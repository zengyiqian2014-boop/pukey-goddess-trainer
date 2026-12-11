-- IPC and validation only. Game calls must be supplied by verified handlers.
-- UE4SS v4 timers: https://docs.ue4ss.com/v4.0.0/upgrade-guide.html
-- Compatibility fallback: documented LoopAsync + ExecuteInGameThread.
-- The installer/native UI must create C:\codex_trainer before start().
local M = {}
local json_ok, json = pcall(require, "json")
local active_instance
local ROOT = [[C:\codex_trainer\]]
local FILES = {
    state = ROOT .. "state.json",
    request = ROOT .. "request.json",
    response = ROOT .. "response.json",
}
local FEATURE = {
    ping = "ping", -- Internal read-only operation; never dispatch a game handler.
    coins = "coins", alcohol = "alcohol", give_card = "cards",
    max_health = "max_health", reveal = "reveal", level = "level",
    max_alcohol = "max_alcohol", hand_limit = "hand_limit",
    rules = "rules", rule_value = "rule_values",
    rules_catalog = "rules_catalog",
    level_test = "level_test",
    card_max = "card_max", card_boost = "card_boost",
    card_alcohol_unlock = "card_alcohol_unlock",
}
local REQUEST_LIMIT, OUTPUT_LIMIT = 16384, 262144
local POLL_INTERVAL_MS, STATE_PUBLISH_TICKS = 100, 2

local function message(value, fallback)
    local text = type(value) == "string" and value or fallback
    text = text or "操作未完成"
    text = text:gsub("[%z\1-\8\11\12\14-\31\127]", " ")
    if #text > 1024 then
        local cut = 1024
        while cut > 0 do
            local next_byte = text:byte(cut + 1)
            if not next_byte or next_byte < 128 or next_byte > 191 then break end
            cut = cut - 1
        end
        text = text:sub(1, cut)
    end
    return text
end

local function read_limited(path, limit)
    local file = io.open(path, "rb")
    if not file then return nil end -- Missing/briefly locked requests are retried.
    local ok, bytes = pcall(file.read, file, limit + 1)
    pcall(file.close, file)
    if not ok or type(bytes) ~= "string" then return nil end
    return bytes, #bytes > limit
end

local function atomic_write(path, value)
    local encoded_ok, payload = pcall(json.encode, value)
    if not encoded_ok or type(payload) ~= "string" or #payload > OUTPUT_LIMIT then
        return false, "状态或响应无法序列化，或超过大小限制"
    end
    local temporary, backup = path .. ".tmp", path .. ".previous"
    local file = io.open(temporary, "wb")
    if not file then return false, "无法写入通信目录，请检查目录是否存在" end
    local wrote, write_error = pcall(function()
        local result, err = file:write(payload)
        if not result then error(err or "write failed", 0) end
        result, err = file:flush()
        if not result then error(err or "flush failed", 0) end
    end)
    local closed_ok, closed = pcall(file.close, file)
    if not wrote or not closed_ok or not closed then
        os.remove(temporary)
        return false, "保存通信文件失败：" .. message(write_error, "关闭文件失败")
    end
    if os.rename(temporary, path) then return true end
    -- Windows CRT rename may refuse to replace an existing file. Preserve the
    -- old file before replacing it; roll it back if the second rename fails.
    -- This fallback has a brief visibility gap, which readers must tolerate.
    local old = io.open(path, "rb")
    if not old then
        os.remove(temporary)
        return false, "无法发布通信文件"
    end
    old:close()
    local stale = io.open(backup, "rb")
    if stale then
        stale:close()
        if not os.remove(backup) then
            os.remove(temporary)
            return false, "无法清理旧的通信备份"
        end
    end
    if not os.rename(path, backup) then
        os.remove(temporary)
        return false, "通信文件正被占用，将稍后重试"
    end
    if os.rename(temporary, path) then
        os.remove(backup)
        return true
    end
    local restored = os.rename(backup, path)
    os.remove(temporary)
    return false, restored and "通信文件发布失败，已恢复旧文件"
        or "通信文件发布失败，旧文件保留在 .previous 备份中"
end

local function integer(value, minimum, maximum)
    return type(value) == "number" and value == value
        and value >= minimum and value <= maximum and value % 1 == 0
end

local function identifier(value, limit)
    return type(value) == "string" and #value > 0 and #value <= limit
        and value:match("^[A-Za-z0-9_./:%-]+$") ~= nil
end

local function valid_request_id(value)
    return identifier(value, 128)
end

local function sanitize(request)
    if type(request) ~= "table" or request.protocol ~= 1
        or not valid_request_id(request.id) then
        return nil, "请求协议或请求编号无效"
    end
    if type(request.action) ~= "string" or not FEATURE[request.action] then
        return nil, "不支持的操作"
    end
    -- Unknown fields never reach game handlers.
    local clean = { protocol = 1, id = request.id, action = request.action }
    local action = request.action
    if action == "coins" then
        if not integer(request.value, 0, 2147483647) then
            return nil, "鬼币必须是 0 到 2147483647 的整数"
        end
        clean.value = request.value
    elseif action == "alcohol" then
        if not identifier(request.drink_id, 192) then return nil, "酒品编号无效" end
        if type(request.value) ~= "number" or request.value ~= request.value
            or request.value < -99 or request.value > 99 or request.value % 1 ~= 0 then
            return nil, "酒精度数必须是 -99 到 99 的整数"
        end
        clean.drink_id, clean.value = request.drink_id, request.value
    elseif action == "give_card" then
        if not identifier(request.card_id, 192) then return nil, "卡牌编号无效" end
        if not integer(request.count, 1, 99) then return nil, "卡牌数量必须是 1 到 99 的整数" end
        clean.card_id, clean.count = request.card_id, request.count
    elseif action == "max_health" or action == "max_alcohol" then
        if request.who ~= "player" and request.who ~= "opponent" then
            return nil, "请选择玩家或女神"
        end
        if not integer(request.value, 1, 1000000) then
            return nil, "上限必须是 1 到 1000000 的整数"
        end
        clean.who, clean.value = request.who, request.value
    elseif action == "reveal" or action == "card_max" or action == "card_boost" or action == "card_alcohol_unlock" then
        if type(request.enabled) ~= "boolean" then return nil, "显示度数开关必须是布尔值" end
        clean.enabled = request.enabled
    elseif action == "level" or action == "level_test" then
        if not integer(request.level_id, -2147483648, 2147483647) then
            return nil, "关卡编号必须是有效整数"
        end
        clean.level_id = request.level_id
    elseif action == "hand_limit" then
        if not integer(request.value, 1, 1000) then return nil, "手牌上限必须是 1 到 1000 的整数" end
        clean.value = request.value
    elseif action == "rules" then
        if not identifier(request.rule_id, 256) then return nil, "规则编号无效" end
        if type(request.enabled) ~= "boolean" then return nil, "规则启用状态无效" end
        clean.rule_id, clean.enabled = request.rule_id, request.enabled
    elseif action == "rule_value" then
        if not identifier(request.rule_id, 256) or not identifier(request.field_id, 256) then
            return nil, "规则或数值字段编号无效"
        end
        if type(request.value) ~= "number" or request.value ~= request.value
            or request.value < -1000000000 or request.value > 1000000000 then
            return nil, "规则数值必须是有效数字"
        end
        clean.rule_id, clean.field_id, clean.value = request.rule_id, request.field_id, request.value
    end
    return clean
end

function M.start(handlers)
    if active_instance and active_instance.active then return nil, "通信模块已在运行" end
    if not json_ok or type(json) ~= "table" or type(json.encode) ~= "function"
        or type(json.decode) ~= "function" then return nil, "缺少 JSON 模块" end
    if type(handlers) ~= "table" or type(handlers.status) ~= "function" then
        return nil, "缺少已验证的状态读取接口"
    end
    local modern_timer = type(LoopInGameThreadWithDelay) == "function"
    if not modern_timer and (type(LoopAsync) ~= "function"
        or type(ExecuteInGameThread) ~= "function") then
        return nil, "当前 UE4SS 不支持需要的游戏线程调度接口"
    end
    local controller = { active = true }
    local responses, last_raw, pending_response = {}, nil, nil
    local snapshot, verified, status_ok, status_message = {}, {}, false, "正在读取游戏状态"
    local ticks_since_state, busy, queued, loop_handle = STATE_PUBLISH_TICKS - 1, false, false, nil

    local function refresh_status()
        local ok, result, verification = pcall(handlers.status)
        if ok and type(result) == "table" then
            local encoded_ok, encoded = pcall(json.encode, result)
            if encoded_ok and type(encoded) == "string" and #encoded <= OUTPUT_LIMIT then
                local decoded_ok, decoded = pcall(json.decode, encoded)
                if decoded_ok and type(decoded) == "table" then
                    snapshot = decoded
                    verified = type(verification) == "table" and verification
                        or type(decoded.verified_features) == "table" and decoded.verified_features or {}
                    status_ok = true
                    status_message = message(decoded.message, "")
                    return
                end
            end
        end
        snapshot, verified, status_ok = {}, {}, false
        status_message = ok and "游戏状态暂时不可读取或无法序列化"
            or "读取游戏状态失败：" .. message(result, "未知错误")
    end

    local function capabilities()
        local available = {}
        for action, key in pairs(FEATURE) do
            if action == "ping" then
                available.ping = status_ok
            else
                available[key] = status_ok and verified[key] == true
                    and type(handlers[action]) == "function"
            end
        end
        return available
    end

    local function publish_state()
        refresh_status()
        local state = {}
        for key, value in pairs(snapshot) do
            if type(key) == "string" then state[key] = value end
        end
        state.protocol = 1
        state.state_update_interval_ms = POLL_INTERVAL_MS * STATE_PUBLISH_TICKS
        state.ready = status_ok and snapshot.ready ~= false
        state.features = capabilities()
        state.verified_features = state.features
        state.message = status_message
        local ok, err = atomic_write(FILES.state, state)
        if not ok then status_message = message(err, "通信文件暂时不可写入") end
    end

    local function flush_response()
        if pending_response then
            if atomic_write(FILES.response, pending_response) then pending_response = nil end
        end
    end

    local function respond(id, action, ok, text, code)
        local response = {
            protocol = 1, id = id or "", action = action or "",
            ok = ok == true, message = message(text, ok and "已完成" or "操作未完成"),
            code = code,
        }
        if valid_request_id(id) then responses[id] = response end
        pending_response = response
        flush_response()
    end

    -- Suppress replay of the last acknowledged request after a normal mod reload.
    local previous = read_limited(FILES.response, OUTPUT_LIMIT)
    if previous then
        local ok, response = pcall(json.decode, previous)
        if ok and type(response) == "table" and response.protocol == 1
            and valid_request_id(response.id) and type(response.ok) == "boolean" then
            responses[response.id] = {
                protocol = 1, id = response.id,
                action = FEATURE[response.action] and response.action or "",
                ok = response.ok, message = message(response.message, "请求已处理"),
                code = type(response.code) == "string" and response.code or "previous_response",
            }
        end
    end

    local function poll_request()
        -- Back pressure: preserve a failed acknowledgement without rerunning its action.
        if pending_response then flush_response(); return end
        local raw, oversized = read_limited(FILES.request, REQUEST_LIMIT)
        if not raw or raw == last_raw then return end
        last_raw = raw
        if oversized then respond(nil, nil, false, "请求文件超过大小限制", "invalid_request"); return end
        local decoded_ok, request = pcall(json.decode, raw)
        if not decoded_ok or type(request) ~= "table" then
            respond(nil, nil, false, "请求不是有效的 JSON 对象", "invalid_request")
            return
        end
        local id = valid_request_id(request.id) and request.id or nil
        local clean, validation_error = sanitize(request)
        if not clean then
            respond(id, FEATURE[request.action] and request.action or nil,
                false, validation_error, "invalid_request")
            return
        end
        -- Validate the whole request before considering an ID-cache hit. An
        -- invalid action/protocol must never inherit an earlier successful ACK.
        if responses[clean.id] then
            pending_response = responses[clean.id]
            flush_response()
            return
        end
        refresh_status()
        if clean.action == "ping" then
            -- A readable status is sufficient: ping checks the bridge even if
            -- gameplay itself is not ready. File publication alone is not a pass.
            respond(clean.id, "ping", status_ok,
                status_ok and "通信与状态读取正常" or "通信已连通，但" .. status_message,
                status_ok and "pong" or "unavailable")
            return
        end
        local key = FEATURE[clean.action]
        if not status_ok or verified[key] ~= true or type(handlers[clean.action]) ~= "function" then
            respond(id, clean.action, false, "该功能尚未完成游戏内验证，当前不可用", "unavailable")
            return
        end
        local called, ok, result_message = pcall(handlers[clean.action], clean)
        if not called then
            respond(id, clean.action, false, "执行失败：" .. message(ok, "未知错误"), "handler_error")
        else
            respond(id, clean.action, ok == true, result_message, ok == true and "ok" or "not_applied")
        end
    end

    local function tick()
        if not controller.active or busy then return end
        busy = true
        local ok, err = pcall(function()
            poll_request()
            ticks_since_state = ticks_since_state + 1
            -- Read current native values five times per second; never reuse a
            -- previous publication as a fresh reading.
            if ticks_since_state >= STATE_PUBLISH_TICKS then
                ticks_since_state = 0
                publish_state()
            end
        end)
        if not ok then
            status_ok, verified = false, {}
            status_message = "通信处理失败：" .. message(err, "未知错误")
        end
        busy = false
    end

    function controller.stop()
        controller.active = false
        if modern_timer and loop_handle and type(CancelDelayedAction) == "function" then
            pcall(CancelDelayedAction, loop_handle)
        end
        if active_instance == controller then active_instance = nil end
    end

    local scheduled, result = pcall(function()
        if modern_timer then
            return LoopInGameThreadWithDelay(POLL_INTERVAL_MS, tick)
        end
        return LoopAsync(POLL_INTERVAL_MS, function()
            if not controller.active then return true end
            if queued or busy then return false end
            queued = true
            local ok = pcall(ExecuteInGameThread, function()
                tick()
                queued = false
            end)
            if not ok then queued = false end
            return false
        end)
    end)
    if not scheduled then
        controller.active = false
        return nil, "无法启动游戏线程轮询：" .. message(result, "未知错误")
    end
    loop_handle, active_instance = result, controller
    return controller
end

return M

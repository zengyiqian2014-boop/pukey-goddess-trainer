-- Local trainer bridge. Only the fixed installed binding modules are loaded.
-- Requests are handled by trainer-core's explicit action/parameter whitelist.
local source = debug.getinfo(1, "S").source:gsub("^@", "")
local DIR = source:match("^(.*[/\\])") or ""
package.path = DIR .. "?.lua;" .. package.path
local core = dofile(DIR .. "trainer-core.lua")
local modules = {}
local MODULE_NAMES = {"bindings-coin-level", "bindings-drinks", "bindings-cards", "bindings-rules", "bindings-card-upgrades", "bindings-card-alcohol-limits"}
local ACTIONS = {"coins", "alcohol", "give_card", "max_health", "max_alcohol", "reveal", "level", "level_test", "hand_limit", "rules", "rule_value", "rules_catalog", "card_max", "card_boost", "card_alcohol_unlock"}
local reloadToken, lastSnapshot, lastVerified = nil, nil, nil
local lastStatusAt = -100
local loadMessages = {}
local function readPrivateFlag(name)
    local f = io.open([[C:\codex_trainer\]] .. name, "rb")
    if not f then return "" end
    local text = f:read(128) or ""
    f:close()
    return text:match("^%s*(.-)%s*$")
end

local function loadModules()
    local nextModules, errors = {}, {}
    for _, name in ipairs(MODULE_NAMES) do
        local chunk, reason = loadfile(DIR .. name .. ".lua")
        if chunk then
            local ok, result = pcall(chunk)
            if ok and type(result) == "table" then nextModules[name] = result
            else errors[#errors + 1] = name .. ": " .. tostring(result) end
        elseif modules[name] then
            errors[#errors + 1] = name .. ": " .. tostring(reason)
        end
        if not nextModules[name] then nextModules[name] = modules[name] end
    end
    local level = nextModules["bindings-coin-level"]
    if level and type(level.set_level_flow_verified) == "function" then
        level.set_level_flow_verified(readPrivateFlag("level-flow-verified.txt") == "27229662")
    end
    modules, loadMessages = nextModules, errors
    lastSnapshot, lastVerified, lastStatusAt = nil, nil, -100
    print("[BacchusTrainer] Binding modules refreshed\n")
end

local function readReloadToken()
    local f = io.open([[C:\codex_trainer\reload.txt]], "rb")
    if not f then return "initial" end
    local token = f:read(128) or "initial"
    f:close()
    return token
end

local function status()
    local token = readReloadToken()
    if token ~= reloadToken then reloadToken = token; loadModules() end
    local now = os.time()
    if lastSnapshot and now == lastStatusAt then return lastSnapshot, lastVerified end
    local merged = {ready = true, bridge_revision=4, alcohol_range={min=-99,max=99}, message = "已连接游戏；功能随当前场景更新"}
    local verified = {}
    for _, name in ipairs(MODULE_NAMES) do
        local mod = modules[name]
        if mod then
            if type(mod.tick)=="function" then
                local tickOK,tickError=pcall(mod.tick)
                if not tickOK then merged.message="部分功能等待游戏状态："..tostring(tickError):sub(1,300) end
            end
            local getter = mod.snapshot or mod.status
            if type(getter) == "function" then
                local ok, result, capabilities = pcall(getter)
                if ok and type(result) == "table" then
                    for key, value in pairs(result) do
                        if key ~= "verified_features" and key ~= "features" and key ~= "message" and key ~= "ready" then
                            merged[key] = value
                        end
                    end
                    capabilities = type(capabilities) == "table" and capabilities or result.verified_features or result.features
                    if type(capabilities) == "table" then
                        for key, value in pairs(capabilities) do
                            if value == true then verified[key] = true end
                        end
                    end
                elseif not ok then
                    merged.message = "部分功能等待游戏状态：" .. tostring(result):sub(1, 300)
                end
            end
        end
    end
    if #loadMessages > 0 then merged.message = "组件刷新失败：" .. loadMessages[1]:sub(1, 300) end
    local level = modules["bindings-coin-level"]
    verified.level_test = readPrivateFlag("enable-level-test.txt") == "27229662"
        and level ~= nil and type(level.level_test) == "function"
    merged.verified_features = verified
    lastSnapshot, lastVerified, lastStatusAt = merged, verified, now
    return merged, verified
end

local handlers = {status = status}
for _, name in ipairs(ACTIONS) do
    local action = name
    handlers[action] = function(request)
        for _, moduleName in ipairs(MODULE_NAMES) do
            local mod = modules[moduleName]
            local fn = mod and (mod[action] or (mod.handlers and mod.handlers[action]))
            if type(fn) == "function" then
                local ok, message = fn(request)
                lastSnapshot, lastStatusAt = nil, -100
                return ok, message
            end
        end
        return false, "该功能仍在接入"
    end
end

loadModules()
reloadToken = readReloadToken()
local controller, errorMessage = core.start(handlers)
if not controller then error("Bacchus trainer bridge: " .. tostring(errorMessage)) end
print("[BacchusTrainer] Local bridge started; game state only, no network\n")

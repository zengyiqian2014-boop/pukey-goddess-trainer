-- Real trainer-core + rxi JSON, with every IPC operation and timer in memory.
local directory = assert(arg[1], "missing backend directory")
local json = assert(loadfile(directory .. "/json.lua"))()
local ROOT = [[C:\codex_trainer\]]
local REQUEST, RESPONSE, STATE = ROOT .. "request.json", ROOT .. "response.json", ROOT .. "state.json"
local passed = 0

local function harness(without_ping_handler)
    local h = { files = {}, status_calls = 0, business_calls = 0, mode = "valid", blocked = false }
    local function checked_path(path)
        assert(type(path) == "string" and path:sub(1, #ROOT) == ROOT, "unexpected IPC path")
        local name = path:sub(#ROOT + 1)
        assert(name:match("^[a-z%.]+$"), "unexpected IPC filename")
        return path
    end
    local fake_io = {}
    function fake_io.open(path, mode)
        checked_path(path)
        assert(mode == "rb" or mode == "wb", "unexpected file mode")
        if mode == "rb" and h.files[path] == nil then return nil end
        if mode == "wb" and h.blocked and path == RESPONSE .. ".tmp" then return nil end
        if mode == "wb" then h.files[path] = "" end
        local file = { closed = false }
        function file:read(limit)
            assert(not self.closed and mode == "rb")
            return h.files[path]:sub(1, limit)
        end
        function file:write(bytes)
            assert(not self.closed and mode == "wb")
            h.files[path] = h.files[path] .. bytes
            return self
        end
        function file:flush() assert(not self.closed); return true end
        function file:close() self.closed = true; return true end
        return file
    end
    local fake_os = {}
    function fake_os.remove(path)
        checked_path(path)
        if h.files[path] == nil then return nil end
        h.files[path] = nil; return true
    end
    function fake_os.rename(source, target)
        checked_path(source); checked_path(target)
        -- Exercise the Windows replacement fallback, not POSIX overwrite.
        if h.files[source] == nil or h.files[target] ~= nil then return nil end
        h.files[target], h.files[source] = h.files[source], nil
        return true
    end
    local env = setmetatable({ io = fake_io, os = fake_os }, { __index = _G })
    env.require = function(name) assert(name == "json"); return json end
    env.LoopInGameThreadWithDelay = function(delay, callback)
        assert(delay == 100 and h.callback == nil)
        h.callback = callback; return 1
    end
    env.CancelDelayedAction = function(handle) assert(handle == 1) end
    local core = assert(loadfile(directory .. "/trainer-core.lua", "t", env))()
    local handlers = {}
    function handlers.status()
        h.status_calls = h.status_calls + 1
        if h.mode == "throw" then error("isolated status failure") end
        if h.mode == "nil" then return nil end
        if h.mode == "invalid" then return "not a status table" end
        if h.mode == "cycle" then local t = {}; t.self = t; return t end
        if h.mode == "oversized" then return { message = string.rep("x", 262145) } end
        return { ready = h.mode ~= "not_gameplay_ready", bridge_revision = 5,
            message = "isolated readable status", coins = 7 }, { coins = true }
    end
    for _, action in ipairs({ "ping", "coins", "alcohol", "give_card", "max_health",
        "max_alcohol", "reveal", "level", "level_test", "hand_limit", "rules",
        "rule_value", "rules_catalog", "card_max", "card_boost", "card_alcohol_unlock" }) do
        handlers[action] = function() h.business_calls = h.business_calls + 1; return true, "mock business ACK" end
    end
    if without_ping_handler then handlers.ping = nil end
    h.controller = assert(core.start(handlers))
    function h:tick() self.callback() end
    function h:send(request, suffix)
        self.files[REQUEST] = json.encode(request) .. (suffix or "")
        self:tick()
        return self.files[RESPONSE] and json.decode(self.files[RESPONSE]) or nil
    end
    function h:state() return json.decode(assert(self.files[STATE])) end
    h:tick() -- Publish the initial status before request-specific assertions.
    return h
end

local function ping(id) return { protocol = 1, id = id, action = "ping" } end
local function check_ping_handlers(h)
    assert(h.business_calls == 0, "ping/invalid request dispatched a business handler")
    h.controller.stop()
    passed = passed + 1
end

do
    local h = harness()
    assert(h:state().features.ping == true and h:state().bridge_revision == 5)
    local before = h.status_calls
    local r = h:send(ping("probe-1"))
    assert(r.protocol == 1 and r.id == "probe-1" and r.action == "ping")
    assert(r.ok == true and r.code == "pong" and h.status_calls == before + 1)
    check_ping_handlers(h)
end
do
    local h = harness(true)
    assert(h:state().features.ping == true)
    assert(h:send(ping("no-ping-handler")).code == "pong")
    check_ping_handlers(h)
end
do
    local h = harness()
    local r = h:send(ping("duplicate"))
    local before = h.status_calls
    h.mode = "throw"
    local duplicate = h:send(ping("duplicate"), " \n")
    assert(duplicate.id == r.id and duplicate.ok == r.ok and duplicate.code == "pong")
    -- The second request coincides with a normal 200 ms publication. It may
    -- refresh the status once, but the cached pong must survive its failure.
    assert(h.status_calls == before + 1, "duplicate added a request-specific status read")
    check_ping_handlers(h)
end
do
    local h = harness()
    assert(h:send(ping("cached-id")).code == "pong")
    local bad = h:send({ protocol = 1, id = "cached-id", action = "unknown" })
    assert(bad.ok == false and bad.code == "invalid_request", "invalid action inherited a cached pong")
    check_ping_handlers(h)
end
for _, request in ipairs({
    { protocol = 1, id = "bad id", action = "ping" },
    { protocol = 1, id = "", action = "ping" },
    { protocol = 2, id = "wrong-protocol", action = "ping" },
    { protocol = 1, id = "unknown-action", action = "unknown" },
}) do
    local h = harness()
    local before = h.status_calls
    local r = h:send(request)
    assert(r.ok == false and r.code == "invalid_request" and h.status_calls == before)
    check_ping_handlers(h)
end
for _, mode in ipairs({ "throw", "nil", "invalid", "cycle", "oversized" }) do
    local h = harness()
    h.mode = mode
    local r = h:send(ping("status-" .. mode))
    assert(r.id == "status-" .. mode and r.action == "ping")
    assert(r.ok == false and r.code == "unavailable" and #r.message > 0)
    for _ = 1, 5 do h:tick() end
    assert(h:state().features.ping == false and h:state().ready == false)
    check_ping_handlers(h)
end
do
    local h = harness()
    h.mode = "not_gameplay_ready"
    local r = h:send(ping("readable-not-playing"))
    assert(r.ok == true and r.code == "pong", "readable bridge was confused with gameplay readiness")
    check_ping_handlers(h)
end
do
    local h = harness()
    local request = ping("ignored-extra-fields")
    request.value, request.drink_id, request.enabled = 123, "left", true
    assert(h:send(request).code == "pong")
    check_ping_handlers(h)
end
do
    local h = harness()
    h.blocked = true
    local before = h.status_calls
    assert(h:send(ping("locked-response")) == nil)
    assert(h.status_calls == before + 1)
    h:tick()
    assert(h.files[RESPONSE] == nil and h.status_calls == before + 2)
    h.blocked = false; h:tick()
    local r = json.decode(assert(h.files[RESPONSE]))
    assert(r.id == "locked-response" and r.ok == true and r.code == "pong")
    assert(h.status_calls == before + 2, "response retry reprocessed a request")
    check_ping_handlers(h)
end
do
    -- Existing business actions still route after their own capability checks.
    local h = harness()
    local r = h:send({ protocol = 1, id = "coins-regression", action = "coins", value = 9 })
    assert(r.ok == true and r.code == "ok" and h.business_calls == 1)
    h.controller.stop()
end

print(passed .. " isolated core polling cases passed; all ping paths called zero business handlers; no real IPC I/O")

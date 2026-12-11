-- Reflection bindings for the captured UE 5.8.4 / public build 27229662.
-- Call snapshot/handlers only on the game thread (trainer-core does this).
-- No offsets, console commands, automatic saves, or raw native calls.
-- Signatures verified in game-reflection.json:
-- BCS_PlayerProgressSubsystem.GetCoin() -> int32 (parameter buffer: 4 bytes)
-- BCS_PlayerProgressSubsystem.SetCoin(NewCoin: int32) -> void (4 bytes)
-- IsSaving()/IsDirty() -> bool (1 byte each)
-- GetCurrentGameLevel()/GetCurrentRoundIndex()/GetCurrentLevelRoundIndex()/
-- GetCurrentLevelWinCount() -> int32 (4 bytes each).
-- Level switching uses real Chobi native commands through CBS_ScriptInstance,
-- not CBS_Command.Execute (that reflected Blueprint event is a native no-op).
-- The core reload chain was reviewed after an actual Boot -> level 3 test.
-- Anytime requests select a target immediately; tick executes only after save/
-- loading/world checks and the native CBS AbortAll/idle barrier pass. The new
-- in-room and active-CBS interruptions to level 3 have historical receipts
-- on this build; these receipts do not verify every level or game mode.
local M = {}
local W = require("ue-wrappers")
local CLASS = "/Script/Bacchus.BCS_PlayerProgressSubsystem"
local SHORT_CLASS = "BCS_PlayerProgressSubsystem"
local BOOT_WORLD_PATH = "/Game/Bacchus/Maps/Boot.Boot"
local OBJECT_KINDS = { UObject = true, AActor = true, UClass = true, UStruct = true, UFunction = true, UWorld = true, UEnum = true }
local LEVEL_UNAVAILABLE = "核心重载链已完成第3关现场验证，等待启用本构建的验证标记"
local REVIEWED_CORE_PROOF = {
    build = 27229662, entrypoint = "idle_boot_menu_normal_save", requested_level = 3,
    evidence_file = "level3-after-travel.json", reviewed = true,
    prepare_return = true, retry_completed_state = 4, reset_return = true, reload_completed_state = 4,
    new_world_observed = true, current_level = 3, current_level_round_index = 1,
    current_round_index = 8, opponent_alcohol_max = 66,
    round_note = "1为关卡内轮数；该现场文件的全局current_round_index为8",
    separate_root_report = "DA_GameLevel_03 / LevelIndex3 / Round1.FamAlcoholMax66，与实际对手66一致",
    beforestart_widget_observed = false,
}
local REVIEWED_INTERRUPTION_PROOF = {
    build = 27229662, reviewed = true,
    scope = "historical_normal_mode_room_and_active_CBS_to_level_3",
    room_restart = { target = 3, level_round_before = 2, level_round_after = 1,
        director_absent_reported_by_operator = true,
        scripts_running_before = false, abort_all_call_ok = true, scripts_running_after = false,
        retry_state = 4, reset_return = true, reload_state = 4,
        request_completed = true, new_world_observed = true },
    active_CBS_restart = { target = 3, scripts_running_before = true,
        abort_all_call_ok = true, scripts_running_after = false,
        retry_state = 4, reset_return = true, reload_state = 4,
        request_completed = true, new_world_observed = true },
    per_attempt_scene_validated_is_not_overridden = true,
    limits = "Historical build-specific flow evidence; other target levels and game modes remain separate tests",
}
local cached_progress
local retained_scripts = {}
local level_flow_verified = false
local last_level_message = LEVEL_UNAVAILABLE
local pending_level
local last_world_diagnostics = {}
local last_level_attempt
local cached_script_classes, cached_script_diagnostic, script_checked_at
local queued_request, travel_pending, stable_execution_context
local request_serial, last_tick_at = 0, -math.huge
local TRAVEL_TIMEOUT_SECONDS = 60

local function integer(value, low, high)
    return type(value) == "number" and value == value
        and value >= low and value <= high and value % 1 == 0
end

local valid_object = W.validObject
local unwrap_object = W.unwrap

-- Use only the wrapper's raw export table for native API methods. A protected
-- metatable or a LocalObject IsValid export does not establish UObject type.
local function object_api(object, method, ...)
    object = unwrap_object(object)
    if not valid_object(object) then error("not a whitelisted UObject wrapper", 0) end
    local fn = W.exported(object, method)
    if not fn then error("missing UObject export: " .. method, 0) end
    return fn(object, ...)
end

-- Property/FName values originate in the documented metadata callbacks. Their
-- own raw exports are safe to inspect without pretending they are UObjects.
local function metadata_api(value, method, ...)
    if not W.kind(value) then error("unknown metadata wrapper", 0) end
    local fn = W.exported(value, method)
    if not fn then error("missing metadata export: " .. method, 0) end
    return fn(value, ...)
end

local function game_call(object, method, ...)
    local ok, value = W.call(object, method, ...)
    if not ok then error(tostring(value), 0) end
    return value
end

local function write_member(object, field, value)
    object = unwrap_object(object)
    if not valid_object(object) then error("not a writable UObject wrapper", 0) end
    object[field] = value
end

local function array_element(array, index)
    array = unwrap_object(array)
    if type(array) == "table" and W.kind(array) == nil then return unwrap_object(rawget(array, index)) end
    if W.kind(array) ~= "TArray" then error("Commands did not return a TArray wrapper", 0) end
    return unwrap_object(array[index])
end

-- Live UE4SS evidence on this host: different Lua wrappers for the same UObject
-- compare unequal. Runtime identity must use valid, nonzero UObject addresses;
-- matching display names alone is insufficient for a gameplay/ownership guard.
local function same_object(left, right)
    left, right = unwrap_object(left), unwrap_object(right)
    if not valid_object(left) or not valid_object(right) then return false end
    local got_left, left_address = pcall(object_api, left, "GetAddress")
    local got_right, right_address = pcall(object_api, right, "GetAddress")
    return got_left and got_right and type(left_address) == "number"
        and type(right_address) == "number" and left_address > 0
        and right_address > 0 and left_address == right_address
end

local function object_name(object)
    object = unwrap_object(object)
    if not valid_object(object) then return nil end
    local ok, name = pcall(object_api, object, "GetFullName")
    return ok and type(name) == "string" and name or nil
end

-- The shipped UEHelpers obtains the viewport from FindFirstOf('Engine').
-- The viewport's reflected World is the active play world. Do not infer this
-- from a map filename or a stale GameInstanceSubsystem's GetWorld() result.
local function play_world()
    local diagnostic = { route = "Engine.GameViewport.World", found = false }
    last_world_diagnostics = diagnostic
    if type(FindFirstOf) ~= "function" then return nil end
    local ok, engine = pcall(FindFirstOf, "Engine")
    if ok then engine = unwrap_object(engine) end
    if not ok or not valid_object(engine) then diagnostic.failed = "engine"; return nil end
    diagnostic.engine = object_name(engine)
    local got_viewport, viewport = pcall(W.read, engine, "GameViewport")
    if not got_viewport or not valid_object(viewport) then diagnostic.failed = "viewport"; return nil end
    diagnostic.viewport = object_name(viewport)
    local got_world, world = pcall(W.read, viewport, "World")
    if not got_world or not valid_object(world) then diagnostic.failed = "viewport_world"; return nil end
    diagnostic.world = object_name(world)
    diagnostic.found = true
    return world
end

local function subsystem(world, method, class_path)
    if not valid_object(world) or type(StaticFindObject) ~= "function" then return nil end
    local ok, result = pcall(function()
        local library = StaticFindObject("/Script/Engine.Default__SubsystemBlueprintLibrary")
        local class = StaticFindObject(class_path)
        if not valid_object(library) or not valid_object(class) then return nil end
        -- JMAP: (ContextObject: UObject*, Class: UClass*) -> UObject*.
        return game_call(library, method, world, class)
    end)
    if ok and valid_object(result) then return result end
    return nil
end

local function progress_instance(object)
    if not valid_object(object) then return false end
    local ok, correct = pcall(object_api, object, "IsA", CLASS)
    if not ok or correct ~= true then return false end
    local named, full_name = pcall(object_api, object, "GetFullName")
    return named and type(full_name) == "string"
        and not full_name:find("Default__", 1, true)
end

local function get_progress()
    local world = play_world()
    local live = subsystem(world, "GetGameInstanceSubsystem", CLASS)
    if progress_instance(live) then cached_progress = live; return live end
    if progress_instance(cached_progress) then return cached_progress end
    cached_progress = nil
    if type(FindFirstOf) == "function" then
        local ok, object = pcall(FindFirstOf, SHORT_CLASS)
        if ok and progress_instance(object) then
            cached_progress = object
            return object
        end
    end
    if type(FindAllOf) == "function" then
        local ok, objects = pcall(FindAllOf, SHORT_CLASS)
        if ok and type(objects) == "table" then
            for _, object in pairs(objects) do
                object = unwrap_object(object)
                if progress_instance(object) then
                    cached_progress = object
                    return object
                end
            end
        end
    end
    return nil
end

local function reflected_member(object, name)
    local ok, value = pcall(W.read, object, name)
    if not ok then return false end
    return type(value) == "function" or (type(value) == "userdata" and valid_object(value))
end

local function read_integer(object, method)
    local ok, value = pcall(game_call, object, method)
    if ok then value = unwrap_object(value) end
    if ok and integer(value, -2147483648, 2147483647) then return value end
    return nil
end

local function read_boolean(object, method)
    local ok, value = pcall(game_call, object, method)
    if ok then value = unwrap_object(value) end
    if ok and type(value) == "boolean" then return value end
    return nil
end

local function find_instance(short_name, class_name, world)
    if type(FindAllOf) ~= "function" then return nil end
    local ok, objects = pcall(FindAllOf, short_name)
    if not ok or type(objects) ~= "table" then return nil end
    for _, object in pairs(objects) do
        object = unwrap_object(object)
        local good, matches = pcall(function()
            return valid_object(object) and object_api(object, "IsA", class_name)
                and not object_api(object, "GetFullName"):find("Default__", 1, true)
                and (world == nil or same_object(object_api(object, "GetOuter"), world))
        end)
        if good and matches then return object end
    end
    return nil
end

local function property_matches(class, field, kind)
    local diagnostic = { name = field, expected = kind, found = false, matches = false }
    local ok, error_value = pcall(function()
        object_api(class, "ForEachProperty", function(property)
            if metadata_api(metadata_api(property, "GetFName"), "ToString") == field then
                diagnostic.found = true
                diagnostic.property = metadata_api(property, "GetFullName")
                diagnostic.matches = PropertyTypes and PropertyTypes[kind] ~= nil
                    and metadata_api(property, "IsA", PropertyTypes[kind]) == true
            end
        end)
    end)
    if not ok then diagnostic.error = tostring(error_value):sub(1, 160) end
    return ok and diagnostic.matches == true, diagnostic
end

local function function_matches(path, expected)
    local diagnostic = { path = path, matches = false, properties = {} }
    local ok, error_value = pcall(function()
        local fn = unwrap_object(StaticFindObject(path))
        if not valid_object(fn) then diagnostic.failed = "not_found"; return end
        diagnostic.object = object_name(fn)
        if diagnostic.object ~= "Function " .. path then diagnostic.failed = "function_identity"; return end
        if (object_api(fn, "GetFunctionFlags") & 0x400) == 0 then diagnostic.failed = "not_native"; return end
        local count, wanted, correct = 0, 0, true
        for _ in pairs(expected) do wanted = wanted + 1 end
        object_api(fn, "ForEachProperty", function(property)
            count = count + 1
            local field = metadata_api(metadata_api(property, "GetFName"), "ToString")
            local kind = expected[field]
            local matches = kind and PropertyTypes and PropertyTypes[kind] ~= nil
                and metadata_api(property, "IsA", PropertyTypes[kind]) == true
            diagnostic.properties[#diagnostic.properties + 1] = {
                name = field, expected = kind, property = metadata_api(property, "GetFullName"), matches = matches == true,
            }
            if not matches then correct = false end
        end)
        diagnostic.parameter_count = count
        diagnostic.matches = correct and count == wanted
        if not diagnostic.matches then diagnostic.failed = "parameter_names_or_types" end
    end)
    if not ok then diagnostic.error = tostring(error_value):sub(1, 160); diagnostic.failed = "reflection_error" end
    return ok and diagnostic.matches == true, diagnostic
end

local function script_classes()
    if cached_script_classes and os.time() - (script_checked_at or 0) < 5 then
        local valid = true
        for _, class in pairs(cached_script_classes) do if not valid_object(class) then valid = false end end
        if valid then return cached_script_classes, cached_script_diagnostic end
    end
    local diagnostic = { ready = false, classes = {}, properties = {}, functions = {}, required_contexts = {} }
    if type(StaticFindObject) ~= "function" or type(StaticConstructObject) ~= "function" then
        diagnostic.failed = "StaticFindObject_or_StaticConstructObject"
        return nil, diagnostic
    end
    local result = {}
    for key, path in pairs({
        asset = "/Script/ChobiScript.CBS_ScriptAsset",
        instance = "/Script/ChobiScript.CBS_ScriptInstance",
        context = "/Script/Bacchus.BCS_ChobiContext",
        retry = "/Script/Bacchus.BCS_ChobiCommand_ContinueToGameLevelOnRetry",
        reload = "/Script/Bacchus.BCS_ChobiCommand_ContinueGame",
    }) do
        local ok, object = pcall(StaticFindObject, path)
        if ok then object = unwrap_object(object) end
        diagnostic.classes[key] = { path = path, object = object_name(object), valid = ok and valid_object(object) }
        if not ok or not valid_object(object) then diagnostic.failed = "class_" .. key; return nil, diagnostic end
        result[key] = object
    end
    for _, check in ipairs({ { "asset", "Commands", "ArrayProperty" }, { "retry", "GameLevel", "IntProperty" } }) do
        local matches, detail = property_matches(result[check[1]], check[2], check[3])
        diagnostic.properties[check[1] .. "." .. check[2]] = detail
        if not matches then diagnostic.failed = "property_" .. check[1] .. "." .. check[2]; return nil, diagnostic end
    end
    local checks = {
        { "/Script/ChobiScript.CBS_ExecutionContext:Initialize", { InWorldContextObject = "ObjectProperty", InOptionalObject = "ObjectProperty" } },
        { "/Script/ChobiScript.CBS_ScriptInstance:Start", { Asset = "ObjectProperty", InContext = "ObjectProperty", ReturnValue = "BoolProperty" } },
        { "/Script/ChobiScript.CBS_ScriptInstance:GetState", { ReturnValue = "EnumProperty" } },
        { "/Script/ChobiScript.CBS_ScriptInstance:Abort", {} },
        { "/Script/Bacchus.BCS_ChobiContext:GetMainGameSubsystem", { ReturnValue = "ObjectProperty" } },
        { "/Script/Bacchus.BCS_ChobiContext:GetPlayerProgressSubsystem", { ReturnValue = "ObjectProperty" } },
        { CLASS .. ":ResetProgressForNewGame", { ReturnValue = "BoolProperty" } },
        { CLASS .. ":GetGameLevelData", { Level = "IntProperty", ReturnValue = "ObjectProperty" } },
        { CLASS .. ":DoesSaveDataExist", { ReturnValue = "BoolProperty" } },
        { CLASS .. ":PrepareNormalContinueFromTitle", { ReturnValue = "BoolProperty" } },
        { "/Script/ChobiScript.CBS_ScriptSubsystem:IsAnyScriptRunning", { ReturnValue = "BoolProperty" } },
        -- Full JMAP: exec 0x14447feb0 -> native 0x14448adb0. AbortAll
        -- copies RunningInstances then aborts each active script. Instance
        -- Abort cancels current/retained commands and invalidates pending work.
        { "/Script/ChobiScript.CBS_ScriptSubsystem:AbortAll", {} },
    }
    for _, check in ipairs(checks) do
        local matches, detail = function_matches(check[1], check[2])
        diagnostic.functions[#diagnostic.functions + 1] = detail
        if not matches then diagnostic.failed = "signature_" .. check[1]; return nil, diagnostic end
    end
    for _, key in ipairs({ "retry", "reload" }) do
        local path = "/Script/Bacchus.Default__BCS_ChobiCommand_" .. (key == "retry" and "ContinueToGameLevelOnRetry" or "ContinueGame")
        local ok, context_class = pcall(function()
            local default = unwrap_object(StaticFindObject(path))
            return W.read(default, "RequiredContextClass")
        end)
        local matches = ok and same_object(context_class, result.context)
        diagnostic.required_contexts[key] = { expected = object_name(result.context), observed = object_name(context_class), matches = matches == true }
        if not matches then diagnostic.failed = "required_context_" .. key; return nil, diagnostic end
    end
    diagnostic.ready = true
    cached_script_classes, cached_script_diagnostic, script_checked_at = result, diagnostic, os.time()
    return result, diagnostic
end

-- All signatures and ECBS_InstanceState::Completed=4 come from this build's
-- JMAP. Start synchronously advances native commands in its interpreter.
-- v4's reflected ArrayProperty setter accepts a Lua table of object values.
local function run_native_command(world, classes, class, game_level, expected)
    local diagnostic = { stage = "construct_instance", completed = false }
    local ok, result = pcall(function()
        local instance = unwrap_object(StaticConstructObject(classes.instance, world))
        if not valid_object(instance) then error("instance") end
        diagnostic.stage = "construct_asset_context_command"
        local asset = unwrap_object(StaticConstructObject(classes.asset, instance))
        local context_object = unwrap_object(StaticConstructObject(classes.context, instance))
        local command = unwrap_object(StaticConstructObject(class, asset))
        if not valid_object(asset) or not valid_object(context_object)
            or not valid_object(command) then error("command") end
        if game_level ~= nil then
            write_member(command, "GameLevel", game_level)
            diagnostic.game_level_readback = W.read(command, "GameLevel")
            if diagnostic.game_level_readback ~= game_level then error("GameLevel did not roundtrip") end
        end
        diagnostic.stage = "commands_array_roundtrip"
        write_member(asset, "Commands", { command })
        local first = array_element(W.read(asset, "Commands"), 1)
        if not same_object(first, command) then error("command array") end
        diagnostic.stage = "initialize_context"
        game_call(context_object, "Initialize", world, nil)
        local resolved_progress = game_call(context_object, "GetPlayerProgressSubsystem")
        local resolved_main = game_call(context_object, "GetMainGameSubsystem")
        diagnostic.progress_matches = same_object(resolved_progress, expected.progress)
        diagnostic.main_return_kind = W.kind(resolved_main) or type(resolved_main)
        if expected.main == nil then
            -- Menu commands are statically proven to need the progress object,
            -- not a MainGame subsystem. Accept a real null UObject, never an
            -- unsupported local/struct wrapper mistaken for a null pointer.
            diagnostic.main_absent = resolved_main == nil
                or (OBJECT_KINDS[W.kind(resolved_main)] == true and not valid_object(resolved_main))
            if not diagnostic.main_absent then error("menu context unexpectedly resolves a MainGame object or unknown wrapper") end
        else diagnostic.main_matches = same_object(resolved_main, expected.main) end
        if not diagnostic.progress_matches or (expected.main ~= nil and not diagnostic.main_matches) then error("context resolves different game objects") end
        -- Retain handles while the engine runs; these are fresh objects, never
        -- existing assets or class default objects belonging to the game.
        retained_scripts[#retained_scripts + 1] = {
            instance = instance, asset = asset, context = context_object, command = command,
        }
        if #retained_scripts > 2 then table.remove(retained_scripts, 1) end
        diagnostic.stage = "start_script"
        local started = game_call(instance, "Start", asset, context_object)
        diagnostic.start_return_type = type(started)
        if type(started) == "boolean" then diagnostic.start_return = started end
        if type(started) ~= "boolean" or started ~= true then error("start did not return boolean true") end
        local state = game_call(instance, "GetState")
        diagnostic.state_return_type = type(state)
        if type(state) == "number" then diagnostic.state = state end
        if not integer(state, 0, 4) or state ~= 4 then
            game_call(instance, "Abort")
            error("not completed synchronously")
        end
        diagnostic.completed = true
        diagnostic.stage = "completed"
        return true
    end)
    if not ok then diagnostic.error = tostring(result):sub(1, 220) end
    return ok and result == true, diagnostic
end

local function context()
    local result = { can_set_coin = false }
    local progress = get_progress()
    if not progress then
        result.reason = "尚未找到已初始化的玩家进度实例，请先开始或继续游戏"
        return result
    end
    result.progress = progress
    result.coin = read_integer(progress, "GetCoin")
    result.current_level = read_integer(progress, "GetCurrentGameLevel")
    result.round_index = read_integer(progress, "GetCurrentRoundIndex")
    result.level_round_index = read_integer(progress, "GetCurrentLevelRoundIndex")
    result.level_win_count = read_integer(progress, "GetCurrentLevelWinCount")
    result.saving = read_boolean(progress, "IsSaving")
    result.loading = read_boolean(progress, "IsLoading")
    result.dirty = read_boolean(progress, "IsDirty")

    -- SaveData is a reflected BCS_SaveGame object property in the captured JMAP.
    -- Do not initialize/replace a save merely to make a trainer feature available.
    local got_save, save = pcall(W.read, progress, "SaveData")
    result.save_loaded = got_save and valid_object(save)
    local got_rule, rule = pcall(W.read, progress, "MainGameRule")
    if got_rule and valid_object(rule) then
        local got_limit, limit = pcall(W.read, rule, "MaxCoins")
        if got_limit and integer(limit, 0, 2147483647) then result.coin_limit = limit end
    end
    if result.coin == nil or result.coin < 0 then
        result.reason = "玩家进度实例已找到，但鬼币读取尚未验证成功"
    elseif not reflected_member(progress, "SetCoin") then
        result.reason = "当前实例未提供已确认的鬼币设置接口"
    elseif not result.save_loaded then
        result.reason = "请先开始或继续游戏，载入存档后再修改鬼币"
    elseif result.saving == nil then
        result.reason = "暂时无法确认游戏是否正在保存，未启用鬼币修改"
    elseif result.saving then
        result.reason = "游戏正在保存，请稍后再修改鬼币"
    else
        result.can_set_coin = true
        result.reason = "鬼币接口已就绪"
    end
    return result
end

-- Selection and execution are separate: a valid loaded target remains selectable
-- during a conversation, missing director, save, load, or world transition.
local function level_context(current, for_execution)
    local diagnostic = { ready = false, progress = object_name(current.progress),
        check_mode = "read_only_anytime_preflight", current_check_is_read_only = true,
        check_side_effects = { creates_objects = false, runs_commands = false, resets_progress = false, travels_world = false },
        flow_verified = level_flow_verified, reviewed_core_flow_proof = REVIEWED_CORE_PROOF,
        selection_scope = "anytime_loaded_progress_with_existing_target",
        interruption_live_verified = level_flow_verified and REVIEWED_INTERRUPTION_PROOF.reviewed == true,
        reviewed_interruption_flow_proof = REVIEWED_INTERRUPTION_PROOF,
        not_yet_proven = { "other_target_levels_individually", "other_game_modes" } }
    if not current.progress or not current.save_loaded then
        diagnostic.failed = "save_loaded"
        return nil, "请先开始或继续游戏，载入进度后再选择关卡", diagnostic
    end
    local maximum = read_integer(current.progress, "GetMaxGameLevel")
    diagnostic.maximum = maximum
    if not maximum or maximum < 1 then
        diagnostic.failed = "max_game_level_return"
        return nil, "尚无法确认游戏关卡列表", diagnostic
    end
    local classes, class_diagnostic = script_classes()
    diagnostic.script_interfaces = class_diagnostic
    if not classes then
        diagnostic.failed = class_diagnostic.failed or "script_interfaces"
        return nil, "选关脚本接口核验失败：" .. diagnostic.failed, diagnostic
    end
    local result = { classes = classes, maximum = math.min(maximum, 5), progress = current.progress, targets = {} }
    diagnostic.targets = {}
    for id = 1, result.maximum do
        local ok, data = pcall(game_call, current.progress, "GetGameLevelData", id)
        local typed, matches = pcall(object_api, data, "IsA", "/Script/Bacchus.BCS_GameLevelDataAsset")
        local available = ok and valid_object(data) and typed and matches == true
        result.targets[id] = available
        diagnostic.targets[#diagnostic.targets + 1] = { id = id, available = available, object = object_name(data) }
    end
    local any_target = false
    for _, available in pairs(result.targets) do if available then any_target = true end end
    if not any_target then diagnostic.failed = "target_assets"; return nil, "尚未载入有效关卡数据", diagnostic end
    if not for_execution then diagnostic.ready = true; return result, nil, diagnostic end
    if current.saving ~= false or current.loading ~= false then
        diagnostic.failed = "save_busy_or_unknown"
        return nil, "等待存取存档结束；目标已保留", diagnostic
    end
    if read_boolean(current.progress, "IsInChallengeMode") ~= false then
        diagnostic.failed = "normal_mode"
        return nil, "此重载链仅核验普通模式，等待普通进度可用", diagnostic
    end
    local world = play_world()
    diagnostic.world_lookup = last_world_diagnostics
    if not valid_object(world) then
        stable_execution_context = nil
        diagnostic.failed = "play_world"
        return nil, "等待游戏世界载入；目标已保留", diagnostic
    end
    local world_progress = subsystem(world, "GetGameInstanceSubsystem", CLASS)
    if not same_object(world_progress, current.progress) then
        stable_execution_context = nil
        diagnostic.failed = "world_progress_identity"
        return nil, "等待世界与玩家进度一致；目标已保留", diagnostic
    end
    local main = subsystem(world, "GetWorldSubsystem", "/Script/Bacchus.BCS_MainGameSubsystem")
    diagnostic.main = object_name(main)
    local world_name = object_name(world)
    diagnostic.world_path = world_name and world_name:match("^%S+%s+(.+)$")
    local scripts = subsystem(world, "GetGameInstanceSubsystem", "/Script/ChobiScript.CBS_ScriptSubsystem")
    diagnostic.script_subsystem = object_name(scripts)
    if not valid_object(scripts) then diagnostic.failed = "script_subsystem"; return nil, "等待原生剧情管理器就绪", diagnostic end
    diagnostic.any_script_running = read_boolean(scripts, "IsAnyScriptRunning")
    if type(diagnostic.any_script_running) ~= "boolean" then
        diagnostic.failed = "script_running_return"; return nil, "暂时无法确认剧情管理器状态", diagnostic
    end
    local world_id, progress_id = object_api(world, "GetAddress"), object_api(current.progress, "GetAddress")
    local main_id = valid_object(main) and object_api(main, "GetAddress") or 0
    if not stable_execution_context or stable_execution_context.world ~= world_id
        or stable_execution_context.progress ~= progress_id or stable_execution_context.main ~= main_id then
        stable_execution_context = { world = world_id, progress = progress_id, main = main_id, since = os.time() }
    end
    diagnostic.stable_seconds = os.time() - stable_execution_context.since
    if diagnostic.stable_seconds < 1 then
        diagnostic.failed = "world_context_settling"; return nil, "等待场景对象稳定；目标已保留", diagnostic
    end
    diagnostic.normal_save_exists = read_boolean(current.progress, "DoesSaveDataExist")
    if diagnostic.normal_save_exists ~= true then
        diagnostic.failed = "normal_save_exists"; return nil, "等待普通存档可用；目标已保留", diagnostic
    end
    result.world, result.main, result.scripts = world, main, scripts
    result.preparation_menu = diagnostic.world_path == BOOT_WORLD_PATH
    diagnostic.ready = true
    return result, nil, diagnostic
end

local function level_catalog(selection)
    local levels = {}
    for id = 1, 5 do
        levels[#levels + 1] = { id = id, name = "关卡 " .. id,
            asset = string.format("DA_GameLevel_%02d", id),
            available = level_flow_verified and selection ~= nil and selection.targets[id] == true }
    end
    return levels
end

local function observe_travel(current)
    if not travel_pending then return end
    if os.time() - travel_pending.created_at >= TRAVEL_TIMEOUT_SECONDS then
        if last_level_attempt then
            last_level_attempt.stage = "scene_validation_timeout"
            last_level_attempt.travel_validation_timed_out = true
            last_level_attempt.travel_timeout_seconds = TRAVEL_TIMEOUT_SECONDS
        end
        if queued_request and queued_request.serial == travel_pending.serial then
            queued_request.status = "failed"
            queued_request.message = "重载已发出，但60秒内未确认新场景；未再次重置，可重新选择关卡"
            last_level_message = queued_request.message
        elseif queued_request and queued_request.status == "queued" then
            queued_request.message = "上一次重载未确认；新目标关卡 " .. queued_request.level_id .. " 仍在队列，等待场景稳定"
        end
        -- Expiry releases only the observation barrier. Never replay the old
        -- native chain, and never execute a newer request in this same tick.
        travel_pending, pending_level, stable_execution_context = nil, nil, nil
        return "timeout"
    end
    local world = play_world()
    local main = valid_object(world) and subsystem(world, "GetWorldSubsystem", "/Script/Bacchus.BCS_MainGameSubsystem") or nil
    if not valid_object(world) or not valid_object(main) then return end
    local world_id, main_id = object_api(world, "GetAddress"), object_api(main, "GetAddress")
    if current.current_level ~= travel_pending.level_id or world_id == travel_pending.world_before
        or (travel_pending.main_before ~= nil and main_id == travel_pending.main_before) then return end
    if last_level_attempt then
        last_level_attempt.new_world_observed = true
        last_level_attempt.progress_and_world_validated = true
        last_level_attempt.stage = "target_and_new_world_observed"
    end
    if queued_request and queued_request.serial == travel_pending.serial then
        queued_request.status = "completed"
        queued_request.message = "关卡 " .. travel_pending.level_id .. " 与新游戏世界已读回"
        last_level_message = queued_request.message
    end
    travel_pending, pending_level = nil, nil
    stable_execution_context = nil
end

function M.snapshot()
    local current = context()
    observe_travel(current)
    local selection, selection_reason, diagnostic = level_context(current, false)
    local executable, execution_reason, execution_diagnostic = level_context(current, true)
    diagnostic.execution = execution_diagnostic
    diagnostic.last_attempt = last_level_attempt
    local can_select = level_flow_verified and selection ~= nil
    local state = {
        ready = current.progress ~= nil and current.coin ~= nil,
        message = current.reason, coin_message = current.reason,
        level_message = queued_request and queued_request.message
            or (can_select and "可随时选择关卡；切换会结束当前剧情并重开目标关卡" or selection_reason or LEVEL_UNAVAILABLE),
        level_scope = "anytime_target_selection_native_abort_and_reload",
        level_core_flow_verified = level_flow_verified,
        level_interruption_live_verified = level_flow_verified and REVIEWED_INTERRUPTION_PROOF.reviewed == true,
        level_interruption_live_verified_scope = REVIEWED_INTERRUPTION_PROOF.scope,
        level_diagnostics = diagnostic, level_test_ready = executable ~= nil,
        level_execution_ready = executable ~= nil and travel_pending == nil,
        level_execution_message = execution_reason,
        level_queued = queued_request ~= nil and queued_request.status == "queued",
        level_travel_pending = travel_pending ~= nil,
        level_travel_timeout_seconds = TRAVEL_TIMEOUT_SECONDS,
        levels = level_catalog(selection),
        verified_features = { coins = current.can_set_coin == true, level = can_select },
    }
    if queued_request then
        state.level_request = { id = queued_request.id, serial = queued_request.serial,
            level_id = queued_request.level_id, status = queued_request.status, message = queued_request.message }
    end
    if current.coin ~= nil then state.coins = current.coin end
    if current.coin_limit ~= nil then state.coin_limit = current.coin_limit end
    if current.current_level ~= nil then state.current_level = current.current_level end
    if current.round_index ~= nil then state.current_round_index = current.round_index end
    if current.level_round_index ~= nil then state.current_level_round_index = current.level_round_index end
    if current.level_win_count ~= nil then state.current_level_win_count = current.level_win_count end
    if current.saving ~= nil then state.save_in_progress = current.saving end
    if current.dirty ~= nil then state.save_dirty = current.dirty end
    return state
end

function M.coins(request)
    if type(request) ~= "table" or not integer(request.value, 0, 2147483647) then
        return false, "鬼币必须是 0 到 2147483647 的整数"
    end
    local current = context()
    if not current.can_set_coin then return false, current.reason end
    -- MaxCoins is exposed for inspection, but its zero/sentinel semantics have
    -- not been established. Let the game's verified setter apply its own rules
    -- and report the exact readback rather than guessing those rules here.
    local ok = pcall(game_call, current.progress, "SetCoin", request.value)
    if not ok then return false, "鬼币设置调用失败，请确认游戏仍在正常对局中" end
    local observed = read_integer(current.progress, "GetCoin")
    if observed == nil then
        return false, "设置接口已调用，但无法读回确认鬼币；未报告修改成功"
    end
    if observed ~= request.value then
        return false, "游戏读回的鬼币为 " .. observed .. "，与请求值不同"
    end
    -- Persistence remains under the game's normal save workflow. No forced
    -- AsyncSaveData, save-object replacement, or direct property writes occur.
    return true, "鬼币已设为 " .. observed
end

-- The marker approves the reviewed core reload chain for this build. It does
-- not turn an accepted queued target into a completed scene switch.
function M.set_level_flow_verified(value)
    level_flow_verified = value == true
    last_level_message = level_flow_verified and "核心重载链已验证；可随时选择目标，安全重载时执行" or LEVEL_UNAVAILABLE
end

-- Optional target-specific dry run. No new UObject is constructed and no
-- command/Reset/Start/OpenLevel is called. GetGameLevelData is a read-only
-- native getter and may resolve the requested existing DataAsset in memory.
function M.level_dry_run(request)
    local current = context()
    local level, reason, diagnostic = level_context(current, true)
    diagnostic.check_mode = "explicit_read_only_dry_run"
    diagnostic.dry_run_only = true
    diagnostic.message = reason or "接口和当前上下文已就绪；尚未执行关卡切换"
    diagnostic.last_attempt = last_level_attempt
    if request ~= nil then
        if type(request) ~= "table" or not integer(request.level_id, 1, 5) then
            diagnostic.ready = false
            diagnostic.failed = "requested_level_id"
            return diagnostic
        end
        diagnostic.requested_level = request.level_id
        if level then
            local ok, data = pcall(game_call, current.progress, "GetGameLevelData", request.level_id)
            local typed, matches = pcall(object_api, data, "IsA", "/Script/Bacchus.BCS_GameLevelDataAsset")
            diagnostic.target_data = { object = object_name(data), valid = ok and valid_object(data), class_matches = typed and matches == true }
            if not ok or not valid_object(data) or not typed or matches ~= true or request.level_id > level.maximum then
                diagnostic.ready = false
                diagnostic.failed = "target_game_level_data"
            end
        end
    end
    return diagnostic
end

local function execute_level(request, current, level)
    local valid, data = pcall(game_call, current.progress, "GetGameLevelData", request.level_id)
    local typed, matches = pcall(object_api, data, "IsA", "/Script/Bacchus.BCS_GameLevelDataAsset")
    if not valid or not valid_object(data) or not typed or matches ~= true then
        return false, "目标关卡数据已不可用，未修改进度"
    end
    last_level_attempt = { requested_level = request.level_id, request_id = request.id,
        request_serial = request.serial, stage = "execution_context_verified",
        commands_completed = false, scene_validated = false,
        world_before_address = object_api(level.world, "GetAddress") }
    if level.main then last_level_attempt.main_before_address = object_api(level.main, "GetAddress") end
    -- The title UI uses this real entry point to select/load the normal slot.
    -- A slot switch clears pending retry state; it must precede the retry
    -- command. Never substitute creation of a new save or a guessed round reset.
    if level.preparation_menu then
        last_level_attempt.stage = "prepare_normal_continue"
        local prepared_ok, prepared = pcall(game_call, current.progress, "PrepareNormalContinueFromTitle")
        last_level_attempt.prepare_call_ok = prepared_ok
        last_level_attempt.prepare_return_type = type(prepared)
        if type(prepared) == "boolean" then last_level_attempt.prepare_return = prepared end
        if not prepared_ok or type(prepared) ~= "boolean" or prepared ~= true then
            return false, "普通继续游戏准备未返回布尔true，未执行选关重置"
        end
    else
        last_level_attempt.prepare_title_slot_skipped = true
    end
    if read_boolean(current.progress, "IsSaving") ~= false or read_boolean(current.progress, "IsLoading") ~= false
        or not valid_object(W.read(current.progress, "SaveData")) then
        return false, "普通存档仍在准备，未执行选关重置"
    end
    -- This is an explicit user-requested interruption, never a snapshot side
    -- effect. Stop old CBS commands before resetting the progress they use.
    last_level_attempt.stage = "abort_old_scripts"
    last_level_attempt.scripts_running_before = read_boolean(level.scripts, "IsAnyScriptRunning")
    local abort_ok, abort_error = pcall(game_call, level.scripts, "AbortAll")
    last_level_attempt.abort_all_call_ok = abort_ok
    last_level_attempt.scripts_running_after = read_boolean(level.scripts, "IsAnyScriptRunning")
    if not abort_ok or last_level_attempt.scripts_running_after ~= false then
        return false, "旧剧情未确认全部停止，未重置进度：" .. (abort_ok and "仍有运行脚本" or tostring(abort_error):sub(1, 120))
    end
    if read_boolean(current.progress, "IsSaving") ~= false or read_boolean(current.progress, "IsLoading") ~= false then
        return false, "停止剧情后存取状态发生变化，未执行进度重置，请重新选择目标"
    end
    last_level_attempt.level_before_retry = read_integer(current.progress, "GetCurrentGameLevel")
    last_level_attempt.round_before_retry = read_integer(current.progress, "GetCurrentRoundIndex")
    last_level_attempt.stage = "retry_command"
    -- Static evidence: ContinueToGameLevelOnRetry's native interpreter method
    -- validates and sets the pending retry target. ResetProgressForNewGame
    -- consumes that target and calls the game's own retry-level initializer.
    -- Without that pending target the consumer can reset an entire new game;
    -- therefore reject every failed/incomplete script before calling it.
    local retry_ok, retry_diagnostic = run_native_command(level.world, level.classes, level.classes.retry, request.level_id, level)
    last_level_attempt.retry = retry_diagnostic
    if not retry_ok then
        return false, "原生选关命令未同步完成，未调用进度重置"
    end
    last_level_attempt.stage = "consume_pending_retry"
    local reset_ok, reset = pcall(game_call, current.progress, "ResetProgressForNewGame")
    last_level_attempt.reset_call_ok = reset_ok
    last_level_attempt.reset_return_type = type(reset)
    if type(reset) == "boolean" then last_level_attempt.reset_return = reset end
    if not reset_ok or type(reset) ~= "boolean" or reset ~= true then
        return false, "重试初始化未返回布尔true（" .. type(reset) .. "），未请求场景重载"
    end
    local observed = read_integer(current.progress, "GetCurrentGameLevel")
    last_level_attempt.level_readback = observed
    if observed ~= request.level_id then
        return false, "原生重试未读回目标关卡，已停止；请检查备份后再继续"
    end
    -- ContinueGame uses the configured MainGameMap and OpenLevelBySoftObjectPtr
    -- with the game's own 'From=Continue' option, rebuilding all world actors.
    -- This chain was reviewed for Boot -> level 3; a new request still records
    -- its own post-travel observations rather than inheriting a scene pass.
    last_level_attempt.stage = "reload_command"
    local reload_ok, reload_diagnostic = run_native_command(level.world, level.classes, level.classes.reload, nil, level)
    last_level_attempt.reload = reload_diagnostic
    if not reload_ok then
        return false, "关卡进度已变更，但原生场景重载命令失败；未报告切换完成"
    end
    pending_level = request.level_id
    travel_pending = { level_id = request.level_id, serial = request.serial, created_at = os.time(),
        world_before = last_level_attempt.world_before_address,
        main_before = last_level_attempt.main_before_address }
    last_level_attempt.stage = "awaiting_reloaded_scene_validation"
    last_level_attempt.commands_completed = true
    last_level_message = "已请求重载至关卡 " .. pending_level .. "，等待新场景确认"
    return true, last_level_message
end

local function enqueue_level(request, require_verified)
    if require_verified and not level_flow_verified then return false, LEVEL_UNAVAILABLE end
    if type(request) ~= "table" or not integer(request.level_id, 1, 5) then
        return false, "目前仅识别到 1 至 5 的关卡数据编号"
    end
    local current = context()
    local selection, reason = level_context(current, false)
    if not selection then return false, reason end
    if not selection.targets[request.level_id] then return false, "目标关卡数据未核验，未加入队列" end
    if type(request.id) == "string" and queued_request and queued_request.id == request.id then
        return queued_request.status ~= "failed", queued_request.message
    end
    request_serial = request_serial + 1
    queued_request = { id = type(request.id) == "string" and request.id or "local-level-" .. request_serial,
        serial = request_serial, level_id = request.level_id, status = "queued",
        message = "已排队关卡 " .. request.level_id .. "；等待安全重载，尚未切换" }
    last_level_message = queued_request.message
    return true, queued_request.message
end

function M.level_test(request) return enqueue_level(request, false) end
function M.level(request) return enqueue_level(request, true) end

-- main.lua calls this on the game thread. Only an explicit queued request can
-- reach the mutating native chain; failed attempts are never replayed by tick.
function M.tick()
    local now = os.time()
    if now - last_tick_at < 2 then return end
    last_tick_at = now
    local current = context()
    if observe_travel(current) == "timeout" then return end
    if not queued_request or queued_request.status ~= "queued" then return end
    if travel_pending then
        queued_request.message = "已排队关卡 " .. queued_request.level_id .. "；等待上一次场景重载完成"
        return
    end
    local level, reason = level_context(current, true)
    if not level then
        queued_request.message = "已排队关卡 " .. queued_request.level_id .. "；" .. tostring(reason)
        return
    end
    local request = queued_request
    request.status, request.message = "executing", "正在结束旧剧情并重载目标关卡"
    local called, ok, message = pcall(execute_level, request, current, level)
    if not called then ok, message = false, "选关调用异常：" .. tostring(ok):sub(1, 220) end
    if queued_request and queued_request.serial == request.serial then
        queued_request.status = ok and "awaiting_scene" or "failed"
        queued_request.message = message or "选关未返回可确认结果"
        last_level_message = queued_request.message
    end
end

M.handlers = { coins = M.coins, level = M.level }
return M

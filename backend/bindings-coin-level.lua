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
-- Its approval marker is separate from the strict, still-observed-at-runtime
-- BeforeStart visibility gate; that preparation UI was not seen in that test.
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
local cached_progress
local retained_scripts = {}
local level_flow_verified = false
local last_level_message = LEVEL_UNAVAILABLE
local pending_level
local last_world_diagnostics = {}
local last_level_attempt
local cached_script_classes, cached_script_diagnostic, script_checked_at
local preparation_baseline
local PREPARATION_WIDGETS = {
    WB_MainGame_BeforeStart_C = "/Game/Bacchus/Art/UI/MainGame/BeforeStart/WB_MainGame_BeforeStart.WB_MainGame_BeforeStart_C",
    WB_MainGame_BeforeStart_V2_C = "/Game/Bacchus/Art/UI/MainGame/BeforeStart/WB_MainGame_BeforeStart_V2.WB_MainGame_BeforeStart_V2_C",
}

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
        -- UE 5.8 registers this inherited function on Widget, not UserWidget.
        { "/Script/UMG.Widget:IsInViewport", { ReturnValue = "BoolProperty" } },
        { "/Script/UMG.Widget:IsVisible", { ReturnValue = "BoolProperty" } },
        { "/Script/Bacchus.BCS_DialogueSubsystem:GetDialogueRequestId", { ReturnValue = "IntProperty" } },
        { "/Script/Bacchus.BCS_DialogueSubsystem:IsDialogueVisible", { ReturnValue = "BoolProperty" } },
        { "/Script/Bacchus.BCS_DialogueSubsystem:IsWaitingForNext", { ReturnValue = "BoolProperty" } },
        { "/Script/Bacchus.BCS_Drinker_Bartender:IsPlayingOneShotFamAnimation", { ReturnValue = "BoolProperty" } },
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

-- Positive preparation evidence is an actual visible BeforeStart widget from
-- these cooked packages, not a guessed phase number. The old menu JMAP lacks
-- their Blueprint bytecode; runtime visibility must therefore be observed.
local function preparation_widget(world, diagnostic)
    diagnostic.widgets = {}
    if type(FindAllOf) ~= "function" then return nil end
    for short, path in pairs(PREPARATION_WIDGETS) do
        local ok, objects = pcall(FindAllOf, short)
        if ok and type(objects) == "table" then
            for _, candidate in pairs(objects) do
                local widget = unwrap_object(candidate)
                if valid_object(widget) then
                    local detail = { object = object_name(widget) }
                    local got, matches = pcall(function()
                        local class = object_api(widget, "GetClass")
                        local class_name = object_name(class)
                        detail.class = class_name
                        if not class_name or class_name:match("^%S+%s+(.+)$") ~= path then return false end
                        if not detail.object or detail.object:find("Default__", 1, true) then return false end
                        detail.same_world = same_object(object_api(widget, "GetWorld"), world)
                        detail.in_viewport = read_boolean(widget, "IsInViewport")
                        detail.visible = read_boolean(widget, "IsVisible")
                        return detail.same_world and detail.in_viewport == true and detail.visible == true
                    end)
                    if not got then detail.error = tostring(matches):sub(1, 140) end
                    if #diagnostic.widgets < 8 then diagnostic.widgets[#diagnostic.widgets + 1] = detail end
                    if got and matches then return widget end
                end
            end
        end
    end
end

local function main_preparation(world, diagnostic)
    local main = subsystem(world, "GetWorldSubsystem", "/Script/Bacchus.BCS_MainGameSubsystem")
    diagnostic.main = object_name(main)
    if not valid_object(main) then preparation_baseline = nil; return nil, "main_not_ready" end
    diagnostic.first_cheer_finished = W.read(main, "bIsFinished1stCheer")
    diagnostic.event_scene = W.read(main, "bIsEventScene")
    diagnostic.current_turn = W.read(main, "CurrentTurn")
    diagnostic.current_phase_for_diagnostics_only = W.read(main, "CurrentPhase")
    local actors = {}
    for _, field in ipairs({ "MainGameDirector", "Player", "Bartender" }) do
        actors[field] = W.read(main, field)
        diagnostic[field] = object_name(actors[field])
        if not valid_object(actors[field]) then return nil, "actor_" .. field end
    end
    local dialogue = subsystem(world, "GetWorldSubsystem", "/Script/Bacchus.BCS_DialogueSubsystem")
    diagnostic.dialogue = object_name(dialogue)
    if not valid_object(dialogue) then return nil, "dialogue_not_ready" end
    diagnostic.dialogue_request_id = read_integer(dialogue, "GetDialogueRequestId")
    diagnostic.dialogue_visible = read_boolean(dialogue, "IsDialogueVisible")
    diagnostic.waiting_for_next = read_boolean(dialogue, "IsWaitingForNext")
    diagnostic.one_shot_animation = read_boolean(actors.Bartender, "IsPlayingOneShotFamAnimation")
    local widget = preparation_widget(world, diagnostic)
    if not widget then preparation_baseline = nil; return nil, "before_start_widget_not_visible" end
    local world_id, widget_id = object_api(world, "GetAddress"), object_api(widget, "GetAddress")
    if not preparation_baseline or preparation_baseline.world ~= world_id or preparation_baseline.widget ~= widget_id then
        preparation_baseline = { world = world_id, widget = widget_id, request = diagnostic.dialogue_request_id, since = os.time(), blocked = false }
    end
    local baseline = preparation_baseline
    -- Request IDs are a world-level incrementing counter, not a per-round zero
    -- flag. Any new dialogue while this preparation widget remains visible
    -- permanently invalidates this particular visible preparation window.
    if diagnostic.dialogue_visible == true or diagnostic.waiting_for_next == true
        or diagnostic.dialogue_request_id ~= baseline.request then baseline.blocked = true end
    diagnostic.dialogue_started_in_this_window = baseline.blocked
    diagnostic.stable_seconds = os.time() - baseline.since
    if diagnostic.event_scene ~= false then return nil, "event_scene" end
    if diagnostic.first_cheer_finished ~= false then return nil, "first_cheer_already_finished" end
    if diagnostic.current_turn ~= 0 then return nil, "turn_already_started" end
    if diagnostic.dialogue_request_id == nil or diagnostic.dialogue_visible ~= false
        or diagnostic.waiting_for_next ~= false then return nil, "dialogue_not_idle" end
    if diagnostic.one_shot_animation ~= false then return nil, "one_shot_animation_active_or_unknown" end
    if baseline.blocked then return nil, "dialogue_started_in_visible_window" end
    if diagnostic.stable_seconds < 1 then return nil, "waiting_for_stable_preparation" end
    return main
end

local function level_context(current)
    local diagnostic = { ready = false, progress = object_name(current.progress),
        check_mode = "read_only_preflight", current_check_is_read_only = true,
        check_side_effects = { creates_objects = false, runs_commands = false, resets_progress = false, travels_world = false },
        flow_verified = level_flow_verified, reviewed_core_flow_proof = REVIEWED_CORE_PROOF,
        beforestart_entrypoint_live_verified = false,
        scalar_policy = "unwrap; require exact bool/int return types",
        not_yet_proven = { "live_beforestart_widget_visibility_and_wait_duration",
            "main_pre_talk_entrypoint_live_execution", "other_target_levels_individually" } }
    if not current.progress or not current.save_loaded then
        diagnostic.failed = "save_loaded"
        return nil, "请先开始或继续游戏，载入存档后再选择关卡", diagnostic
    end
    if current.saving ~= false or current.loading ~= false then
        diagnostic.failed = "save_busy_or_unknown"
        return nil, "游戏正在存取存档，或无法确认存取状态，请稍后选关", diagnostic
    end
    local progress = current.progress
    if read_boolean(progress, "IsInChallengeMode") ~= false then
        diagnostic.failed = "normal_mode"
        return nil, "此原生重试流程仅验证普通模式，挑战模式暂不执行", diagnostic
    end
    local world = play_world()
    diagnostic.world_lookup = last_world_diagnostics
    if not valid_object(world) then
        diagnostic.failed = "play_world"
        return nil, "当前游戏世界尚未就绪", diagnostic
    end
    local world_name = object_name(world)
    diagnostic.selection_scope = "visible_pre_talk_beforestart_widget_or_idle_boot"
    diagnostic.world_path = world_name and world_name:match("^%S+%s+(.+)$")
    local is_boot = diagnostic.world_path == BOOT_WORLD_PATH
    local classes, class_diagnostic = script_classes()
    diagnostic.script_interfaces = class_diagnostic
    if not classes then
        diagnostic.failed = class_diagnostic.failed or "script_interfaces"
        return nil, "选关脚本接口核验失败：" .. diagnostic.failed, diagnostic
    end
    local main
    if not is_boot then
        diagnostic.preparation = { evidence = "visible cooked BeforeStart widget plus idle dialogue/animation and stable request counter",
            cooked_widget_packages_observed = true, blueprint_wait_script_reviewed = false,
            requires_actual_widget_visibility = true, minimum_stable_seconds = 1 }
        local prep_failure
        main, prep_failure = main_preparation(world, diagnostic.preparation)
        if not main then
            diagnostic.failed = "preparation_" .. (prep_failure or "not_ready")
            return nil, "只在酒桌开口前的准备界面选关；当前未确认安全准备窗口（" .. (prep_failure or "not_ready") .. "）", diagnostic
        end
    else preparation_baseline = nil end
    diagnostic.normal_save_exists = read_boolean(progress, "DoesSaveDataExist")
    if diagnostic.normal_save_exists ~= true then
        diagnostic.failed = "normal_save_exists"
        return nil, "主菜单尚未确认普通存档，未准备选关", diagnostic
    end
    local scripts = subsystem(world, "GetGameInstanceSubsystem", "/Script/ChobiScript.CBS_ScriptSubsystem")
    diagnostic.script_subsystem = object_name(scripts)
    if valid_object(scripts) then diagnostic.any_script_running = read_boolean(scripts, "IsAnyScriptRunning") end
    -- A MainGame preparation script may intentionally wait for this very UI.
    -- Only the Boot path requires the entire script subsystem to be idle.
    if is_boot and diagnostic.any_script_running ~= false then
        diagnostic.failed = "menu_scripts_idle"
        return nil, "请等待主菜单的启动演出结束，再选择关卡", diagnostic
    end
    diagnostic.runtime_identity = {
        world = same_object(world, world), progress = same_object(progress, progress),
    }
    if not diagnostic.runtime_identity.world or not diagnostic.runtime_identity.progress then
        diagnostic.failed = "valid_nonzero_object_address"
        return nil, "当前对象身份地址未通过核验，未准备选关测试", diagnostic
    end
    local maximum = read_integer(progress, "GetMaxGameLevel")
    diagnostic.maximum = maximum
    if not maximum or maximum < 1 then
        diagnostic.failed = "max_game_level_return"
        return nil, "无法确认游戏最大关卡数，未准备选关测试", diagnostic
    end
    diagnostic.ready = true
    return { classes = classes, maximum = math.min(maximum, 5), world = world, main = main, progress = progress,
        preparation_menu = is_boot }, nil, diagnostic
end

local function level_catalog(available, maximum)
    local levels = {}
    -- These five cooked DataAsset filenames are observed; labels are numeric,
    -- not invented story/chapter names. Scene .umap files are not level IDs.
    for id = 1, 5 do
        levels[#levels + 1] = {
            id = id, name = "关卡 " .. id,
            asset = string.format("DA_GameLevel_%02d", id),
            available = available == true and id <= (maximum or 0),
        }
    end
    return levels
end

function M.snapshot()
    local current = context()
    local level, level_reason, level_diagnostic = level_context(current)
    level_diagnostic.last_attempt = last_level_attempt
    local can_select = level_flow_verified and level ~= nil
    if pending_level and current.current_level == pending_level then
        -- The old world can still be alive between an OpenLevel request and
        -- travel. Do not mislabel this interim progress change as a new scene.
        local observed_world = play_world()
        local observed_main = valid_object(observed_world)
            and subsystem(observed_world, "GetWorldSubsystem", "/Script/Bacchus.BCS_MainGameSubsystem") or nil
        local observed, world_address, main_address = pcall(function()
            return object_api(observed_world, "GetAddress"), object_api(observed_main, "GetAddress")
        end)
        if observed and last_level_attempt and world_address ~= last_level_attempt.world_before_address
            and main_address ~= last_level_attempt.main_before_address then
            last_level_attempt.new_world_observed = true
            last_level_message = "目标进度 " .. pending_level .. " 与新游戏世界已读回；本次场景及对手确认单独记录"
        else last_level_message = "目标进度 " .. pending_level .. " 已读回，等待新游戏世界载入" end
    end
    local state = {
        ready = current.progress ~= nil and current.coin ~= nil,
        message = current.reason,
        coin_message = current.reason,
        level_message = (pending_level and current.current_level == pending_level) and last_level_message
            or (level and last_level_message or level_reason),
        level_scope = "visible_pre_talk_beforestart_widget_or_idle_boot",
        level_core_flow_verified = level_flow_verified,
        level_preparation_entrypoint_live_verified = false,
        level_diagnostics = level_diagnostic,
        level_test_ready = level ~= nil,
        levels = level_catalog(can_select, level and level.maximum),
        verified_features = { coins = current.can_set_coin == true, level = can_select },
    }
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
-- not assert a visible BeforeStart widget or relax any current readiness gate.
function M.set_level_flow_verified(value)
    level_flow_verified = value == true
    last_level_message = level_flow_verified and "核心重载链已验证；仅在严格准备窗口或空闲主菜单可选关" or LEVEL_UNAVAILABLE
end

-- Optional target-specific dry run. No new UObject is constructed and no
-- command/Reset/Start/OpenLevel is called. GetGameLevelData is a read-only
-- native getter and may resolve the requested existing DataAsset in memory.
function M.level_dry_run(request)
    local current = context()
    local level, reason, diagnostic = level_context(current)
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

function M.level_test(request)
    if type(request) ~= "table" or not integer(request.level_id, 1, 5) then
        return false, "目前仅识别到 1 至 5 的关卡数据编号"
    end
    local current = context()
    local level, reason = level_context(current)
    if not level then return false, reason end
    if request.level_id > level.maximum then return false, "该编号超过游戏当前最大关卡数" end
    local valid, data = pcall(game_call, current.progress, "GetGameLevelData", request.level_id)
    if not valid or not valid_object(data) then return false, "所选关卡数据未能载入，未修改进度" end
    local typed, matches = pcall(object_api, data, "IsA", "/Script/Bacchus.BCS_GameLevelDataAsset")
    if not typed or matches ~= true then return false, "目标数据不是已核验的关卡资源类型，未修改进度" end
    last_level_attempt = { requested_level = request.level_id, stage = "preparation_verified",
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
    last_level_attempt.stage = "awaiting_reloaded_scene_validation"
    last_level_attempt.commands_completed = true
    last_level_message = "已请求重载至关卡 " .. pending_level .. "，等待新场景确认"
    return true, last_level_message
end

function M.level(request)
    if not level_flow_verified then return false, LEVEL_UNAVAILABLE end
    return M.level_test(request)
end

M.handlers = { coins = M.coins, level = M.level }
return M

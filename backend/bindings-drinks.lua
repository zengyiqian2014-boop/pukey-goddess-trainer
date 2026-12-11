-- Local offline single-player bindings. Call all exports on the game thread.
-- Signature/property provenance: game-reflection.json, UE4SS v4.0.0 runtime
-- JMAP for this installed build. No offsets, memory writes or console commands.
-- Native Drink/PreviewAlcoholDelta read DrinkData.Alcohol, apply the glass
-- multiplier, truncate and clamp to [-99,99]; FinalAlcohol/ResultAlcohol are
-- outputs recomputed by the game, so this module never edits those outputs.
-- LP and alcohol tolerance are distinct. max_health modifies the player's
-- reflected CurrentMaxLP, validated by native GetMaxLP; downward changes use
-- native SetLP to keep CurrentLP <= CurrentMaxLP. No enemy LP/HP field exists in
-- the exported Drinker/Bartender hierarchy, so enemy health stays unavailable.
-- The former tolerance operation is exported separately as max_alcohol.
-- CurrentMaxLP is derived again by the game at progression/initialization
-- boundaries; this is a runtime override, not a modification of level tables.
local M = {}
local ROOT = "/Script/Bacchus."
local UNAVAILABLE = "请先进入对局，等待酒杯和双方角色加载完成"
local revealEnabled = false
local signatureCache = {}
local cachedMain, cachedAbility, cachedProgress
local cachedViewport, discoveryWorld, lastDiscoveryScan = nil, nil, -math.huge
local discoveredMains, discoveredViewports = {}, {}
local discoveryDiagnostics = {}
local actorSource = "unavailable"

local Wrappers=require("ue-wrappers")
local wrapperKind=Wrappers.kind
local exported=Wrappers.exported
local objectValid=Wrappers.validObject
local unwrap=Wrappers.unwrap
local sameObject=Wrappers.sameObject
local read=Wrappers.read
local call=Wrappers.call

local function valid(object, classPath)
    object=unwrap(object)
    if not objectValid(object) then return false end
    local ok, result = pcall(function()
        if classPath then
            -- Some UObject bindings accept a UClass or a prefixed full name
            -- for IsA rather than a bare path. Compare reflected ancestry as
            -- a fallback; this also handles Blueprint subclasses explicitly.
            local isaOk, isa = pcall(function() return object:IsA(classPath) end)
            if not isaOk or not isa then
                local class = object:GetClass()
                local matches = false
                for _ = 1, 32 do
                    if not objectValid(class) then break end
                    if class:GetFullName():match("^%S+%s+(.+)$") == classPath then matches = true; break end
                    class = class:GetSuperStruct()
                end
                if not matches then return false end
            end
        end
        local name = object:GetFullName()
        return not name:find("Default__", 1, true) and not name:find("REINST_", 1, true)
    end)
    return ok and result == true
end

local function finite(value)
    return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function integer(value, minimum, maximum)
    return finite(value) and value >= minimum and value <= maximum and value % 1 == 0
end

local function propertyIs(object, name, kind)
    local details = {name=name, expected_type=kind, found=false, type_matches=false, classes_checked={}}
    if not valid(object) then details.error="对象无效"; return false, details end
    if not PropertyTypes or not PropertyTypes[kind] then
        details.error="PropertyTypes 中缺少目标类型"; return false, details
    end
    -- Runtime-probed API: UClass:ForEachProperty supplies one FProperty.
    -- FProperty is not UObject: do not assume Reflection:GetProperty or
    -- FProperty:IsValid exists. Walk super structs for inherited properties.
    local ok, result = pcall(function()
        local class = object:GetClass()
        for _ = 1, 32 do
            if not objectValid(class) then break end
            details.classes_checked[#details.classes_checked+1] = class:GetFullName()
            class:ForEachProperty(function(property)
                if property:GetFName():ToString() == name then
                    details.found = true
                    details.property = property:GetFullName()
                    details.type_matches = property:IsA(PropertyTypes[kind]) == true
                    return true
                end
            end)
            if details.found then return details.type_matches end
            class = class:GetSuperStruct()
        end
        return false
    end)
    if not ok then details.error=tostring(result):sub(1,512) end
    return ok and result == true, details
end

local function signature(path, expected)
    if signatureCache[path] ~= nil then return signatureCache[path] end
    if type(StaticFindObject) ~= "function" or not PropertyTypes then return false end
    local ok, result = pcall(function()
        local fn = StaticFindObject(path)
        if not objectValid(fn) then return false end
        local count, matches = 0, true
        fn:ForEachProperty(function(property)
            count = count + 1
            local name = property:GetFName():ToString()
            local kind = expected[name]
            if not kind or not PropertyTypes[kind] or not property:IsA(PropertyTypes[kind]) then
                matches = false
            end
        end)
        local expectedCount = 0
        for _ in pairs(expected) do expectedCount = expectedCount + 1 end
        return matches and count == expectedCount
    end)
    -- A failed lookup may succeed once the game's module has finished loading.
    if ok and result then signatureCache[path] = true end
    return ok and result == true
end

local function findAll(shortName)
    if type(FindAllOf) ~= "function" then return {} end
    local ok, objects = pcall(FindAllOf, shortName)
    if ok and type(objects)=="table" then
        for index,object in pairs(objects) do objects[index]=unwrap(object) end
        return objects
    end
    return {}
end

local function getProgress()
    if valid(cachedProgress, ROOT .. "BCS_PlayerProgressSubsystem") then return cachedProgress end
    cachedProgress = nil
    for _, candidate in pairs(findAll("BCS_PlayerProgressSubsystem")) do
        if valid(candidate, ROOT .. "BCS_PlayerProgressSubsystem") then
            cachedProgress = candidate
            return candidate
        end
    end
end

local function lifeStatus()
    local progress = getProgress()
    local diagnostics = {progress_found=progress~=nil, ready=false}
    local function unavailable(predicate, message)
        diagnostics.failed_predicate, diagnostics.message = predicate, message
        return nil, diagnostics
    end
    if not progress then return unavailable("progress_found", "尚未找到有效玩家进度对象") end
    local named, name = pcall(function() return progress:GetFullName() end)
    if named then diagnostics.progress_object=name end
    local propertyOk, propertyDetails = propertyIs(progress, "CurrentMaxLP", "IntProperty")
    diagnostics.max_lp_property_ok, diagnostics.max_lp_property = propertyOk, propertyDetails
    diagnostics.get_lp_signature = signature(ROOT .. "BCS_PlayerProgressSubsystem:GetLP", {ReturnValue="IntProperty"})
    diagnostics.get_max_lp_signature = signature(ROOT .. "BCS_PlayerProgressSubsystem:GetMaxLP", {ReturnValue="IntProperty"})
    diagnostics.set_lp_signature = signature(ROOT .. "BCS_PlayerProgressSubsystem:SetLP", {NewLP="IntProperty"})
    local cok, current, mok, maximum
    if diagnostics.get_lp_signature then cok, current=call(progress,"GetLP") end
    if diagnostics.get_max_lp_signature then mok, maximum=call(progress,"GetMaxLP") end
    diagnostics.get_lp_ok, diagnostics.get_max_lp_ok = cok==true, mok==true
    diagnostics.current_lp_type, diagnostics.max_lp_type = type(current), type(maximum)
    if finite(current) then diagnostics.current_lp=current
    elseif not cok and current~=nil then diagnostics.get_lp_error=tostring(current):sub(1,512) end
    if finite(maximum) then diagnostics.max_lp=maximum
    elseif not mok and maximum~=nil then diagnostics.get_max_lp_error=tostring(maximum):sub(1,512) end
    local raw=read(progress,"CurrentMaxLP")
    diagnostics.raw_max_lp_type=type(raw)
    if finite(raw) then diagnostics.raw_max_lp=raw end
    diagnostics.current_in_range=integer(current,0,2147483647)
    diagnostics.maximum_in_range=integer(maximum,1,2147483647)
    diagnostics.current_within_max=finite(current) and finite(maximum) and current<=maximum
    diagnostics.property_matches_getter=finite(maximum) and raw==maximum
    if not propertyOk then return unavailable("max_lp_property_ok","玩家 LP 上限属性未通过反射类型检查") end
    if not diagnostics.get_lp_signature then return unavailable("get_lp_signature","GetLP 原生签名尚未通过核验") end
    if not diagnostics.get_max_lp_signature then return unavailable("get_max_lp_signature","GetMaxLP 原生签名尚未通过核验") end
    if not diagnostics.set_lp_signature then return unavailable("set_lp_signature","SetLP 原生签名尚未通过核验") end
    if not cok then return unavailable("get_lp_ok","玩家当前 LP 暂时无法读取") end
    if not mok then return unavailable("get_max_lp_ok","玩家 LP 上限暂时无法读取") end
    if not diagnostics.current_in_range then return unavailable("current_in_range","玩家当前 LP 不在有效整数范围") end
    if not diagnostics.maximum_in_range then return unavailable("maximum_in_range","玩家 LP 上限尚未初始化，请载入对局") end
    if not diagnostics.current_within_max then return unavailable("current_within_max","当前 LP 大于上限，进度状态尚未同步") end
    if not diagnostics.property_matches_getter then return unavailable("property_matches_getter","LP 上限属性与原生 getter 读回不一致") end
    diagnostics.ready, diagnostics.message = true, "玩家 LP 接口已就绪"
    return {object=progress, current=current, maximum=maximum}, diagnostics
end

local function text(value, fallback)
    if type(value) == "string" and value ~= "" then return value end
    local convert=exported(value,"ToString")
    if not convert then return fallback end
    local ok, result = pcall(convert,value)
    if ok and type(result) == "string" and result ~= "" then return result end
    return fallback
end

local function mainUsable(object)
    return valid(object, ROOT .. "BCS_MainGameSubsystem")
        and valid(read(object, "Player"), ROOT .. "BCS_Drinker_Player")
        and valid(read(object, "Bartender"), ROOT .. "BCS_Drinker_Bartender")
end

local function getMain()
    local diag = {source="unavailable", candidates={}}
    discoveryDiagnostics = diag
    local function name(object)
        if not objectValid(object) then return nil end
        local ok, value=pcall(function() return object:GetFullName() end)
        return ok and value or nil
    end
    local function worldOf(object)
        if not objectValid(object) then return nil end
        local ok, value=pcall(function() return object:GetWorld() end)
        value=unwrap(value)
        return ok and valid(value) and value or nil
    end
    local function viewportWorld(viewport)
        if not valid(viewport,"/Script/Engine.GameViewportClient") then return nil end
        local world=read(viewport,"World")
        if valid(world,"/Script/Engine.World") then
            cachedViewport=viewport
            diag.viewport,diag.world=name(viewport),name(world)
            return world
        end
    end
    local world=viewportWorld(cachedViewport)
    if not world and type(FindFirstOf)=="function" then
        for _,class in ipairs({"GameEngine","Engine"}) do
            local ok,engine=pcall(FindFirstOf,class)
            if ok and valid(engine) then world=viewportWorld(read(engine,"GameViewport")) end
            if world then break end
        end
    end
    if not world then
        for _,viewport in pairs(findAll("GameViewportClient")) do
            world=viewportWorld(viewport)
            if world then break end
        end
    end
    local function acceptable(candidate)
        if not valid(candidate,ROOT.."BCS_MainGameSubsystem") then return false end
        local ownerWorld=worldOf(candidate)
        return world==nil or sameObject(ownerWorld,world)
    end
    if world and not sameObject(discoveryWorld,world) then
        discoveryWorld,cachedMain,cachedAbility=world,nil,nil
        discoveredMains,discoveredViewports={},{}
        lastDiscoveryScan=-math.huge
    end
    if acceptable(cachedMain) then diag.source="cached_current_world";diag.main=name(cachedMain);return cachedMain end
    -- Captured native signature: GetWorldSubsystem(ContextObject, Class).
    if world and signature("/Script/Engine.SubsystemBlueprintLibrary:GetWorldSubsystem",
        {ContextObject="ObjectProperty",Class="ClassProperty",ReturnValue="ObjectProperty"}) then
        local ok,library=pcall(StaticFindObject,"/Script/Engine.Default__SubsystemBlueprintLibrary")
        local cok,class=pcall(StaticFindObject,ROOT.."BCS_MainGameSubsystem")
        local libraryValid=ok and objectValid(library)
        if libraryValid and cok and valid(class) then
            local got,candidate=call(library,"GetWorldSubsystem",world,class)
            diag.canonical_getter_ok=got
            if got and acceptable(candidate) then
                cachedMain=candidate;diag.source="GameViewport.World/GetWorldSubsystem";diag.main=name(candidate)
                return candidate
            elseif not got then diag.canonical_error=tostring(candidate):sub(1,512) end
        end
    end
    for _,candidate in pairs(findAll("BCS_MainGameSubsystem")) do
        if acceptable(candidate) then cachedMain=candidate;diag.source="FindAllOf_current_world";diag.main=name(candidate);return candidate end
    end
    -- Rare fallback only: short-name lookup may miss derived classes. Cache a
    -- full name/ancestry scan instead of walking GUObjectArray every second.
    if type(ForEachUObject)=="function" and os.time()-lastDiscoveryScan>=15 then
        lastDiscoveryScan=os.time();discoveredMains,discoveredViewports={},{}
        local count=0
        local ok,errorMessage=pcall(function()
            ForEachUObject(function(object)
                count=count+1
                local n=name(object) or ""
                if n:find("MainGameSubsystem",1,true) and valid(object,ROOT.."BCS_MainGameSubsystem") then
                    discoveredMains[#discoveredMains+1]=object
                elseif n:find("ViewportClient",1,true) and valid(object,"/Script/Engine.GameViewportClient") then
                    discoveredViewports[#discoveredViewports+1]=object
                end
            end)
        end)
        diag.full_scan_ok,diag.full_scan_objects=ok,count
        if not ok then diag.full_scan_error=tostring(errorMessage):sub(1,512) end
    end
    if not world then
        for _,viewport in ipairs(discoveredViewports) do world=viewportWorld(viewport);if world then break end end
    end
    local matches={}
    for _,candidate in ipairs(discoveredMains) do
        if acceptable(candidate) then matches[#matches+1]=candidate end
        if #diag.candidates<8 then diag.candidates[#diag.candidates+1]={name=name(candidate),world=name(worldOf(candidate)),actors_ready=mainUsable(candidate)} end
    end
    if #matches==1 then
        cachedMain=matches[1];diag.source="cached_UObject_scan";diag.main=name(cachedMain)
        return cachedMain
    end
    diag.matching_candidates=#matches
end

local function drinkers(main)
    if not main then actorSource="unavailable";return nil, nil end
    local player, opponent = read(main, "Player"), read(main, "Bartender")
    local directValid=valid(player,ROOT.."BCS_Drinker_Player") and valid(opponent,ROOT.."BCS_Drinker_Bartender")
    if not signature(ROOT .. "BCS_MainGameStateAbility:GetDrinkerPlayer", {ReturnValue="ObjectProperty"})
        or not signature(ROOT .. "BCS_MainGameStateAbility:GetDrinkerBartender", {ReturnValue="ObjectProperty"}) then
        actorSource="subsystem_reflected_actors"
        return directValid and player or nil,directValid and opponent or nil
    end
    local function resolve(ability)
        if not valid(ability, ROOT .. "BCS_MainGameStateAbility") then return nil, nil end
        local pok, p = call(ability, "GetDrinkerPlayer")
        local ook, o = call(ability, "GetDrinkerBartender")
        if pok and ook and valid(p, ROOT .. "BCS_Drinker_Player")
            and valid(o, ROOT .. "BCS_Drinker_Bartender") and sameObject(p,player) and sameObject(o,opponent) then
            return p, o
        end
    end
    local p, o = resolve(cachedAbility)
    if p then actorSource="state_ability_getters";return p, o end
    cachedAbility = nil
    local examined = 0
    for _, ability in pairs(findAll("BCS_MainGameStateAbility")) do
        examined = examined + 1
        if examined > 128 then break end
        p, o = resolve(ability)
        if p then cachedAbility = ability;actorSource="state_ability_getters"; return p, o end
    end
    actorSource="subsystem_reflected_actors"
    return directValid and player or nil,directValid and opponent or nil
end

local function status(actor)
    local component = actor and read(actor, "DrinkerStatus")
    if not valid(component, ROOT .. "BCS_DrinkerStatusComponent")
        or not propertyIs(component, "AlcoholMax", "IntProperty")
        or not propertyIs(component, "AlcoholCurrent", "IntProperty") then return nil end
    local maximum, current = read(component, "AlcoholMax"), read(component, "AlcoholCurrent")
    if not integer(maximum, 0, 2147483647) or not integer(current, 0, 2147483647) then return nil end
    if not signature(ROOT .. "BCS_DrinkerStatusComponent:GetAlcoholPercent", {ReturnValue="FloatProperty"}) then return nil end
    local ok, percent = call(component, "GetAlcoholPercent")
    if not ok or not finite(percent) then return nil end
    return {object=component, maximum=maximum, current=current, percent=percent}
end

local SLOTS = {
    {id="left", label="左杯", getter="GetGlassLeft"},
    {id="center", label="中杯", getter="GetGlassCenter"},
    {id="right", label="右杯", getter="GetGlassRight"},
}

local function glasses(main)
    local result = {}
    local diagnostics={slots={}}
    local placement = main and read(main, "GlassPlacementHandler")
    diagnostics.handler_valid=valid(placement,ROOT.."BCS_GlassPlacementHandler")
    if valid(placement) then
        local ok,name=pcall(function()return placement:GetFullName()end)
        if ok then diagnostics.handler=name end
        local board=read(placement,"GlassesOnBoard")
        local bok,count=pcall(function()return #board end)
        if bok then diagnostics.board_glass_count=count end
    end
    if not diagnostics.handler_valid then return result,diagnostics end
    for _, slot in ipairs(SLOTS) do
        local slotInfo={slot=slot.id}
        diagnostics.slots[#diagnostics.slots+1]=slotInfo
        if signature(ROOT .. "BCS_GlassPlacementHandler:" .. slot.getter, {ReturnValue="ObjectProperty"}) then
            slotInfo.signature_ok=true
            local ok, glass = call(placement, slot.getter)
            slotInfo.getter_ok=ok
            slotInfo.glass_valid=valid(glass,ROOT.."BCS_Glass")
            if valid(glass) then slotInfo.glass=glass:GetFullName() end
            if ok and valid(glass, ROOT .. "BCS_Glass") and propertyIs(glass, "DrinkData", "ObjectProperty") then
                local drink = read(glass, "DrinkData")
                slotInfo.drink_valid=valid(drink,ROOT.."BCS_DrinkDataAsset")
                if valid(drink) then slotInfo.drink=drink:GetFullName() end
                if valid(drink, ROOT .. "BCS_DrinkDataAsset") and propertyIs(drink, "Alcohol", "IntProperty") then
                    local alcohol = read(drink, "Alcohol")
                    slotInfo.alcohol_type=type(alcohol)
                    if finite(alcohol) then slotInfo.alcohol=alcohol end
                    slotInfo.integer_ok=integer(alcohol, -2147483648, 2147483647)
                    if integer(alcohol, -2147483648, 2147483647) then
                        local multiplier = 1
                        local effect = read(glass, "EffectToDrink")
                        local factor = read(effect,"Multiplier")
                        if finite(factor) then multiplier = factor end
                        local raw = alcohol * multiplier
                        local effective = raw < 0 and math.ceil(raw) or math.floor(raw)
                        effective = math.max(-99, math.min(99, effective))
                        result[#result+1] = {slot=slot.id, label=slot.label,
                            name=text(read(drink, "DrinkName"), slot.label),
                            alcohol=alcohol, effective_alcohol=effective, multiplier=multiplier,
                            glass=glass, drink=drink}
                        slotInfo.added=true
                    end
                end
            end
        end
    end
    diagnostics.result_count=#result
    return result,diagnostics
end

local function context()
    local main = getMain()
    local player, opponent = drinkers(main)
    local cups,glassDiagnostics=glasses(main)
    return {main=main, player=status(player), opponent=status(opponent), glasses=cups,
        diagnostics={discovery=discoveryDiagnostics,actor_source=actorSource,glasses=glassDiagnostics}}
end

function M.snapshot()
    local ctx = context()
    local life, lpDiagnostics = lifeStatus()
    local state = {glasses={}, drinks={}, reveal_enabled=revealEnabled,
        message=UNAVAILABLE, max_health_scope="runtime_player_lp",
        max_health_targets={player=life ~= nil, opponent=false},
        health_note="玩家生命为 LP；未发现女神独立 LP/生命值。双方 AlcoholMax 是另一项酒精耐受。"}
    state.lp_diagnostics = lpDiagnostics
    state.drink_diagnostics = ctx.diagnostics
    state.performance = {}
    if signature("/Script/Engine.KismetSystemLibrary:GetConsoleVariableFloatValue",
        {VariableName="StrProperty", ReturnValue="FloatProperty"}) then
        local ok, values = pcall(function()
            local library = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
            local result = {}
            for _, name in ipairs({"r.ScreenPercentage","r.VSync","r.OneFrameThreadLag",
                "sg.EffectsQuality","r.MotionBlurQuality","r.DepthOfFieldQuality","t.MaxFPS"}) do
                result[name] = library:GetConsoleVariableFloatValue(name)
            end
            return result
        end)
        if ok then state.performance.console_values = values end
    end
    local verified = {alcohol=false, max_health=false, reveal=false}
    for _, entry in ipairs(ctx.glasses) do
        state.glasses[#state.glasses+1] = {slot=entry.slot, name=entry.name,
            alcohol=entry.alcohol, effective_alcohol=entry.effective_alcohol}
        state.drinks[#state.drinks+1] = {id=entry.slot, name=entry.label .. " · " .. entry.name}
    end
    verified.reveal = #ctx.glasses > 0
    verified.alcohol = verified.reveal and signature(ROOT .. "BCS_MainGameSubsystem:MakeDuplicatedDrinkDataAsset",
        {OriginalDrinkData="ObjectProperty", ReturnValue="ObjectProperty"})
    verified.max_health = life ~= nil
    verified.max_alcohol = ctx.player ~= nil and ctx.opponent ~= nil
        and signature(ROOT .. "BCS_DrinkerStatusComponent:SetAlcoholMax", {Value="IntProperty"})
    if ctx.player then
        state.player_alcohol_max, state.player_alcohol_current = ctx.player.maximum, ctx.player.current
        state.player_alcohol_percent = ctx.player.percent
    end
    if ctx.opponent then
        state.opponent_alcohol_max, state.opponent_alcohol_current = ctx.opponent.maximum, ctx.opponent.current
        state.opponent_alcohol_percent = ctx.opponent.percent
    end
    if life then
        state.player_lp, state.player_max_lp = life.current, life.maximum
        state.player_current, state.player_max = life.current, life.maximum
        state.player_percent = life.current / life.maximum
    end
    if signature(ROOT .. "BCS_PlayerProgressSubsystem:GetAlcoholMax", {ReturnValue="IntProperty"}) then
        local progress = getProgress()
        if progress then
            local ok, value = call(progress, "GetAlcoholMax")
            if ok and integer(value, 0, 2147483647) then state.player_progress_alcohol_max = value end
        end
    end
    if verified.reveal then state.message = "当前对局已连接；度数修改作用当前杯，生命上限仅支持玩家 LP"
    elseif ctx.main then state.message="当前对局已连接，等待桌面酒杯状态更新"
    elseif life then state.message = "玩家 LP 已连接；请进入对局后使用酒杯功能" end
    return state, verified
end

function M.alcohol(request)
    if type(request) ~= "table" or not integer(request.value, -99, 99) then
        return false, "本游戏酒精度为整数，请输入 -99 到 99 的整数"
    end
    local ctx = context()
    if not ctx.main or not signature(ROOT .. "BCS_MainGameSubsystem:MakeDuplicatedDrinkDataAsset",
        {OriginalDrinkData="ObjectProperty", ReturnValue="ObjectProperty"}) then return false, UNAVAILABLE end
    local selected
    for _, entry in ipairs(ctx.glasses) do if entry.slot == request.drink_id then selected = entry; break end end
    if not selected then return false, "该杯当前不存在，请刷新后选择左杯、中杯或右杯" end
    local ok, duplicate = call(ctx.main, "MakeDuplicatedDrinkDataAsset", selected.drink)
    if not ok or not valid(duplicate, ROOT .. "BCS_DrinkDataAsset") or sameObject(duplicate,selected.drink)
        or not propertyIs(duplicate, "Alcohol", "IntProperty") then
        return false, "游戏未能创建该杯的独立酒品副本，未修改原始酒品"
    end
    local applied, err = pcall(function()
        duplicate.Alcohol = request.value
        if read(duplicate, "Alcohol") ~= request.value then error("酒品度数读回不一致", 0) end
        -- Only the selected logical glass receives the duplicate; templates and
        -- all other same-name glasses keep their original drink data.
        selected.glass.DrinkData = duplicate
        if not sameObject(read(selected.glass, "DrinkData"),duplicate) then error("酒杯引用读回不一致", 0) end
    end)
    if not applied then
        pcall(function() selected.glass.DrinkData = selected.drink end)
        return false, "设置失败，已尝试恢复该杯：" .. tostring(err)
    end
    local suffix = request.value == 100 and "；游戏每杯实际结算最高 99" or ""
    if selected.multiplier ~= 1 then suffix = suffix .. "；本杯现有倍率效果继续生效" end
    return true, selected.label .. "基础度数已设为 " .. tostring(request.value) .. suffix
end

function M.max_alcohol(request)
    if type(request) ~= "table" or (request.who ~= "player" and request.who ~= "opponent")
        or not integer(request.value, 1, 1000000) then return false, "请选择玩家或女神，并输入 1 到 1000000 的整数" end
    if not signature(ROOT .. "BCS_DrinkerStatusComponent:SetAlcoholMax", {Value="IntProperty"}) then
        return false, "当前游戏的耐受上限接口尚不可用"
    end
    local ctx = context()
    local target = ctx[request.who]
    if not target then return false, UNAVAILABLE end
    local ok = call(target.object, "SetAlcoholMax", request.value)
    if not ok then return false, "游戏未能应用耐受上限" end
    local actual = read(target.object, "AlcoholMax")
    if actual ~= request.value then return false, "游戏未接受该上限，当前为 " .. tostring(actual) end
    return true, (request.who == "player" and "玩家" or "女神") .. "当前回合耐受上限已设为 " .. tostring(actual)
end

function M.max_health(request)
    if type(request) ~= "table" or (request.who ~= "player" and request.who ~= "opponent")
        or not integer(request.value, 1, 1000000) then return false, "请选择目标，并输入 1 到 1000000 的整数" end
    if request.who == "opponent" then
        return false, "女神未发现独立 LP/生命上限；AlcoholMax 是酒精耐受，不能当作生命修改"
    end
    local life = lifeStatus()
    if not life then return false, "玩家 LP 尚未就绪，请先载入游戏进度" end
    local targetCurrent = math.min(life.current, request.value)
    local ok, message = pcall(function()
        life.object.CurrentMaxLP = request.value
        local mok, maximum = call(life.object, "GetMaxLP")
        if not mok or maximum ~= request.value then error("LP 上限读回不一致", 0) end
        if targetCurrent ~= life.current then
            local applied = call(life.object, "SetLP", targetCurrent)
            if not applied then error("当前 LP 未能同步到新上限", 0) end
        end
        local cok, current = call(life.object, "GetLP")
        if not cok or current ~= targetCurrent then error("当前 LP 读回不一致", 0) end
    end)
    if not ok then
        -- Restore the maximum first so the native setter can restore old LP.
        pcall(function()
            life.object.CurrentMaxLP = life.maximum
            call(life.object, "SetLP", life.current)
        end)
        return false, "生命上限设置失败，已尝试恢复原值：" .. tostring(message)
    end
    return true, "玩家生命 LP 上限已设为 " .. tostring(request.value)
        .. "；当前 LP " .. tostring(targetCurrent) .. "，升级或重新载入时游戏可能重算上限"
end

function M.reveal(request)
    if type(request) ~= "table" or type(request.enabled) ~= "boolean" then return false, "显示度数开关无效" end
    if request.enabled and #context().glasses == 0 then return false, UNAVAILABLE end
    revealEnabled = request.enabled
    return true, revealEnabled and "修改器已免费显示当前酒杯度数，不消耗卡牌" or "修改器已关闭度数显示"
end

M.status = M.snapshot
return M

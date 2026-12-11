-- Offline single-player Fam-rule bindings. All exports require the game thread.
-- Requiring this module performs no game calls, loads, hooks or file writes.
-- Evidence: installed game's UE4SS v4.0.0 JMAP + native implementation review.
-- ApplyFamSkillCombo does NOT cancel existing rule abilities. Rebuild therefore
-- calls CancelFamSkillAbilities first, verifies ability shutdown, then applies
-- zero/one/two rules. Clearing only CurrentFamSkills would leave real effects.
-- Numeric edits are limited to reviewed native active ability classes. Their
-- reflected OnSkillAbilityEnded / OnSkillAbilityActivated events dispatch the
-- same native cleanup/reinstall bodies as their normal lifecycle. This restores
-- tracked drink values, clears cached coin multipliers, removes installed drink
-- result effects, and rebinds listeners. No shared asset/CDO is edited.
-- This module never restarts a round and never accepts an asset path to load.
-- Only the explicit rules_catalog action loads the 19 numbered Fam DataAssets
-- present in this installed UTOC directory. Snapshot never loads assets.
-- Historical outcomes (already spent coins, drunk glasses, dealt penalties) are
-- not undone by disabling a rule; its continuing effects are ended normally.
-- UE4SS APIs: UObject/UStruct/Property, TArray:Empty/ForEach, StaticFindObject,
-- FindAllOf documented at https://docs.ue4ss.com/v4.0.0/lua-api.html .

local M = {}
local B = "/Script/Bacchus."
local G = "/Script/GameplayAbilities.GameplayAbility:"
local FAMILY = B .. "BCS_FamSkillItemDataAsset"
local ABILITY = B .. "BCS_FamSkillGameplayAbility"
local MAIN = B .. "BCS_MainGameSubsystem"
local SKILL = B .. "BCS_SkillGameplayAbility:"
local CACHE_SECONDS = 3
local RULE_ASSET_ROOT="/Game/Bacchus/Gameplay/MainGame/SkillItem/FamSkill/"
-- Exact cooked directory records; the Deck/CutIn assets are not rules.
local RULE_ASSET_NAMES={
    "DA_FamSkillItem_0001","DA_FamSkillItem_0002","DA_FamSkillItem_0003",
    "DA_FamSkillItem_0004","DA_FamSkillItem_0005","DA_FamSkillItem_0006",
    "DA_FamSkillItem_0007","DA_FamSkillItem_0008","DA_FamSkillItem_0009",
    "DA_FamSkillItem_0010","DA_FamSkillItem_0011","DA_FamSkillItem_0012",
    "DA_FamSkillItem_0013","DA_FamSkillItem_0014","DA_FamSkillItem_0015",
    "DA_FamSkillItem_0016","DA_FamSkillItem_0017","DA_FamSkillItem_0018",
    "DA_FamSkillItem_0019",
}
local RULE_WHITELIST={}
for _,name in ipairs(RULE_ASSET_NAMES)do RULE_WHITELIST[RULE_ASSET_ROOT..name.."."..name]=RULE_ASSET_ROOT..name end
local signaturesCache = {}
local cachedMain, cachedCatalog, lastCatalogTime = nil, {}, -math.huge
local explicitCatalog={}
local catalogResult={requested=19,available=0,disabled=0,failed=0,read=false,failures={}}
local cachedViewport, currentDiscoveryWorld, discoveryScanTime = nil, nil, -math.huge
local discoveredMains, discoveredViewports = {}, {}
local mainDiagnostics = {}
local currentRulesDiagnostics = {}
local abilityDiagnostics = {}
local abilityQueryCache, abilityScanASC, abilityScanTime = nil,nil,-math.huge
local scannedAbilities = {}
local overrides = {}

-- Only fields whose native installation/cleanup and field use were reviewed.
-- The event payload magnitude is zero when reinstalling: a positive magnitude
-- would overwrite Multiplier from the original rule's payload.
local SPECS = {
    {class=B.."BCS_FamSkillAbility_MultiplyCostCoin", fields={
        {property="Multiplier", name="鬼币规则倍率", kind="FloatProperty", min=0, max=1000},
    }},
    {class=B.."BCS_FamSkillAbility_MultiplyGlassAlcohol", fields={
        {property="Multiplier", name="酒精倍率", kind="FloatProperty", min=0.01, max=100},
        {property="FamRuleGaugeMultiplier", name="规则计量倍率（0 为自动）", kind="IntProperty", min=0, max=1000},
    }},
    {class=B.."BCS_FamSkillAbility_PlayerMaxDownUnlessStronger", fields={
        {property="MaxDownPerTurn", name="每回合耐受上限减少量", kind="IntProperty", min=0, max=1000000},
    }},
    {class=B.."BCS_FamSkillAbility_OverkillOnlyFinish", fields={
        {property="ResetBelowMax", name="未超量时重置的耐受差值", kind="IntProperty", min=0, max=1000000},
    }},
    -- These native ends clear a shared per-card bool rather than an owned
    -- reference-counted seal. Reinstall only with one rule and one live Fam
    -- ability, so one rule's cleanup cannot remove another rule's seal.
    {class=B.."BCS_FamSkillAbility_SealRandomTricks", solo=true, fields={
        {property="SealChance", name="封印概率（0 到 1）", kind="FloatProperty", min=0, max=1},
        {property="CheckSealChance", name="查看卡封印概率（0 到 1）", kind="FloatProperty", min=0, max=1},
    }},
    {class=B.."BCS_FamSkillAbility_LockRandomTrickType", solo=true, fields={
        {property="CheckRerollChance", name="查看卡重抽概率（0 到 1）", kind="FloatProperty", min=0, max=1},
    }},
}
for _, spec in ipairs(SPECS) do
    spec.short = spec.class:match("%.([^%.]+)$")
    for _, field in ipairs(spec.fields) do
        field.id = spec.short .. "." .. field.property
        field.integer = field.kind == "IntProperty"
    end
end

local Wrappers=require("ue-wrappers")
local wrapperKind=Wrappers.kind
local exported=Wrappers.exported
local objectValid=Wrappers.validObject
local unwrap=Wrappers.unwrap
local sameObject=Wrappers.sameObject
local read=Wrappers.read
local call=Wrappers.call
local fullName=Wrappers.fullName

local function valid(object)
    return objectValid(unwrap(object))
end
local function isA(object, class)
    object=unwrap(object)
    if not valid(object) then return false end
    local ok, result = pcall(function() return object:IsA(class) end)
    if ok and result == true then return true end
    -- Bare-path IsA compatibility: inspect actual reflected class ancestry.
    ok, result = pcall(function()
        local current=object:GetClass()
        for _=1,32 do
            if not valid(current) then break end
            if current:GetFullName():match("^%S+%s+(.+)$")==class then return true end
            current=current:GetSuperStruct()
        end
        return false
    end)
    return ok and result==true
end
local function instance(object)
    object=unwrap(object)
    local name = fullName(object)
    return valid(object) and name ~= "" and not name:find("Default__",1,true)
        and not name:find("REINST_",1,true) and not name:find("SKEL_",1,true)
end
local function finite(value)
    return type(value)=="number" and value==value and value>-math.huge and value<math.huge
end
local function text(value, fallback)
    if type(value)=="string" and value~="" then return value end
    local convert=exported(value,"ToString")
    if not convert then return fallback end
    local ok, result = pcall(convert,value)
    return ok and type(result)=="string" and result~="" and result or fallback
end
local function propertyIs(object, name, kind)
    if not valid(object) or not PropertyTypes or PropertyTypes[kind]==nil then return false end
    local ok, result = pcall(function()
        local class=object:GetClass()
        for _=1,32 do
            if not valid(class) then break end
            local found,correct=false,false
            class:ForEachProperty(function(property)
                if property:GetFName():ToString()==name then
                    found=true
                    correct=property:IsA(PropertyTypes[kind])==true
                    return true
                end
            end)
            if found then return correct end
            class=class:GetSuperStruct()
        end
        return false
    end)
    return ok and result==true
end
local function find(path)
    if type(StaticFindObject)~="function" then return nil end
    local ok, object=pcall(StaticFindObject,path)
    return ok and valid(object) and object or nil
end
local function catalogBridge()
    if type(LoadAsset)~="function" or type(StaticFindObject)~="function"
        or type(debug)~="table" or type(debug.getmetatable)~="function"
        or type(debug.getuservalue)~="function" or not PropertyTypes
        or not PropertyTypes.BoolProperty then return false end
    local class=find(FAMILY)
    return class~=nil and fullName(class)=="Class "..FAMILY
        and exported(class,"IsValid")~=nil and exported(class,"GetFullName")~=nil
end
local function signature(path, expected)
    local cached=signaturesCache[path]
    if valid(cached) then return cached end
    local fn=find(path)
    if not fn then return nil end
    local ok, correct=pcall(function()
        if fullName(fn)~="Function "..path or (fn:GetFunctionFlags() & 0x400)==0 then return false end
        local count, good=0,true
        fn:ForEachProperty(function(property)
            count=count+1
            local name=property:GetFName():ToString()
            local kind=expected[name]
            if not kind or not PropertyTypes or PropertyTypes[kind]==nil
                or not property:IsA(PropertyTypes[kind]) then good=false end
        end)
        local total=0
        for _ in pairs(expected) do total=total+1 end
        return good and count==total
    end)
    if ok and correct then signaturesCache[path]=fn; return fn end
end
local function findAll(short)
    if type(FindAllOf)~="function" then return {} end
    local ok, list=pcall(FindAllOf,short)
    if ok and type(list)=="table" then
        for index,object in pairs(list) do list[index]=unwrap(object) end
        return list
    end
    return {}
end
local function array(value)
    value=unwrap(value)
    if type(value)=="table" then
        local result={}
        for index,element in ipairs(value) do
            result[index]=unwrap(element)
            if index>=256 then break end
        end
        return result,true
    end
    local result={}
    if wrapperKind(value)~="TArray" then return result,false end
    local each=exported(value,"ForEach")
    if not each then return result,false end
    local ok=pcall(function()
        each(value,function(_,element)
            result[#result+1]=unwrap(element)
            if #result>=256 then return true end
        end)
    end)
    return result,ok
end
local function ruleId(asset)
    if not instance(asset) or not isA(asset,FAMILY) then return nil end
    local path=fullName(asset):match("^%S+%s+(.+)$")
    if not path or #path>192 or not path:match("^[A-Za-z0-9_./:%-]+$") then return nil end
    return path
end
local function mainUsable(main)
    return instance(main) and isA(main,MAIN)
        and instance(read(main,"Player")) and instance(read(main,"Bartender"))
        and instance(read(main,"MainGameDirector"))
end
local function main()
    local diag={source="unavailable",candidates={}}
    mainDiagnostics=diag
    local function worldOf(object)
        if not valid(object) then return nil end
        local ok,value=pcall(function()return object:GetWorld()end)
        value=unwrap(value)
        return ok and valid(value) and value or nil
    end
    local function fromViewport(viewport)
        if not instance(viewport) or not isA(viewport,"/Script/Engine.GameViewportClient") then return nil end
        local world=read(viewport,"World")
        if instance(world) and isA(world,"/Script/Engine.World") then
            cachedViewport=viewport;diag.viewport=fullName(viewport);diag.world=fullName(world)
            return world
        end
    end
    local world=fromViewport(cachedViewport)
    if not world and type(FindFirstOf)=="function" then
        for _,name in ipairs({"GameEngine","Engine"}) do
            local ok,engine=pcall(FindFirstOf,name)
            if ok and instance(engine) then world=fromViewport(read(engine,"GameViewport")) end
            if world then break end
        end
    end
    if not world then
        for _,viewport in pairs(findAll("GameViewportClient")) do world=fromViewport(viewport);if world then break end end
    end
    local function acceptable(candidate)
        return instance(candidate) and isA(candidate,MAIN) and (not world or sameObject(worldOf(candidate),world))
    end
    if world and not sameObject(currentDiscoveryWorld,world) then
        currentDiscoveryWorld,cachedMain=world,nil
        discoveredMains,discoveredViewports={},{}
        discoveryScanTime=-math.huge
    end
    if acceptable(cachedMain) then diag.source="cached_current_world";diag.main=fullName(cachedMain);return cachedMain end
    if world and signature("/Script/Engine.SubsystemBlueprintLibrary:GetWorldSubsystem",
        {ContextObject="ObjectProperty",Class="ClassProperty",ReturnValue="ObjectProperty"}) then
        local library=find("/Script/Engine.Default__SubsystemBlueprintLibrary")
        local class=find(MAIN)
        if library and class then
            local ok,candidate=call(library,"GetWorldSubsystem",world,class)
            diag.canonical_getter_ok=ok
            if ok and acceptable(candidate) then
                cachedMain=candidate;diag.source="GameViewport.World/GetWorldSubsystem";diag.main=fullName(candidate)
                return candidate
            elseif not ok then diag.canonical_error=tostring(candidate):sub(1,512) end
        end
    end
    for _, candidate in pairs(findAll("BCS_MainGameSubsystem")) do
        if acceptable(candidate) then cachedMain=candidate;diag.source="FindAllOf_current_world";diag.main=fullName(candidate);return candidate end
    end
    if type(ForEachUObject)=="function" and os.time()-discoveryScanTime>=15 then
        discoveryScanTime=os.time();discoveredMains,discoveredViewports={},{}
        local count=0
        local ok,why=pcall(function()
            ForEachUObject(function(object)
                count=count+1
                local name=fullName(object)
                if name:find("MainGameSubsystem",1,true) and instance(object) and isA(object,MAIN) then
                    discoveredMains[#discoveredMains+1]=object
                elseif name:find("ViewportClient",1,true) and instance(object) and isA(object,"/Script/Engine.GameViewportClient") then
                    discoveredViewports[#discoveredViewports+1]=object
                end
            end)
        end)
        diag.full_scan_ok,diag.full_scan_objects=ok,count
        if not ok then diag.full_scan_error=tostring(why):sub(1,512) end
    end
    if not world then
        for _,viewport in ipairs(discoveredViewports) do world=fromViewport(viewport);if world then break end end
    end
    local matches={}
    for _,candidate in ipairs(discoveredMains) do
        if acceptable(candidate) then matches[#matches+1]=candidate end
        if #diag.candidates<8 then diag.candidates[#diag.candidates+1]={name=fullName(candidate),world=fullName(worldOf(candidate)),actors_ready=mainUsable(candidate)} end
    end
    if #matches==1 then cachedMain=matches[1];diag.source="cached_UObject_scan";diag.main=fullName(cachedMain);return cachedMain end
    diag.matching_candidates=#matches
end
local function activeRules(game)
    currentRulesDiagnostics={main_found=game~=nil}
    if not game or not signature(MAIN..":GetCurrentFamSkills",{ReturnValue="ArrayProperty"}) then return nil end
    local ok, result=call(game,"GetCurrentFamSkills")
    currentRulesDiagnostics.getter_ok=ok
    currentRulesDiagnostics.getter_type=type(result)
    if not ok then currentRulesDiagnostics.error=tostring(result):sub(1,512);return nil end
    local list, readable=array(result)
    currentRulesDiagnostics.getter_count=#list
    currentRulesDiagnostics.getter_readable=readable
    local propertyList,propertyReadable=array(read(game,"CurrentFamSkills"))
    currentRulesDiagnostics.property_count=#propertyList
    currentRulesDiagnostics.property_readable=propertyReadable
    -- The captured native getter copies this exact reflected property. Prefer
    -- its live property view if a returned-array wrapper dropped elements.
    if propertyReadable and #propertyList>#list and #propertyList<=2 then
        list,readable=propertyList,true
        currentRulesDiagnostics.source="CurrentFamSkills_property"
    else currentRulesDiagnostics.source="GetCurrentFamSkills" end
    if not readable or #list>2 then return nil end
    currentRulesDiagnostics.elements={}
    for index,asset in ipairs(list) do
        asset=unwrap(asset);list[index]=asset
        currentRulesDiagnostics.elements[#currentRulesDiagnostics.elements+1]={type=type(asset),valid=valid(asset),name=fullName(asset),id=ruleId(asset)}
        if not ruleId(asset) then currentRulesDiagnostics.invalid_element=index;return nil end
    end
    return list
end
local function catalogAsset(asset,expectedId)
    local id=ruleId(asset)
    if not id or id~=expectedId or not RULE_WHITELIST[id] then return false,"规则路径、类型或实例校验失败" end
    if not propertyIs(asset,"bIsEnabled","BoolProperty") then return false,"bIsEnabled反射类型校验失败" end
    local enabled=read(asset,"bIsEnabled")
    if enabled==false then return false,"disabled" end
    if enabled~=true then return false,"bIsEnabled未返回布尔值" end
    return true
end
local function catalog(current)
    local now=os.time()
    if now-lastCatalogTime>=CACHE_SECONDS then
        for _,asset in pairs(findAll("BCS_FamSkillItemDataAsset")) do
            local id=ruleId(asset)
            if id and catalogAsset(asset,id) then cachedCatalog[id]=asset end
        end
        lastCatalogTime=now
    end
    -- Preserve explicitly loaded assets even when FindAllOf omits subclasses.
    for id,asset in pairs(explicitCatalog)do
        if catalogAsset(asset,id) then cachedCatalog[id]=asset
        else explicitCatalog[id]=nil;cachedCatalog[id]=nil end
    end
    for id,asset in pairs(cachedCatalog)do if not catalogAsset(asset,id) then cachedCatalog[id]=nil end end
    -- Retain a real active rule for removal even if its enable flag changed.
    for _,asset in ipairs(current or {})do
        local id=ruleId(asset)
        if id and RULE_WHITELIST[id] then cachedCatalog[id]=asset end
    end
    return cachedCatalog
end
local function canonicalRule(source)
    source=unwrap(source)
    if ruleId(source) then return source end
    -- Native director activation may use a skill effect as SourceObject.
    if isA(source,B.."BCS_SkillEffect") then
        local owner=read(source,"OwnerSkillItem")
        if ruleId(owner) then return owner end
    end
    return nil
end
local function sourceRule(ability)
    if signature(G.."GetCurrentSourceObject",{ReturnValue="ObjectProperty"}) then
        local ok, source=call(ability,"GetCurrentSourceObject")
        if ok then local rule=canonicalRule(source); if rule then return rule end end
    end
    -- The native activation helper also retains the original GameplayEventData.
    local payload=read(ability,"CurrentEventData")
    for _,field in ipairs({"OptionalObject","OptionalObject2"}) do
        local rule=canonicalRule(read(payload,field));if rule then return rule end
    end
end
local function mapValues(value)
    value=unwrap(value)
    if type(value)=="table" then
        local result={}
        for _,element in pairs(value) do
            if type(element)~="function" then result[#result+1]=unwrap(element) end
            if #result>=64 then break end
        end
        return result
    end
    local result={}
    if wrapperKind(value)~="TMap" then return result end
    local each=exported(value,"ForEach")
    if not each then return result end
    pcall(function()
        each(value,function(_,element)
            result[#result+1]=unwrap(element)
            if #result>=64 then return true end
        end)
    end)
    return result
end
local function uniqueClassSource(ability,current)
    -- Some one-shot director specs have no SourceObject. Resolve only an
    -- unambiguous relationship from the actual current assets' reflected
    -- SkillDataMap -> RankDataMap -> SkillEffects -> FamAbilityClass graph.
    -- Never infer a rule from a translated label, an ID range or a guessed tag.
    local ok, class=pcall(function() return ability:GetClass() end)
    if not ok or not valid(class) then return nil end
    local found
    for _,rule in ipairs(current or {}) do
        local matches=false
        for _,skill in ipairs(mapValues(read(rule,"SkillDataMap"))) do
            for _,rank in ipairs(mapValues(read(skill,"RankDataMap"))) do
                local effects=array(read(rank,"SkillEffects"))
                for _,effect in ipairs(effects) do
                    if isA(effect,B.."BCS_SkillEffect_ActivateDirectorAbility_Fam")
                        and sameObject(read(effect,"FamAbilityClass"),class) then matches=true end
                end
            end
        end
        if matches then
            if found and not sameObject(found,rule) then return nil end
            found=rule
        end
    end
    return found
end
local function abilities(game)
    local result={}
    local director=game and read(game,"MainGameDirector")
    local asc=director and read(director,"AbilitySystem")
    local diag={base_candidates=0,concrete_candidates=0,active_candidates=0,owner_matches=0}
    abilityDiagnostics=diag
    if game and signature(B.."BCS_AbilitySystemFunctionLibrary:GetMainGameDirectorAbilitySystem",
        {WorldContextObject="ObjectProperty",ReturnValue="ObjectProperty"}) then
        local library=find(B.."Default__BCS_AbilitySystemFunctionLibrary")
        if library then
            local ok,canonical=call(library,"GetMainGameDirectorAbilitySystem",game)
            if ok and valid(canonical) then asc=canonical;diag.asc_source="canonical_director_getter" end
        end
    end
    diag.asc=fullName(asc)
    if not valid(asc) or not signature(G.."GetAbilitySystemComponentFromActorInfo",{ReturnValue="ObjectProperty"}) then return result,false end
    if not sameObject(abilityScanASC,asc) then
        abilityScanASC,abilityScanTime,scannedAbilities=asc,-math.huge,{}
        abilityQueryCache=nil
    end
    local candidates={}
    local now=os.time()
    if abilityQueryCache and sameObject(abilityQueryCache.asc,asc) and abilityQueryCache.time==now then
        candidates=abilityQueryCache.candidates
        diag.base_candidates=abilityQueryCache.base_count
        diag.concrete_candidates=abilityQueryCache.concrete_count
        diag.query_cached=true
    else
        local seen={}
        local function add(ability)
            ability=unwrap(ability)
            local key=fullName(ability)
            if key~="" and not seen[key] then seen[key]=true;candidates[#candidates+1]=ability end
        end
        local raw=findAll("BCS_FamSkillGameplayAbility")
        for _,ability in pairs(raw) do add(ability);diag.base_candidates=diag.base_candidates+1 end
        -- Do not rely on a base-class short-name query to include derived BP
        -- instances: discover exact concrete classes from current real rules.
        local current=array(game and read(game,"CurrentFamSkills"))
        local classes={}
        for _,rule in ipairs(current) do
            for _,skill in ipairs(mapValues(read(rule,"SkillDataMap"))) do
                for _,rank in ipairs(mapValues(read(skill,"RankDataMap"))) do
                    local effects=array(read(rank,"SkillEffects"))
                    for _,effect in ipairs(effects) do
                        if isA(effect,B.."BCS_SkillEffect_ActivateDirectorAbility_Fam") then
                            local class=read(effect,"FamAbilityClass")
                            local ok,short=pcall(function()return class:GetFName():ToString()end)
                            if ok and type(short)=="string" then classes[short]=true end
                        end
                    end
                end
            end
        end
        for short in pairs(classes) do
            for _,ability in pairs(findAll(short)) do add(ability);diag.concrete_candidates=diag.concrete_candidates+1 end
        end
        if #current>0 and #candidates==0 and type(ForEachUObject)=="function" and now-abilityScanTime>=15 then
            abilityScanTime=now;scannedAbilities={}
            local classCache={}
            local ok,why=pcall(function()
                ForEachUObject(function(object)
                    if instance(object) then
                        local got,class=pcall(function()
                            local meta=unwrap(object:GetClass())
                            return valid(meta) and meta:GetFullName() or nil
                        end)
                        if got and class then
                            if classCache[class]==nil then classCache[class]=isA(object,ABILITY) end
                            if classCache[class] then scannedAbilities[#scannedAbilities+1]=object end
                        end
                    end
                end)
            end)
            diag.full_scan_ok=ok
            if not ok then diag.full_scan_error=tostring(why):sub(1,512) end
        end
        for _,ability in ipairs(scannedAbilities) do add(ability) end
        abilityQueryCache={asc=asc,time=now,candidates=candidates,base_count=diag.base_candidates,concrete_count=diag.concrete_candidates}
    end
    diag.total_candidates=#candidates
    for _,ability in pairs(candidates) do
        if instance(ability) and isA(ability,ABILITY) and read(ability,"bIsActive")==true then
            diag.active_candidates=diag.active_candidates+1
            local ok, owner=call(ability,"GetAbilitySystemComponentFromActorInfo")
            if ok and sameObject(owner,asc) then result[#result+1]=ability;diag.owner_matches=diag.owner_matches+1 end
        end
    end
    return result,true
end
local function nativeSpec(ability)
    if not valid(ability) then return nil end
    local ok, actual=pcall(function()
        local class=unwrap(ability:GetClass())
        return valid(class) and class:GetFullName() or nil
    end)
    if not ok then return nil end
    for _,spec in ipairs(SPECS) do if actual=="Class "..spec.class then return spec end end
end
local function fieldEntries(game,current)
    local result={}
    local enabled={}
    for _,rule in ipairs(current or {}) do enabled[ruleId(rule)]=true end
    local live, readable=abilities(game)
    local mapped=0
    for _,ability in ipairs(live) do
        local source=sourceRule(ability)
        local id=source and ruleId(source)
        if not id or not enabled[id] then
            source=uniqueClassSource(ability,current)
            id=source and ruleId(source)
        end
        local spec=nativeSpec(ability)
        if id and enabled[id] then
            mapped=mapped+1
            if spec and (not spec.solo or (#current==1 and #live==1)) then
                for _,field in ipairs(spec.fields) do
                    local value=read(ability,field.property)
                    if propertyIs(ability,field.property,field.kind) and finite(value) then
                        result[id]=result[id] or {}
                        result[id][#result[id]+1]={ability=ability,field=field,value=value,game=game,spec=spec}
                    end
                end
            end
        end
    end
    return result,readable,#live,mapped
end
local function lifecycleAvailable()
    return signature(SKILL.."OnSkillAbilityEnded",{bWasCancelled="BoolProperty"})
        and signature(SKILL.."OnSkillAbilityActivated",{TriggerEventData="StructProperty"})
end
local function controls(game,current)
    local library=find(B.."Default__BCS_AbilitySystemFunctionLibrary")
    local live, readable=abilities(game)
    local ok=game~=nil and current~=nil and readable and library~=nil
        and signature(B.."BCS_AbilitySystemFunctionLibrary:CancelFamSkillAbilities",{WorldContextObject="ObjectProperty"})~=nil
        and signature(MAIN..":ApplyFamSkillCombo",{Primary="ObjectProperty",Partner="ObjectProperty"})~=nil
        and propertyIs(game,"CurrentFamSkill","ObjectProperty")
        and propertyIs(game,"CurrentFamSkills","ArrayProperty")
    return ok,library,live
end
local function refreshBoard(game)
    local board=read(game,"Board")
    if valid(board) and signature(B.."BCS_Board:UpdateFamSkillDisplay",{FamSkill="ObjectProperty"}) then
        call(board,"UpdateFamSkillDisplay",read(game,"CurrentFamSkill"))
    end
end
local function verifyInstalledEffect(entry)
    if entry.spec.short=="BCS_FamSkillAbility_MultiplyCostCoin" then
        local wanted=read(entry.ability,"Multiplier")
        local actual=read(entry.game,"CoinUsedMultiplier")
        if not finite(actual) or math.abs(actual-wanted)>math.max(1e-5,math.abs(wanted)*1e-5) then
            return false,"实际鬼币消耗倍率未更新"
        end
        if read(entry.ability,"bMultiplyGainedCoin")==true then
            actual=read(entry.game,"FamCoinGainedMultiplier")
            if not finite(actual) or math.abs(actual-wanted)>math.max(1e-5,math.abs(wanted)*1e-5) then
                return false,"实际鬼币获得倍率未更新"
            end
        end
    elseif entry.spec.short=="BCS_FamSkillAbility_OverkillOnlyFinish" then
        local effect=read(entry.ability,"InstalledEffect")
        if not instance(effect) or not isA(effect,B.."BCS_DrinkResultEffect_OverkillOnly") then
            return false,"实际饮酒结算效果未能重新安装"
        end
        local bartender=read(entry.game,"Bartender")
        local status=bartender and read(bartender,"DrinkerStatus")
        local effects=array(status and read(status,"DrinkResultEffects"))
        local found=false
        for _,candidate in ipairs(effects) do if sameObject(candidate,effect) then found=true; break end end
        if not found then return false,"重装的效果没有接入女神实际饮酒结算" end
    end
    return true
end
local function reinstall(entry,value)
    if not instance(entry.ability) or read(entry.ability,"bIsActive")~=true
        or not lifecycleAvailable() then return false,"规则能力已结束，请刷新后重试" end
    local old=read(entry.ability,entry.field.property)
    local ended=call(entry.ability,"OnSkillAbilityEnded",true)
    if not ended then return false,"游戏未能清理旧规则效果，未修改参数" end
    local ok, message=pcall(function()
        entry.ability[entry.field.property]=value
        local applied=call(entry.ability,"OnSkillAbilityActivated",{EventMagnitude=0})
        if not applied then error("规则效果重装失败",0) end
        local actual=read(entry.ability,entry.field.property)
        if not finite(actual) or math.abs(actual-value)>math.max(1e-5,math.abs(value)*1e-5) then
            error("规则参数读回不一致",0)
        end
        if read(entry.ability,"bIsActive")~=true then error("规则能力不再处于活动状态",0) end
        local installed,why=verifyInstalledEffect(entry)
        if not installed then error(why,0) end
    end)
    if not ok then
        pcall(function()
            call(entry.ability,"OnSkillAbilityEnded",true)
            entry.ability[entry.field.property]=old
            call(entry.ability,"OnSkillAbilityActivated",{EventMagnitude=0})
        end)
        return false,tostring(message).."，已尝试恢复原参数"
    end
    return true
end
local function replayOverrides(game,current)
    local fields=fieldEntries(game,current)
    for id,entries in pairs(fields) do
        for _,entry in ipairs(entries) do
            local wanted=overrides[id] and overrides[id][entry.field.id]
            if wanted~=nil and wanted~=entry.value then
                local ok, why=reinstall(entry,wanted)
                if not ok then return false,why end
            end
        end
    end
    return true
end
local function sameRules(a,b)
    if not a or #a~=#b then return false end
    for i,asset in ipairs(b) do if ruleId(a[i])~=ruleId(asset) then return false end end
    return true
end
local function rebuild(game,desired,library)
    abilityQueryCache=nil
    local ok=call(library,"CancelFamSkillAbilities",game)
    if not ok then return false,"游戏未能取消旧规则能力" end
    local remaining, readable=abilities(game)
    if not readable or #remaining>0 then return false,"旧规则能力尚未全部结束，未叠加新规则" end
    if #desired>0 then
        ok=call(game,"ApplyFamSkillCombo",desired[1],desired[2])
        if not ok then return false,"新规则应用失败" end
    else
        -- Native ApplyCombo(nil,nil) resets pending combo state but does not
        -- empty the public current-rule list; clear that list after real End.
        ok=call(game,"ApplyFamSkillCombo",nil,nil)
        if not ok then return false,"规则组合状态清理失败" end
        ok=pcall(function()
            local list=read(game,"CurrentFamSkills")
            local empty=wrapperKind(list)=="TArray" and exported(list,"Empty")
            if not empty then error("当前规则列表不是可用的 TArray",0) end
            empty(list)
            game.CurrentFamSkill=nil
        end)
        if not ok then return false,"规则能力已取消，但当前规则列表未能清理" end
    end
    local actual=activeRules(game)
    if not sameRules(actual,desired) then return false,"游戏规则列表读回与目标不一致" end
    abilityQueryCache=nil
    local adjusted,why=replayOverrides(game,actual)
    refreshBoard(game)
    if not adjusted then return false,"规则已切换，但自定义数值重装失败："..tostring(why) end
    return true
end

function M.snapshot()
    local game=main()
    local current=activeRules(game)
    local available=catalog(current)
    local canChange=controls(game,current)
    local fields,_,liveCount,mappedCount=fieldEntries(game,current)
    local canValues=lifecycleAvailable()~=nil
    local canCatalog=catalogBridge()
    local enabled={}
    for _,asset in ipairs(current or {}) do enabled[ruleId(asset)]=true end
    local state={rules={},rule_capabilities={add=canChange==true,remove=canChange==true,values=false},
        rules_scope="current_rule_activation",rules_max_active=2,
        rules_message=game and "开关会先结束旧规则效果，再应用当前组合；最多同时两条规则" or "请先进入对局后修改酒鬼规则",
        rule_values_note="仅列出已核验的活动效果参数；封印类概率仅在单条规则时可编辑，随机规则重装会重新选取目标",
        rule_catalog_status=catalogResult,
        rule_diagnostics={live_abilities=liveCount,mapped_abilities=mappedCount,
            discovery=mainDiagnostics,current_rules={},current_rules_readable=current~=nil,
            current_arrays=currentRulesDiagnostics,ability_discovery=abilityDiagnostics}}
    for _,asset in ipairs(current or {}) do
        state.rule_diagnostics.current_rules[#state.rule_diagnostics.current_rules+1]={id=ruleId(asset),name=text(read(asset,"ItemName"),fullName(asset))}
    end
    for id,asset in pairs(available) do
        local record={id=id,name=text(read(asset,"ItemName"),id:match("([^/.]+)$") or id),enabled=enabled[id]==true,fields={}}
        local seen={}
        for _,entry in ipairs(fields[id] or {}) do
            local field=entry.field
            if not seen[field.id] and canValues then
                record.fields[#record.fields+1]={id=field.id,name=field.name,value=entry.value,
                    integer=field.integer,min=field.min,max=field.max}
                seen[field.id]=true
                state.rule_capabilities.values=true
            end
        end
        table.sort(record.fields,function(a,b)return a.id<b.id end)
        state.rules[#state.rules+1]=record
    end
    table.sort(state.rules,function(a,b)
        if a.enabled~=b.enabled then return a.enabled end
        if a.name~=b.name then return a.name<b.name end
        return a.id<b.id
    end)
    local verified={rules=canChange==true and #state.rules>0,rule_values=state.rule_capabilities.values,
        rules_catalog=canCatalog==true}
    return state,verified
end

function M.rules_catalog(request)
    if request~=nil and type(request)~="table" then return false,"规则目录请求无效" end
    if not catalogBridge() then return false,"完整规则目录读取接口尚未就绪" end
    local report={requested=#RULE_ASSET_NAMES,available=0,disabled=0,failed=0,loaded=0,already_loaded=0,read=true,failures={}}
    for _,name in ipairs(RULE_ASSET_NAMES)do
        local id=RULE_ASSET_ROOT..name.."."..name
        local asset=find(id)
        local loadError
        if asset then report.already_loaded=report.already_loaded+1
        else
            -- The package string is taken only from the fixed cooked whitelist.
            -- No caller-provided field can affect what LoadAsset receives.
            local loaded,reason=pcall(LoadAsset,id)
            if loaded then
                asset=find(id)
                if asset then report.loaded=report.loaded+1 end
            else loadError=type(reason)=="string" and reason:sub(1,256) or "资源读取失败" end
        end
        local accepted,reason=catalogAsset(asset,id)
        if accepted then
            explicitCatalog[id]=asset;cachedCatalog[id]=asset
            report.available=report.available+1
        else
            explicitCatalog[id]=nil;cachedCatalog[id]=nil
            if reason=="disabled" then report.disabled=report.disabled+1
            else
                report.failed=report.failed+1
                report.failures[#report.failures+1]={id=id,reason=loadError or reason}
            end
        end
    end
    catalogResult=report
    lastCatalogTime=-math.huge
    return true,"规则目录读取完成：可用 "..report.available.." 条，停用 "..report.disabled
        .." 条，失败 "..report.failed.." 条；未改变当前规则组合"
end

function M.rules(request)
    if type(request)~="table" or type(request.rule_id)~="string" or type(request.enabled)~="boolean" then
        return false,"规则开关请求无效"
    end
    local game=main()
    local current=activeRules(game)
    local ok,library=controls(game,current)
    if not ok then return false,"请先进入对局，等待规则系统就绪" end
    local selected=catalog(current)[request.rule_id]
    if not selected then return false,"所选规则当前未加载，请刷新规则列表" end
    local desired,found={},false
    for _,asset in ipairs(current) do
        if ruleId(asset)==request.rule_id then found=true
        else desired[#desired+1]=asset end
    end
    if request.enabled==found then return true,found and "该规则已经开启" or "该规则已经关闭" end
    if request.enabled then
        if #current>=2 then return false,"当前最多同时开启两条规则，请先关闭其中一条" end
        desired={table.unpack(current)}
        desired[#desired+1]=selected
    end
    local changed,why=rebuild(game,desired,library)
    if not changed then
        -- Canonical reapplication, not raw restoration of effect arrays.
        local restored=rebuild(game,current,library)
        return false,tostring(why)..(restored and "；已恢复原规则组合" or "；请检查当前规则状态")
    end
    return true,(request.enabled and "已开启规则：" or "已关闭规则：")
        ..text(read(selected,"ItemName"),"所选规则").."；旧能力已结束，效果按当前组合重装"
end

function M.rule_value(request)
    if type(request)~="table" or type(request.rule_id)~="string" or type(request.field_id)~="string"
        or not finite(request.value) then return false,"规则数值请求无效" end
    local game=main()
    local current=activeRules(game)
    if not current then return false,"请先进入对局并开启目标规则" end
    local fields=fieldEntries(game,current)
    local targets={}
    for _,entry in ipairs(fields[request.rule_id] or {}) do
        if entry.field.id==request.field_id then targets[#targets+1]=entry end
    end
    if #targets==0 then return false,"请先开启该规则；当前字段尚未映射到已核验的实际效果能力" end
    local field=targets[1].field
    if request.value<field.min or request.value>field.max or (field.integer and request.value%1~=0) then
        return false,"该数值必须在 "..tostring(field.min).." 到 "..tostring(field.max).." 之间"..(field.integer and "，并且为整数" or "")
    end
    local applied={}
    for _,entry in ipairs(targets) do
        local changed,why=reinstall(entry,request.value)
        if not changed then
            for _,previous in ipairs(applied) do reinstall(previous,previous.value) end
            return false,why
        end
        applied[#applied+1]=entry
    end
    overrides[request.rule_id]=overrides[request.rule_id] or {}
    overrides[request.rule_id][field.id]=request.value
    return true,field.name.."已设为 "..tostring(request.value).."；实际规则效果已清理并重装"
end

M.status=M.snapshot
return M

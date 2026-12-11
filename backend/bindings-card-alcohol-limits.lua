-- All exports require the game thread. Loading this module is inert.
-- Only an explicit enable permits writes; snapshot is read-only, and the host
-- calls tick() from its existing poll (internally limited to once per 2 seconds).
--
-- Installed-build native evidence (analysis addresses, never used by Lua):
-- Main.CanUseTrick 144dea6f0 reads the card's ranked alcohol threshold, then
-- 144dee900 applies TrickUseRestriction.RequiredAlcoholMultiplier/Addition plus
-- a Soul adjustment; it separately tests bRequirePlayerAlcoholAtLeastBartender.
-- The pure native GetEffectiveTrickRequiredAlcohol getter 144dcbb70 computes
-- the same threshold. We verify every actual owned hand clone through it.
-- Only those THREE reflected restriction fields are edited. Card/rank data,
-- fees, type locks, seals, target checks and action phases remain game-owned.
-- No hooks, offsets, generic commands, asset loads, card activation, or timers.
local M={}
local W=require("ue-wrappers")
local B="/Script/Bacchus."
local MAIN=B.."BCS_MainGameSubsystem"
local PROGRESS=B.."BCS_PlayerProgressSubsystem"
local CARD=B.."BCS_SkillItemDataAsset"
local LIB=B.."BCS_SkillDataFunctionLibrary"
local FIELDS={"RequiredAlcoholMultiplier","RequiredAlcoholAddition","bRequirePlayerAlcoholAtLeastBartender"}
local TYPES={RequiredAlcoholMultiplier="FloatProperty",RequiredAlcoholAddition="IntProperty",bRequirePlayerAlcoholAtLeastBartender="BoolProperty"}
local MAX_ADDITION=1000000
local MAX_PASSES=3
local MAX_HAND=4096
local signatures={}
-- main.loadModules reloads this file in the same Lua state. Keep only scalar
-- state/records in _G so an enabled override never loses its restoration data.
-- No game/file function is called while creating or reusing this table.
local STATE_KEY="__Codex_Bacchus_CardAlcoholLimits_State_v1"
local persisted=rawget(_G,STATE_KEY)
if type(persisted)~="table" then
    persisted={enabled=false,nextCheck=0,backups={},last={message="未开启卡牌醉酒度解限",checked=0,verified=false}}
    rawset(_G,STATE_KEY,persisted)
end
local enabled=persisted.enabled==true
local nextCheck=type(persisted.nextCheck)=="number" and persisted.nextCheck or 0
local backups=type(persisted.backups)=="table" and persisted.backups or {}
local last=type(persisted.last)=="table" and persisted.last or {message="未开启卡牌醉酒度解限",checked=0,verified=false}
local function persist()
    persisted.enabled,persisted.nextCheck,persisted.backups,persisted.last=enabled,nextCheck,backups,last
end

local function errorText(value)return type(value)=="string" and value:sub(1,400) or type(value)end
local function finite(value)return type(value)=="number" and value==value and value>-math.huge and value<math.huge end
local function int(value)return finite(value) and value%1==0 and value>=-2147483648 and value<=2147483647 end
local function meta(value,method,...)
    local fn=W.exported(value,method)
    if not fn then return false,"缺少导出方法 "..method end
    local args=table.pack(...)
    return pcall(function()return fn(value,table.unpack(args,1,args.n))end)
end
local function find(path)
    if type(StaticFindObject)~="function" then return nil end
    local ok,value=pcall(StaticFindObject,path)
    value=W.unwrap(value)
    return ok and W.validObject(value) and value or nil
end
local function exact(value,path)
    if not W.validObject(value) then return false end
    local ok,class=meta(value,"GetClass")
    return ok and W.fullName(W.unwrap(class))=="Class "..path
end
local function isA(value,path)
    if not W.validObject(value) then return false end
    local class=find(path)
    if not class then return false end
    local ok,result=meta(value,"IsA",class)
    return ok and result==true
end
local function fieldName(property)
    local ok,name=meta(property,"GetFName")
    if not ok then return nil end
    ok,name=meta(name,"ToString")
    return ok and type(name)=="string" and name or nil
end
local function signature(path,expected)
    if signatures[path] then return true end
    local fn=find(path)
    if not fn or W.fullName(fn)~="Function "..path then return false end
    local ok,flags=meta(fn,"GetFunctionFlags")
    if not ok or not finite(flags) or flags%1~=0 or flags<0 or flags>0xffffffff or (flags & 0x400)==0 then return false end
    local each=W.exported(fn,"ForEachProperty")
    if not each then return false end
    local count,correct=0,true
    ok=pcall(each,fn,function(property)
        count=count+1
        local name=fieldName(property)
        local kind=name and expected[name]
        local token=kind and PropertyTypes and PropertyTypes[kind]
        if not token then correct=false;return end
        local got,matched=meta(property,"IsA",token)
        if not got or matched~=true then correct=false end
    end)
    local wanted=0;for _ in pairs(expected)do wanted=wanted+1 end
    if ok and correct and count==wanted then signatures[path]=true;return true end
    return false
end
local function array(value)
    value=W.unwrap(value)
    if type(value)=="table" and not W.kind(value) then
        if #value>MAX_HAND then return nil end
        local result={};for i,item in ipairs(value)do result[i]=W.unwrap(item)end
        return result
    end
    if W.kind(value)~="TArray" then return nil end
    local each=W.exported(value,"ForEach")
    if not each then return nil end
    local result,overflow={},false
    local ok=pcall(each,value,function(_,item)
        if #result>=MAX_HAND then overflow=true;return true end
        result[#result+1]=W.unwrap(item)
    end)
    return ok and not overflow and result or nil
end
local function subsystem(world,path,instance)
    local method=instance and "GetGameInstanceSubsystem" or "GetWorldSubsystem"
    if not signature("/Script/Engine.SubsystemBlueprintLibrary:"..method,
        {ContextObject="ObjectProperty",Class="ClassProperty",ReturnValue="ObjectProperty"}) then return nil end
    local library,class=find("/Script/Engine.Default__SubsystemBlueprintLibrary"),find(path)
    if not library or not class then return nil end
    local ok,value=W.call(library,method,world,class)
    return ok and exact(value,path) and value or nil
end
local function identity(value)
    if not W.validObject(value) then return nil end
    local name=W.fullName(value)
    local ok,address=meta(value,"GetAddress")
    if not ok or type(address)~="number" or address==0 or name=="" then return nil end
    return string.format("%x",address).."|"..name
end
local function restriction(main)
    local value=W.read(main,"TrickUseRestriction")
    if W.kind(value)~="UScriptStruct" then return nil end
    local result={}
    for _,field in ipairs(FIELDS)do result[field]=W.read(value,field)end
    if not finite(result.RequiredAlcoholMultiplier) or not int(result.RequiredAlcoholAddition)
        or type(result.bRequirePlayerAlcoholAtLeastBartender)~="boolean" then return nil end
    result.bLockToFirstUsedSkillItemID=W.read(value,"bLockToFirstUsedSkillItemID")
    result.TrickUseCoinCost=W.read(value,"TrickUseCoinCost")
    if type(result.bLockToFirstUsedSkillItemID)~="boolean" or not int(result.TrickUseCoinCost)then return nil end
    return result
end
-- Reacquire live objects on every call. No UObject wrapper is retained in a
-- module cache or backup across polls, level changes or garbage collection.
local function live()
    if type(FindFirstOf)~="function" then return nil,"对象访问接口尚未就绪" end
    local world
    for _,kind in ipairs({"GameEngine","Engine"})do
        local ok,engine=pcall(FindFirstOf,kind)
        if ok and W.validObject(engine) then
            world=W.read(W.read(engine,"GameViewport"),"World")
            if W.validObject(world) then break end
        end
    end
    if not W.validObject(world) then return nil,"请先进入对局" end
    local main=subsystem(world,MAIN,false)
    if not main then return nil,"当前世界没有主游戏子系统" end
    local worldId,mainId=identity(world),identity(main)
    if not worldId or not mainId then return nil,"当前对局对象身份无法核验" end
    return {world=world,main=main,key=worldId.."|"..mainId}
end
local function context()
    local ctx,reason=live()
    if not ctx then return nil,reason end
    local world,main=ctx.world,ctx.main
    local progress=subsystem(world,PROGRESS,true)
    if not progress or not W.validObject(W.read(main,"Player"))then return nil,"请先进入对局并等待玩家加载" end
    for _,method in ipairs({"IsSaving","IsLoading"})do
        if not signature(PROGRESS..":"..method,{ReturnValue="BoolProperty"}) then return nil,"存档状态接口未核验" end
        local ok,value=W.call(progress,method)
        if not ok or value~=false then return nil,"存档正在存取，请稍后重试" end
    end
    if not signature(PROGRESS..":GetCurrentSkillItems",{ReturnValue="ArrayProperty"})
        or not signature(LIB..":GetEffectiveTrickRequiredAlcohol",
            {WorldContextObject="ObjectProperty",SkillItem="ObjectProperty",ReturnValue="IntProperty"})then
        return nil,"手牌酒精阈值原生接口未通过签名核验"
    end
    local ok,items=W.call(progress,"GetCurrentSkillItems")
    local hand=ok and array(items)
    if not hand then return nil,"无法核验当前真实手牌" end
    for _,card in ipairs(hand)do
        if not exact(card,CARD)then return nil,"手牌包含无法核验的对象，未修改限制" end
        local got,outer=meta(card,"GetOuter")
        if not got or not W.sameObject(W.unwrap(outer),progress)then return nil,"手牌不是当前玩家持有的独立副本" end
    end
    local r=restriction(main)
    local library=find(B.."Default__BCS_SkillDataFunctionLibrary")
    if not r or not library then return nil,"酒精限制结构或读取库尚未就绪" end
    ctx.progress,ctx.hand,ctx.restriction,ctx.library=progress,hand,r,library
    return ctx
end
local function sameIdentity(record,ctx)
    return ctx~=nil and type(ctx.key)=="string" and ctx.key==record.key
end
local function write(record,desired,ctx)
    if not sameIdentity(record,ctx) then return false,"原对局对象已离开" end
    local before=restriction(ctx.main)
    if not before then return false,"酒精限制结构无效" end
    local ok,reason=pcall(function()
        local value=W.read(ctx.main,"TrickUseRestriction")
        record.applied=record.applied or {}
        for _,field in ipairs(FIELDS)do
            -- Record the attempted value first: even a setter that writes and
            -- then throws can only be restored if that exact value is present.
            record.applied[field]=desired[field]
            value[field]=desired[field]
        end
    end)
    if not ok then return false,errorText(reason) end
    local actual=restriction(ctx.main)
    if not actual then return false,"限制写入后无法重新读取" end
    for _,field in ipairs(FIELDS)do if actual[field]~=desired[field]then return false,"限制字段实际读回不符："..field end end
    if actual.bLockToFirstUsedSkillItemID~=before.bLockToFirstUsedSkillItemID or actual.TrickUseCoinCost~=before.TrickUseCoinCost then
        return false,"非酒精条件发生变化，已停止"
    end
    record.applied={};for _,field in ipairs(FIELDS)do record.applied[field]=actual[field]end
    return true
end
local function restore(record,ctx)
    if not sameIdentity(record,ctx) then return 0,3 end
    local current=restriction(ctx.main)
    if not current or not record.applied then return 0,0 end
    local restored,skipped=0,0
    for _,field in ipairs(FIELDS)do
        if current[field]==record.applied[field]then
            local ok=pcall(function()
                local value=W.read(ctx.main,"TrickUseRestriction")
                value[field]=record.original[field]
            end)
            local actual=restriction(ctx.main)
            if ok and actual and actual[field]==record.original[field]then restored=restored+1 else skipped=skipped+1 end
        else skipped=skipped+1 end -- Another writer owns this value now.
    end
    record.applied=nil
    return restored,skipped
end
local function restoreAll(ctx)
    ctx=ctx or live()
    local restored,skipped=0,0
    for _,record in pairs(backups)do local a,b=restore(record,ctx);restored=restored+a;skipped=skipped+b end
    backups={}
    return restored,skipped
end
local function thresholds(ctx)
    local maximum=-2147483648
    local samples={}
    for index,card in ipairs(ctx.hand)do
        local ok,value=W.call(ctx.library,"GetEffectiveTrickRequiredAlcohol",ctx.main,card)
        if not ok or not int(value)then return nil,"原生卡牌阈值未返回int32" end
        if value>maximum then maximum=value end
        if #samples<12 then samples[#samples+1]={name=W.fullName(card),required_alcohol=value}end
    end
    return {maximum=#ctx.hand>0 and maximum or 0,count=#ctx.hand,samples=samples}
end
local function refresh(ctx)
    if not signature(B.."BCS_SkillItemPlacementHandler:GetPlacementSkillItems",{ReturnValue="ArrayProperty"})
        or not signature(B.."BCS_SkillItem:HandleTrickUseConditionChanged",{})then return 0 end
    local handler=W.read(ctx.main,"SkillItemPlacementHandler")
    if not isA(handler,B.."BCS_SkillItemPlacementHandler")then return 0 end
    local ok,items=W.call(handler,"GetPlacementSkillItems")
    local actors=ok and array(items)
    if not actors then return 0 end
    local owned={};for _,card in ipairs(ctx.hand)do local key=identity(card);if key then owned[key]=card end end
    local count=0
    for _,actor in ipairs(actors)do
        if isA(actor,B.."BCS_SkillItem")then
            local card=W.read(actor,"SkillItemData")
            local key=identity(card)
            if key and owned[key] and W.sameObject(card,owned[key])then
                if W.call(actor,"HandleTrickUseConditionChanged")then count=count+1 end
            end
        end
    end
    return count
end
local function apply(ctx)
    local record=backups[ctx.key]
    if not record then
        record={key=ctx.key,original={}}
        for _,field in ipairs(FIELDS)do record.original[field]=ctx.restriction[field]end
        backups[ctx.key]=record
    elseif record.applied then
        for _,field in ipairs(FIELDS)do
            if ctx.restriction[field]~=record.applied[field]then record.original[field]=ctx.restriction[field]end
        end
    end
    local desired={RequiredAlcoholMultiplier=0,RequiredAlcoholAddition=0,bRequirePlayerAlcoholAtLeastBartender=false}
    for pass=1,MAX_PASSES do
        local ok,reason=write(record,desired,ctx)
        if not ok then restore(record,ctx);return false,reason end
        -- Reacquire from main, and use the GAME'S getter on every real clone.
        local actual=restriction(ctx.main)
        if not actual or actual.bRequirePlayerAlcoholAtLeastBartender~=false then restore(record,ctx);return false,"女神醉酒度对比条件未解除" end
        local result;result,reason=thresholds(ctx)
        if not result then restore(record,ctx);return false,reason end
        if result.maximum<=0 then
            last={verified=true,checked=result.count,maximum_required=result.maximum,samples=result.samples,
                addition=desired.RequiredAlcoholAddition,passes=pass,ui_refreshed=refresh(ctx),
                message="卡牌醉酒度门槛已解除；已逐张核验 "..result.count.." 张真实手牌的原生阈值"}
            return true,last.message
        end
        local adjustment=desired.RequiredAlcoholAddition-result.maximum
        if adjustment< -MAX_ADDITION or adjustment>0 or not int(adjustment)then
            restore(record,ctx);return false,"魂效果附加阈值超过有界校准范围，已恢复酒精限制"
        end
        desired.RequiredAlcoholAddition=adjustment
    end
    restore(record,ctx)
    return false,"三次有界校准后原生阈值仍未全部解除，已恢复酒精限制"
end

function M.card_alcohol_unlock(request)
    if type(request)~="table" or type(request.enabled)~="boolean"then return false,"醉酒度解限开关无效" end
    if not request.enabled then
        enabled=false
        local restored,skipped=restoreAll()
        local ctx=context();local refreshed=ctx and refresh(ctx)or 0
        last={verified=false,checked=0,ui_refreshed=refreshed,
            message="已关闭醉酒度解限；恢复 "..restored.." 项，跳过 "..skipped.." 项已改变或无法恢复的字段"}
        persist()
        return true,last.message
    end
    local ctx,reason=context()
    if not ctx then return false,reason end
    local ok,message=apply(ctx)
    if not ok then enabled=false;restoreAll(ctx);last={verified=false,checked=0,ui_refreshed=refresh(ctx),message=message};persist();return false,message end
    enabled=true;nextCheck=os.time()+2
    persist()
    return true,message
end
function M.tick()
    if not enabled or os.time()<nextCheck then return true end
    nextCheck=os.time()+2
    local ctx,reason=context()
    if not ctx then last.message="解限已开启，等待对局/存档状态恢复："..reason;last.verified=false;persist();return false,last.message end
    local ok,message=apply(ctx)
    if not ok then enabled=false;restoreAll(ctx);last={verified=false,checked=0,ui_refreshed=refresh(ctx),message="解限维护失败并已关闭："..message}end
    persist()
    return ok,last.message
end
function M.snapshot()
    local ctx,reason=context()
    local diagnostics={};for key,value in pairs(last)do diagnostics[key]=value end
    local state={card_alcohol_unlock_enabled=enabled,
        card_alcohol_unlock_message=enabled and last.message or(last.message or reason),
        card_alcohol_unlock_diagnostics=diagnostics}
    if ctx then
        state.card_alcohol_unlock_current_restriction=ctx.restriction
        state.card_alcohol_unlock_hand_count=#ctx.hand
        if not enabled then
            diagnostics.observed_thresholds,diagnostics.observed_thresholds_error=thresholds(ctx)
        end
    elseif not enabled then state.card_alcohol_unlock_message=reason end
    state.message=state.card_alcohol_unlock_message
    return state,{card_alcohol_unlock=ctx~=nil or enabled or next(backups)~=nil}
end
M.status=M.snapshot
return M

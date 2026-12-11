-- Real binding discovery/cup/ability functions; every Unreal API is a mock.
local directory=assert(arg[1])
local B="/Script/Bacchus."
local function up(fn,name)
    for i=1,100 do local key,value=debug.getupvalue(fn,i);if not key then break end;if key==name then return value end end
    error("missing tested closure "..name)
end
local function harness(filename)
    local h={now=100,all={},queries={},global_scans=0,get_world_calls=0,game_writes=0,next_id=0}
    local W={unwrap=function(v)return v end}
    function W.kind(v)return type(v)=="table" and v._kind or nil end
    function W.validObject(v)return type(v)=="table" and v._object==true end
    function W.fullName(v)return W.validObject(v) and v._name or "" end
    function W.sameObject(a,b)return W.validObject(a) and W.validObject(b) and a._id==b._id end
    function W.read(v,key)return type(v)=="table" and v[key] or nil end
    function W.exported(v,key)return type(v)=="table" and v[key] or nil end
    function W.call(v,key,...)
        if not W.validObject(v) or type(v[key])~="function" then return false,"missing mocked getter" end
        return pcall(v[key],v,...)
    end
    function h:object(class,name,properties)
        self.next_id=self.next_id+1
        local value={_object=true,_name=(class:match("([^%.]+)$") or class).." "..name,_id=self.next_id,_types={[class]=true}}
        function value:GetFullName()return self._name end
        function value:IsA(path)return self._types[path]==true end
        function value:GetAddress()return self._id end
        function value:GetWorld()h.get_world_calls=h.get_world_calls+1;error("GetWorld intentionally unavailable")end
        local meta={_object=true,_name="Class "..class,_id=self.next_id+10000}
        function meta:GetFullName()return self._name end
        function meta:GetSuperStruct()return nil end
        function meta:ForEachProperty(callback)
            for key,kind in pairs(properties or {})do
                callback({GetFName=function()return {ToString=function()return key end}end,
                    GetFullName=function()return kind.." "..key end,IsA=function(_,wanted)return wanted==kind end})
            end
        end
        function value:GetClass()return meta end
        return value
    end
    h.world=h:object("/Script/Engine.World","Room1")
    h.viewport=h:object("/Script/Engine.GameViewportClient","ActiveViewport");h.viewport.World=h.world
    h.engine=h:object("/Script/Engine.GameEngine","ActiveEngine");h.engine.GameViewport=h.viewport
    h.main=h:object(B.."BCS_MainGameSubsystem","Main1")
    h.by_world={[h.world._id]=h.main}
    local main_class=h:object("/Script/CoreUObject.Class",B.."BCS_MainGameSubsystem")
    local library=h:object("/Script/Engine.SubsystemBlueprintLibrary","Default__SubsystemBlueprintLibrary")
    function library:GetWorldSubsystem(world,class)
        assert(class==main_class)
        if h.fail_canonical then error("isolated canonical failure")end
        return h.by_world[world._id]
    end
    local signatures={
        ["/Script/Engine.SubsystemBlueprintLibrary:GetWorldSubsystem"]={ContextObject="ObjectProperty",Class="ClassProperty",ReturnValue="ObjectProperty"},
        ["/Script/GameplayAbilities.GameplayAbility:GetAbilitySystemComponentFromActorInfo"]={ReturnValue="ObjectProperty"},
    }
    for _,name in ipairs({"GetGlassLeft","GetGlassCenter","GetGlassRight"})do
        signatures[B.."BCS_GlassPlacementHandler:"..name]={ReturnValue="ObjectProperty"}
    end
    local env=setmetatable({require=function(name)assert(name=="ue-wrappers");return W end,
        os={time=function()return h.now end},PropertyTypes={ObjectProperty="ObjectProperty",ClassProperty="ClassProperty",IntProperty="IntProperty"}},
        {__index=_G})
    env.FindFirstOf=function(name)assert(name=="Engine" or name=="GameEngine");return h.engine end
    env.FindAllOf=function(name)
        h.queries[name]=(h.queries[name] or 0)+1
        return h.all[name] or {}
    end
    env.ForEachUObject=function()h.global_scans=h.global_scans+1;error("global scan forbidden")end
    env.LoadAsset=function()h.game_writes=h.game_writes+1;error("snapshot loaded an asset")end
    env.StaticFindObject=function(path)
        if path=="/Script/Engine.Default__SubsystemBlueprintLibrary"then return library end
        if path==B.."BCS_MainGameSubsystem"then return main_class end
        local spec=signatures[path]
        if not spec then return nil end
        local fn=h:object("/Script/CoreUObject.Function",path)
        fn._name="Function "..path
        function fn:GetFunctionFlags()return 0x400 end
        function fn:ForEachProperty(callback)
            for key,kind in pairs(spec)do
                callback({GetFName=function()return {ToString=function()return key end}end,
                    IsA=function(_,expected)return kind==expected end})
            end
        end
        return fn
    end
    h.module=assert(loadfile(directory.."/"..filename,"t",env))()
    h.lookup=filename=="bindings-drinks.lua" and up(up(h.module.snapshot,"context"),"getMain") or up(h.module.snapshot,"main")
    function h:clean()
        assert(self.global_scans==0 and self.get_world_calls==0 and self.game_writes==0)
        assert((self.queries.BCS_MainGameSubsystem or 0)==0 and (self.queries.GameViewportClient or 0)==0)
    end
    return h
end

for _,filename in ipairs({"bindings-drinks.lua","bindings-rules.lua"})do
    local h=harness(filename)
    assert(h.lookup()==h.main,"canonical object without GetWorld was rejected")
    local second_world=h:object("/Script/Engine.World","Room2")
    local second_main=h:object(B.."BCS_MainGameSubsystem","Main2")
    h.viewport.World=second_world;h.by_world[second_world._id]=second_main
    assert(h.lookup()==second_main,"active world transition retained stale main")
    h.by_world[second_world._id]=nil
    h.all.BCS_MainGameSubsystem={h.main}
    h.all.GameViewportClient={h.viewport}
    for _=1,20 do h.now=h.now+16;assert(h.lookup()==nil,"missing canonical result guessed another world")end
    h.viewport.World=nil;assert(h.lookup()==nil,"missing active world guessed another viewport")
    h.viewport.World=second_world;h.by_world[second_world._id]=second_main;h.fail_canonical=true
    assert(h.lookup()==nil,"canonical failure fell back to an object scan")
    h:clean()
end

do
    -- Values are freshly read on every call; cache only object/metadata lookup.
    local h=harness("bindings-drinks.lua")
    local placement=h:object(B.."BCS_GlassPlacementHandler","Placement")
    h.main.GlassPlacementHandler=placement;placement.GlassesOnBoard={}
    local drinks={}
    for index,name in ipairs({"GetGlassLeft","GetGlassCenter","GetGlassRight"})do
        local drink=h:object(B.."BCS_DrinkDataAsset","Drink"..index,{Alcohol="IntProperty"})
        drink.Alcohol=index;drink.DrinkName="fixture";drinks[index]=drink
        local glass=h:object(B.."BCS_Glass","Glass"..index,{DrinkData="ObjectProperty"})
        glass.DrinkData=drink
        placement[name]=function()return glass end
        placement.GlassesOnBoard[index]=glass
    end
    local cups=up(up(h.module.snapshot,"context"),"glasses")
    local first=cups(h.lookup());assert(#first==3 and first[1].alcohol==1)
    drinks[1].Alcohol=-5
    local second=cups(h.lookup());assert(#second==3 and second[1].alcohol==-5 and second[1].effective_alcohol==-5)
    assert(second[2].alcohol==2 and second[3].alcohol==3)
    h:clean()
end

do
    local h=harness("bindings-rules.lua")
    local abilities=up(up(h.module.snapshot,"controls"),"abilities")
    local asc=h:object("/Script/GameplayAbilities.AbilitySystemComponent","DirectorASC")
    h.main.MainGameDirector=h:object(B.."BCS_MainGameDirector","Director");h.main.MainGameDirector.AbilitySystem=asc
    local rule=h:object(B.."BCS_FamSkillItemDataAsset","Rule")
    local effect=h:object(B.."BCS_SkillEffect_ActivateDirectorAbility_Fam","Effect")
    local class=h:object("/Script/CoreUObject.Class","TargetRuleAbility")
    function class:GetFName()return {ToString=function()return "TargetRuleAbility"end}end
    effect.FamAbilityClass=class
    rule.SkillDataMap={skill={RankDataMap={rank={SkillEffects={effect}}}}}
    h.main.CurrentFamSkills={rule}
    local values,readable=abilities(h.main)
    assert(#values==0 and readable==false,"missing target ability should wait")
    assert(h.queries.TargetRuleAbility==1,"concrete rule class was not queried")
    local ability=h:object(B.."BCS_FamSkillGameplayAbility","OwnedAbility")
    ability.bIsActive=true
    function ability:GetAbilitySystemComponentFromActorInfo()return asc end
    h.all.TargetRuleAbility={ability};h.now=h.now+1
    values,readable=abilities(h.main);assert(readable and #values==1 and values[1]==ability)
    local foreign=h:object("/Script/GameplayAbilities.AbilitySystemComponent","ForeignASC")
    function ability:GetAbilitySystemComponentFromActorInfo()return foreign end
    h.now=h.now+1;values,readable=abilities(h.main)
    assert(#values==0 and readable==false,"foreign-world active ability was accepted")
    h.main.CurrentFamSkills={};h.all.TargetRuleAbility={};h.now=h.now+1
    values,readable=abilities(h.main);assert(#values==0 and readable,"first rule add was disabled by an empty ability list")
    h.main.MainGameDirector=nil
    local controls=up(h.module.snapshot,"controls")
    assert(controls(h.main,{})==false,"rules write gate accepted missing director")
    local ok=h.module.rule_value({rule_id="fixture",field_id="fixture",value=1})
    assert(ok==false,"numeric setter accepted missing director")
    h:clean()
end

print("Binding discovery/cup/ability regressions passed: no global scans, cross-world guesses, or gameplay writes")

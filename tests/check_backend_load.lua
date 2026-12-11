-- Dependency/startup check only. Never invoke the registered poll callback.
local directory=assert(arg[1],"missing isolated Scripts directory")
package.path=directory.."/?.lua"
package.cpath=""
local nativeCalls={}
for _,name in ipairs({"StaticFindObject","FindFirstOf","FindAllOf","ForEachUObject",
    "LoadAsset","RegisterHook","RegisterKeyBind","ExecuteInGameThread","LoopAsync",
    "ExecuteWithDelay","ExecuteAsync","NotifyOnNewObject"})do
    _G[name]=function()
        nativeCalls[#nativeCalls+1]=name
        error("unexpected game call: "..name)
    end
end
local reads={}
local hostLoading=false
io.open=function(path,mode)
    reads[#reads+1]={path=path,mode=mode}
    assert(hostLoading,"module performs file I/O while loading")
    assert(mode=="rb","startup attempted a file write")
    local name=path:match("^C:\\codex_trainer\\([a-z%-]+%.txt)$")
    assert(name=="level-flow-verified.txt" or name=="reload.txt"
        or path==[[C:\codex_trainer\response.json]],"unexpected startup path")
    return nil
end
for _,name in ipairs({"json","ue-wrappers","trainer-core","bindings-coin-level",
    "bindings-drinks","bindings-cards","bindings-rules","bindings-card-upgrades",
    "bindings-card-alcohol-limits"})do
    local value=require(name)
    assert(type(value)=="table",name.." did not return a module table")
end
assert(#reads==0,"binding load attempted file I/O")
local registrations=0
LoopInGameThreadWithDelay=function(delay,callback)
    assert(hostLoading and delay==100 and type(callback)=="function")
    registrations=registrations+1
    return 1
end
hostLoading=true
assert(loadfile(directory.."/main.lua"))()
assert(registrations==1,"host did not register exactly one poll callback")
assert(#nativeCalls==0,"load swallowed an unexpected game call")
print("Fresh installed Lua modules and host loaded; no game calls or file writes")

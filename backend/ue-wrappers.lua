-- Shared UE4SS v4 wrapper guards. Loading this module performs no game calls.
-- kind/exported only inspect Lua metadata. Runtime-probed layout:
--   debug.getmetatable(value).__name = UObject / AActor / UScriptStruct ...
--   debug.getuservalue(value, 3) = exported method table
-- LuaMadeSimple.cpp:535-575 protects the metatable and consults that method
-- table before falling back to Unreal property lookup. Never probe an unknown
-- userdata with :IsValid(), :get(), :GetClass(), :GetFullName(), or :type().
-- These guards distinguish wrapper types; they cannot make unsupported native
-- return types or game functions safe. Callers still validate signatures and
-- execute authorized operations on the game thread.
local M={}
local OBJECT_KINDS={UObject=true,AActor=true,UClass=true,UStruct=true,UFunction=true,UWorld=true,UEnum=true}
local kinds=setmetatable({},{__mode="k"})

function M.kind(value)
    if type(value)~="userdata" and type(value)~="table" then return nil end
    if type(debug)~="table" or type(debug.getmetatable)~="function" then return nil end
    local ok,mt=pcall(debug.getmetatable,value)
    if not ok or type(mt)~="table" then return nil end
    if kinds[mt] then return kinds[mt] end
    local name=rawget(mt,"__name")
    if type(name)=="string" and name~="" then kinds[mt]=name;return name end
end

function M.exported(value,method)
    if type(value)~="userdata" or type(method)~="string" then return nil end
    if type(debug)~="table" or type(debug.getuservalue)~="function" then return nil end
    local ok,methods=pcall(debug.getuservalue,value,3)
    if not ok or type(methods)~="table" then return nil end
    local fn=rawget(methods,method)
    return type(fn)=="function" and fn or nil
end

function M.unwrap(value)
    for _=1,4 do
        local kind=M.kind(value)
        if kind~="RemoteUnrealParam" and kind~="LocalUnrealParam" then return value end
        local getter=M.exported(value,"get") or M.exported(value,"Get")
        if not getter then return nil end
        local ok,actual=pcall(getter,value)
        if not ok or actual==nil or rawequal(actual,value) then return nil end
        value=actual
    end
    return nil
end

function M.validObject(value)
    value=M.unwrap(value)
    if not OBJECT_KINDS[M.kind(value)] then return false end
    local check=M.exported(value,"IsValid")
    if not check then return false end
    local ok,result=pcall(check,value)
    return ok and result==true
end

function M.fullName(value)
    value=M.unwrap(value)
    if not M.validObject(value) then return "" end
    local getter=M.exported(value,"GetFullName")
    if not getter then return "" end
    local ok,result=pcall(getter,value)
    return ok and type(result)=="string" and result or ""
end

function M.sameObject(left,right)
    left,right=M.unwrap(left),M.unwrap(right)
    if not M.validObject(left) or not M.validObject(right) then return false end
    local lg,rg=M.exported(left,"GetAddress"),M.exported(right,"GetAddress")
    if lg and rg then
        local lok,la=pcall(lg,left)
        local rok,ra=pcall(rg,right)
        if lok and rok and type(la)=="number" and type(ra)=="number" and la~=0 and ra~=0 then return la==ra end
    end
    local ln,rn=M.fullName(left),M.fullName(right)
    return ln~="" and ln==rn
end

function M.read(value,field)
    if type(field)~="string" then return nil end
    value=M.unwrap(value)
    -- Native struct returns can also be represented as ordinary Lua tables.
    if type(value)=="table" and M.kind(value)==nil then return M.unwrap(rawget(value,field)) end
    if M.kind(value)=="UScriptStruct" then
        local check=M.exported(value,"IsValid")
        if not check then return nil end
        local ok,result=pcall(check,value)
        if not ok or result~=true then return nil end
    elseif not M.validObject(value) then return nil end
    local ok,result=pcall(function()return value[field]end)
    if ok then return M.unwrap(result) end
end

function M.call(value,method,...)
    value=M.unwrap(value)
    if not M.validObject(value) or type(method)~="string" then return false,"目标不是有效 UObject" end
    local args=table.pack(...)
    local ok,result=pcall(function()return value[method](value,table.unpack(args,1,args.n))end)
    return ok,M.unwrap(result)
end
return M

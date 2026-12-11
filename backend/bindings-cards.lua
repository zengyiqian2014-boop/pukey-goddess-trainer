-- Player trick-card bindings; require this module from the game-thread IPC host.
-- No registration, asset loading, game call, or file I/O happens at require time.
-- snapshot() reads loaded objects only. give_card() may load one explicitly
-- requested, exact whitelisted asset; it never accepts arbitrary asset paths.
--
-- Signature evidence: game-reflection.json, /Script/Bacchus, exported 2026-12-10:
-- BCS_PlayerProgressSubsystem:AddCurrentSkillItemAllowOverLimit
--   (SourceSkillItem: ObjectProperty<BCS_SkillItemDataAsset>) -> void
-- BCS_PlayerProgressSubsystem:GetCurrentSkillItems
--   () -> ArrayProperty<ObjectProperty<BCS_SkillItemDataAsset>>
-- BCS_SkillItemDataAsset:HasUsableTrick () -> BoolProperty
-- BCS_SkillItemDataAsset: bIsEnabled BoolProperty; SkillItemID IntProperty;
--   ItemName TextProperty. BCS_FamSkillItemDataAsset is the opponent subclass.
-- BCS_PlayerProgressSubsystem:GetBaseHandLimit / GetHandLimit () -> IntProperty;
--   BaseHandLimit is the actual subsystem's reflected private IntProperty.
-- This module uses no widget setters, raw offsets, raw memory, or guessed calls.
--
-- UE4SS v4.0.0 API references:
-- https://docs.ue4ss.com/v4.0.0/lua-api/global-functions/findallof.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/global-functions/findfirstof.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/global-functions/staticfindobject.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/global-functions/loadasset.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/classes/ustruct.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/classes/property.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/classes/ufunction.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/classes/tarray.html
-- https://docs.ue4ss.com/v4.0.0/lua-api/classes/ftext.html

local M = {}
local UW = require("ue-wrappers")
local SCRIPT = "/Script/Bacchus."
local PROGRESS_CLASS = SCRIPT .. "BCS_PlayerProgressSubsystem"
local CARD_CLASS = SCRIPT .. "BCS_SkillItemDataAsset"
local ADD_PATH = PROGRESS_CLASS .. ":AddCurrentSkillItemAllowOverLimit"
local GET_PATH = PROGRESS_CLASS .. ":GetCurrentSkillItems"
local USABLE_PATH = CARD_CLASS .. ":HasUsableTrick"
local BASE_LIMIT_PATH = PROGRESS_CLASS .. ":GetBaseHandLimit"
local HAND_LIMIT_PATH = PROGRESS_CLASS .. ":GetHandLimit"
local ASSET_ROOT = "/Game/Bacchus/Gameplay/MainGame/SkillItem/"

-- Exact .uasset package names observed in static-analysis.json / give_any_card.
-- Opponent FamSkill assets, Blueprint classes, and all unlisted paths are absent.
local PACKAGE_NAMES = {
    "DA_SkillItemV2_0001", "DA_SkillItemV2_0002", "DA_SkillItemV2_0003",
    "DA_SkillItemV2_0004", "DA_SkillItemV2_0005", "DA_SkillItemV2_0006",
    "DA_SkillItemV2_0007", "DA_SkillItemV2_0008", "DA_SkillItemV2_0009",
    "DA_SkillItemV2_0010", "DA_SkillItemV2_0101", "DA_SkillItemV2_0102",
    "DA_SkillItemV2_0103", "DA_SkillItemV2_0104", "DA_SkillItemV2_0201",
    "DA_SkillItemV2_0202", "DA_SkillItemV2_0203", "DA_SkillItemV2_0204",
    "DA_SkillItem_0006", "DA_SkillItem_0007", "DA_SkillItem_0008",
}
local whitelist = {}
for _, name in ipairs(PACKAGE_NAMES) do
    whitelist[ASSET_ROOT .. name .. "." .. name] = ASSET_ROOT .. name
end

local cached_progress
local cached_signatures
local cached_cards, last_scan = {}, -math.huge
local card_diagnostics = {}

local function valid(object)
    return UW.validObject(object)
end

local function exact_class(object, path)
    if not valid(object) then return false end
    local ok, result = pcall(function()
        return object:GetClass():GetFullName() == "Class " .. path
    end)
    return ok and result == true
end

local function find(path)
    if type(StaticFindObject) ~= "function" then return nil end
    local ok, result = pcall(StaticFindObject, path)
    if ok and valid(result) then return result end
    return nil
end

-- Known signatures come from the captured jmap. At runtime also require the
-- exact native function object and an exact list of parameter names/types.
-- Object/array element target classes were checked in that jmap; the public
-- UE4SS Property API does not expose their target classes for a second check.
local function signature(path, expected)
    local fn = find(path)
    if not fn then return nil end
    local ok, matches = pcall(function()
        if fn:GetFullName() ~= "Function " .. path then return false end
        if (fn:GetFunctionFlags() & 0x400) == 0 then return false end -- FUNC_Native
        local count, correct = 0, true
        fn:ForEachProperty(function(property)
            count = count + 1
            local item = expected[count]
            if not item or type(PropertyTypes) ~= "table" or PropertyTypes[item[2]] == nil then
                correct = false
                return true
            end
            if property:GetFName():ToString() ~= item[1]
                or not property:IsA(PropertyTypes[item[2]]) then
                correct = false
                return true
            end
        end)
        return correct and count == #expected
    end)
    return ok and matches and fn or nil
end

local function signatures()
    if cached_signatures and valid(cached_signatures.add)
        and valid(cached_signatures.get) and valid(cached_signatures.usable) then
        return cached_signatures
    end
    local result = {
        add = signature(ADD_PATH, {{"SourceSkillItem", "ObjectProperty"}}),
        get = signature(GET_PATH, {{"ReturnValue", "ArrayProperty"}}),
        usable = signature(USABLE_PATH, {{"ReturnValue", "BoolProperty"}}),
    }
    if not result.add or not result.get or not result.usable then
        cached_signatures = nil
        return nil, "玩家发卡接口尚未就绪：原生函数或参数类型未通过核验"
    end
    cached_signatures = result
    return result
end

local function progress()
    if exact_class(cached_progress, PROGRESS_CLASS) then return cached_progress end
    cached_progress = nil
    if type(FindAllOf) == "function" then
        local ok, instances = pcall(FindAllOf, "BCS_PlayerProgressSubsystem")
        if ok and type(instances) == "table" then
            for _, object in pairs(instances) do
                if exact_class(object, PROGRESS_CLASS) then
                    if cached_progress then
                        cached_progress = nil
                        return nil, "检测到多个玩家进度对象，暂不发卡"
                    end
                    cached_progress = object
                end
            end
        end
    elseif type(FindFirstOf) == "function" then
        local ok, object = pcall(FindFirstOf, "BCS_PlayerProgressSubsystem")
        if ok and exact_class(object, PROGRESS_CLASS) then cached_progress = object end
    end
    if not cached_progress then return nil, "玩家手牌尚未就绪，请先进入单人游戏" end
    return cached_progress
end

local function inventory(object, functions)
    local ok, result = pcall(function()
        local items = functions.get(object)
        local total = #items -- UE4SS TArray is documented as one-indexed.
        if type(total) ~= "number" or total < 0 or total > 4096 or total % 1 ~= 0 then
            error("invalid player hand length", 0)
        end
        local counts = {}
        for index = 1, total do
            local item = UW.unwrap(items[index])
            if not exact_class(item, CARD_CLASS) then
                error("player hand item is not a valid player card", 0)
            end
            local id = item.SkillItemID
            if type(id) ~= "number" or id % 1 ~= 0 then error("invalid card ID", 0) end
            counts[id] = (counts[id] or 0) + 1
        end
        return {total = total, counts = counts}
    end)
    if ok then return result end
    card_diagnostics.inventory_error = tostring(result):sub(1, 350)
    return nil, "无法核实玩家当前手牌，暂不发卡"
end

local function inspect_card(object, path, functions)
    -- Exact class equality excludes BCS_FamSkillItemDataAsset and any widget.
    if not whitelist[path] or not exact_class(object, CARD_CLASS) then return nil end
    local ok, result = pcall(function()
        if object:GetFullName() ~= "BCS_SkillItemDataAsset " .. path then return nil end
        if object.bIsEnabled ~= true or functions.usable(object) ~= true then return nil end
        local number = object.SkillItemID
        if type(number) ~= "number" or number % 1 ~= 0 then return nil end
        local name = object.ItemName:ToString()
        if type(name) ~= "string" or name == "" then
            name = path:match("%.([^%.]+)$") or path
        end
        return {object = object, id = path, name = name, number = number}
    end)
    return ok and result or nil
end

local function scan_cards(functions, force)
    local now = os.time()
    if not force and now - last_scan < 4 then return cached_cards end
    last_scan, cached_cards = now, {}
    card_diagnostics = {loaded_candidates = 0, whitelisted = 0, samples = {}}
    -- FindAllOf only returns loaded, non-default instances. No asset is loaded
    -- to populate a menu; canonical whitelisted package paths exclude clones.
    if type(FindAllOf) == "function" then
        local ok, instances = pcall(FindAllOf, "BCS_SkillItemDataAsset")
        if ok and type(instances) == "table" then
            for _, object in pairs(instances) do
                local named, full_name = pcall(function() return object:GetFullName() end)
                local path = named and type(full_name) == "string" and full_name:match("^[^ ]+ (.+)$")
                card_diagnostics.loaded_candidates = card_diagnostics.loaded_candidates + 1
                if path and whitelist[path] then card_diagnostics.whitelisted = card_diagnostics.whitelisted + 1 end
                if #card_diagnostics.samples < 5 then
                    local ok, detail = pcall(function()
                        return {name = full_name, class = object:GetClass():GetFullName(), enabled = object.bIsEnabled,
                            usable = functions.usable(object), id = object.SkillItemID, label = object.ItemName:ToString()}
                    end)
                    card_diagnostics.samples[#card_diagnostics.samples + 1] = ok and detail or {name = full_name, error = tostring(detail):sub(1,160)}
                end
                local card = path and inspect_card(object, path, functions)
                if card then cached_cards[path] = card end
            end
        end
    else
        for path in pairs(whitelist) do
            local card = inspect_card(find(path), path, functions)
            if card then cached_cards[path] = card end
        end
    end
    return cached_cards
end

local function card_snapshot()
    local state = {cards = {}, verified_features = {cards = false}}
    local functions, reason = signatures()
    if not functions then state.message = reason; return state end
    local object
    object, reason = progress()
    if not object then state.message = reason; return state end
    local hand
    hand, reason = inventory(object, functions)
    if not hand then state.message = reason; return state end
    state.hand_count = hand.total
    for path, card in pairs(scan_cards(functions)) do
        if exact_class(card.object, CARD_CLASS) then
            state.cards[#state.cards + 1] = {id = path, name = card.name}
        end
    end
    table.sort(state.cards, function(a, b)
        if a.name == b.name then return a.id < b.id end
        return a.name < b.name
    end)
    state.verified_features.cards = #state.cards > 0
    if not state.verified_features.cards then
        state.message = "玩家发卡接口已核实，尚未载入可用玩家卡牌；请先进入牌局"
    else
        state.message = "玩家手牌接口已就绪；卡牌列表为已载入且可使用的玩家酒诡"
    end
    return state
end

function M.give_card(request)
    if type(request) ~= "table" or type(request.card_id) ~= "string"
        or not whitelist[request.card_id] then
        return false, "卡牌编号不在已核实的玩家资源白名单中"
    end
    local count = request.count
    if type(count) ~= "number" or count ~= count or count % 1 ~= 0 or count < 1 or count > 99 then
        return false, "卡牌数量必须是 1–99 的整数"
    end
    local functions, reason = signatures()
    if not functions then return false, reason end
    local object
    object, reason = progress()
    if not object then return false, reason end
    local before
    before, reason = inventory(object, functions)
    if not before then return false, reason end
    if before.total + count > 4096 then return false, "玩家手牌数量超过当前可核验范围" end

    local path = request.card_id
    local source = find(path)
    if not valid(source) then
        if type(LoadAsset) ~= "function" then
            return false, "所选卡牌尚未载入，当前 UE4SS 无法载入该资源"
        end
        -- Only this explicit give_card request may load this one existing asset.
        -- LoadAsset is documented to require the game thread; the IPC host must
        -- call both exported functions there. Its undocumented return is ignored.
        local loaded = pcall(LoadAsset, path)
        if not loaded then return false, "所选卡牌资源载入失败" end
        source = find(path)
    end
    local card = inspect_card(source, path, functions)
    if not card then return false, "所选资源不是已启用、可使用的玩家酒诡卡牌" end

    local added = 0
    for _ = 1, count do
        if not exact_class(object, PROGRESS_CLASS) or not valid(card.object) then
            return false, string.format("玩家对象已失效；本次已确认加入 %d 张", added)
        end
        local called = pcall(function() functions.add(object, card.object) end)
        if not called then
            return false, string.format("发卡接口调用失败；本次已确认加入 %d 张", added)
        end
        local after = inventory(object, functions)
        -- The native add function returns void. Never acknowledge success just
        -- because it returned: require an actual extra matching player-hand item.
        if not after or after.total ~= before.total + 1
            or (after.counts[card.number] or 0) ~= (before.counts[card.number] or 0) + 1 then
            return false, string.format("无法确认新增卡牌，已停止后续操作；本次已确认加入 %d 张", added)
        end
        added, before = added + 1, after
    end
    last_scan = -math.huge
    return true, string.format("已向玩家手牌加入「%s」%d 张", card.name, added)
end

local function limit_context()
    local object, reason = progress()
    if not object then return nil, reason end
    local base_fn = signature(BASE_LIMIT_PATH, {{"ReturnValue", "IntProperty"}})
    local limit_fn = signature(HAND_LIMIT_PATH, {{"ReturnValue", "IntProperty"}})
    if not base_fn or not limit_fn then return nil, "手牌上限读取接口未通过类型核验" end
    local property_ok, property_matches = pcall(function()
        local found = false
        object:GetClass():ForEachProperty(function(property)
            if property:GetFName():ToString() == "BaseHandLimit" then
                found = type(PropertyTypes) == "table" and PropertyTypes.IntProperty ~= nil
                    and property:IsA(PropertyTypes.IntProperty)
                return true
            end
        end)
        return found
    end)
    if not property_ok or not property_matches then
        return nil, "玩家基础手牌上限属性未通过类型核验"
    end
    local read_ok, base, limit = pcall(function()
        local current_base = base_fn(object)
        if object.BaseHandLimit ~= current_base then error("base getter/property mismatch", 0) end
        return current_base, limit_fn(object)
    end)
    if not read_ok or type(base) ~= "number" or base % 1 ~= 0
        or type(limit) ~= "number" or limit % 1 ~= 0
        or base < -2147483648 or base > 2147483647 or limit < 1 or limit > 2147483647 then
        return nil, "玩家当前有效手牌上限暂不可读取"
    end
    return {object = object, base = base, limit = limit, base_fn = base_fn, limit_fn = limit_fn}
end

function M.hand_limit(request)
    local value = type(request) == "table" and request.value
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0 or value < 1 or value > 1000 then
        return false, "手牌上限必须是 1–1000 的整数"
    end
    local context, reason = limit_context()
    if not context then return false, reason end
    -- GetHandLimit includes live bonuses. Adjust the actual player's reflected
    -- base by the observed difference, then verify the effective native getter.
    -- Do not edit the rule data asset, soul bonuses, or the current hand array.
    local target_base = context.base + value - context.limit
    if target_base < -2147483648 or target_base > 2147483647 then
        return false, "当前手牌加成超出可调整范围"
    end
    local write_ok, actual = pcall(function()
        context.object.BaseHandLimit = target_base
        return context.limit_fn(context.object)
    end)
    if write_ok and actual == value then
        return true, string.format("玩家有效手牌上限已设为 %d", actual)
    end
    local restored, original = pcall(function()
        context.object.BaseHandLimit = context.base
        return context.limit_fn(context.object)
    end)
    if not restored or original ~= context.limit then
        return false, "未能确认手牌上限，且无法确认原值已恢复；请重新读取游戏状态"
    end
    return false, "有效手牌上限未达到目标，已恢复原值"
end

function M.snapshot()
    local state = card_snapshot()
    local context, reason = limit_context()
    state.verified_features.hand_limit = context ~= nil
    if context then state.hand_limit = context.limit end
    if not context then state.hand_limit_message = reason end
    state.cards_message = state.message
    state.card_diagnostics = card_diagnostics
    return state
end

return M

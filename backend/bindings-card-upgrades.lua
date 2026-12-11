-- Offline player-card upgrades for UE 5.8.4 / Steam build 27229662.
-- Requiring this module has no automatic behaviour or game/file writes.
-- Call exports only on the game thread. Enabled modes refresh at most every
-- two seconds from snapshot(); turning a mode on explicitly authorizes that.
-- Rank: GetMaxSkillRank native 0x144b116f0 returns 3. SetSkillRank's native
-- implementation clamps 0..3, broadcasts OnSkillRankChanged and marks dirty.
-- Probability: these four exact Blueprint classes were reviewed in the JMAP.
-- Three compare RandomPercent >= RandomIntegerInRange(1,100). CheckGlass sends
-- RandomAdditionlalChance as ability Level, which uses the same comparison.
-- Fam double drinking is the existing SelectGlassTwice_Fam ability/tag; there
-- is no invented generic "drink count" field or forced out-of-turn activation.
-- Only effect objects actually owned by a held card clone are edited. Shared
-- canonical assets, default objects, opponent cards and ability CDOs are excluded.
local M = {}
local UW = require("ue-wrappers")
local B = "/Script/Bacchus."
local PROGRESS = B .. "BCS_PlayerProgressSubsystem"
local CARD = B .. "BCS_SkillItemDataAsset"
local ROOT = "/Game/Bacchus/Gameplay/MainGame/SkillItem/"
local EFFECT_ROOT = ROOT .. "Skill/"
local NAMES = {
    "DA_SkillItemV2_0001", "DA_SkillItemV2_0002", "DA_SkillItemV2_0003",
    "DA_SkillItemV2_0004", "DA_SkillItemV2_0005", "DA_SkillItemV2_0006",
    "DA_SkillItemV2_0007", "DA_SkillItemV2_0008", "DA_SkillItemV2_0009",
    "DA_SkillItemV2_0010", "DA_SkillItemV2_0101", "DA_SkillItemV2_0102",
    "DA_SkillItemV2_0103", "DA_SkillItemV2_0104", "DA_SkillItemV2_0201",
    "DA_SkillItemV2_0202", "DA_SkillItemV2_0203", "DA_SkillItemV2_0204",
    "DA_SkillItem_0006", "DA_SkillItem_0007", "DA_SkillItem_0008",
}
local whitelist = {}
for _, name in ipairs(NAMES) do whitelist[ROOT .. name .. "." .. name] = ROOT .. name end
local SPECS = {
    BP_SkillEffect_AddDrawCard = "RandomPercent",
    BP_SkillEffect_ReduceAlcoholResultRandom = "RandomPercent",
    BP_SkillEffect_SelectGlassTwice_Fam = "RandomPercent",
    BP_SkillEffect_SelectGlass_CheckGlassAlcohol = "RandomAdditionlalChance",
}
local classes = {}
for name, field in pairs(SPECS) do
    classes[EFFECT_ROOT .. name .. "." .. name .. "_C"] = { field = field, name = name }
end
-- This namespace is created only by an explicit action, and preserves in-memory
-- restoration records across a host-side require-cache refresh. No disk backup.
local STATE_KEY = "BacchusCardUpgrades_27229662_v1"
local fallback = { max_enabled = false, boost_enabled = false, backups = {}, last_refresh = -math.huge }
local signatures = {}
local last_scan = -math.huge
local cached_catalog = {}

local function state(create)
    local value = rawget(_G, STATE_KEY)
    if type(value) == "table" then return value end
    if create then rawset(_G, STATE_KEY, fallback) end
    return fallback
end
local function valid(object) return UW.validObject(object) end
local function unwrap(value) return UW.unwrap(value) end
local function read(object, field) return UW.read(object, field) end
local function name(object)
    if not valid(object) then return "" end
    local ok, result = pcall(function() return object:GetFullName() end)
    return ok and type(result) == "string" and result or ""
end
local function same_object(a, b) return UW.sameObject(a, b) end
local function instance(object)
    local text = name(object)
    return valid(object) and text ~= "" and not text:find("Default__", 1, true)
        and not text:find("REINST_", 1, true) and not text:find("SKEL_", 1, true)
end
local function exact(object, class)
    return instance(object) and name(object:GetClass()) == "Class " .. class
end
local function integer(value, low, high)
    return type(value) == "number" and value == value and value % 1 == 0 and value >= low and value <= high
end
local function find(path)
    if type(StaticFindObject) ~= "function" then return nil end
    local ok, result = pcall(StaticFindObject, path)
    return ok and valid(result) and result or nil
end
local function signature(path, expected)
    if valid(signatures[path]) then return signatures[path] end
    local fn = find(path)
    if not fn then return nil end
    local ok, matches = pcall(function()
        if name(fn) ~= "Function " .. path or (fn:GetFunctionFlags() & 0x400) == 0 then return false end
        local count, correct, wanted = 0, true, 0
        for _ in pairs(expected) do wanted = wanted + 1 end
        fn:ForEachProperty(function(property)
            count = count + 1
            local kind = expected[property:GetFName():ToString()]
            if not kind or not PropertyTypes or not PropertyTypes[kind]
                or not property:IsA(PropertyTypes[kind]) then correct = false end
        end)
        return correct and count == wanted
    end)
    if ok and matches then signatures[path] = fn; return fn end
end
local function functions()
    local result = {
        get = signature(PROGRESS .. ":GetSkillRank", { SkillItemID = "IntProperty", ReturnValue = "IntProperty" }),
        set = signature(PROGRESS .. ":SetSkillRank", { SkillItemID = "IntProperty", NewRank = "IntProperty" }),
        maximum = signature(B .. "BCS_SkillDataFunctionLibrary:GetMaxSkillRank", { ReturnValue = "IntProperty" }),
        hand = signature(PROGRESS .. ":GetCurrentSkillItems", { ReturnValue = "ArrayProperty" }),
        saving = signature(PROGRESS .. ":IsSaving", { ReturnValue = "BoolProperty" }),
        loading = signature(PROGRESS .. ":IsLoading", { ReturnValue = "BoolProperty" }),
    }
    for _, fn in pairs(result) do if not valid(fn) then return nil end end
    if not result.get or not result.set or not result.maximum or not result.hand or not result.saving or not result.loading then return nil end
    return result
end
local function values(container, limit)
    container=unwrap(container)
    local result = {}
    if type(container) == "table" and not UW.kind(container) then
        for _, value in pairs(container) do
            result[#result + 1] = unwrap(value)
            if #result >= (limit or 256) then break end
        end
        return result, true
    end
    local kind=UW.kind(container)
    if kind~="TArray" and kind~="TMap" then return result,false end
    local each=UW.exported(container,"ForEach")
    if not each then return result,false end
    local ok = pcall(each,container,function(_, value)
        result[#result + 1] = unwrap(value)
        if #result >= (limit or 256) then return true end
    end)
    return result, ok
end
local function context()
    local f = functions()
    if not f then return nil, "卡牌等级原生签名尚未通过核验" end
    local ok, list = pcall(FindAllOf, "BCS_PlayerProgressSubsystem")
    local progress
    if ok and type(list) == "table" then
        for _, object in pairs(list) do
            if exact(object, PROGRESS) then
                if progress then return nil, "发现多个玩家进度实例，暂不修改卡牌" end
                progress = object
            end
        end
    end
    if not progress or not valid(read(progress, "SaveData")) then return nil, "请先载入玩家存档" end
    local ready, result = pcall(function()
        if f.saving(progress) ~= false or f.loading(progress) ~= false then return nil end
        local library = find(B .. "Default__BCS_SkillDataFunctionLibrary")
        if not library then return nil end
        local maximum = f.maximum(library)
        if maximum ~= 3 then return nil end -- build-specific native evidence
        local hand, readable = values(f.hand(progress), 4096)
        if not readable then return nil end
        return { progress = progress, functions = f, maximum = maximum, hand = hand }
    end)
    if ready and result then return result end
    return nil, "存档正在存取，或手牌及最高等级尚未就绪"
end
local function catalog(load_missing)
    if not load_missing and os.time() - last_scan < 4 then return cached_catalog end
    last_scan, cached_catalog = os.time(), {}
    for path, package in pairs(whitelist) do
        local object = find(path)
        if not object and load_missing and type(LoadAsset) == "function" then
            pcall(LoadAsset, path)
            object = find(path)
        end
        if object and exact(object, CARD) and read(object, "bIsEnabled") == true then
            local id = read(object, "SkillItemID")
            if integer(id, 1, 2147483647) then cached_catalog[id] = { object = object, id = id, path = path } end
        end
    end
    return cached_catalog
end
local function canonical(card, progress)
    if not exact(card, CARD) then return nil end
    local own_path = name(card):match("^%S+%s+(.+)$")
    if whitelist[own_path] then return nil end
    -- Live evidence: native GetCurrentSkillItems returns real cloned assets
    -- named Progress.DA_SkillItemV2_NNNN with Source=nil. Source is optional;
    -- do not reject a native hand item solely because this backlink is absent.
    -- Require ownership by this exact live PlayerProgress and a matching loaded
    -- canonical whitelist asset ID. The caller only passes native hand entries.
    local ok, outer = pcall(function() return unwrap(card:GetOuter()) end)
    if not ok or not same_object(outer, progress) then return nil end
    local id = read(card, "SkillItemID")
    local entry = integer(id, 1, 2147483647) and catalog(false)[id] or nil
    if entry and exact(entry.object, CARD) and read(entry.object, "SkillItemID") == id then return entry.object end
end
local function owned_by(object, owner)
    local current = object
    for _ = 1, 16 do
        if same_object(current, owner) then return true end
        if not instance(current) then return false end
        local ok, outer = pcall(function() return current:GetOuter() end)
        if not ok then return false end
        current = unwrap(outer)
    end
    return false
end
local function int_property(object, field)
    local ok, found = pcall(function()
        local matched = false
        object:GetClass():ForEachProperty(function(property)
            if property:GetFName():ToString() == field then
                matched = PropertyTypes and PropertyTypes.IntProperty
                    and property:IsA(PropertyTypes.IntProperty)
            end
        end)
        return matched == true
    end)
    return ok and found
end
local function targets(current)
    local result, seen, clones = {}, {}, 0
    local diagnostic = { hand_count = #current.hand, player_clones = 0,
        owned_effects = 0, rejected_effect_ownership = 0, matched_percent_fields = 0, samples = {}, rejected_effect_samples = {}, effect_samples = {} }
    local function inspect(effect, card, id, depth)
        if depth > 5 or not instance(effect) then return end
        if not owned_by(effect, card) then
            diagnostic.rejected_effect_ownership = diagnostic.rejected_effect_ownership + 1
            if #diagnostic.rejected_effect_samples < 5 then
                local ok, outer = pcall(function() return effect:GetOuter() end)
                diagnostic.rejected_effect_samples[#diagnostic.rejected_effect_samples + 1] = {
                    effect = name(effect), outer = ok and name(outer) or "", expected_owner = name(card),
                }
            end
            return
        end
        local object_name = name(effect)
        if seen[object_name] then return end
        seen[object_name] = true
        diagnostic.owned_effects = diagnostic.owned_effects + 1
        local class = name(effect:GetClass()):match("^%S+%s+(.+)$")
        local spec = classes[class]
        if spec and int_property(effect, spec.field) and integer(read(effect, spec.field), 0, 100) then
            result[#result + 1] = { object = effect, name = object_name, field = spec.field,
                card = card, id = id, clock = id == 5 and spec.name == "BP_SkillEffect_SelectGlassTwice_Fam" }
            diagnostic.matched_percent_fields = diagnostic.matched_percent_fields + 1
        end
        if class == B .. "BCS_SkillEffectSelector_Random" or class == B .. "BCS_SkillEffectSelector_WeightedRandom" then
            for _, option in ipairs(values(read(effect, "Options"))) do
                for _, child in ipairs(values(read(option, "SkillEffects"))) do inspect(child, card, id, depth + 1) end
            end
        end
    end
    for _, card in ipairs(current.hand) do
        local source = canonical(card, current.progress)
        local gotOuter, outer = pcall(function() return unwrap(card:GetOuter()) end)
        local entry = catalog(false)[read(card, "SkillItemID")]
        if #diagnostic.samples < 5 then diagnostic.samples[#diagnostic.samples + 1] = {
            card = name(card), canonical = name(source),
            id = read(card, "SkillItemID"), accepted_clone = source ~= nil,
            outer = gotOuter and name(outer) or tostring(outer), progress = name(current.progress),
            same_outer = gotOuter and same_object(outer, current.progress), catalog_entry = entry and name(entry.object) or "",
            exact_card = exact(card, CARD),
        } end
        if source then
            clones = clones + 1
            local id = read(card, "SkillItemID")
            for _, skill in ipairs(values(read(card, "SkillDataMap"))) do
                for _, rank in ipairs(values(read(skill, "RankDataMap"))) do
                    for _, effect in ipairs(values(read(rank, "SkillEffects"))) do inspect(effect, card, id, 0) end
                end
            end
        end
    end
    diagnostic.player_clones = clones
    return result, clones, diagnostic
end
local function apply_max(current, load_missing)
    local count, failed = 0, 0
    for id in pairs(catalog(load_missing)) do
        local ok = pcall(function()
            local old = current.functions.get(current.progress, id)
            if not integer(old, 0, current.maximum) then error("rank") end
            if old ~= current.maximum then current.functions.set(current.progress, id, current.maximum) end
            if current.functions.get(current.progress, id) ~= current.maximum then error("readback") end
        end)
        if ok then count = count + 1 else failed = failed + 1 end
    end
    return count, failed
end
local function apply_boost(current, s)
    local list, clones, diagnostic = targets(current)
    local changed, clock, failed = 0, 0, 0
    for _, target in ipairs(list) do
        local key = target.name .. ":" .. target.field
        local old = read(target.object, target.field)
        if not s.backups[key] then s.backups[key] = { object = target.object, name = target.name,
            owner = target.card, field = target.field, previous = old } end
        local ok = pcall(function()
            target.object[target.field] = 100
            if read(target.object, target.field) ~= 100 then error("readback") end
        end)
        if ok then changed = changed + 1; if target.clock then clock = clock + 1 end
        else failed = failed + 1 end
    end
    s.boost_count, s.clock_count, s.clone_count = changed, clock, clones
    s.boost_diagnostics = diagnostic
    s.boost_message = "概率增强已开启：当前 " .. changed .. " 个已核验实例参数为100%"
        .. "；错乱之钟女神双杯实例 " .. clock .. " 个。新手牌最多2秒后处理"
    if changed == 0 then s.boost_message = "概率增强已开启，等待持有可调概率卡牌的独立实例；未修改共享模板" end
    if failed > 0 then s.boost_message = s.boost_message .. "；" .. failed .. " 项读回失败" end
    -- An enabled waiting mode is not a successful gameplay modification. Keep
    -- the opt-in for future hand instances, but never acknowledge zero writes
    -- as a completed 100% probability change.
    return failed == 0 and changed > 0
end
local function restore(s)
    local restored, skipped = 0, 0
    for key, entry in pairs(s.backups) do
        local remove = true
        if instance(entry.object) and name(entry.object) == entry.name and owned_by(entry.object, entry.owner) then
            if read(entry.object, entry.field) == 100 then
                local ok = pcall(function()
                    entry.object[entry.field] = entry.previous
                    if read(entry.object, entry.field) ~= entry.previous then error("readback") end
                end)
                if ok then restored = restored + 1 else skipped = skipped + 1; remove = false end
            else skipped = skipped + 1 end
        end
        if remove then s.backups[key] = nil end
    end
    s.boost_count, s.clock_count = 0, 0
    s.boost_message = "概率增强已关闭，恢复 " .. restored .. " 个仍存活的原实例参数"
    if skipped > 0 then s.boost_message = s.boost_message .. "；" .. skipped .. " 项被其他逻辑修改，未覆盖" end
    return skipped == 0
end
function M.card_max(request)
    if type(request) ~= "table" or type(request.enabled) ~= "boolean" then return false, "enabled必须为布尔值" end
    local s = state(true)
    if not request.enabled then
        s.max_enabled = false
        s.max_message = "最高等级模式已关闭；已经升至3阶的卡牌等级保留"
        return true, s.max_message
    end
    local current, reason = context()
    if not current then return false, reason end
    local count, failed = apply_max(current, true)
    s.max_enabled = count > 0 and failed == 0
    s.max_count = count
    s.max_message = "已读回确认 " .. count .. " 种已启用玩家卡牌达到最高3阶"
    if failed > 0 then s.max_message = s.max_message .. "；" .. failed .. " 种未通过确认" end
    return s.max_enabled, s.max_message
end
function M.card_boost(request)
    if type(request) ~= "table" or type(request.enabled) ~= "boolean" then return false, "enabled必须为布尔值" end
    local s = state(true)
    if not request.enabled then s.boost_enabled = false; return restore(s), s.boost_message end
    local current, reason = context()
    if not current then return false, reason end
    s.boost_enabled, s.last_refresh = true, -math.huge
    local ok = apply_boost(current, s)
    return ok, s.boost_message
end
function M.snapshot()
    local s = state(false)
    local current, reason = context()
    if current and (s.max_enabled or s.boost_enabled) and os.time() - s.last_refresh >= 2 then
        s.last_refresh = os.time()
        if s.max_enabled then
            local count, failed = apply_max(current, false)
            s.max_count = count
            s.max_message = "最高3阶模式已开启：" .. count .. " 种卡牌已核验"
            if failed > 0 then s.max_message = s.max_message .. "，" .. failed .. " 项暂未读回" end
        end
        if s.boost_enabled then apply_boost(current, s) end
    end
    return {
        card_max_enabled = s.max_enabled == true, card_boost_enabled = s.boost_enabled == true,
        card_upgrades_message = s.max_message or reason or "最高卡牌等级为3阶；关闭后保留已升级等级",
        card_boost_message = s.boost_message or reason or "仅增强当前玩家手牌的独立效果实例；错乱之钟为女神双杯效果",
        card_rank_maximum = 3, card_max_verified_count = s.max_count or 0,
        card_boost_instance_count = s.boost_count or 0, clock_double_instance_count = s.clock_count or 0,
        card_boost_diagnostics = s.boost_diagnostics,
        card_boost_scope = "held_player_card_clones_only",
        verified_features = { card_max = current ~= nil or s.max_enabled == true,
            card_boost = current ~= nil or s.boost_enabled == true or next(s.backups) ~= nil },
    }
end
M.handlers = { card_max = M.card_max, card_boost = M.card_boost }
return M

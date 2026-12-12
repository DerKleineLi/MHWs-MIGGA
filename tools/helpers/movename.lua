-- movename: official move names (the game's action guide texts) of action classes
-- requires:

-- The action guide (VariousDataManager._Setting._ActionGuideSetting) names every move of a
-- weapon: _ActionGuideName_WpNN / _ActionGuideName_Common hold { _Action = guide id enum,
-- _ActionName = message Guid }. Guide ids are named after the action classes
-- (WP10_BATON_V_SLASH_SUPER ~ app.Wp10Action.cBatonVSlashSuper), so a class finds its name by:
--   1. the same words           cBatonVSlashSuper     -> BATON_V_SLASH_SUPER
--   2. the same words reordered cAimAttackAir         -> AIR_AIM_ATTACK
--   3. a guide name it starts with (the longest)      cAimAttackHit -> AIM_ATTACK
--   4. a guide name starting with it (the shortest)   cBatonMoveAttack -> BATON_MOVE_ATTACK_ONE
--   5. 3 or 4 with its last words dropped              cSelfJumpNoCombo -> SELF_JUMP
-- Digits count as words (cBatonMoveAttack2 -> BATON_MOVE_ATTACK_TWO).
-- Classes with no guide entry (idle, damage, ...) or an empty text give nil.
-- The Ascendance update moved the weapon guides into one data pack per weapon (a prefab in
-- _DataPackList, loaded on demand) and added the expansion's moves in _ActionGuideName_WpNN_MR
-- (ids WP10_EXP_...; the EXP_BOOST_ names carry markup: removed, the boost icon becomes a
-- "（增幅）" / " (Boost)" suffix so a boost move differs from the plain one). The pack is
-- loaded once: standby, then on a later frame one instance is created, its data kept and the
-- instance destroyed. Until then the weapon's names are nil.

local message_get, message_get_in = nil, nil
do
    local message_type = sdk.find_type_definition("via.gui.message")
    message_get = message_type and message_type:get_method("get(System.Guid)")
    message_get_in = message_type and message_type:get_method("get(System.Guid, via.Language)")
end

-- UI language code -> via.Language (zh = Simplified Chinese unless the game shows Traditional)
local VIA_LANGUAGE = { jp = 0, en = 1, fr = 2, zh = 13 }

-- digits as words; "Ex" in class names is EXTRA in guide ids
-- (cExNeutralTriAttack ~ EXTRA_NEUTRAL_TRI_ATTACK)
local WORD_ALIASES = {
    ["1"] = "one",
    ["2"] = "two",
    ["3"] = "three",
    ["4"] = "four",
    ["5"] = "five",
    ex = "extra",
}
local function word(name_part)
    name_part = name_part:lower()
    return WORD_ALIASES[name_part] or name_part
end

-- "Wp10" / "Common" -> { exact = {key -> guid}, sorted = {key -> guid}, keys = {...} } or false
local guides = {}
local found = {}  -- class full name -> guid or false

local function sorted_key(words)
    local copy = {}
    for index, word_text in ipairs(words) do
        copy[index] = word_text
    end
    table.sort(copy)
    return table.concat(copy)
end

local function field_of(managed_object, name)
    local ok, field_value = pcall(managed_object.get_field, managed_object, name)
    return ok and field_value or nil
end

-- weapon data packs (Ascendance): part -> { prefab } while loading, the pack when loaded, false
local packs = {}
local pack_loader = false

local function load_packs()
    for part, state in pairs(packs) do
        if type(state) == "table" and state.prefab then
            local ok, ready = pcall(state.prefab.call, state.prefab, "get_Ready")
            if ok and ready then
                packs[part] = false
                pcall(function()
                    local guide_object = state.prefab:call("instantiate(via.vec3)",
                        Vector3f.new(0, -10000, 0))
                    if not guide_object then return end
                    local holder = guide_object:call("getComponent(System.Type)",
                        sdk.typeof("app.ActionGuideDataPackHolder"))
                    local pack = holder and holder:call("get_ActionGuideDataPack")
                    if pack then
                        packs[part] = { pack = pack:add_ref_permanent() }
                    end
                    guide_object:call("destroy(via.GameObject)", guide_object)
                end)
            end
        end
    end
end

-- the name lists of a part: { list, ... }, false if none, nil while loading
local function name_lists(setting, part)
    local direct = field_of(setting, "_ActionGuideName_" .. part)
    if direct then
        return { direct, field_of(setting, "_ActionGuideName_" .. part .. "_MR") }
    end
    local weapon = tonumber(part:match("^Wp(%d+)$") or "")
    local list = weapon and field_of(setting, "_DataPackList")
    if not list then return false end
    local state = packs[part]
    if state == nil then
        local ok, prefab = pcall(list.call, list, "getPrefab", weapon)
        if not (ok and prefab) then
            packs[part] = false
            return false
        end
        prefab:call("set_Standby", true)
        packs[part] = { prefab = prefab:add_ref_permanent() }
        if not pack_loader then
            pack_loader = true
            re.on_frame(load_packs)
        end
        return nil
    end
    if state == false then return false end
    if not state.pack then return nil end
    return {
        field_of(state.pack, "_ActionGuideName_" .. part),
        field_of(state.pack, "_ActionGuideName_" .. part .. "_MR"),
    }
end

local function add_names(guide, name_list)
    local values = name_list and name_list:call("get_Values")
    if not values or values:get_size() == 0 then return end

    local id_names = {}
    local enum_type = values:get_element(0):get_type_definition():get_field("_Action"):get_type()
    for _, field in ipairs(enum_type:get_fields()) do
        if field:is_static() then
            local ok, number = pcall(field.get_data, field, nil)
            if ok and type(number) == "number" then
                id_names[number] = field:get_name()
            end
        end
    end

    for i = 0, values:get_size() - 1 do
        local entry = values:get_element(i)
        local name = entry and id_names[entry:get_field("_Action")]
        name = name and name:gsub("^WP%d+_", ""):gsub("^COMMON_", ""):gsub("^EXP_", "")
        if name then
            local words = {}
            for name_part in name:gmatch("[^_]+") do
                words[#words + 1] = word(name_part)
            end
            local key = table.concat(words)
            local guid = entry:get_field("_ActionName")
            if guide.exact[key] == nil then
                guide.exact[key] = guid
                guide.keys[#guide.keys + 1] = key
            end
            local unordered_key = sorted_key(words)
            if guide.sorted[unordered_key] == nil then
                guide.sorted[unordered_key] = guid
            end
            -- a boost move also answers for its plain name when that has none (猎虫连斩)
            if words[1] == "boost" and #words > 1 then
                local plain = table.concat(words, "", 2)
                if guide.exact[plain] == nil then
                    guide.exact[plain] = guid
                    guide.keys[#guide.keys + 1] = plain
                end
            end
        end
    end
end

-- the guide of a part, false if the game has none, nil while the game data is not loaded yet
local function load_guide(part)
    if guides[part] ~= nil then return guides[part] end
    local manager = sdk.get_managed_singleton("app.VariousDataManager")
    local setting = manager and manager:get_field("_Setting")
    setting = setting and setting:get_field("_ActionGuideSetting")
    if not setting then return nil end
    local lists = name_lists(setting, part)
    if lists == nil then return nil end
    guides[part] = false
    if not lists then return false end

    local guide = { exact = {}, sorted = {}, keys = {} }
    for i = 1, 2 do -- the base list first: its names win
        add_names(guide, lists[i])
    end
    if #guide.keys == 0 then return false end
    guides[part] = guide
    return guide
end

local function match(guide, key, words)
    if guide.exact[key] then return guide.exact[key] end
    local guid = guide.sorted[sorted_key(words)]
    if guid then return guid end
    local best, best_length = nil, 3
    for _, candidate in ipairs(guide.keys) do
        if #candidate > best_length and key:sub(1, #candidate) == candidate then
            best, best_length = guide.exact[candidate], #candidate
        end
    end
    if best then return best end
    local function starting_with(prefix)
        local found_guid, found_length = nil, math.huge
        for _, candidate in ipairs(guide.keys) do
            if #candidate < found_length and candidate:sub(1, #prefix) == prefix then
                found_guid, found_length = guide.exact[candidate], #candidate
            end
        end
        return found_guid
    end
    best = starting_with(key)
    if best then return best end
    for word_count = #words - 1, 2, -1 do
        local shorter = table.concat(words, "", 1, word_count)
        best = guide.exact[shorter] or starting_with(shorter)
        if best then return best end
    end
    return nil
end

-- code: UI language code ("en", "zh", ...), nil = the game's text language
local function text_of(guid, code)
    if not guid or not message_get then return nil end
    local ok, text
    local language = code and VIA_LANGUAGE[code]
    if language and message_get_in and not (H.game_language and H.game_language() == code) then
        ok, text = pcall(message_get_in.call, message_get_in, nil, guid, language)
    else
        ok, text = pcall(message_get.call, message_get, nil, guid)
    end
    if ok and type(text) == "string" then
        local boost = text:find("<ICON BOOST>", 1, true) ~= nil
        text = text:gsub("<[^>]*>", "") -- markup such as <COLOR ...> and <ICON BOOST>
        if text ~= "" then
            if boost then
                local shown = code or (H.game_language and H.game_language())
                text = text .. (shown == "zh" and "（增幅）" or " (Boost)")
            end
            return text
        end
    end
    return nil
end

-- official move name of an action class ("app.Wp10Action.cBatonVSlashSuper" -> "强化袈裟斩"),
-- nil when the game has none. code: UI language ("en", "zh", "jp", "fr"), nil = the game's text
-- language; the game's own text is used when it matches (so zh keeps Traditional Chinese)
function H.move_name(class_name, code)
    if not class_name then return nil end
    local guid = found[class_name]
    if guid == nil then
        guid = false
        local loaded = true
        local namespace, short = class_name:match("^app%.(%w+)%.c(%w+)$")
        if short then
            local words = {}
            for name_part in short:gmatch("[%u%d]%l*") do
                words[#words + 1] = word(name_part)
            end
            local key = table.concat(words)
            local parts = {}
            local weapon_part = namespace:match("^(Wp%d+)Action$")
            if weapon_part then
                parts[#parts + 1] = weapon_part
            end
            parts[#parts + 1] = "Common"
            for _, part in ipairs(parts) do
                local guide = load_guide(part)
                if guide == nil then -- wait for it: a later part may match loosely
                    loaded = false
                    break
                end
                local candidate = guide and match(guide, key, words)
                if candidate and text_of(candidate) then
                    guid = candidate
                    break
                end
            end
        end
        if guid or loaded then
            found[class_name] = guid
        end
    end
    return guid and text_of(guid, code) or nil
end

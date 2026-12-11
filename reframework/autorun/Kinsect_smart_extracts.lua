--[[
Kinsect Smart Extracts

How the game stores extracts:
Wp10Insect.setExtraStock(color) pushes the current stock and then the new color through a
ring buffer of size _ExtraStockNum, so when the stock is full the oldest extract is dropped.
During multi-hit kinsect actions (e.g. focus strike on a wound, colab attacks) the game keeps
the MULTI_HIT_ACTION flag on, and setExtraStock refuses new extracts once the stock is full.

What the mod does:
- Turns MULTI_HIT_ACTION off before each setExtraStock, so later hits still count.
- After setExtraStock, rewrites the stock from (old stock + new color): when it overflows,
  drop the oldest duplicate color first (red, white, orange), then the oldest green, then the
  oldest extract.
- Optionally replaces green with another color, or ignores green (works with smart extracts off).
--]]

local CONFIG_FILENAME = "kinsect_smart_extracts.json"

-- --- Game enums, resolved by name ---

local function enum_values(type_name)
    local values = {}
    local td = sdk.find_type_definition(type_name)
    if td then
        for _, field in ipairs(td:get_fields()) do
            if field:is_static() then
                local ok, value = pcall(field.get_data, field, nil)
                if ok and type(value) == "number" then values[field:get_name()] = value end
            end
        end
    end
    return values
end

local EXTRACT = enum_values("app.Wp10Def.EXTRACT_TYPE")
local NONE = EXTRACT.NONE or -1
local RED, WHITE, ORANGE, GREEN = EXTRACT.RED, EXTRACT.WHITE, EXTRACT.ORANGE, EXTRACT.GREEN
local MULTI_HIT_ACTION = enum_values("app.Wp10InsectDef.INSECT_ACTION_FLAG").MULTI_HIT_ACTION

local resolved = RED and WHITE and ORANGE and GREEN and MULTI_HIT_ACTION
if not resolved then
    log.warn("[Kinsect Smart Extracts] extract types not found; the mod does nothing.")
end

-- "replace green" options; the config keeps the old numbers (-1 ignore, 0..3 colors)
local REPLACE_OPTIONS = { -1, 0, 1, 2, 3 }
local REPLACE_COLOR = { [0] = RED, [1] = WHITE, [2] = ORANGE, [3] = GREEN }

-- --- Texts ---

local LANGUAGE_CODES = { "auto", "en", "zh" }

local texts = {
    en = {
        title = "Kinsect Smart Extracts",
        enabled = "Enabled",
        smart = "Smart extracts",
        replace_green = "Replace green with",
        replace = { [-1] = "Nothing (ignore green)", [0] = "Red", [1] = "White", [2] = "Orange", [3] = "Green (unchanged)" },
        language_label = "Language",
        lang_auto = "Auto (game)",
    },
    zh = {
        title = "猎虫智能点灯 (Kinsect Smart Extracts)",
        enabled = "启用",
        smart = "智能点灯",
        replace_green = "绿灯替换为",
        replace = { [-1] = "禁用绿灯", [0] = "红灯", [1] = "白灯", [2] = "橙灯", [3] = "绿灯（不替换）" },
        language_label = "语言",
        lang_auto = "跟随游戏",
    },
}

-- --- Config ---

local config = {
    enabled = true,
    smart = true,
    replace_green = 3,
    language = "auto",
}

do
    local saved = json.load_file(CONFIG_FILENAME)
    if type(saved) == "table" then
        if type(saved.smart) == "boolean" then
            config.smart = saved.smart
            if type(saved.enabled) == "boolean" then config.enabled = saved.enabled end
        elseif type(saved.enabled) == "boolean" then
            config.smart = saved.enabled -- older versions: "enabled" was the smart extracts option
        end
        if saved.replace_green == -1 or REPLACE_COLOR[saved.replace_green] ~= nil then
            config.replace_green = saved.replace_green
        end
        if saved.language == "auto" or texts[saved.language] then config.language = saved.language end
    end
end

-- --- Language ---

local app_language_to_code = {}
do
    local names = { ENGLISH = "en", SIMPLELIFIED_CHINESE = "zh", TRANSITIONAL_CHINESE = "zh" }
    for name, value in pairs(enum_values("app.LanguageDef.LANGUAGE_APP")) do
        if names[name] then app_language_to_code[value] = names[name] end
    end
end

local get_text_language_method = nil
do
    local td = sdk.find_type_definition("app.OptionUtil")
    get_text_language_method = td and td:get_method("getTextLanguage()")
end

local function ui_language()
    if config.language ~= "auto" then return texts[config.language] and config.language or "en" end
    if not get_text_language_method then return "en" end
    local ok, value = pcall(get_text_language_method.call, get_text_language_method, nil)
    return ok and app_language_to_code[value] or "en"
end

-- --- Core ---

local function read_stock(insect)
    local stock = {}
    local array = insect:get_field("_ExtraStock")
    if not array then return nil end
    for i, element in ipairs(array:get_elements()) do
        stock[i] = element.value__
    end
    return stock, array
end

-- old stock + new color -> what should be kept, in order (oldest first)
local function smart_stock(old, new_color, capacity)
    local list = {}
    for _, color in ipairs(old) do
        if color ~= NONE then list[#list + 1] = color end
    end
    list[#list + 1] = new_color

    while #list > capacity do
        local counts = {}
        for _, color in ipairs(list) do counts[color] = (counts[color] or 0) + 1 end
        local drop = nil
        for _, color in ipairs({ RED, WHITE, ORANGE }) do
            if (counts[color] or 0) > 1 then drop = color break end
        end
        if not drop and counts[GREEN] then drop = GREEN end

        local removed = false
        if drop then
            for i, color in ipairs(list) do
                if color == drop then table.remove(list, i) removed = true break end
            end
        end
        if not removed then table.remove(list, 1) end
    end
    return list
end

local function write_stock(array, list)
    for i = 0, array:get_size() - 1 do
        array[i] = list[i + 1] or NONE
    end
end

sdk.hook(sdk.find_type_definition("app.Wp10Insect"):get_method("setExtraStock(app.Wp10Def.EXTRACT_TYPE, via.vec3)"),
function(args)
    if not resolved or not config.enabled then return end
    local insect = sdk.to_managed_object(args[2])
    local hunter = insect and insect:get_Hunter()
    if not (hunter and hunter:get_IsMaster()) then return end

    local color = sdk.to_int64(args[3]) & 0xFFFFFFFF
    local ignore = false
    if color == GREEN and config.replace_green ~= 3 then
        if config.replace_green == -1 then
            ignore = true
        else
            color = REPLACE_COLOR[config.replace_green]
            args[3] = sdk.to_ptr(color)
        end
    end
    if not (ignore or config.smart) then return end

    if config.smart then
        -- let later hits of a multi-hit action count; the game turns the flag on again each frame
        insect:offInsectActionFlag(MULTI_HIT_ACTION)
    end

    local old = read_stock(insect)
    if not old then return end
    local storage = thread.get_hook_storage()
    storage.insect = insect
    storage.old = old
    storage.color = color
    storage.ignore = ignore
    storage.smart = config.smart
end, function(retval)
    local storage = thread.get_hook_storage()
    local insect = storage and storage.insect
    if not insect then return retval end
    storage.insect = nil

    -- only touch the stock when the game actually took the extract
    if (sdk.to_int64(retval) & 1) == 0 then return retval end
    local _, array = read_stock(insect)
    if not array then return retval end

    if storage.ignore then
        write_stock(array, storage.old) -- green is ignored: keep the stock as it was
        return retval
    end
    if not storage.smart then return retval end

    local capacity = insect:get_field("_ExtraStockNum")
    if type(capacity) ~= "number" then return retval end
    write_stock(array, smart_stock(storage.old, storage.color, math.min(capacity, array:get_size())))
    return retval
end)

-- --- UI ---

re.on_draw_ui(function()
    local t = texts[ui_language()]
    if not imgui.tree_node(t.title .. "###KinsectSmartExtracts") then return end

    local changed
    changed, config.enabled = imgui.checkbox(t.enabled .. "###KSEEnabled", config.enabled)

    local new_index
    local language_index = 1
    for i, code in ipairs(LANGUAGE_CODES) do if code == config.language then language_index = i end end
    changed, new_index = imgui.combo(t.language_label .. "###KSELanguage", language_index, { t.lang_auto, "English", "中文" })
    if changed then config.language = LANGUAGE_CODES[new_index] end

    changed, config.smart = imgui.checkbox(t.smart .. "###KSESmart", config.smart)

    local names, index = {}, 1
    for i, value in ipairs(REPLACE_OPTIONS) do
        names[i] = t.replace[value]
        if value == config.replace_green then index = i end
    end
    changed, new_index = imgui.combo(t.replace_green .. "###KSEReplace", index, names)
    if changed then config.replace_green = REPLACE_OPTIONS[new_index] end

    imgui.tree_pop()
end)

re.on_config_save(function()
    json.dump_file(CONFIG_FILENAME, config)
end)

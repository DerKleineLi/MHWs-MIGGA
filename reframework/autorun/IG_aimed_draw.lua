--[[
Insect Glaive Aimed Draw

Aim the kinsect towards the center of the screen when drawing the weapon with R2.

How it works:
app.Wp10SubAction.cInsectAttack.doEnter() sends the kinsect to the aim point unless the
current base action is a special draw (cWpSpOn / cWpMoveSpOn); in that case it sends it
straight ahead. The game decides this with two ACTION_ID != comparisons. While the master
hunter's doEnter runs, this mod makes exactly those comparisons (same thread, one side being
a special draw action) report "not equal", so the game takes its own aim branch.
--]]

-- --- Config ---

local CONFIG_FILENAME = "IGAimedDraw_settings.json"

local LANGUAGE_CODES = { "auto", "en", "zh" }

local texts = {
    en = {
        title = "Insect Glaive Aimed Draw",
        enabled = "Enabled",
        language_label = "Language",
        lang_auto = "Auto (game)",
    },
    zh = {
        title = "操虫棍瞄准拔刀 (Insect Glaive Aimed Draw)",
        enabled = "启用",
        language_label = "语言",
        lang_auto = "跟随游戏",
    },
}

local config = {
    enabled = true,
    language = "auto",
}

do
    local saved = json.load_file(CONFIG_FILENAME)
    if type(saved) == "table" then
        if type(saved.enabled) == "boolean" then
            config.enabled = saved.enabled
        end
        if saved.language == "auto" or texts[saved.language] then
            config.language = saved.language
        end
    end
end

-- language: "auto" follows the game's text language
local app_language_to_code = {}
do
    local names = { ENGLISH = "en", SIMPLELIFIED_CHINESE = "zh", TRANSITIONAL_CHINESE = "zh" }
    local language_type = sdk.find_type_definition("app.LanguageDef.LANGUAGE_APP")
    if language_type then
        for _, field in ipairs(language_type:get_fields()) do
            local code = names[field:get_name()]
            if code and field:is_static() then
                local ok, language_id = pcall(field.get_data, field, nil)
                if ok and type(language_id) == "number" then
                    app_language_to_code[language_id] = code
                end
            end
        end
    end
end

local get_text_language_method = nil
do
    local option_util_type = sdk.find_type_definition("app.OptionUtil")
    get_text_language_method = option_util_type and option_util_type:get_method("getTextLanguage()")
end

local function ui_language()
    if config.language ~= "auto" then return texts[config.language] and config.language or "en" end
    if not get_text_language_method then return "en" end
    local ok, app_language = pcall(get_text_language_method.call, get_text_language_method, nil)
    return ok and app_language_to_code[app_language] or "en"
end

-- special draw actions, resolved by class name from the hunter's action list
local SPECIAL_DRAW_CLASSES = { cWpSpOn = true, cWpMoveSpOn = true }

local special_draw_ids = nil      -- set of "category:index"
local special_draw_list_address = nil -- action list the ids were resolved from
local warned_missing = false

local function resolve_special_draw_ids(hunter)
    local controller = hunter:get_BaseActionController()
    if not controller then return nil end
    local list = controller:get_field("_ActionList")
    if not list then return nil end

    local list_address = list:get_address()
    if special_draw_ids and special_draw_list_address == list_address then return special_draw_ids end

    local ids, found = {}, 0
    for category = 0, list:call("get_Count") - 1 do
        local actions = list:call("get_Item", category)
        if actions then
            for index = 0, actions:get_size() - 1 do
                local action = actions:get_element(index)
                if action and SPECIAL_DRAW_CLASSES[action:get_type_definition():get_name()] then
                    ids[category .. ":" .. index] = true
                    found = found + 1
                end
            end
        end
    end

    if found == 0 then
        if not warned_missing then
            log.warn("[IG Aimed Draw] special draw actions not found; the mod does nothing.")
            warned_missing = true
        end
        return nil
    end
    special_draw_ids = ids
    special_draw_list_address = list_address
    return ids
end

-- --- Core ---

local enter_thread = nil -- thread id while the master hunter's cInsectAttack.doEnter runs

sdk.hook(sdk.find_type_definition("app.Wp10SubAction.cInsectAttack"):get_method("doEnter()"),
function(args)
    if not config.enabled then return end
    local this = sdk.to_managed_object(args[2])
    if not this then return end
    local hunter = this:get_Chara()
    if not hunter then return end
    if not (hunter:get_IsMaster() and hunter:get_IsUserControl()) then return end

    local ok, ids = pcall(resolve_special_draw_ids, hunter)
    if ok and ids then
        enter_thread = thread.get_id()
    end
end, function(retval)
    if enter_thread == thread.get_id() then
        enter_thread = nil
    end
    return retval
end)

local function is_special_draw(action_id_pointer)
    local ok, id = pcall(sdk.to_valuetype, action_id_pointer, "ace.ACTION_ID")
    if not ok or not id then return false end
    return special_draw_ids[id:get_field("_Category") .. ":" .. id:get_field("_Index")] == true
end

-- static method: args[1] is the thread context, args[2] / args[3] are the operands
sdk.hook(sdk.find_type_definition("ace.ACTION_ID"):get_method("op_Inequality(ace.ACTION_ID, ace.ACTION_ID)"),
function(args)
    if enter_thread == nil or enter_thread ~= thread.get_id() then return end
    if is_special_draw(args[2]) or is_special_draw(args[3]) then
        thread.get_hook_storage().force_not_equal = true
    end
end, function(retval)
    if enter_thread == nil then return retval end
    local storage = thread.get_hook_storage()
    if storage and storage.force_not_equal then
        storage.force_not_equal = nil
        return sdk.to_ptr(true)
    end
    return retval
end)

-- --- UI ---

re.on_draw_ui(function()
    local text = texts[ui_language()]
    -- "###" keeps the node's id (and its open state) when the language changes
    if imgui.tree_node(text.title .. "###IGAimedDraw") then
        local changed
        changed, config.enabled = imgui.checkbox(text.enabled .. "###IGAimedDrawEnabled", config.enabled)

        local language_index = 1
        for index, code in ipairs(LANGUAGE_CODES) do
            if code == config.language then
                language_index = index
            end
        end
        local new_index
        changed, new_index = imgui.combo(text.language_label .. "###IGAimedDrawLanguage", language_index,
            { text.lang_auto, "English", "中文" })
        if changed then
            config.language = LANGUAGE_CODES[new_index]
        end

        imgui.tree_pop()
    end
end)

re.on_config_save(function()
    json.dump_file(CONFIG_FILENAME, config)
end)

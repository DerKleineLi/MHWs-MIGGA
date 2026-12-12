--[[
Input Lag Customizer (Formerly No KeyLag)

Remove or customize input lag for various actions (dodging, attacks).

Put this lua file into the steamapps\common\MonsterHunterWilds\reframework\autorun folder
把这个lua文件放到steamapps\common\MonsterHunterWilds\reframework\autorun文件夹中
このluaファイルをsteamapps\common\MonsterHunterWilds\reframework\autorunフォルダに入れてください
Enregistrez ce code dans un fichier .lua à l'emplacement
steamapps\common\MonsterHunterWilds\reframework\autorun

How it works:
The game writes the per-weapon key lag values every time it runs
app.cPlayerCommandController.systemMergedInputSetting (weapon change, reload, ...).
Right after that, this mod remembers the values the game just wrote (= the game defaults
of the current game version) and overwrites them with the configured ones.
Disabling the mod or resetting a weapon simply asks the game to run that function again.
--]]

-- --- Constants ---

local CONFIG_FILENAME = "No_KeyLag.json"
local WEAPON_TYPE_COUNT = 14 -- app.WeaponDef.TYPE 0..13

-- app.PlayerKey.PAD values handled by this mod, in display order
-- 0 ATTACK_00, 1 ATTACK_01, 2 ATTACK_SP, 3 ATTACK_SP_B, 6 WEAPON_OFF, 7 DODGE
local KEY_ORDER = { 0, 1, 2, 3, 6, 7 }
local valid_key_indices = {}
for _, key_index in ipairs(KEY_ORDER) do
    valid_key_indices[key_index] = true
end

-- Used only until the game has written its own values for a weapon this session.
local FALLBACK_DEFAULTS = {
    [0]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [1]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05, [6] = 0.05 },
    [2]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [3]  = { [0] = 0.05, [1] = 0.05, [2] = 0.1,  [3] = 0.05, [7] = 0.1 },
    [4]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [5]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05, [7] = 0.05 },
    [6]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [7]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [8]  = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [9]  = { [0] = 0.05, [1] = 0.05, [2] = 0.02, [3] = 0.05 },
    [10] = { [0] = 0.05, [1] = 0.05, [2] = 0.1,  [3] = 0.05, [7] = 0.1 },
    [11] = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [12] = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
    [13] = { [0] = 0.05, [1] = 0.05, [2] = 0.05, [3] = 0.05 },
}

-- UI languages ("auto" follows the game's text language)
local LANGUAGE_CODES = { "auto", "en", "zh", "jp", "fr" }
local LANGUAGE_NAMES = { auto = nil, en = "English", zh = "中文", jp = "日本語", fr = "Français" }
-- via.Language values, used to read the game's own weapon names in the UI language
local VIA_LANGUAGE = { en = 1, zh = 13, jp = 0, fr = 2 }

local DISPLAY_MODES = { "ps", "xbox", "kbm" }

-- --- UI Text Translations ---

local texts = {
    zh = {
        mod_title = "输入延迟自定义器 (No KeyLag)",
        enable_mod_label = "启用 Mod",
        language_label = "语言:",
        lang_auto = "跟随游戏",
        display_mode_label = "按键显示模式:",
        note_line1 = "注意：按键显示模式只会影响界面上按键名称的显示，不影响 Mod 的实际效果。",
        note_line2 = "即使你在游戏中重新绑定了按键，Mod 仍会对实际使用的按键生效，只是界面中显示的仍是默认按键。",
        weapon_settings_label = "武器按键延迟设置",
        reset_button_label = "重置为游戏默认值",
        default_hint = "游戏默认 %.3f",
        display_modes = { ps = "PlayStation", xbox = "Xbox", kbm = "键鼠" },
        action_names = {
            [0] = "攻击1",
            [1] = "攻击2",
            [2] = "特殊攻击",
            [3] = "特殊攻击B",
            [6] = "收刀",
            [7] = "回避",
        },
        ps_key_names = {
            [0] = "三角",
            [1] = "圆圈",
            [2] = "R2",
            [3] = "R1",
            [6] = "方块",
            [7] = "叉",
        },
        xbox_key_names = { [0] = "Y", [1] = "B", [2] = "RT", [3] = "RB", [6] = "X", [7] = "A" },
        kbm_key_names = {
            [0] = "左键",
            [1] = "右键",
            [2] = "R",
            [3] = "Shift",
            [6] = "E",
            [7] = "空格",
        },
        weapon_0 = "大剑",
        weapon_1 = "片手剑",
        weapon_2 = "双刀",
        weapon_3 = "太刀",
        weapon_4 = "大锤",
        weapon_5 = "狩猎笛",
        weapon_6 = "长枪",
        weapon_7 = "铳枪",
        weapon_8 = "斩斧",
        weapon_9 = "盾斧",
        weapon_10 = "操虫棍",
        weapon_11 = "弓",
        weapon_12 = "重弩",
        weapon_13 = "轻弩",
    },
    en = {
        mod_title = "Input Lag Customizer (No KeyLag)",
        enable_mod_label = "Enable Mod",
        language_label = "Language:",
        lang_auto = "Auto (game)",
        display_mode_label = "Button Display Mode:",
        note_line1 = "Note: The button display mode only affects how button names appear in the UI and does not impact the mod's actual functionality.",
        note_line2 = "Even if you've remapped your keys in-game, the mod still works with your current key bindings — only the default key names are shown in the UI.",
        weapon_settings_label = "Weapon Key Lag Settings",
        reset_button_label = "Reset to Game Defaults",
        default_hint = "game default %.3f",
        display_modes = { ps = "PlayStation", xbox = "Xbox", kbm = "Keyboard/Mouse" },
        action_names = {
            [0] = "Attack 1",
            [1] = "Attack 2",
            [2] = "Special Attack",
            [3] = "Special Attack B",
            [6] = "Sheathe",
            [7] = "Dodge",
        },
        ps_key_names = {
            [0] = "Triangle",
            [1] = "Circle",
            [2] = "R2",
            [3] = "R1",
            [6] = "Square",
            [7] = "Cross",
        },
        xbox_key_names = { [0] = "Y", [1] = "B", [2] = "RT", [3] = "RB", [6] = "X", [7] = "A" },
        kbm_key_names = {
            [0] = "LMB",
            [1] = "RMB",
            [2] = "R",
            [3] = "Shift",
            [6] = "E",
            [7] = "Space",
        },
        weapon_0 = "Great Sword",
        weapon_1 = "Sword & Shield",
        weapon_2 = "Dual Blades",
        weapon_3 = "Long Sword",
        weapon_4 = "Hammer",
        weapon_5 = "Hunting Horn",
        weapon_6 = "Lance",
        weapon_7 = "Gunlance",
        weapon_8 = "Switch Axe",
        weapon_9 = "Charge Blade",
        weapon_10 = "Insect Glaive",
        weapon_11 = "Bow",
        weapon_12 = "Heavy Bowgun",
        weapon_13 = "Light Bowgun",
    },
    jp = {
        mod_title = "入力遅延カスタマイザー (No KeyLag)",
        enable_mod_label = "Modを有効化",
        language_label = "言語:",
        lang_auto = "ゲームに合わせる",
        display_mode_label = "ボタン表示モード:",
        note_line1 = "注意：ボタン表示モードはUI上のボタン名の表示にのみ影響し、Modの実際の動作には影響しません。",
        note_line2 = "ゲーム内でキーを変更していても、Modは現在のキー設定に対して正しく動作します（UIにはデフォルトのキーが表示されます）。",
        weapon_settings_label = "武器キー遅延設定",
        reset_button_label = "ゲームのデフォルトに戻す",
        default_hint = "デフォルト %.3f",
        display_modes = { ps = "PlayStation", xbox = "Xbox", kbm = "Keyboard/Mouse" },
        action_names = {
            [0] = "攻撃1",
            [1] = "攻撃2",
            [2] = "特殊攻撃",
            [3] = "特殊攻撃B",
            [6] = "納刀",
            [7] = "回避",
        },
        ps_key_names = {
            [0] = "Triangle",
            [1] = "Circle",
            [2] = "R2",
            [3] = "R1",
            [6] = "Square",
            [7] = "Cross",
        },
        xbox_key_names = { [0] = "Y", [1] = "B", [2] = "RT", [3] = "RB", [6] = "X", [7] = "A" },
        kbm_key_names = {
            [0] = "LMB",
            [1] = "RMB",
            [2] = "R",
            [3] = "Shift",
            [6] = "E",
            [7] = "Space",
        },
        weapon_0 = "大剣",
        weapon_1 = "片手剣",
        weapon_2 = "双剣",
        weapon_3 = "太刀",
        weapon_4 = "ハンマー",
        weapon_5 = "狩猟笛",
        weapon_6 = "ランス",
        weapon_7 = "ガンランス",
        weapon_8 = "スラッシュアックス",
        weapon_9 = "チャージアックス",
        weapon_10 = "操虫棍",
        weapon_11 = "弓",
        weapon_12 = "ヘビィボウガン",
        weapon_13 = "ライトボウガン",
    },
    fr = {
        mod_title = "Input Lag Customizer (No KeyLag)",
        enable_mod_label = "Activer le Mod",
        language_label = "Langue:",
        lang_auto = "Auto (jeu)",
        display_mode_label = "Type de touches à afficher:",
        note_line1 = "Note: Le mode d'affichage des touches n'affecte que les noms affichés dans l'interface, et non le fonctionnement réel du mod.",
        note_line2 = "Même si vous avez modifié les touches dans le jeu, le mod fonctionne avec les nouvelles assignations — seule l’interface continue d’afficher les touches par défaut.",
        weapon_settings_label = "Paramètres de chaque arme",
        reset_button_label = "Valeurs par défaut du jeu",
        default_hint = "défaut du jeu %.3f",
        display_modes = { ps = "PlayStation", xbox = "Xbox", kbm = "Clavier/Souris" },
        action_names = {
            [0] = "Attaque 1",
            [1] = "Attaque 2",
            [2] = "Attaque spéciale",
            [3] = "Attaque spéciale B",
            [6] = "Rengainer",
            [7] = "Esquive",
        },
        ps_key_names = {
            [0] = "Triangle",
            [1] = "Cercle",
            [2] = "R2",
            [3] = "R1",
            [6] = "Carré",
            [7] = "Croix",
        },
        xbox_key_names = { [0] = "Y", [1] = "B", [2] = "RT", [3] = "RB", [6] = "X", [7] = "A" },
        kbm_key_names = {
            [0] = "Souris 1",
            [1] = "Souris 2",
            [2] = "R",
            [3] = "Shift",
            [6] = "E",
            [7] = "Espace",
        },
        weapon_0 = "Grande épée",
        weapon_1 = "Épée et bouclier",
        weapon_2 = "Lames doubles",
        weapon_3 = "Épée longue",
        weapon_4 = "Marteau",
        weapon_5 = "Corne de chasse",
        weapon_6 = "Lance",
        weapon_7 = "Lancecanon",
        weapon_8 = "Morpho-hache",
        weapon_9 = "Volto-hache",
        weapon_10 = "Insectoglaive",
        weapon_11 = "Arc",
        weapon_12 = "Fusarbalète lourd",
        weapon_13 = "Fusarbalète léger",
    },
}

-- --- Config ---

local function default_weapon_lags()
    local weapon_lags = {}
    for weapon_type = 0, WEAPON_TYPE_COUNT - 1 do
        weapon_lags[weapon_type] = {}
        for _, key_index in ipairs(KEY_ORDER) do
            weapon_lags[weapon_type][key_index] = (FALLBACK_DEFAULTS[weapon_type] or {})[key_index] or 0.0
        end
    end
    return weapon_lags
end

local config = {
    enabled = true,
    display_mode = "ps",
    language = "auto",
    wps = default_weapon_lags(),
}

-- JSON turns integer keys into strings; turn them back
local function convert_keys_to_integers(json_table)
    if type(json_table) ~= "table" then return json_table end
    local converted = {}
    for key, entry in pairs(json_table) do
        local number_key = tonumber(key)
        if number_key ~= nil and math.floor(number_key) == number_key then
            converted[number_key] = convert_keys_to_integers(entry)
        else
            converted[key] = entry
        end
    end
    return converted
end

-- Older versions stored the display mode as a translated string
local function migrate_display_mode(saved_mode)
    if saved_mode == "ps" or saved_mode == "xbox" or saved_mode == "kbm" then return saved_mode end
    if saved_mode == "PlayStation" then return "ps" end
    if saved_mode == "Xbox" then return "xbox" end
    if type(saved_mode) == "string" then return "kbm" end -- "Keyboard/Mouse", "键鼠", "Clavier/Souris"
    return "ps"
end

do
    local ok, saved = pcall(json.load_file, CONFIG_FILENAME)
    if ok and type(saved) == "table" then
        if type(saved.enabled) == "boolean" then
            config.enabled = saved.enabled
        end
        if saved.display_mode ~= nil then
            config.display_mode = migrate_display_mode(saved.display_mode)
        end
        if type(saved.language) == "string" and (saved.language == "auto" or texts[saved.language]) then
            config.language = saved.language
        end
        if type(saved.wps) == "table" then
            local weapon_lags = convert_keys_to_integers(saved.wps)
            for weapon_type, key_lags in pairs(weapon_lags) do
                if config.wps[weapon_type] and type(key_lags) == "table" then
                    for key_index, lag_time in pairs(key_lags) do
                        if valid_key_indices[key_index] and type(lag_time) == "number" then
                            config.wps[weapon_type][key_index] = lag_time
                        end
                    end
                end
            end
        end
    end
end

-- --- Language ---

-- app.LanguageDef.LANGUAGE_APP -> UI language code, resolved by enum name
local app_language_to_code = {}
do
    local names = {
        JAPANESE = "jp", ENGLISH = "en", FRENCH = "fr",
        SIMPLELIFIED_CHINESE = "zh", TRANSITIONAL_CHINESE = "zh",
    }
    local language_type = sdk.find_type_definition("app.LanguageDef.LANGUAGE_APP")
    if language_type then
        for _, field in ipairs(language_type:get_fields()) do
            local code = names[field:get_name()]
            if code and field:is_static() then
                local ok, enum_value = pcall(field.get_data, field, nil)
                if ok and type(enum_value) == "number" then
                    app_language_to_code[enum_value] = code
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

local function game_language_code()
    if not get_text_language_method then return "en" end
    local ok, app_language = pcall(get_text_language_method.call, get_text_language_method, nil)
    if not ok then return "en" end
    return app_language_to_code[app_language] or "en"
end

local function ui_language()
    if config.language == "auto" then return game_language_code() end
    return texts[config.language] and config.language or "en"
end

local function get_text(id)
    local text = texts[ui_language()][id]
    if text == nil then
        text = texts.en[id]
    end
    return text or id
end

-- Weapon names come from the game's own texts; the tables above are only a fallback.
local weapon_name_cache = {}
local get_weapon_type_name_method = nil
local message_get_method = nil
do
    local weapon_util_type = sdk.find_type_definition("app.WeaponUtil")
    get_weapon_type_name_method = weapon_util_type
        and weapon_util_type:get_method("getWeaponTypeName(app.WeaponDef.TYPE)")
    local message_type = sdk.find_type_definition("via.gui.message")
    message_get_method = message_type and message_type:get_method("get(System.Guid, via.Language)")
end

local function weapon_name(weapon_type)
    local language = ui_language()
    local cache_key = language .. weapon_type
    if weapon_name_cache[cache_key] then return weapon_name_cache[cache_key] end
    local name = nil
    if get_weapon_type_name_method and message_get_method then
        local ok, game_name = pcall(function()
            local guid = get_weapon_type_name_method:call(nil, weapon_type)
            return message_get_method:call(nil, guid, VIA_LANGUAGE[language])
        end)
        if ok and type(game_name) == "string" and game_name ~= "" then
            name = game_name
        end
    end
    -- game texts may not be ready yet; retry later
    if not name then return get_text("weapon_" .. weapon_type) end
    weapon_name_cache[cache_key] = name
    return name
end

-- --- Game access ---

local function get_master_player()
    local player_manager = sdk.get_managed_singleton("app.PlayerManager")
    return player_manager and player_manager:getMasterPlayer()
end

local function get_current_weapon_type()
    local player = get_master_player()
    local hunter = player and player:get_Character()
    if not hunter then return nil end
    local weapon_type = hunter:get_WeaponType()
    if weapon_type == nil or weapon_type < 0 or weapon_type >= WEAPON_TYPE_COUNT then return nil end
    return weapon_type
end

local function get_master_command_controller()
    local player = get_master_player()
    if not player then return nil end
    local controller = player:get_Controller()
    local holder = controller and controller:get_ControllerEntityHolder()
    local master = holder and holder:get_Master()
    return master and master:get_CommandController()
end

-- --- Core ---

-- [weapon_type][key_index] = lag time the game itself wrote this session
local game_defaults = {}

local function get_game_default(weapon_type, key_index)
    local captured = game_defaults[weapon_type] and game_defaults[weapon_type][key_index]
    if captured then return captured end
    return (FALLBACK_DEFAULTS[weapon_type] or {})[key_index] or 0.0
end

-- Called right after the game has (re)written the key lag values.
local function on_game_lag_written(command_controller)
    local weapon_type = get_current_weapon_type()
    if not weapon_type then return end
    local input = command_controller:get_MergedVirtualInput()
    if not input then return end

    game_defaults[weapon_type] = game_defaults[weapon_type] or {}
    for _, key_index in ipairs(KEY_ORDER) do
        local key = input:getKey(key_index)
        if key then
            game_defaults[weapon_type][key_index] = key:get_LagTime()
            if config.enabled then
                local lag_time = config.wps[weapon_type][key_index]
                if type(lag_time) == "number" then
                    key:set_LagTime(lag_time)
                end
            end
        end
    end
end

-- Ask the game to rewrite its own values (and let the hook below apply the config).
local refresh_requested = false
local function request_refresh()
    refresh_requested = true
end

re.on_frame(function()
    if not refresh_requested then return end
    refresh_requested = false
    local command_controller = get_master_command_controller()
    if command_controller then
        command_controller:call("systemMergedInputSetting")
    end
end)

local pending_controller = nil
local command_controller_type = sdk.find_type_definition("app.cPlayerCommandController")
local merged_setting_method = command_controller_type
    and command_controller_type:get_method("systemMergedInputSetting")
if merged_setting_method then
    sdk.hook(merged_setting_method, function(args)
        pending_controller = sdk.to_managed_object(args[2])
    end, function(retval)
        local command_controller = pending_controller
        pending_controller = nil
        if not command_controller then return retval end
        local master_controller = get_master_command_controller()
        if master_controller and master_controller:get_address() == command_controller:get_address() then
            local ok, err = pcall(on_game_lag_written, command_controller)
            if not ok then
                log.error("[No KeyLag] " .. tostring(err))
            end
        end
        return retval
    end)
else
    log.error("[No KeyLag] app.cPlayerCommandController.systemMergedInputSetting not found; the mod is inactive.")
end

-- --- User Interface ---

local function key_label(key_index)
    local names = get_text(config.display_mode .. "_key_names")
    local action = get_text("action_names")[key_index] or ("Key " .. key_index)
    local button = type(names) == "table" and names[key_index]
    return button and (action .. " [" .. button .. "]") or action
end

local function draw_combo(label, id, current_option, options, display_names)
    imgui.text(label)
    imgui.same_line()
    imgui.push_item_width(150)
    local current_index = 1
    local combo_names = {}
    for index, option in ipairs(options) do
        combo_names[index] = display_names[index]
        if option == current_option then
            current_index = index
        end
    end
    local changed, new_index = imgui.combo(id, current_index, combo_names)
    imgui.pop_item_width()
    if changed and options[new_index] ~= current_option then return true, options[new_index] end
    return false, current_option
end

local function draw_weapon(weapon_type)
    if not imgui.tree_node(weapon_name(weapon_type) .. "###WNode" .. weapon_type) then return end

    local current_weapon_type = get_current_weapon_type()
    for _, key_index in ipairs(KEY_ORDER) do
        local lag_time = config.wps[weapon_type][key_index]
        local changed, new_lag_time = imgui.drag_float(
            key_label(key_index) .. "##Key" .. key_index .. "W" .. weapon_type,
            lag_time, 0.001, 0, 0.5, "%.4f")
        if changed then
            new_lag_time = math.max(0, math.min(0.5, new_lag_time))
            config.wps[weapon_type][key_index] = new_lag_time
            if config.enabled and weapon_type == current_weapon_type then
                request_refresh()
            end
        end
        imgui.same_line()
        imgui.text(string.format(get_text("default_hint"), get_game_default(weapon_type, key_index)))
    end

    if imgui.button(get_text("reset_button_label") .. "##ResetBtn" .. weapon_type) then
        for _, key_index in ipairs(KEY_ORDER) do
            config.wps[weapon_type][key_index] = get_game_default(weapon_type, key_index)
        end
        if weapon_type == current_weapon_type then
            request_refresh()
        end
    end
    imgui.tree_pop()
end

re.on_draw_ui(function()
    if not imgui.tree_node(get_text("mod_title") .. "###NoKeyLagMain") then return end

    local changed
    changed, config.enabled = imgui.checkbox(
        get_text("enable_mod_label") .. "##NoKeyLagEnable", config.enabled)
    if changed then
        request_refresh()
    end

    local language_names = {}
    for index, code in ipairs(LANGUAGE_CODES) do
        language_names[index] = LANGUAGE_NAMES[code] or get_text("lang_auto")
    end
    changed, config.language = draw_combo(get_text("language_label"), "##NoKeyLagLanguage", config.language,
        LANGUAGE_CODES, language_names)

    local mode_names = {}
    for index, mode in ipairs(DISPLAY_MODES) do
        mode_names[index] = get_text("display_modes")[mode]
    end
    changed, config.display_mode = draw_combo(get_text("display_mode_label"), "##NoKeyLagDisplayMode",
        config.display_mode, DISPLAY_MODES, mode_names)

    imgui.text(get_text("note_line1"))
    imgui.text(get_text("note_line2"))
    imgui.separator()

    if imgui.tree_node(get_text("weapon_settings_label") .. "###NoKeyLagWeapons") then
        for weapon_type = 0, WEAPON_TYPE_COUNT - 1 do
            draw_weapon(weapon_type)
        end
        imgui.tree_pop()
    end
    imgui.tree_pop()
end)

-- --- Configuration Saving ---

re.on_config_save(function()
    local ok, err = pcall(json.dump_file, CONFIG_FILENAME, {
        enabled = config.enabled,
        display_mode = config.display_mode,
        language = config.language,
        wps = config.wps,
    })
    if not ok then
        log.error("[No KeyLag] Failed to save settings: " .. tostring(err))
    end
end)

-- Apply to the current weapon right away (e.g. after "Reset scripts")
request_refresh()

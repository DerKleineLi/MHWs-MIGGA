--[[
Kinsect, Don't Come Back!

How it works:
- The kinsect asks to fly back with Wp10Insect.requestChangeAction(<a recall action>). The
  request is handled on a later frame. The mod intercepts it and, depending on what the hunter
  or the kinsect is doing at that moment, lets it through, cancels it (kinsect hovers) or
  replaces it with the fast jump-slash recall.
- "What is going on" is tracked per thread: the hooked hunter actions and the kinsect action
  update record themselves while they run, and the recall request reads that record.
- Kinsect action IDs are resolved by class name from the kinsect's action list.
--]]

-- --- Constants ---

local CONFIG_FILENAME = "Kinsect_dont_come_back.json"

-- situations, in priority order
local attack_types = {
    "charged_attack",
    "helicopter_start",
    "helicopter_end",
    "aim_attack_start",
    "aim_attack_end",
    "wide_sweep",
    "combo_attacks_end",
}
local speed_types = { "Unchanged", "Skip", "Instant" }
local recall_types = { "Disabled", "Normal", "Instant" }
local colab_types = { "Unchanged", "Always", "onAim", "notMarking", "onAimAndNotMarking", "Never" }

local AUTO_BACK_DISABLED_AT = 199.95
local AUTO_BACK_NEVER = 9999.0
local INSTANT_BACK_TIME = 0.1
local ITEM_KEY = 6 -- app.PlayerKey.PAD index used by the item button (square)

-- kinsect actions whose update decides an "... end" situation, checked in this order
local INSECT_END_BASES = {
    { "app.Wp10InsectAction.cPassBase", "combo_attacks_end" },
    { "app.Wp10InsectAction.cFightTogetherConstBase", "helicopter_end" },
    { "app.Wp10InsectAction.cAimAttack", "aim_attack_end" },
}

-- --- Texts ---

local LANGUAGE_CODES = { "auto", "en", "zh" }

local texts = {
    en = {
        title = "Kinsect, Don't Come Back!",
        language_label = "Language",
        lang_auto = "Auto (game)",
        item_button_recall = "Item Button Recall Kinsect",
        colab_type = "Kinsect Fight Together Timing",
        auto_back_time = "Auto Back Time",
        auto_back_hint = "Default: 3.0; Set to 200.0 to disable auto back",
        is_tripple_up = "Tripple Up Config",
        not_tripple_up = "Not Tripple Up Config",
        charged_attack = "Charged Attack",
        helicopter_start = "Helicopter Start",
        aim_attack_start = "Focus Strike Start",
        aim_attack_end = "Focus Strike End",
        wide_sweep = "Wide Sweep",
        combo_attacks_end = "Ground Colab Attacks End",
        helicopter_end = "Air Colab Attacks End (Including Helicopter End)",
        speed = { Unchanged = "Unchanged", Skip = "Skip", Instant = "Instant" },
        recall = { Disabled = "Disabled", Normal = "Normal", Instant = "Instant" },
        colab = {
            Unchanged = "Unchanged", Always = "Always", onAim = "On aim", notMarking = "Not marking",
            onAimAndNotMarking = "On aim and not marking", Never = "Never",
        },
    },
    zh = {
        title = "猎虫别回来 (Kinsect, Don't Come Back!)",
        language_label = "语言",
        lang_auto = "跟随游戏",
        item_button_recall = "道具键召回猎虫",
        colab_type = "猎虫协同攻击时机",
        auto_back_time = "自动返回时间",
        auto_back_hint = "默认 3.0；设为 200.0 则不自动返回",
        is_tripple_up = "三灯状态",
        not_tripple_up = "非三灯状态",
        charged_attack = "蓄力攻击",
        helicopter_start = "螺旋斩开始",
        aim_attack_start = "集中攻击开始",
        aim_attack_end = "集中攻击结束",
        wide_sweep = "横扫",
        combo_attacks_end = "地面协同攻击结束",
        helicopter_end = "空中协同攻击结束（含螺旋斩结束）",
        speed = { Unchanged = "不变", Skip = "不召回", Instant = "瞬间召回" },
        recall = { Disabled = "关闭", Normal = "普通召回", Instant = "瞬间召回" },
        colab = {
            Unchanged = "不变", Always = "总是", onAim = "瞄准时", notMarking = "未标记时",
            onAimAndNotMarking = "瞄准且未标记时", Never = "从不",
        },
    },
}

-- --- Config ---

local function default_group()
    local group = {}
    for _, attack_type in ipairs(attack_types) do group[attack_type] = 1 end
    return group
end

local config = {
    auto_back_time = 200.0,
    is_tripple_up = default_group(),
    not_tripple_up = default_group(),
    item_button_recall = 1,
    colab_type = 1,
    language = "auto",
}

local function valid_index(value, list)
    return type(value) == "number" and value >= 1 and value <= #list and math.floor(value) == value
end

do
    local saved = json.load_file(CONFIG_FILENAME)
    if type(saved) == "table" then
        if type(saved.auto_back_time) == "number" then
            config.auto_back_time = math.max(0, math.min(200, saved.auto_back_time))
        end
        for _, group in ipairs({ "is_tripple_up", "not_tripple_up" }) do
            if type(saved[group]) == "table" then
                for _, attack_type in ipairs(attack_types) do
                    if valid_index(saved[group][attack_type], speed_types) then
                        config[group][attack_type] = saved[group][attack_type]
                    end
                end
            end
        end
        if valid_index(saved.item_button_recall, recall_types) then config.item_button_recall = saved.item_button_recall end
        if valid_index(saved.colab_type, colab_types) then config.colab_type = saved.colab_type end
        if saved.language == "auto" or texts[saved.language] then config.language = saved.language end
    end
end

-- --- Language ---

local app_language_to_code = {}
do
    local names = { ENGLISH = "en", SIMPLELIFIED_CHINESE = "zh", TRANSITIONAL_CHINESE = "zh" }
    local td = sdk.find_type_definition("app.LanguageDef.LANGUAGE_APP")
    if td then
        for _, field in ipairs(td:get_fields()) do
            local code = names[field:get_name()]
            if code and field:is_static() then
                local ok, value = pcall(field.get_data, field, nil)
                if ok and type(value) == "number" then app_language_to_code[value] = code end
            end
        end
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

-- --- Helpers ---

local ActionIDType = sdk.find_type_definition("ace.ACTION_ID")

local function make_action_id(id)
    local instance = ValueType.new(ActionIDType)
    sdk.set_native_field(instance, ActionIDType, "_Category", id[1])
    sdk.set_native_field(instance, ActionIDType, "_Index", id[2])
    return instance
end

local function is_master(hunter)
    return hunter and hunter:get_IsMaster() and hunter:get_IsUserControl()
end

local function get_master_player()
    local player_manager = sdk.get_managed_singleton("app.PlayerManager")
    return player_manager and player_manager:getMasterPlayer()
end

local function get_kinsect()
    local player = get_master_player()
    local hunter = player and player:get_Character()
    return hunter and hunter:get_Wp10Insect()
end

local function get_aim()
    local player = get_master_player()
    local context_holder = player and player:get_ContextHolder()
    local hunter_context = context_holder and context_holder:get_Hunter()
    local action_arg = hunter_context and hunter_context:get_ActionArg()
    return action_arg and action_arg:get_IsAim()
end

-- --- Kinsect action IDs, resolved by class name ---

local insect_ids = nil
local insect_ids_list_addr = nil
local warned_missing = false

local function resolve_insect_ids(insect)
    local controller = insect:get_ActionController()
    local list = controller and controller:get_field("_ActionList")
    if not list then return nil end
    local addr = list:get_address()
    if insect_ids and insect_ids_list_addr == addr then return insect_ids end

    local ids = { recall = {} }
    for category = 0, list:call("get_Count") - 1 do
        local actions = list:call("get_Item", category)
        if actions then
            for index = 0, actions:get_size() - 1 do
                local action = actions:get_element(index)
                local name = action and action:get_type_definition():get_full_name()
                local key = category .. ":" .. index
                if name == "app.Wp10InsectAction.cBack" then
                    ids.recall[key] = true
                    -- two cBack entries (ordered recall, auto recall) with no static data telling
                    -- them apart (_IsOrder is runtime state); the ordered one comes first
                    if not ids.order_back then ids.order_back = { category, index } end
                elseif name == "app.Wp10InsectAction.cAimBack" then
                    ids.recall[key] = true
                elseif name == "app.Wp10InsectAction.cJumpSlashBack" then
                    ids.recall[key] = true
                    ids.jump_slash_back = { category, index }
                elseif name == "app.Wp10InsectAction.cAirIdle" then
                    ids.air_idle = { category, index }
                end
            end
        end
    end

    if not (ids.order_back and ids.jump_slash_back and ids.air_idle) then
        if not warned_missing then
            log.warn("[Kinsect Don't Come Back] kinsect actions not found; the mod does nothing.")
            warned_missing = true
        end
        return nil
    end
    insect_ids = ids
    insect_ids_list_addr = addr
    return ids
end

-- --- Auto back time ---

local function apply_auto_back_time(insect)
    local param = insect:get_field("_ActionParam")
    if not param then return end
    local target = config.auto_back_time >= AUTO_BACK_DISABLED_AT and AUTO_BACK_NEVER or config.auto_back_time
    local current = param:get_field("_InsectAutoBackTime")
    if type(current) ~= "number" or math.abs(current - target) > 1e-4 then
        param:set_field("_InsectAutoBackTime", target)
    end
end

-- --- Situation tracking (per thread) ---

-- thread id -> situation name (hunter actions) or the updating kinsect action pointer
local context = {}

local function push_context(value)
    local tid = thread.get_id()
    local storage = thread.get_hook_storage()
    storage.tid = tid
    storage.prev = context[tid]
    context[tid] = value
end

local function pop_context()
    local storage = thread.get_hook_storage()
    if storage and storage.tid then
        context[storage.tid] = storage.prev
    end
end

local function track_hunter_action(type_name, method_name, situation)
    local td = sdk.find_type_definition(type_name)
    local method = td and td:get_method(method_name)
    if not method then
        log.warn("[Kinsect Don't Come Back] missing " .. type_name .. "." .. method_name)
        return
    end
    sdk.hook(method, function(args) push_context(situation) end,
        function(retval) pop_context() return retval end)
end

track_hunter_action("app.Wp10Action.cHoldAttackSuper", "doUpdate()", "charged_attack")
track_hunter_action("app.Wp10Action.cBatonUpSlashSuper", "doEnter()", "helicopter_start")
track_hunter_action("app.Wp10Action.cAimAttack", "doEnter()", "aim_attack_start")
track_hunter_action("app.Wp10Action.cBatonSSlash", "doEnter()", "wide_sweep")

sdk.hook(sdk.find_type_definition("app.cWp10InsectActionBase"):get_method("update()"),
    function(args) push_context(args[2]) end,
    function(retval) pop_context() return retval end)

-- kinsect action type -> "... end" situation (false when none)
local insect_situation_cache = {}

local function insect_situation(action)
    local td = action:get_type_definition()
    local name = td:get_full_name()
    local cached = insect_situation_cache[name]
    if cached ~= nil then return cached or nil end

    local bases = {}
    local t = td
    while t and t:get_full_name() ~= "app.cWp10InsectActionBase" do
        bases[t:get_full_name()] = true
        t = t:get_parent_type()
    end
    local situation = false
    for _, entry in ipairs(INSECT_END_BASES) do
        if bases[entry[1]] then situation = entry[2] break end
    end
    insect_situation_cache[name] = situation
    return situation or nil
end

local function current_situation()
    local value = context[thread.get_id()]
    if value == nil then return nil end
    if type(value) == "string" then return value end
    local action = sdk.to_managed_object(value)
    return action and insect_situation(action)
end

local END_SITUATIONS = { combo_attacks_end = true, helicopter_end = true, aim_attack_end = true }

-- --- Core: recall requests ---

local forcing_request = false
local pending_instant_back = false -- a jump-slash recall the mod requested, waiting to start

local function request_insect_action(insect, id)
    forcing_request = true
    pcall(insect.call, insect, "requestChangeAction(ace.ACTION_ID, System.Boolean)", make_action_id(id), true)
    forcing_request = false
end

sdk.hook(sdk.find_type_definition("app.Wp10Insect"):get_method("requestChangeAction(ace.ACTION_ID, System.Boolean)"),
function(args)
    if forcing_request then return end
    local insect = sdk.to_managed_object(args[2])
    if not insect or not is_master(insect:get_Hunter()) then return end

    local ids = resolve_insect_ids(insect)
    if not ids then return end
    apply_auto_back_time(insect)

    local action_id = sdk.to_valuetype(args[3], "ace.ACTION_ID")
    if not action_id then return end
    if not ids.recall[action_id:get_field("_Category") .. ":" .. action_id:get_field("_Index")] then return end

    local situation = current_situation()
    if not situation then return end

    local handling = insect:get_field("_Wp10")
    local group = (handling and handling:get_IsTrippleUp()) and config.is_tripple_up or config.not_tripple_up
    local speed = speed_types[group[situation]]

    if speed == "Skip" then
        if END_SITUATIONS[situation] then
            request_insect_action(insect, ids.air_idle)
        end
        return sdk.PreHookResult.SKIP_ORIGINAL
    elseif speed == "Instant" then
        request_insect_action(insect, ids.jump_slash_back)
        pending_instant_back = true
        return sdk.PreHookResult.SKIP_ORIGINAL
    end
end, nil)

-- the requested jump-slash recall starts on a later frame: shorten it when it does
local JumpSlashBackName = "app.Wp10InsectAction.cJumpSlashBack"

sdk.hook(sdk.find_type_definition("app.cWp10InsectActionBase"):get_method("enter()"),
function(args)
    if not pending_instant_back then return end
    local action = sdk.to_managed_object(args[2])
    if not action or not is_master(action:get_Hunter()) then return end

    pending_instant_back = false -- whatever starts next consumes the pending request
    if action:get_type_definition():get_full_name() == JumpSlashBackName then
        thread.get_hook_storage().instant_action = action
    end
end, function(retval)
    local storage = thread.get_hook_storage()
    local action = storage and storage.instant_action
    if action then
        action._BackTime = INSTANT_BACK_TIME
        storage.instant_action = nil
    end
    return retval
end)

-- --- Item button recall ---

local master_command_controller_addr = nil
local master_player_controller_addr = nil

re.on_frame(function()
    local player = get_master_player()
    local controller = player and player:get_Controller()
    if not controller then
        master_player_controller_addr = nil
        master_command_controller_addr = nil
        return
    end
    local addr = controller:get_address()
    if addr == master_player_controller_addr and master_command_controller_addr then return end

    local holder = controller:get_ControllerEntityHolder()
    local entity = holder and holder:get_Master()
    local command_controller = entity and entity:get_CommandController()
    master_player_controller_addr = addr
    master_command_controller_addr = command_controller and command_controller:get_address()
end)

sdk.hook(sdk.find_type_definition("app.cPlayerCommandController"):get_method("update"),
function(args)
    if config.item_button_recall == 1 or not master_command_controller_addr then return end
    if sdk.to_int64(args[2]) == master_command_controller_addr then
        thread.get_hook_storage().command_controller = args[2]
    end
end, function(retval)
    local storage = thread.get_hook_storage()
    local ptr = storage and storage.command_controller
    if not ptr then return retval end
    storage.command_controller = nil

    local command_controller = sdk.to_managed_object(ptr)
    local input = command_controller and command_controller:get_MergedVirtualInput()
    local key = input and input:getKey(ITEM_KEY)
    if not (key and key:get_OnTrigger()) then return retval end

    local insect = get_kinsect()
    local ids = insect and resolve_insect_ids(insect)
    if not ids then return retval end
    if recall_types[config.item_button_recall] == "Normal" then
        request_insect_action(insect, ids.order_back)
    elseif recall_types[config.item_button_recall] == "Instant" then
        request_insect_action(insect, ids.jump_slash_back)
    end
    return retval
end)

-- --- Fight together timing ---

sdk.hook(sdk.find_type_definition("app.Wp10Action.cWp10BatonAttackBase"):get_method("get_EnableInsectFightTogether()"),
function(args)
    if config.colab_type == 1 then return end
    local this = sdk.to_managed_object(args[2])
    if this and is_master(this:get_Chara()) then
        thread.get_hook_storage().master = true
    end
end, function(retval)
    local storage = thread.get_hook_storage()
    if not (storage and storage.master) then return retval end
    storage.master = nil

    local colab_type = colab_types[config.colab_type]
    if colab_type == "Always" then return sdk.to_ptr(true) end
    if colab_type == "Never" then return sdk.to_ptr(false) end

    local is_aim = get_aim()
    local player = get_master_player()
    local hunter = player and player:get_Character()
    local wp = hunter and hunter:get_WeaponHandling()
    if not wp then return retval end
    local is_marking = wp:isMarkingShellEnable()
    if colab_type == "onAim" and is_aim then return sdk.to_ptr(true) end
    if colab_type == "notMarking" and not is_marking then return sdk.to_ptr(true) end
    if colab_type == "onAimAndNotMarking" and is_aim and not is_marking then return sdk.to_ptr(true) end
    return retval
end)

-- --- UI ---

local function draw_combo(label, id, current_index, display_names)
    local changed, new_index = imgui.combo(label .. "##KDCB" .. id, current_index, display_names)
    if changed and new_index ~= current_index then return true, new_index end
    return false, current_index
end

local function option_names(list, names)
    local out = {}
    for i, key in ipairs(list) do out[i] = names[key] or key end
    return out
end

-- which situations each group shows (the others cannot happen in that state)
local GROUP_ROWS = {
    is_tripple_up = { "charged_attack", "aim_attack_start", "aim_attack_end", "wide_sweep", "combo_attacks_end", "helicopter_end" },
    not_tripple_up = { "helicopter_start", "aim_attack_start", "aim_attack_end", "wide_sweep", "combo_attacks_end", "helicopter_end" },
}

local function draw_group(t, group)
    if not imgui.tree_node(t[group] .. "###KDCB" .. group) then return end
    local names = option_names(speed_types, t.speed)
    for _, situation in ipairs(GROUP_ROWS[group]) do
        local _, value = draw_combo(t[situation], group .. situation, config[group][situation], names)
        config[group][situation] = value
    end
    imgui.tree_pop()
end

re.on_draw_ui(function()
    local t = texts[ui_language()]
    if not imgui.tree_node(t.title .. "###KDCBMain") then return end

    local language_names = { t.lang_auto, "English", "中文" }
    local language_index = 1
    for i, code in ipairs(LANGUAGE_CODES) do if code == config.language then language_index = i end end
    local changed, new_index = draw_combo(t.language_label, "language", language_index, language_names)
    if changed then config.language = LANGUAGE_CODES[new_index] end

    changed, config.item_button_recall = draw_combo(t.item_button_recall, "recall", config.item_button_recall, option_names(recall_types, t.recall))
    changed, config.colab_type = draw_combo(t.colab_type, "colab", config.colab_type, option_names(colab_types, t.colab))

    changed, config.auto_back_time = imgui.drag_float(t.auto_back_time .. "##KDCBautoback", config.auto_back_time, 0.1, 0, 200, "%.2f")
    if changed then
        local insect = get_kinsect()
        if insect then pcall(apply_auto_back_time, insect) end
    end
    imgui.text(t.auto_back_hint)

    draw_group(t, "is_tripple_up")
    draw_group(t, "not_tripple_up")

    imgui.tree_pop()
end)

re.on_config_save(function()
    json.dump_file(CONFIG_FILENAME, config)
end)

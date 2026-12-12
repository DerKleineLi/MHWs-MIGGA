-- cancel: answer the master hunter's cancel checks (which branch may cancel the current action)
-- requires: core
--
-- Every frame the action table asks the hunter, for each branch it reaches, whether the current
-- action may be cancelled into it now: HunterCharacter.checkCancelMotion for the cancel part and
-- checkPreCancelMotion for the pre-input part (a press inside it is kept until the cancel part
-- opens). The question (app.ACTION_CANCEL_INDEX) names the target action and the cancel flag the
-- target is bound to (the ActionToCancelIndexTable of app.motion_track.WpCancelBase and of the
-- weapon's cancel track); a question that gates a whole group of branches names only the flag.
-- The game answers from the current motion's cancel track: flags like _Dodge / _PreDodge,
-- turned into numbered bits by myFlagsToCancelFlags.
--
-- H.on_cancel(callback): callback(question) runs for every question about the master hunter, with
--   question.index    the cancel flag number (see H.cancel_flags)
--   question.pre      true for the pre-input part
--   question.target   class name of the target action, nil for a group gate
--   question.layer    action layer of the target (0 base, 1 sub)
--   question.weapon   true when the question is about the weapon's cancel track (_MotionSequenceID 1,
--              app.HunterDef.CANCEL_MOTION_SEQUENCE.WP). Questions with it false (0, COMMON) are
--              about the common track, e.g. sheathed actions and items, where the same numbers
--              mean other flags: answer weapon flags (H.cancel_flags of a WpNNCancel) only when true.
--   question.allowed  the game's answer
-- callback returns true (open), false (closed) or nil (keep the answer). The answer decides: a
-- flag answered open lets its branch cancel at once, button branches included. With several
-- callbacks the last one that returns a value wins.
-- H.cancel_open(index, pre): the game's own answer for a flag now, without the callbacks.
-- A branch is only asked about when the current action's table reaches it. To open a branch
-- the table never evaluates, that table has to run (call it from a table hook).

local CANCEL_INDEX_TYPE = sdk.find_type_definition("app.ACTION_CANCEL_INDEX")
local ACTION_ID_TYPE = sdk.find_type_definition("ace.ACTION_ID")

-- Cancel flag numbers of a cancel track type, by flag field without the leading "_":
-- H.cancel_flags("app.motion_track.Wp10Cancel") -> { Move = 0, Dodge = 3, JUMP = 25, ... }.
-- Read from the game (each flag alone through myFlagsToCancelFlags on a scratch track), so the
-- numbers follow game updates. Pre-input fields (_PreDodge, _Pre_JUMP) share the number.
local flag_cache = {}

function H.cancel_flags(track_type)
    if flag_cache[track_type] then
        return flag_cache[track_type]
    end
    local flags = {}
    local ok, err = pcall(function()
        local track = sdk.create_instance(track_type, true):add_ref()
        local function bit_array(length)
            local bits = sdk.create_instance("System.Collections.BitArray", true):add_ref()
            bits:call(".ctor(System.Int32)", length)
            return bits
        end
        local cancel = bit_array(track:get_field("MaxFlagNum"))
        local pre = bit_array(track:get_field("MaxFlagNum"))
        track:set_field("_CancelFlags", cancel)
        track:set_field("_PreCancelFlags", pre)
        track:set_field("_GroupCancelFlags", bit_array(track:get_field("MaxGroupNum")))
        track:set_field("_PreGroupCancelFlags", bit_array(track:get_field("MaxGroupNum")))

        local fields = {}
        local track_class = sdk.find_type_definition(track_type)
        while track_class and track_class:get_full_name() ~= "app.motion_track.HunterCancelBase" do
            for _, field in ipairs(track_class:get_fields()) do
                if not field:is_static() and field:get_type():get_full_name() == "System.Boolean" then
                    fields[#fields + 1] = field:get_name()
                end
            end
            track_class = track_class:get_parent_type()
        end
        for _, name in ipairs(fields) do
            for _, other in ipairs(fields) do
                track:set_field(other, false)
            end
            track:set_field(name, true)
            cancel:call("SetAll", false)
            track:call("myFlagsToCancelFlags")
            for i = 0, cancel:call("get_Length") - 1 do
                if cancel:call("Get", i) then
                    local short = name:gsub("^_", "")
                    flags[short] = i
                    break
                end
            end
        end
    end)
    if not ok then
        log.error("[helpers] cancel_flags " .. track_type .. ": " .. tostring(err))
    end
    flag_cache[track_type] = flags
    return flags
end

-- group bit the game's tables use with each flag (0 for move/turn/idle/step up)
local group_bits = nil

local function group_bit(index)
    if not group_bits then
        group_bits = {}
        local base_track = sdk.find_type_definition("app.motion_track.WpCancelBase")
        local table_field = base_track and base_track:get_field("ActionToCancelIndexTable")
        local entries = table_field and table_field:get_data(nil)
        for i = 0, (entries and entries:get_size() or 0) - 1 do
            local entry = entries:get_element(i)
            local flag = entry:get_field("_CancelIndex")
            if group_bits[flag] == nil then
                group_bits[flag] = entry:get_field("_GroupBit")
            end
        end
    end
    return group_bits[index] or 1
end

local callbacks = {}
local asking = false -- our own question is running: the hooks let it through
local answering = false -- the callbacks are running: inside the action table's pass
local answers = {} -- [index .. pre] = the game's answer during this frame's pass
local answers_action = nil -- the action the answers belong to
local hooked = false

local function ask(hunter, index, pre)
    local question = ValueType.new(CANCEL_INDEX_TYPE)
    local id = ValueType.new(ACTION_ID_TYPE)
    id:set_field("_Category", -1)
    id:set_field("_Index", -1)
    question:set_field("_ActionLayer", 0)
    question:set_field("_ActionID", id)
    question:set_field("_CancelIndex", index)
    question:set_field("_GroupBit", group_bit(index))
    question:set_field("_MotionSequenceID", 1)
    asking = true
    local ok, allowed
    if pre then
        ok, allowed = pcall(hunter.call, hunter, "checkPreCancelMotion(app.ACTION_CANCEL_INDEX)", question)
    else
        ok, allowed = pcall(hunter.call, hunter,
            "checkCancelMotion(app.ACTION_CANCEL_INDEX, System.Boolean)", question, false)
    end
    asking = false
    return ok and allowed == true
end

-- Inside the callbacks the answers are kept for the frame: the table asks all its questions in one
-- pass, after the cancel track has set this frame's flags. An action change inside the frame
-- (the old action's pass, then the new action's first pass) drops them: the old action's open
-- flags would otherwise answer for the new one.
function H.cancel_open(index, pre)
    local hunter = H.master_hunter()
    if not hunter then return false end
    if not answering then return ask(hunter, index, pre) end
    local key = index .. (pre and "p" or "c")
    if answers[key] == nil then
        answers[key] = ask(hunter, index, pre)
    end
    return answers[key]
end

local action_lists = {}

local function target_name(hunter, layer, id)
    local category, index = id:get_field("_Category"), id:get_field("_Index")
    if category < 0 then return nil end
    local controller = layer == 1 and hunter:get_SubActionController() or hunter:get_BaseActionController()
    local list = controller and controller:get_field("_ActionList")
    if not list then return nil end
    local names = action_lists[layer]
    if not names or names.addr ~= list:get_address() then
        names = { addr = list:get_address() }
        action_lists[layer] = names
    end
    local key = category .. ":" .. index
    if names[key] == nil then
        local actions = category < list:call("get_Count") and list:call("get_Item", category)
        local action = actions and index < actions:get_size() and actions:get_element(index)
        names[key] = action and action:get_type_definition():get_full_name() or false
    end
    return names[key] or nil
end

local function hook(signature, pre)
    sdk.hook(sdk.find_type_definition("app.HunterCharacter"):get_method(signature),
    function(args)
        if asking or #callbacks == 0 then return end
        local hunter = sdk.to_managed_object(args[2])
        local master = H.master_hunter()
        if not hunter or not master or hunter:get_address() ~= master:get_address() then return end
        thread.get_hook_storage().cancel = { hunter = hunter, question = args[3] }
    end, function(retval)
        local storage = thread.get_hook_storage()
        local call = storage and storage.cancel
        if not call then return retval end
        storage.cancel = nil
        local cancel_index = sdk.to_valuetype(call.question, CANCEL_INDEX_TYPE)
        local layer = cancel_index:get_field("_ActionLayer")
        local current = call.hunter:get_BaseActionController():get_CurrentActionID()
        local action_key = current:get_field("_Category") * 65536 + current:get_field("_Index")
        if action_key ~= answers_action then
            answers = {}
            answers_action = action_key
        end
        local question = {
            index = cancel_index:get_field("_CancelIndex"),
            pre = pre,
            layer = layer,
            weapon = cancel_index:get_field("_MotionSequenceID") == 1,
            target = target_name(call.hunter, layer, cancel_index:get_field("_ActionID")),
            allowed = (sdk.to_int64(retval) & 1) == 1,
        }
        local answer = nil
        answering = true
        for _, callback in ipairs(callbacks) do
            local ok, returned = pcall(callback, question)
            if not ok then
                log.error("[helpers] on_cancel: " .. tostring(returned))
            elseif returned ~= nil then
                answer = returned
            end
        end
        answering = false
        if answer == nil or answer == question.allowed then return retval end
        return sdk.to_ptr(answer and 1 or 0)
    end)
end

local function install()
    if hooked then return end
    hooked = true
    hook("checkCancelMotion(app.ACTION_CANCEL_INDEX, System.Boolean)", false)
    hook("checkPreCancelMotion(app.ACTION_CANCEL_INDEX)", true)
    re.on_application_entry("UpdateMotionFrame", function()
        answers = {}
    end)
end

function H.on_cancel(callback)
    install()
    callbacks[#callbacks + 1] = callback
end

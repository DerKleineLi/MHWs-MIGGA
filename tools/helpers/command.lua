-- command: read, block or inject the master hunter's input commands
-- requires: core

-- Every frame the game turns input into commands (cPlayerCommandController, 133 of them,
-- e.g. 22 = triangle trigger, 24 = circle trigger) and writes three bitsets into the hunter's
-- cPlayerCommandResult; the action table then reads them:
--   normal  the command's input happened
--   cancel  the input happened inside the command's cancel window (what attack branches use)
--   keep    the button is held
-- H.on_commands(callback) runs callback() each frame right after the bitsets are written and
-- before the action table reads them. Inside it, read with H.command(kind, command) and change with
-- H.set_command(kind, command, on): off blocks an input, on injects it (an injected cancel bit is a
-- cancel window that opens exactly when you want).
--
-- Windows come from the current motion's cancel track (e.g. app.motion_track.Wp10Cancel): each
-- command is bound to one flag of it, which has a pre-input part (_Pre_X) and a cancel part (X).
-- A press before the pre-input window is dropped. A press inside it is remembered, and the action
-- changes as soon as the cancel window opens. A press inside the cancel window changes it on the
-- next frame. Each command keeps its own accepted press (pressing it again adds nothing), and
-- accepted presses of different commands do not clear each other: when the windows open the
-- action table takes the one it checks first, whatever the press order (USlash: dodge > triangle
-- > circle, both ways). Some branches (circle from USlash) are registered "by case" by the table's
-- prepare scan and do not show up here: no binding, no accepted press, yet they are pre-input too.
-- H.command_section(command) tells which part is open now, H.command_accepted(command) whether
-- the current action has an accepted press of the command (only for commands bound the normal way).

local KIND_FIELD = {
    normal = "_CommandResultNormal",
    cancel = "_CommandResultCancel",
    keep = "_CommandResultKeep",
}
local callbacks = {}
local current_result = nil -- the master's cPlayerCommandResult, only set while callbacks run
local hooked = false

local function master_result()
    local player = H.master_player()
    local holder = player and player:get_ContextHolder()
    local context = holder and holder:get_Hunter()
    return context and context:get_CommandResult()
end

local function install()
    if hooked then return end
    hooked = true
    sdk.hook(sdk.find_type_definition("app.cPlayerCommandResult")
        :get_method("mergeResult(app.cPlayerCommandController)"), function(args)
        if #callbacks > 0 then
            thread.get_hook_storage().command_result = args[2]
        end
    end, function(retval)
        local storage = thread.get_hook_storage()
        local result_address = storage and storage.command_result
        if not result_address then return retval end
        storage.command_result = nil
        local command_result = master_result()
        if not command_result or command_result:get_address() ~= sdk.to_int64(result_address) then
            return retval
        end
        current_result = command_result
        for _, callback in ipairs(callbacks) do
            local ok, err = pcall(callback)
            if not ok then
                log.error("[helpers] on_commands: " .. tostring(err))
            end
        end
        current_result = nil
        return retval
    end)
end

local function master_command_controller()
    local player = H.master_player()
    local controller = player and player:get_Controller()
    local holder = controller and controller:get_ControllerEntityHolder()
    local entity = holder and holder:get_Master()
    return entity and entity:get_CommandController()
end

-- Command numbers by checker: H.find_commands("1Trigger", 6) -> { 18, 112 } (every command that
-- triggers on button 6, the item button). checker: the part after "app.cPlayerCommandChecker_".
-- button: matched against the checker's _ButtonIndex (nil = any). Cached per command list (its
-- object and size); an empty result is not cached: read right after loading into the game, the
-- list can lack commands it has later (a cached empty result left the item button unseen).
local found = { address = nil, size = nil, results = {} }

function H.find_commands(checker, button)
    local controller = master_command_controller()
    local holder = controller and controller:get_field("_CommandHolder")
    local list = holder and holder:get_field("_CommandList")
    if not list then return {} end
    local size = list:get_size()
    if found.address ~= list:get_address() or found.size ~= size then
        found = { address = list:get_address(), size = size, results = {} }
    end
    local key = checker .. ":" .. tostring(button)
    if found.results[key] then return found.results[key] end

    local type_name = "app.cPlayerCommandChecker_" .. checker
    local commands = {}
    for i = 0, size - 1 do
        local input = list:get_element(i)
        local command_checker = input and input:get_field("_CommandChecker")
        if command_checker and command_checker:get_type_definition():get_full_name() == type_name then
            local ok, index = pcall(command_checker.get_field, command_checker, "_ButtonIndex")
            if button == nil or (ok and index == button) then
                commands[#commands + 1] = i
            end
        end
    end
    if #commands > 0 then
        found.results[key] = commands
    end
    return commands
end

function H.on_commands(callback)
    install()
    callbacks[#callbacks + 1] = callback
end

-- kind: "normal", "cancel" or "keep". Outside on_commands it reads the last frame's result.
function H.command(kind, command)
    local command_result = current_result or master_result()
    local bits = command_result and command_result:get_field(KIND_FIELD[kind])
    return bits ~= nil and bits:call("isOn(System.Int32)", command)
end

-- only inside an on_commands callback
function H.set_command(kind, command, on)
    local bits = current_result and current_result:get_field(KIND_FIELD[kind])
    if not bits then return false end
    bits:call(on and "on(System.Int32)" or "off(System.Int32)", command)
    return true
end

-- The command's window now: "cancel", "pre" (pre-input only), "none" (a press is dropped),
-- or nil when the current action does not bind the command at all.
function H.command_section(command)
    local controller = master_command_controller()
    local hunter = H.master_hunter()
    if not (controller and hunter) then return nil end
    for layer = 0, 1 do
        local bound = controller:call("getCancelIndex", layer, command)
        if bound and bound:call("get_IsValid") then
            local index = bound:get_field("_CancelIndex")
            if hunter:call("checkCancelMotion", index, false) then return "cancel" end
            if hunter:call("checkPreCancelMotion", index) then return "pre" end
            return "none"
        end
    end
    return nil
end

-- The current action already has a press of the command that the game accepted
-- (made inside its pre-input or cancel window). Cleared when the action changes.
function H.command_accepted(command)
    local controller = master_command_controller()
    local holder = controller and controller:get_field("_CommandHolder")
    local list = holder and holder:get_field("_CommandList")
    local input = list and list:get_element(command)
    local input_infos = input and input:get_field("_InputInfo")
    if not input_infos then return false end
    for i = 0, input_infos:get_size() - 1 do
        local input_info = input_infos:get_element(i)
        if input_info and input_info:get_field("_Pushed") then return true end
    end
    return false
end

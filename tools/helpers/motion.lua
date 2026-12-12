-- motion: read the current motion, change it, play a sequence of motions
-- requires: core

local motion_cache = { address = nil, component = nil }

-- a layer (default 0) of the master hunter's via.motion.Motion
function H.motion_layer(layer_index)
    local player = H.master_player()
    local game_object = player and player:get_Object()
    if not game_object then return nil end
    if motion_cache.address ~= game_object:get_address() or not motion_cache.component then
        motion_cache.address = game_object:get_address()
        motion_cache.component = game_object:getComponent(sdk.typeof("via.motion.Motion"))
    end
    return motion_cache.component and motion_cache.component:getLayer(layer_index or 0)
end

-- current motion: bank, id, frame
function H.get_motion()
    local layer = H.motion_layer()
    if not layer then return nil end
    return layer:get_MotionBankID(), layer:get_MotionID(), layer:get_Frame()
end

-- switch to a motion now.
-- blend_frames: interpolation frames; mode: via.motion.InterpolationMode;
-- curve: via.motion.InterpolationCurve
function H.change_motion(bank, id, start_frame, blend_frames, mode, curve)
    local layer = H.motion_layer()
    if not layer then return false end
    layer:call(
        "changeMotion(System.UInt32, System.UInt32, System.Single, System.Single, via.motion.InterpolationMode, via.motion.InterpolationCurve)",
        bank, id, start_frame or 0.0, blend_frames or 0.0, mode or 1, curve or 0)
    return true
end

-- Play a sequence of motions, one after another:
--   H.play_motions({
--       { id = 270, to_frame = 15 },                          -- no start: keep 270 if it is playing
--       { id = 278, start = 5, interp = 20, mode = 2, curve = 1, to_frame = 55 },
--       { id = 261, start = 70 },                             -- no to_frame: last step
--   }, { bank = 20 })
-- Each step plays until its motion reaches to_frame, then the next step starts.
-- interp: blend frames. loop = true: the step restarts its motion (from start, with its interp)
-- when it nears the motion's end, until another motion takes over (loop_margin: frames before
-- the end, default 2).
-- The sequence stops by itself when another motion takes over (the player did something else).
-- options.bank: default bank for the steps (else the current bank)
-- options.after_action: class name or {category, index}; wait until the hunter is in this action
--   before the first step. Use it right after H.change_action, because the new action plays its
--   own motion when it starts (needs the action module).
-- Only one sequence runs at a time; a new one replaces the old one.
-- Returns the sequence: sequence.active tells if it still runs, H.stop_motions() stops it.
local current = nil

function H.stop_motions()
    if current then
        current.active = false
    end
    current = nil
end

local SETTLE_UPDATES = 5 -- updates to wait for a step's motion to show up
local LOOP_SETTLE_UPDATES = 3 -- updates after a loop restart before checking the end again

local function start_step(sequence)
    local step = sequence.steps[sequence.step]
    if step.start ~= nil then
        H.change_motion(step.bank or sequence.bank, step.id, step.start, step.interp, step.mode, step.curve)
    end
    -- the layer may report the old motion for an update or two (after a change, or when called
    -- from an action's doEnter before the action's own motion is applied)
    sequence.seen = false
    sequence.settle = 0
end

function H.play_motions(steps, options)
    options = options or {}
    assert(options.after_action == nil or H.is_action, "after_action needs the action helper")
    H.stop_motions()
    local bank = options.bank or H.get_motion()
    local sequence = {
        steps = steps,
        step = 1,
        bank = bank,
        active = true,
        after_action = options.after_action,
        waited = 0,
        seen = false,
        settle = 0,
    }
    current = sequence
    if not sequence.after_action then
        start_step(sequence)
    end
    return sequence
end

re.on_application_entry("UpdateMotionFrame", function()
    local sequence = current
    if not sequence then return end

    if sequence.after_action then
        sequence.waited = sequence.waited + 1
        if sequence.waited > 30 then -- the action never started
            H.stop_motions()
            return
        end
        if not H.is_action(sequence.after_action) then return end
        sequence.after_action = nil
        start_step(sequence)
        return
    end

    local bank, id, frame = H.get_motion()
    if not bank then return end
    local step = sequence.steps[sequence.step]
    if bank ~= (step.bank or sequence.bank) or id ~= step.id then
        if not sequence.seen and sequence.settle < SETTLE_UPDATES then
            sequence.settle = sequence.settle + 1
            return
        end
        H.stop_motions() -- another motion took over
        return
    end
    sequence.seen = true

    if step.loop then
        if sequence.loop_settle and sequence.loop_settle > 0 then
            sequence.loop_settle = sequence.loop_settle - 1
            return
        end
        local layer = H.motion_layer()
        local end_frame = layer and layer:get_EndFrame() or 0
        if end_frame > 0 and frame >= end_frame - (step.loop_margin or 2) then
            H.change_motion(step.bank or sequence.bank, step.id, step.start or 0,
                step.interp, step.mode, step.curve)
            sequence.loop_settle = LOOP_SETTLE_UPDATES
        end
    elseif step.to_frame and frame >= step.to_frame then
        if sequence.step == #sequence.steps then
            H.stop_motions()
            return
        end
        sequence.step = sequence.step + 1
        start_step(sequence)
    elseif not step.to_frame and sequence.step == #sequence.steps then
        H.stop_motions() -- last step is playing, nothing left to do
    end
end)

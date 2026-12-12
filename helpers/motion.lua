-- motion: read the current motion, change it, play a sequence of motions
-- requires: core

local motion_cache = { addr = nil, component = nil }

-- a layer (default 0) of the master hunter's via.motion.Motion
function H.motion_layer(layer_index)
    local player = H.master_player()
    local object = player and player:get_Object()
    if not object then return nil end
    if motion_cache.addr ~= object:get_address() or not motion_cache.component then
        motion_cache.addr = object:get_address()
        motion_cache.component = object:getComponent(sdk.typeof("via.motion.Motion"))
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
-- interp: blend frames; mode: via.motion.InterpolationMode; curve: via.motion.InterpolationCurve
function H.change_motion(bank, id, start_frame, interp, mode, curve)
    local layer = H.motion_layer()
    if not layer then return false end
    layer:call("changeMotion(System.UInt32, System.UInt32, System.Single, System.Single, via.motion.InterpolationMode, via.motion.InterpolationCurve)",
        bank, id, start_frame or 0.0, interp or 0.0, mode or 1, curve or 0)
    return true
end

-- Play a sequence of motions, one after another:
--   H.play_motions({
--       { id = 270, to_frame = 15 },                          -- no start: keep 270 if it is playing
--       { id = 278, start = 5, interp = 20, mode = 2, curve = 1, to_frame = 55 },
--       { id = 261, start = 70 },                             -- no to_frame: last step
--   }, { bank = 20 })
-- Each step plays until its motion reaches to_frame, then the next step starts.
-- loop = true: the step restarts its motion (from start, with its interp) when it nears the
-- motion's end, until another motion takes over (loop_margin: frames before the end, default 2).
-- The sequence stops by itself when another motion takes over (the player did something else).
-- opts.bank: default bank for the steps (else the current bank)
-- opts.after_action: class name or {category, index}; wait until the hunter is in this action
--   before the first step. Use it right after H.change_action, because the new action plays its
--   own motion when it starts (needs the action module).
-- Only one sequence runs at a time; a new one replaces the old one.
-- Returns the sequence: seq.active tells if it still runs, H.stop_motions() stops it.
local current = nil

function H.stop_motions()
    if current then current.active = false end
    current = nil
end

local SETTLE_UPDATES = 5 -- updates to wait for a step's motion to show up
local LOOP_SETTLE_UPDATES = 3 -- updates after a loop restart before checking the end again

local function start_step(seq)
    local step = seq.steps[seq.step]
    if step.start ~= nil then
        H.change_motion(step.bank or seq.bank, step.id, step.start, step.interp, step.mode, step.curve)
    end
    -- the layer may report the old motion for an update or two (after a change, or when called
    -- from an action's doEnter before the action's own motion is applied)
    seq.seen = false
    seq.settle = 0
end

function H.play_motions(steps, opts)
    opts = opts or {}
    assert(opts.after_action == nil or H.is_action, "after_action needs the action helper")
    H.stop_motions()
    local bank = opts.bank or H.get_motion()
    local seq = { steps = steps, step = 1, bank = bank, active = true,
        after_action = opts.after_action, waited = 0, seen = false, settle = 0 }
    current = seq
    if not seq.after_action then start_step(seq) end
    return seq
end

re.on_application_entry("UpdateMotionFrame", function()
    local seq = current
    if not seq then return end

    if seq.after_action then
        seq.waited = seq.waited + 1
        if seq.waited > 30 then H.stop_motions() return end -- the action never started
        if not H.is_action(seq.after_action) then return end
        seq.after_action = nil
        start_step(seq)
        return
    end

    local bank, id, frame = H.get_motion()
    if not bank then return end
    local step = seq.steps[seq.step]
    if bank ~= (step.bank or seq.bank) or id ~= step.id then
        if not seq.seen and seq.settle < SETTLE_UPDATES then
            seq.settle = seq.settle + 1
            return
        end
        H.stop_motions() -- another motion took over
        return
    end
    seq.seen = true

    if step.loop then
        if seq.loop_settle and seq.loop_settle > 0 then
            seq.loop_settle = seq.loop_settle - 1
            return
        end
        local layer = H.motion_layer()
        local end_frame = layer and layer:get_EndFrame() or 0
        if end_frame > 0 and frame >= end_frame - (step.loop_margin or 2) then
            H.change_motion(step.bank or seq.bank, step.id, step.start or 0, step.interp, step.mode, step.curve)
            seq.loop_settle = LOOP_SETTLE_UPDATES
        end
    elseif step.to_frame and frame >= step.to_frame then
        if seq.step == #seq.steps then H.stop_motions() return end
        seq.step = seq.step + 1
        start_step(seq)
    elseif not step.to_frame and seq.step == #seq.steps then
        H.stop_motions() -- last step is playing, nothing left to do
    end
end)

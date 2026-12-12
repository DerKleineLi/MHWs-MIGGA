# Helpers for action mods

Small Lua modules that mods inline, only the ones they need. Released mods stay single files
with no dependencies.

## Use in a mod

Put a marker block near the top of the mod (after the header comment):

```lua
-- #helpers action, motion
-- #end helpers
```

Then run:

```
python tools/helpers/inline.py                 # every mod in reframework/autorun with a block
python tools/helpers/inline.py X.lua           # one file
python tools/helpers/inline.py --check         # exit 1 if a block is out of date
```

The block is filled with `local H = {}` and the listed modules plus what they require, in
order. Re-run after changing a module. Never edit the generated block, edit `tools/helpers/*.lua`.
Line endings of the mod file are kept.

## Modules

| module | requires | gives |
|---|---|---|
| `core` | | `H.enum(type)`, `H.master_player()`, `H.master_hunter()` |
| `action` | core | `H.get_action()`, `H.is_action(a)`, `H.action_name(c, i)`, `H.find_action(class, layer, nth)`, `H.action_names(layer)`, `H.change_action(a)` |
| `motion` | core | `H.get_motion()`, `H.change_motion(bank, id, start, interp, mode, curve)`, `H.play_motions(steps, opts)`, `H.stop_motions()` |
| `command` | core | `H.on_commands(fn)`, `H.command(kind, cmd)`, `H.set_command(kind, cmd, on)`, `H.find_commands(checker, button)`, `H.command_section(cmd)`, `H.command_accepted(cmd)` |
| `insect` | core | `H.master_insect()`, `H.insect_action()`, `H.insect_action_name(c, i)`, `H.find_insect_action(class)`, `H.change_insect_action(class)` |
| `lang` | core | `H.game_language()`, `H.ui_language(setting, texts)` |
| `cancel` | core | `H.on_cancel(fn)`, `H.cancel_open(flag, pre)`, `H.cancel_flags(track_type)` |
| `movename` | | `H.move_name(class, code)`: official move name of an action class (action guide texts) in a UI language code (nil: the game's), nil if none. Ascendance: the weapon's guide is a data pack loaded on the first call, names are nil until then (a frame or two) |

An action `a` is a class full name (`"app.Wp10Action.cBatonVSlash"`) or `{category, index}`.
Everything works on the master hunter (the local player).

## Recipes

Open a cancel window (answer the action table's cancel checks):

```lua
local F = H.cancel_flags("app.motion_track.Wp10Cancel") -- { Dodge = 3, JUMP = 25, ... }
H.on_cancel(function(q)
    -- jump whenever a ground combo attack could follow
    if q.index == F.JUMP then
        return H.cancel_open(F.JUMP, q.pre) or H.cancel_open(F.ATTACK_00_COMBO, q.pre)
    end
end)
```

`q.target` names the target action (nil for a check that gates a group of branches), so a rule
can also open one action only. Only branches the current action's table reaches are asked
about; for the others the table has to run (see IG_better_cancel.lua).

Change where a branch goes (detect + change action):

```lua
-- USlash -> VSlash becomes USlash -> WSlash
local last = nil
re.on_frame(function()
    local category, index = H.get_action()
    local name = category and H.action_name(category, index)
    if name ~= last and name == "app.Wp10Action.cBatonVSlash" and last == "app.Wp10Action.cBatonUSlash" then
        H.change_action("app.Wp10Action.cBatonWSlash")
    end
    last = name
end)
```

The original target runs for the frame or two until the request is applied; to avoid even
that, block the input that leads to it and request the new action yourself (command module).

Change what an action does (change action + motions):

```lua
H.change_action("app.Wp10Action.cBatonMoveAttack")
H.play_motions({
    { id = 270, start = 0, to_frame = 15 },
    { id = 278, start = 5, interp = 20, mode = 2, curve = 1, to_frame = 55 },
    { id = 261, start = 70 },
}, { bank = 20, after_action = "app.Wp10Action.cBatonMoveAttack" })
```

`after_action` waits until the new action is running: an action plays its own motion when it
starts, which would replace a motion changed earlier. A step without `start` keeps the motion
that is playing (only waits for `to_frame`). The sequence stops by itself when another motion
takes over.

Looping fall (IG Kinsect Slash): `loop = true` restarts the step's motion from `start` (with its
blend) a couple of frames before the motion's end, until another motion takes over (landing):

```lua
H.play_motions({ { id = 190, start = 0, interp = 20, mode = 2, curve = 1, loop = true } }, { bank = 20 })
```

State jump (other action, same motion):

```lua
local bank, id, frame = H.get_motion()
H.change_action("app.Wp10Action.cBatonMoveAttack")
H.play_motions({ { bank = bank, id = id, start = frame } }, { after_action = "app.Wp10Action.cBatonMoveAttack" })
```

Change a branch only for a special input (input intent + the game's own branch):

Do not rebuild the game's pre-input and priority rules. Record the intent when the button is
pressed, and act only when the game itself enters the action you replace; anything else (a dodge
pressed later, another branch, no branch at all) just drops the intent.

```lua
-- back + forward + triangle: the attack triangle leads to becomes a left double stab
local intent = false
local last_action = nil

H.on_commands(function()
    if intent or not H.command("normal", 22) then return end
    local section = H.command_section(22) -- a press before the pre-input window is dropped
    if section == "pre" or section == "cancel" then intent = back_forward_done() end
end)

re.on_application_entry("UpdateMotionFrame", function()
    local category, index = H.get_action()
    local action = category and (category .. ":" .. index)
    if action ~= last_action then last_action, intent = action, false end -- any change drops it
end)

-- in a doEnter hook of the attacks triangle leads to:
--     if intent then H.play_motions(left_double_stab_steps, { bank = 20 }) end
```

`doEnter` runs before the action change is seen by the frame callback, so the intent is still
there when the replaced action starts. IG_better_stab.lua uses this for its hotkey.

Custom cancel window / block an input (command):

```lua
H.on_commands(function()
    -- triangle pressed early in USlash: let it cancel now
    if H.command("normal", 22) and H.is_action("app.Wp10Action.cBatonUSlash") then
        H.set_command("cancel", 22, true)
    end
end)
```

## How the game does it (what the helpers rely on)

- **Actions**: `BaseActionController._ActionList` holds every action object; the class name
  identifies it, so IDs are looked up by name and cached per list object (weapon switch).
  `changeActionRequest` is applied on a following update.
- **Action table**: each weapon's table (`app.WpXX_Export.updateTable`) is compiled code that
  restarts from its root every frame. Its only state is the current action, so "where am I in
  the combo" is the current action ID.
- **Motions**: an action plays its motion when it starts; `changeMotion` on the motion layer
  afterwards replaces it, and the action keeps running until that motion ends.
- **Commands and cancel windows**: on every action change the game binds each command to a
  cancel index (`cPlayerCommandController.setCancelIndexForCommand`). Each frame every command
  computes its bits from the input and the motion's cancel tracks and merges them into
  `cPlayerCommandResult`; the table reads `checkNormalCommand/checkCancelCommand/checkKeepCommand`.
  Setting a bit there changes what the table sees, for every branch. (Overriding
  `HunterCharacter.checkCancelMotion` only reaches the branches that check a cancel index
  directly, like dodge, not attacks.)
- Command numbers are positions in `cPlayerCommandController._CommandHolder._CommandList`
  (133 in total). Known: 22/23 triangle trigger, 24/25 circle trigger, 55/56 triangle/circle held.
- **Pre-input**: the motion's cancel track (`app.motion_track.Wp10Cancel`, `HunterCommonCancel`,
  ...) has each flag twice: `_Pre_X` (pre-input window) and `X` (cancel window), placed per motion.
  `H.command_section(cmd)` reads which one is open for a command (`HunterCharacter.checkPreCancelMotion`
  / `checkCancelMotion` on the command's bound cancel index). Each command keeps its last presses in
  `cPlayerCommandInput._InputInfo`, with the section they were made in (`H.command_accepted`).
- Recorded (IG, triangle; USlash: pre-input from about frame 38, cancel from 76.6; VSlash: 25 / 50):
  - before the pre-input window: `22: normal` only, the press is dropped
  - inside the pre-input window: the press is kept, and the next attack starts on the frame the
    cancel window opens (up to ~38 frames later in USlash)
  - inside the cancel window: the next attack starts on the next frame
  - pressing triangle again adds no new entry
  - triangle then dodge, and dodge then triangle: both stay accepted, both windows open on the same
    frame, dodge wins either way. Circle then triangle, and triangle then circle: triangle wins
    either way. So there is no "last press wins": USlash checks dodge > triangle > circle.
  - while triangle waits (`PushToSuccess` stays on until the action changes), circle's command 24
    (same conflict group G2) no longer succeeds: the first accepted command blocks its group.
  - circle from USlash is pre-input too (pressed at frame 40, derives at 77; pressed at 34: dropped),
    but leaves no binding and no `_InputInfo` entry. On every action change `cPlayerBTableManager`
    runs the action table in PREPARE_ACTION mode to scan which commands the action uses
    (`cPlayerBTableScanInfo`); circle is probably registered "by case" there
    (`registerCommandWithCase`). Not verified yet.
  - every command also has conflict groups (`cRuntimePlayerCommandHolder._ConflictResolve`, G1..G6
    or CONTINUE) and an update order (`_CommandList_Update`): triangle 22 / circle 24 are in G2,
    dodge (8, 27, 49..54) in G1/G4, button + stick variants come before the plain button. They
    decide between commands that succeed on the same frame; no effect across frames was seen.
  - so `normal` = pressed now, `cancel` = pressed now and the window is open. A derivation change
    that depends on input should decide on an accepted press and use it when the action changes.
- Inside an `on_commands` callback, the frame after a button is released read action 0/0 and
  motion 0 once; check `H.get_action()` for nil/0 there, or decide outside the callback.

## Rules for writing helpers

- One module per file, first line `-- name: description`, second line `-- requires: a, b`.
- Define everything on `H`; module locals stay local (each module is wrapped in `do ... end`).
- Keep them small. Hooks are installed on first use, check the master first and return early.
- Errors in callbacks are caught and logged with `[helpers]`.

## Testing

A file with a marker block can be loaded through the bridge (`ref exec -File`). A hook
installed during an exec only fires from the next frame on.

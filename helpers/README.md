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
| `action` | core | `H.get_action()`, `H.is_action(a)`, `H.action_name(c, i)`, `H.find_action(class, layer, nth)`, `H.change_action(a)` |
| `motion` | core | `H.get_motion()`, `H.change_motion(bank, id, start, interp, mode, curve)`, `H.play_motions(steps, opts)`, `H.stop_motions()` |
| `command` | core | `H.on_commands(fn)`, `H.command(kind, cmd)`, `H.set_command(kind, cmd, on)` |
| `lang` | core | `H.game_language()`, `H.ui_language(setting, texts)` |

An action `a` is a class full name (`"app.Wp10Action.cBatonVSlash"`) or `{category, index}`.
Everything works on the master hunter (the local player).

## Recipes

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

State jump (other action, same motion):

```lua
local bank, id, frame = H.get_motion()
H.change_action("app.Wp10Action.cBatonMoveAttack")
H.play_motions({ { bank = bank, id = id, start = frame } }, { after_action = "app.Wp10Action.cBatonMoveAttack" })
```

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
- Recorded on the press frame (IG, USlash):
  - in idle: `22: normal + cancel`, `23: normal`, `55: normal + keep`
  - in USlash before its window: `22: normal` only, and nothing happens
  - in USlash inside its window: `22: normal + cancel`, and the next attack starts
  - so `normal` = pressed now, `cancel` = pressed now and the window is open. Pressing early
    is not buffered here: those presses are lost.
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

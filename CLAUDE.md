# MHWs-MIGGA — dev notes (dev branch only)

REFramework Lua mods for Monster Hunter Wilds. Each `reframework/autorun/*.lua` is an independent mod,
released separately on Nexus (profile: Actri) and managed as its own Fluffy Mod Manager entry.

## Git rules
- `main` = released mods and nothing else: only `reframework/` (autorun + data presets), so the GitHub zip
  unpacks straight into the game folder. No README, no tools, no .md files on `main`.
- `dev` = work branch: the mods plus `tools/` and the .md files (this file, `tools/helpers/README.md`).
  Other local branches are fine. **Never push** unless the user asks; commit only when the user says so.
- Still excluded via `.git/info/exclude` (not .gitignore): `/tools/probes/`, `/.claude/`, `/.mcp.json`.
- Release (only when the user asks): copy `reframework/` from `dev` to `main` as one commit, never merge
  `dev` into `main` (that would bring tools and .md files):
  `git checkout main` → `git rm -rq reframework` → `git checkout dev -- reframework` → commit → `git checkout dev`.
  Switching to `main` removes `tools/` and `CLAUDE.md` from the working tree until you switch back.
- `tools/` was its own repo until 2026-12-12; its history is merged into `dev` (paths before that are
  without the `tools/` prefix). Backup of its old `.git`: `C:\Games\MHWs-MIGGA_tools_git_backup`.

## Paths
- Main game: `C:\Program Files (x86)\Steam\steamapps\common\MonsterHunterWilds` (REFramework managed by Fluffy entry `reframework`)
- DLC beta: `C:\Program Files (x86)\Steam\steamapps\common\MonsterHunterWildsBetatest` (manual install, no Fluffy)
- Fluffy: `C:\Games\Fluffy Manager\Games\MonsterHunterWilds` — `installed.ini` = which entries are enabled + their files.
  **Only read installed.ini, never write it.** Toggling entries is done in the Fluffy GUI (by the user).
- REFramework log: `<game>\re2_framework_log.txt` (previous run: `re2_framework_log.prev.txt`)
- REFramework config: `<game>\re2_fw_config.txt` (`ScriptRunner_LogToDisk=true` is needed for Lua callback errors to reach the log)
- re-engine-mcp: `C:\Games\re-engine-mcp` (C# WebAPI plugin in `<game>\reframework\plugins\source`, HTTP on localhost:8899)
- Old REFramework backup: `C:\Games\REF_backup\`

## tools/ref (PowerShell; `tools\ref.cmd <cmd>`; add `-Game beta` for the DLC beta)
- `status` — process, REF build, bridge heartbeat, each mod: Fluffy ON/off + game file vs repo
- `exec "<lua>"` / `exec -File x.lua` / `exec -Fresh` — run Lua in the game via the bridge; expressions return values.
  Helpers inside: `print`, `T(type)`, `S(singleton)`, `dump(obj, filter)`, `methods(obj|td, filter)`, `session` (persists).
  Quoting from PowerShell: wrap in single quotes, escape inner double quotes as `\"`; for anything longer use `-File`.
  Multi-line code passed inline through `ref.cmd` is cut at the first newline (cmd limitation) — use `-File` or `tools\ref.ps1`.
- `repl` — interactive console (for the user)
- `log [-Tail n] [-Follow] [-Errors] [-Lua] [-Grep re]`
- `sync <mod-id|-All> [-Force]` — repo → Fluffy `Mods\<entry>\` → game (only if the entry is ON; presets only if missing)
- `api <endpoint> [k=v ...] [-Body json]` — re-engine-mcp WebAPI over HTTP (same as the MCP tools; endpoint list: C:\Games\re-engine-mcp\reframework\plugins\source\WebAPI\HTTP_API.md)
- `diff`, `install-bridge`, `launch`, `stop`, `restart`
- Mod ↔ Fluffy entry mapping: `tools/mods.json`

## tools/helpers (shared Lua helpers, inlined per mod)
- Mods ask for modules with `-- #helpers a, b` ... `-- #end helpers`; `python tools/helpers/inline.py` fills the block
  (only the listed modules + their requires). Edit `tools/helpers/*.lua`, never the generated block. See `tools/helpers/README.md`.

## Code style (checked by `python tools/lua_check.py audit`)
- One statement per line; the only one-line form is a guard `if <cond> then return/break end`.
- Names say what they hold, in full words: no single letters (except `_`, `H`, x/y/z, numeric-for `i`/`j`),
  no letter+digit, no vague words (data, value, result, object...), no abbreviations (cmd, td, wp, fn...).
- Lines up to 110 characters (a long string literal may run over; never split a string into `..` parts).
- File header: one `--[[ title / description / How it works --]]` block at the top; sections `-- --- Title ---`.
- Cleanups must not change behavior: `python tools/lua_check.py same <file>` compiles HEAD and the working
  file in the running game and compares bytecode without debug info (renamed internal fields show as constants).
- Never rename JSON config/preset keys, globals shared between mods, or the helper API.

## Dev loop
1. Edit `reframework/autorun/<mod>.lua` in the repo.
2. `tools\ref.cmd sync <mod-id>`.
3. Reload scripts in-game: REFramework menu (Insert) → ScriptRunner → Reset scripts. **No Lua/API way to trigger this; ask the user.**
4. Probe with `ref exec`, check `ref log -Errors`.
- A brand-new file in a mod must be registered by reinstalling that entry in Fluffy (off → on); `sync` warns about it.
- Noise in the log at startup (`Scan.cpp ... Failed to find function start`, `IntegrityCheckBypass ... DD2`) is normal.

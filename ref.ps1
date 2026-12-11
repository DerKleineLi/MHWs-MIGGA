<#
.SYNOPSIS
  ref - REFramework dev helper for MHWs-MIGGA (local only, never committed).

.DESCRIPTION
  ref status                      game / REFramework / bridge / mod state
  ref exec "<lua>"                run Lua inside the game, print output (expression results are returned)
  ref exec -File x.lua            run a Lua file
  ref repl                        interactive Lua console (:q quit, :fresh reset session, :file <path>)
  ref log [-Tail 50] [-Follow] [-Errors] [-Grep <regex>] [-Lua]
  ref install-bridge              copy tools/dev_bridge/_dev_bridge.lua into the game's autorun
  ref sync [<mod> ...] [-All] [-Force]
                                  repo -> Fluffy Mods\<entry> -> game (only if the entry is enabled in Fluffy)
                                  presets are copied only if missing (-Force overwrites)
  ref diff                        compare repo / Fluffy source / game for every mod
  ref api <endpoint> [k=v ...] [-Body json]   call the re-engine-mcp WebAPI (localhost:8899), e.g. ref api search query=Wp10 limit=5
  ref launch | stop | restart     start / close (gracefully; -Force kills after 20 s) the game

  Common: -Game main|beta  (default from tools/ref.config.json)
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)][string]$Command = "help",
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Rest,
    [string]$Game,
    [string]$File,
    [int]$Timeout = 15,
    [switch]$Fresh,
    [switch]$Raw,
    [int]$Tail = 60,
    [switch]$Follow,
    [switch]$Errors,
    [switch]$Lua,
    [string]$Grep,
    [switch]$All,
    [switch]$Force,
    [string]$Body
)

$ErrorActionPreference = "Stop"
$ToolsDir = $PSScriptRoot
$RepoDir = Split-Path $ToolsDir -Parent
$Config = Get-Content (Join-Path $ToolsDir "ref.config.json") -Raw | ConvertFrom-Json
if (-not $Game) { $Game = $Config.default_game }
$GameCfg = $Config.games.$Game
if (-not $GameCfg) { throw "unknown game '$Game' (see tools/ref.config.json)" }
$GameDir = $GameCfg.path
$DataDir = Join-Path $GameDir "reframework\data"
$BridgeDir = Join-Path $DataDir "_dev_bridge"
$LogFile = Join-Path $GameDir "re2_framework_log.txt"
$Utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-Color($text, $color) { Write-Host $text -ForegroundColor $color }

function Get-GameProcess {
    $exeName = if ($GameCfg.exe) { $GameCfg.exe } else { "MonsterHunterWilds" }
    $exe = Join-Path $GameDir "$exeName.exe"
    Get-Process $exeName -ErrorAction SilentlyContinue | Where-Object {
        try { $_.Path -eq $exe } catch { $false }
    } | Select-Object -First 1
}

function Get-Heartbeat {
    $hb = Join-Path $BridgeDir "heartbeat.json"
    if (-not (Test-Path $hb)) { return $null }
    try {
        $j = Get-Content $hb -Raw | ConvertFrom-Json
        $age = [int]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [int64]$j.time)
        $j | Add-Member -NotePropertyName age -NotePropertyValue $age -Force
        return $j
    } catch { return $null }
}

function Assert-BridgeAlive {
    if (-not (Get-GameProcess)) { throw "game ($Game) is not running" }
    $hb = Get-Heartbeat
    if (-not $hb -or $hb.age -gt 10) {
        throw "bridge not responding (no fresh heartbeat). Is _dev_bridge.lua installed (ref install-bridge) and scripts loaded?"
    }
}

# ── Lua execution ─────────────────────────────────────────────────────────────

function Invoke-Lua([string]$source, [switch]$fresh) {
    Assert-BridgeAlive
    $id = [Guid]::NewGuid().ToString("N").Substring(0, 12)
    $header = "-- id: $id`n"
    if ($fresh) { $header += "-- fresh`n" }
    $tmp = Join-Path $BridgeDir "in.tmp"
    $in = Join-Path $BridgeDir "in.lua"
    $out = Join-Path $BridgeDir "out_$id.json"
    [IO.File]::WriteAllText($tmp, $header + $source, $Utf8)
    Move-Item -Force $tmp $in
    $deadline = (Get-Date).AddSeconds($Timeout)
    while (-not (Test-Path $out)) {
        if ((Get-Date) -gt $deadline) { throw "timeout after $Timeout s waiting for $out (game paused / in a loading screen?)" }
        Start-Sleep -Milliseconds 50
    }
    $text = $null
    for ($i = 0; $i -lt 20; $i++) {
        try { $text = [IO.File]::ReadAllText($out, $Utf8); if ($text) { break } } catch { }
        Start-Sleep -Milliseconds 50
    }
    Remove-Item $out -ErrorAction SilentlyContinue
    return ($text | ConvertFrom-Json)
}

function Show-LuaResult($r) {
    if ($Raw) { $r | ConvertTo-Json -Depth 5; return }
    foreach ($line in $r.output) { Write-Host $line }
    if ($r.ok) {
        if ($null -ne $r.result) { Write-Color "=> $($r.result)" Cyan }
        Write-Color "($($r.elapsed_ms) ms)" DarkGray
    } else {
        Write-Color $r.error Red
    }
}

# ── Fluffy helpers (read-only on Fluffy's state) ─────────────────────────────

function Get-FluffyInstalled {
    $result = @{}
    if (-not $GameCfg.fluffy) { return $result }
    $ini = Join-Path $GameCfg.fluffy "installed.ini"
    if (-not (Test-Path $ini)) { return $result }
    $cur = $null
    foreach ($line in Get-Content $ini) {
        if ($line -match '^\[(.*)\]$') { $cur = @{ section = $Matches[1]; name = $Matches[1]; files = @() }; $result[$Matches[1]] = $cur; continue }
        if (-not $cur) { continue }
        if ($line -match '^ModName=(.*)$') { $cur.name = $Matches[1] }
        elseif ($line -match '^file=(.*)$') { $cur.files += ($Matches[1] -replace '\\', '/').ToLower() }
    }
    $byName = @{}
    foreach ($v in $result.Values) { $byName[$v.name] = $v }
    return $byName
}

function Get-Mods { (Get-Content (Join-Path $ToolsDir "mods.json") -Raw | ConvertFrom-Json).mods }

function Resolve-Mods([string[]]$names) {
    $mods = Get-Mods
    if ($All -or -not $names) {
        if (-not $All) { throw "name a mod (id or Fluffy name) or pass -All. ids: $(($mods | ForEach-Object id) -join ', ')" }
        return $mods
    }
    foreach ($n in $names) {
        $m = $mods | Where-Object { $_.id -ieq $n -or $_.fluffy -ieq $n }
        if (-not $m) { throw "unknown mod '$n'. ids: $(($mods | ForEach-Object id) -join ', ')" }
        $m
    }
}

function Test-SameContent($a, $b) {
    if (-not (Test-Path $a) -or -not (Test-Path $b)) { return $false }
    # compare ignoring CRLF/LF differences
    $x = [IO.File]::ReadAllText($a) -replace "`r`n", "`n"
    $y = [IO.File]::ReadAllText($b) -replace "`r`n", "`n"
    return $x -ceq $y
}

function Copy-File($src, $dst) {
    $d = Split-Path $dst -Parent
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null }
    Copy-Item -Force $src $dst
}

# ── commands ─────────────────────────────────────────────────────────────────

switch ($Command.ToLower()) {

    "status" {
        Write-Color "game: $Game  ($GameDir)" White
        $p = Get-GameProcess
        if ($p) { Write-Color "  process: running (pid $($p.Id), started $($p.StartTime))" Green } else { Write-Color "  process: not running" Yellow }
        $dll = Join-Path $GameDir "dinput8.dll"
        if (Test-Path $dll) { Write-Host "  dinput8.dll: $((Get-Item $dll).LastWriteTime)  sha1 $((Get-FileHash $dll -Algorithm SHA1).Hash.Substring(0,10))" } else { Write-Color "  dinput8.dll: MISSING (REFramework not installed)" Red }
        if (Test-Path $LogFile) {
            $head = Get-Content $LogFile -TotalCount 12
            $tag = ($head | Select-String 'Tag: (.*)').Matches | ForEach-Object { $_.Groups[1].Value }
            $commits = ($head | Select-String 'Total commits: (.*)').Matches | ForEach-Object { $_.Groups[1].Value }
            $build = ($head | Select-String 'Build date: (.*)').Matches | ForEach-Object { $_.Groups[1].Value }
            Write-Host "  log: $((Get-Item $LogFile).LastWriteTime)  REF tag $tag, total commits $commits, build $build"
        }
        $bridge = Join-Path $GameDir "reframework\autorun\_dev_bridge.lua"
        if (Test-Path $bridge) {
            $same = Test-SameContent $bridge (Join-Path $ToolsDir "dev_bridge\_dev_bridge.lua")
            Write-Host "  bridge: installed$(if (-not $same) { ' (OUTDATED - run ref install-bridge)' })"
        } else { Write-Color "  bridge: not installed (ref install-bridge)" Yellow }
        $hb = Get-Heartbeat
        if ($hb) {
            $c = if ($hb.age -le 10) { "Green" } else { "DarkGray" }
            Write-Color "  heartbeat: $($hb.age)s ago, frame $($hb.frame), REF $($hb.tag) +$($hb.commit_count)" $c
        }
        if ($GameCfg.fluffy) {
            $inst = Get-FluffyInstalled
            Write-Host "  mods (Fluffy entry: enabled? / game file vs repo):"
            foreach ($m in Get-Mods) {
                $on = $inst.ContainsKey($m.fluffy)
                $state = foreach ($f in $m.files) { if (Test-SameContent (Join-Path $RepoDir $f) (Join-Path $GameDir $f)) { "same" } elseif (Test-Path (Join-Path $GameDir $f)) { "DIFF" } else { "absent" } }
                $line = "    {0,-30} {1,-8} {2}" -f $m.fluffy, $(if ($on) { "ON" } else { "off" }), ($state -join ",")
                Write-Color $line $(if (-not $on) { "DarkGray" } elseif ($state -contains "DIFF") { "Yellow" } else { "Gray" })
            }
        }
    }

    "exec" {
        if ($File) { $src = [IO.File]::ReadAllText((Resolve-Path $File)) }
        elseif ($Rest) { $src = $Rest -join " " }
        else { $src = [Console]::In.ReadToEnd() }
        $r = Invoke-Lua $src -fresh:$Fresh
        Show-LuaResult $r
        if (-not $r.ok) { exit 1 }
    }

    "repl" {
        Write-Color "Lua REPL on $Game. :q quit, :fresh reset session, :file <path>. End a line with \ to continue." DarkGray
        $fresh = $false
        while ($true) {
            $buf = ""
            $prompt = "lua> "
            while ($true) {
                Write-Host -NoNewline $prompt -ForegroundColor Green
                $line = [Console]::ReadLine()
                if ($null -eq $line) { exit 0 }
                if ($line.EndsWith("\")) { $buf += $line.Substring(0, $line.Length - 1) + "`n"; $prompt = "...> "; continue }
                $buf += $line; break
            }
            $t = $buf.Trim()
            if ($t -eq "") { continue }
            if ($t -eq ":q") { break }
            if ($t -eq ":fresh") { $fresh = $true; Write-Color "(session will be reset on next exec)" DarkGray; continue }
            if ($t.StartsWith(":file ")) { $buf = [IO.File]::ReadAllText((Resolve-Path $t.Substring(6).Trim())) }
            try { Show-LuaResult (Invoke-Lua $buf -fresh:$fresh); $fresh = $false } catch { Write-Color $_.Exception.Message Red }
        }
    }

    "log" {
        if (-not (Test-Path $LogFile)) { throw "no log at $LogFile" }
        $pattern = $null
        if ($Errors) { $pattern = '\[(error|critical|warn|warning)\]|error|exception|attempt to|stack traceback' }
        if ($Lua) { $pattern = '\[(lua|Lua)|\.lua|dev_bridge|ScriptRunner' }
        if ($Grep) { $pattern = $Grep }
        $filter = { param($l) if (-not $pattern -or $l -match $pattern) { $l } }
        $color = { param($l)
            if ($l -match '\[(error|critical)\]') { Write-Color $l Red }
            elseif ($l -match '\[(warn|warning)\]') { Write-Color $l Yellow }
            else { Write-Host $l } }
        if ($Follow) {
            Get-Content $LogFile -Tail $Tail -Wait | ForEach-Object { $x = & $filter $_; if ($x) { & $color $x } }
        } else {
            $lines = Get-Content $LogFile
            if ($pattern) { $lines = $lines | Where-Object { $_ -match $pattern } }
            $lines | Select-Object -Last $Tail | ForEach-Object { & $color $_ }
        }
    }

    "install-bridge" {
        $dst = Join-Path $GameDir "reframework\autorun\_dev_bridge.lua"
        Copy-File (Join-Path $ToolsDir "dev_bridge\_dev_bridge.lua") $dst
        if (-not (Test-Path $BridgeDir)) { New-Item -ItemType Directory -Force $BridgeDir | Out-Null }
        Write-Color "installed $dst" Green
        if (Get-GameProcess) { Write-Color "game is running: reload scripts in-game (REFramework menu > ScriptRunner > Reset scripts)" Yellow }
    }

    "sync" {
        $inst = Get-FluffyInstalled
        foreach ($m in Resolve-Mods $Rest) {
            Write-Color "== $($m.id)  [$($m.fluffy)]" White
            $entry = $null
            if ($GameCfg.fluffy) { $entry = $inst[$m.fluffy] }
            foreach ($f in $m.files) {
                $src = Join-Path $RepoDir $f
                if (-not (Test-Path $src)) { Write-Color "  missing in repo: $f" Red; continue }
                if ($GameCfg.fluffy) {
                    $fluffyDst = Join-Path $GameCfg.fluffy "Mods\$($m.fluffy)\$f"
                    if (Test-SameContent $src $fluffyDst) { Write-Host "  fluffy src  up to date: $f" }
                    else { Copy-File $src $fluffyDst; Write-Color "  fluffy src  updated:    $f" Green }
                    if (-not $entry) { Write-Color "  entry is OFF in Fluffy -> not copied to game (enable it in Fluffy)" DarkGray; continue }
                    if ($entry.files -notcontains $f.ToLower()) {
                        Write-Color "  NEW file not registered by Fluffy -> reinstall '$($m.fluffy)' in Fluffy (off, then on)" Yellow; continue
                    }
                }
                $gameDst = Join-Path $GameDir $f
                if (Test-SameContent $src $gameDst) { Write-Host "  game        up to date: $f" }
                else { Copy-File $src $gameDst; Write-Color "  game        updated:    $f" Green }
            }
            foreach ($f in $m.presets) {
                $src = Join-Path $RepoDir $f; $dst = Join-Path $GameDir $f
                if (-not (Test-Path $dst)) { Copy-File $src $dst; Write-Color "  preset      added:      $f" Green }
                elseif ($Force -and -not (Test-SameContent $src $dst)) { Copy-File $src $dst; Write-Color "  preset      overwritten: $f" Yellow }
                elseif (-not (Test-SameContent $src $dst)) { Write-Color "  preset      differs (kept game version, -Force to overwrite): $f" DarkYellow }
            }
        }
        if (Get-GameProcess) { Write-Color "game is running: reload scripts in-game to pick up changes" Yellow }
    }

    "diff" {
        $inst = Get-FluffyInstalled
        foreach ($m in Get-Mods) {
            foreach ($f in @($m.files) + @($m.presets) | Where-Object { $_ }) {
                $r = Join-Path $RepoDir $f; $g = Join-Path $GameDir $f
                $fl = if ($GameCfg.fluffy -and ($m.files -contains $f)) { Join-Path $GameCfg.fluffy "Mods\$($m.fluffy)\$f" } else { $null }
                $sg = if (Test-Path $g) { if (Test-SameContent $r $g) { "=" } else { "DIFF" } } else { "absent" }
                $sf = if ($fl) { if (Test-Path $fl) { if (Test-SameContent $r $fl) { "=" } else { "DIFF" } } else { "absent" } } else { "-" }
                $c = if ($sg -eq "DIFF" -or $sf -eq "DIFF") { "Yellow" } else { "Gray" }
                Write-Color ("{0,-58} fluffy:{1,-7} game:{2}" -f $f, $sf, $sg) $c
            }
        }
    }

    "api" {
        # ref api search query=Wp10Action limit=5      -> GET /api/explorer/search?...
        # ref api /api/player                          -> GET as-is
        # ref api chain -Body '{...}'                  -> POST /api/explorer/chain
        if (-not $Rest) { throw "usage: ref api <endpoint|/path> [k=v ...] [-Body json]" }
        $ep = $Rest[0]
        $path = if ($ep.StartsWith("/")) { $ep } else { "/api/explorer/$ep" }
        $q = @($Rest | Select-Object -Skip 1 | ForEach-Object { $k, $v = $_ -split '=', 2; "$k=$([Uri]::EscapeDataString($v))" }) -join "&"
        $url = "http://localhost:8899$path$(if ($q) { "?$q" })"
        try {
            if ($Body) { $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $url -Body $Body -ContentType "application/json" -TimeoutSec $Timeout }
            else { $r = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec $Timeout }
            $r.Content
        } catch {
            if ($_.Exception.Response) { (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } else { throw "WebAPI not reachable at localhost:8899 (main game running with the C# plugin?): $($_.Exception.Message)" }
            exit 1
        }
    }

    { $_ -in "launch", "stop", "restart" } {
        if ($_ -in "stop", "restart") {
            $p = Get-GameProcess
            if ($p) {
                Write-Host "closing $Game (pid $($p.Id))..."
                [void]$p.CloseMainWindow()
                if (-not $p.WaitForExit(20000)) {
                    if ($Force) { Stop-Process -Id $p.Id -Force; Write-Color "killed" Yellow }
                    else { throw "game did not exit within 20 s (a dialog may be open). Use -Force to kill it." }
                }
                Write-Color "stopped" Green
                Start-Sleep -Seconds 3
            } else { Write-Host "$Game not running" }
        }
        if ($_ -in "launch", "restart") {
            if (Get-GameProcess) { Write-Color "already running" Yellow; break }
            Start-Process "steam://rungameid/$($GameCfg.steam_appid)"
            Write-Color "launch requested via Steam (appid $($GameCfg.steam_appid))" Green
        }
    }

    default {
        Get-Help $PSCommandPath -Detailed | Out-String | Write-Host
    }
}

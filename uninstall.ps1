# Elara one-line uninstaller (Windows PowerShell 5.1 or newer, no admin needed).
#   irm https://raw.githubusercontent.com/eyeball18/elara-releases/main/uninstall.ps1 | iex
# Removes what install.ps1 put on this PC: Elara's AI connections, the Start Menu shortcut and the Elara folder.
# It never deletes your vault folders (your notes) and never touches anything outside the Elara folder except
# the Elara entries in the AI apps' config files and the Start Menu shortcut. It never kills a process.
#
# Piping to iex cannot pass flags. The one "Remove Elara? (y/N)" question is asked on the console, so just answer it.
# To skip the question (or to preview with -WhatIf):
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/eyeball18/elara-releases/main/uninstall.ps1))) -Yes
# With no console (a pipe, a scheduled task) and no -Yes it refuses; ELARA_UNINSTALL_YES=1 counts as -Yes.
# It runs the installed Elara.exe --elara-reset first (disconnects every AI app, forgets the vaults, removes Elara's settings under ~/.ekv
# and its app profile). Your vault folders are kept unless you answer y to "Also delete these vault folders and their notes?" or pass -DeleteVaults.
#
# -Keep: only the program goes. The list of your vaults, who may use them, the plugins (under ~/.ekv) and what you set in Elara stay, so a later install has all of it again.
#
# -Window <process id>: Settings > About > Remove in Elara starts this hidden (main/removeElara.ts), before it moves a vault or closes. Every check that can be made then comes first, and
# the line "ready" in the file -Log says so ("no: <why>" that it ends here). Then it waits for one word of the window in that file: "stop", or "go <n>" (n vaults are in the Recycle Bin) and
# for the window to close. It never deletes a vault and stops wherever somebody at a console would have to look. It says the end in a message box, and one with a Retry button where something
# stands in the way: Elara's window may be gone by then, with no button left to press. (-TellFile <file>: there instead, for the tests; Retry is a file <file>.retry.)
param(
  [string]$Base,
  [switch]$WhatIf,
  [switch]$Yes,
  [switch]$DeleteVaults,
  [switch]$Keep,
  [int]$Window,
  [string]$Log,
  [int]$WaitSeconds = 60,
  [string]$TellFile
)

# The whole body runs in a script block scope, so under `irm | iex` no preference, function or variable stays in the caller's session.
& {
  $ErrorActionPreference = "Stop"
  $failed = $false
  $ready = $false # behind a window: every check made before it closes has passed
  $why = ""       # and why not, for the window to say
  $inBin = ""     # where the vaults are that the window moved
  if ($Window -and -not $Log) { $Log = Join-Path ([IO.Path]::GetTempPath()) "elara-remove.txt" }

  function Say([string]$m) { if ($Window) { try { [IO.File]::AppendAllText($Log, "$m`r`n") } catch { } } else { Write-Host $m } }

  # Elara's line in Windows' list of installed apps (main/update/installedEntry.ts writes it). Only the one of this folder: another install's line stays.
  function Remove-InstalledEntry([string]$dir, [bool]$dry, [string]$pre, [string]$key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Elara") {
    try {
      $at = (Get-ItemProperty -LiteralPath $key -ErrorAction Stop).InstallLocation
      if (-not $at -or [IO.Path]::GetFullPath($at).TrimEnd("\") -ne [IO.Path]::GetFullPath($dir).TrimEnd("\")) { return }
    } catch { return } # no such line
    Say "$($pre)Remove Elara from Windows' list of installed apps"
    if ($dry) { return }
    try { Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction Stop } catch { Say "Elara's line in Windows' list of installed apps could not be removed ($($_.Exception.Message))." }
  }

  # For somebody with no console to read, once the window is gone. With -Again it has a Retry button: was that pressed?
  function Tell([string]$m, [string]$icon, [switch]$Again) {
    if (-not $ready) { return $false }
    if ($TellFile) {
      [IO.File]::WriteAllText($TellFile, $m)
      $end = (Get-Date).AddSeconds($WaitSeconds)
      while ($Again) {
        if (Test-Path -LiteralPath "$TellFile.retry") { Remove-Item -LiteralPath "$TellFile.retry"; return $true }
        if ((Get-Date) -gt $end) { break }
        Start-Sleep -Milliseconds 100
      }
      return $false
    }
    Add-Type -AssemblyName System.Windows.Forms
    $top = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true }
    $pressed = [System.Windows.Forms.MessageBox]::Show($top, $m, "Elara", $(if ($Again) { "RetryCancel" } else { "OK" }), $icon)
    $top.Dispose()
    return "$pressed" -eq "Retry"
  }

  # The window's word in the file, "go <n>" or "stop". Opened so that the window can write at the same moment.
  function Get-Word {
    try {
      $s = New-Object IO.StreamReader ([IO.File]::Open($Log, "Open", "Read", "ReadWrite"))
      try { $t = $s.ReadToEnd() } finally { $s.Dispose() }
      if ($t -match "(?m)^(go \d+|stop)\r?$") { return $Matches[1] }
    } catch { }
  }

  # The programs that run out of a folder.
  function Get-Running([string]$dir) {
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
      $pp = $null
      try { $pp = $p.Path } catch { }
      if ($pp -and (Is-Under $pp $dir)) { $p }
    }
  }

  # Can the whole folder go? Windows moves none that a program stands in or has a file open in, also one whose path it does not tell (a program run as administrator). Moved, and back at once.
  function Test-Free([string]$dir) {
    $aside = "$dir.$PID"
    try { [IO.Directory]::Move($dir, $aside) } catch { return $false }
    for ($i = 0; ; $i++) {
      try { [IO.Directory]::Move($aside, $dir); return $true }
      catch { if ($i -ge 100) { throw "Elara's folder could not get its name back. It is called $aside now" }; Start-Sleep -Milliseconds 100 }
    }
  }

  # Deletes a file or a folder whole. Links in it are unlinked first (it walks real folders only), so this can never follow one into somebody's notes. What is busy for a moment gets 5 s.
  function Remove-Whole([string]$path) {
    $link = [IO.FileAttributes]::ReparsePoint
    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    if ($item.PSIsContainer) {
      if ($item.Attributes -band $link) { [IO.Directory]::Delete($path, $false); return }
      $stack = New-Object Collections.Stack
      $stack.Push($path)
      while ($stack.Count -gt 0) {
        $dir = [string]$stack.Pop()
        foreach ($sub in @(Get-ChildItem -LiteralPath $dir -Force -Directory -ErrorAction SilentlyContinue)) {
          if ($sub.Attributes -band $link) { try { [IO.Directory]::Delete($sub.FullName, $false) } catch { } }
          else { $stack.Push($sub.FullName) }
        }
      }
    }
    for ($i = 0; ; $i++) {
      try { Remove-Item -LiteralPath $path -Recurse -Force; return }
      catch { if (-not (Test-Path -LiteralPath $path)) { return }; if ($i -ge 10) { throw }; Start-Sleep -Milliseconds 500 }
    }
  }

  # Is it there? A server that is off takes half a minute for every answer, and Test-Path then throws (until 25 Dec 2026 one vault on such a server stopped every removal): each is asked once, for 5 s.
  $answers = @{}
  function Is-There([string]$p) {
    try {
      $root = [IO.Path]::GetPathRoot($p)
      if (-not $answers.ContainsKey($root)) {
        $ask = [Delegate]::CreateDelegate([Func[string, bool]], [IO.Directory].GetMethod("Exists"))
        $said = $ask.BeginInvoke($root, $null, $null)
        $answers[$root] = $said.AsyncWaitHandle.WaitOne(5000) -and $ask.EndInvoke($said)
      }
      return $answers[$root] -and (Test-Path -LiteralPath $p)
    } catch { return $false }
  }

  function Norm([string]$p) { return [IO.Path]::GetFullPath($p).TrimEnd("\", "/") }

  function Is-Under([string]$p, [string]$dir) {
    $a = (Norm $p) + "\"
    $b = (Norm $dir) + "\"
    return $a.StartsWith($b, [StringComparison]::OrdinalIgnoreCase)
  }

  function Does-PointIntoBase($entry, [string]$base) {
    $vals = @()
    if ($entry -and $entry.command) { $vals += [string]$entry.command }
    if ($entry -and $entry.args) { foreach ($a in @($entry.args)) { $vals += [string]$a } }
    foreach ($v in $vals) {
      if ($v.Length -lt 3 -or $v -notmatch "^[A-Za-z]:[\\/]") { continue }
      try { if ((Norm $v) -ieq (Norm $base) -or (Is-Under $v $base)) { return $true } } catch { }
    }
    return $false
  }

  # Removes the Elara and ekv* servers that point into the base from one MCP server table. Returns the removed names. ("Elara" was left behind until 24 Dec 2026.)
  function Remove-FromServers($servers, [string]$base) {
    $gone = @()
    if (-not $servers) { return $gone }
    foreach ($prop in @($servers.PSObject.Properties)) {
      if ($prop.Name -match "^(ekv|elara)(-|$)" -and (Does-PointIntoBase $prop.Value $base)) { $gone += $prop.Name }
    }
    return $gone
  }

  # Edits one JSON config file in place (backup kept next to it). Returns the removed entry names (empty when nothing changed).
  function Clean-JsonConfig([string]$file, [string]$base, [bool]$dry) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return @() }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($file) | ConvertFrom-Json } catch { Say "  could not read $file as JSON, left alone"; return @() }
    if (-not $doc) { return @() }
    $removed = @()
    $tables = @()
    if ($doc.PSObject.Properties["mcpServers"]) { $tables += , @{ where = "user"; servers = $doc.mcpServers } }
    if ($doc.PSObject.Properties["projects"] -and $doc.projects) {
      foreach ($pp in @($doc.projects.PSObject.Properties)) {
        if ($pp.Value -and $pp.Value.PSObject.Properties["mcpServers"]) { $tables += , @{ where = "project $($pp.Name)"; servers = $pp.Value.mcpServers } }
      }
    }
    foreach ($t in $tables) {
      foreach ($n in (Remove-FromServers $t.servers $base)) {
        $removed += $n
        if (-not $dry) { $t.servers.PSObject.Properties.Remove($n) }
      }
    }
    if ($removed.Count -gt 0 -and -not $dry) {
      Copy-Item -LiteralPath $file -Destination "$file.elara-uninstall.bak" -Force
      $text = $doc | ConvertTo-Json -Depth 100
      $tmp = "$file.elara-uninstall-tmp"
      [IO.File]::WriteAllText($tmp, $text, (New-Object Text.UTF8Encoding $false))
      Move-Item -LiteralPath $tmp -Destination $file -Force
    }
    return $removed
  }

  # Edits ~/.claude/settings.json (CLAUDE_CONFIG_DIR respected): removes only hook entries whose command names the Elara folder, keeps every
  # other hook and the file valid JSON (backup next to it, temp file then move). Returns the number of hooks removed.
  function Clean-ClaudeHooks([string]$file, [string]$base, [bool]$dry) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return 0 }
    $doc = $null
    try { $doc = [IO.File]::ReadAllText($file) | ConvertFrom-Json } catch { Say "  could not read $file as JSON, left alone"; return 0 }
    if (-not $doc -or -not $doc.PSObject.Properties["hooks"] -or -not $doc.hooks) { return 0 }
    $needle = ($base.Replace("\", "/").TrimEnd("/") + "/")
    $count = 0
    foreach ($ev in @($doc.hooks.PSObject.Properties)) {
      $groups = @($ev.Value)
      $newGroups = @()
      $before = $count
      foreach ($g in $groups) {
        if (-not ($g -and $g.PSObject.Properties["hooks"])) { $newGroups += , $g; continue }
        $keep = @()
        foreach ($h in @($g.hooks)) {
          # old form: one shell string in command; exec form: the exe in command and the script path in args (no shell string)
          $cmd = if ($h -and $h.PSObject.Properties["command"]) { ([string]$h.command).Replace("\", "/") } else { "" }
          if ($h -and $h.PSObject.Properties["args"] -and $h.args) { $cmd = $cmd + " " + ((@($h.args) | ForEach-Object { ([string]$_).Replace("\", "/") }) -join " ") }
          if ($cmd -and $cmd.IndexOf($needle, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $count++ } else { $keep += , $h }
        }
        if ($keep.Count -eq @($g.hooks).Count) { $newGroups += , $g }
        elseif ($keep.Count -gt 0) { $g.hooks = $keep; $newGroups += , $g }
      }
      if ($count -gt $before) {
        if ($newGroups.Count -eq 0) { $doc.hooks.PSObject.Properties.Remove($ev.Name) } else { $ev.Value = $newGroups }
      }
    }
    if ($count -gt 0 -and -not $dry) {
      if (@($doc.hooks.PSObject.Properties).Count -eq 0) { $doc.PSObject.Properties.Remove("hooks") }
      Copy-Item -LiteralPath $file -Destination "$file.elara-uninstall.bak" -Force
      $text = $doc | ConvertTo-Json -Depth 100
      $tmp = "$file.elara-uninstall-tmp"
      [IO.File]::WriteAllText($tmp, $text, (New-Object Text.UTF8Encoding $false))
      Move-Item -LiteralPath $tmp -Destination $file -Force
    }
    return $count
  }

  try {
    if ($Keep -and $DeleteVaults) { throw "-Keep and -DeleteVaults do not go together. Nothing was removed" }
    if ($Window) {
      if ($DeleteVaults) { throw "a vault is never deleted from Elara's window" }
      $win = Get-Process -Id $Window -ErrorAction SilentlyContinue
      if ($win) { [void]$win.Handle } # this very program, also when Windows gives its number to another one later
    } else { Say "Close Claude Code, Cursor and Claude Desktop first." }
    $envBase = $null
    if ($Base) { $baseDir = $Base } elseif ($env:ELARA_RELEASE_DIR) { $baseDir = $env:ELARA_RELEASE_DIR; $envBase = $true }
    else {
      if (-not $env:LOCALAPPDATA) { throw "LOCALAPPDATA is not set; pass -Base <the Elara folder>" }
      $baseDir = Join-Path $env:LOCALAPPDATA "Elara"
    }
    $explicit = [bool]$Base -or [bool]$envBase
    $baseDir = Norm $baseDir
    $dry = [bool]$WhatIf
    $homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $env:HOME }
    $pre = if ($dry) { "Would " } else { "" }

    # Never operate on a drive root, the home folder or a folder that holds the home folder.
    $root = [IO.Path]::GetPathRoot($baseDir).TrimEnd("\", "/")
    if ($baseDir -ieq $root) { throw "refusing to remove a drive root ($baseDir)" }
    foreach ($guard in @($homeDir, $env:LOCALAPPDATA, $env:APPDATA)) {
      if ($guard -and (Is-Under $guard $baseDir)) { throw "refusing to remove $baseDir (it is or contains your home or app-data folder); pass -Base <the Elara folder>" }
    }
    if (-not (Test-Path -LiteralPath $baseDir -PathType Container)) {
      Say "Elara is not installed in $baseDir. Nothing to remove."
      return
    }
    $looksLikeElara = (Test-Path -LiteralPath (Join-Path $baseDir "ELARA-RELEASES.json")) -or (Test-Path -LiteralPath (Join-Path $baseDir "runtime")) -or (Test-Path -LiteralPath (Join-Path $baseDir "current")) -or (@(Get-ChildItem -LiteralPath $baseDir -Directory -Filter "app-*" -ErrorAction SilentlyContinue).Count -gt 0)
    if ($Window) { $looksLikeElara = Test-Path -LiteralPath (Join-Path $baseDir "ELARA-RELEASES.json") -PathType Leaf } # the file every installed Elara has
    if (-not $looksLikeElara) { throw "$baseDir does not look like an Elara folder (no ELARA-RELEASES.json, runtime, current or app-* inside). Nothing removed." }

    # 1. A running Elara blocks everything. Nothing is killed. (Behind a window this is asked once that has closed.)
    if (-not $Window) {
      $running = @(Get-Running $baseDir)
      if ($running.Count -gt 0) {
        Say "Close Elara first: it is still running ($((@($running | ForEach-Object { "$($_.ProcessName) pid $($_.Id)" })) -join ', '))."
        Say "Nothing was removed."
        $failed = $true
        return
      }
    }

    # The app profile (%APPDATA%\Elara, or ELARA_USER_DATA): what the person set in Elara, and Electron's own files.
    $appdata = if ($env:APPDATA) { $env:APPDATA } elseif ($homeDir) { Join-Path $homeDir "AppData\Roaming" } else { $null }
    $profileDir = if ($env:ELARA_USER_DATA) { $env:ELARA_USER_DATA } elseif ($appdata) { Join-Path $appdata "Elara" } else { $null }
    if ($profileDir) { $profileDir = Norm $profileDir }

    # The vaults on the list. A list that cannot be read, or is gone, says nothing about where the notes are: Elara's own copy of it is asked, as Elara does, and where that cannot be
    # read either nothing is removed (until 24 Dec 2026 the check below was left out then, without a word).
    $ekvHome = if ($env:EKV_HOME) { $env:EKV_HOME } elseif ($homeDir) { Join-Path $homeDir ".ekv" } else { $null }
    $manifests = @()
    if ($ekvHome) {
      $registry = Join-Path $ekvHome "vaults.json"
      $lists = @(@($registry, (Join-Path $ekvHome "vaults.last-good.json")) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
      $reg = $null
      foreach ($f in $lists) {
        try { $reg = [IO.File]::ReadAllText($f) | ConvertFrom-Json } catch { }
        if ($reg -and $reg.PSObject.Properties["vaults"]) { break }
        $reg = $null
      }
      if ($lists.Count -gt 0 -and -not $reg) { throw "the list of your vaults cannot be read ($registry), so nobody can tell whether notes lie in the Elara folder. Nothing was removed" }
      if ($reg) { foreach ($v in @($reg.vaults)) { if ($v -and $v.manifest) { $manifests += [string]$v.manifest } } }
    }
    # Notes must not go with a folder that goes: each vault's own folder and every folder it names is looked at (a notes folder of a vault elsewhere was missed until 24 Dec 2026). One that is not there holds none.
    $goes = @($baseDir)
    if (-not $Keep -and $profileDir) { $goes += $profileDir }
    foreach ($m in $manifests) {
      $places = @(Split-Path -Parent $m)
      if (Is-There $m) { try {
        $j = [IO.File]::ReadAllText($m) | ConvertFrom-Json
        foreach ($p in @($j.dataDir) + @($j.folders | ForEach-Object { $_.path })) { if ($p) { $places += [IO.Path]::GetFullPath([IO.Path]::Combine($places[0], [string]$p)) } }
      } catch { } } # else its own folder alone
      foreach ($p in $places) {
        foreach ($g in $goes) {
          if (-not $p -or -not (Is-Under $p $g) -or -not (Is-There $p)) { continue }
          Say "Your notes at $p are inside the Elara folder. Move them out first; nothing was removed."
          $why = "Notes of yours lie in Elara's own folder, which goes with it: $p. Move them somewhere else first."
          $failed = $true
          return
        }
      }
    }
    $dirs = @($manifests | ForEach-Object { Split-Path -Parent $_ } | Select-Object -Unique | Where-Object { $_ -and (Is-There $_) })
    if ($dirs.Count -gt 0 -and -not $DeleteVaults) { Say "Your notes are kept in: $($dirs -join '; ')" }
    elseif ($dirs.Count -gt 0) { Say "-DeleteVaults: these vault folders and their notes will be deleted: $($dirs -join '; ')" }
    $deleteVaults = [bool]$DeleteVaults

    # Ask once.
    Say "Elara folder: $baseDir"
    if ($dry) { Say "Dry run (-WhatIf): nothing will be changed." }
    elseif (-not ($Yes -or $Window -or $env:ELARA_UNINSTALL_YES -eq "1")) { # the window asked
      $noConsole = $false
      try { $noConsole = [Console]::IsInputRedirected } catch { $noConsole = $true }
      if ($noConsole) { throw "no console to ask on: run it in a PowerShell window, or pass -Yes. Nothing was removed" }
      $ans = Read-Host "Remove Elara? (y/N)"
      if ($ans -notmatch "^\s*[yY]") { Say "Cancelled. Nothing was removed."; return }
      if ($dirs.Count -gt 0 -and -not $deleteVaults -and -not $Keep) {
        Say "Registered vault folders:"
        foreach ($vd in $dirs) { Say "  $vd" }
        $ans2 = Read-Host "Also delete these vault folders and their notes, for good and not into the Recycle Bin? [y/N]"
        if ($ans2 -match "^\s*[yY]") { $deleteVaults = $true }
      }
    }

    # Behind a window: all that can be known before is known, and nothing is changed. The window moves its vaults after this line, not before (until 24 Dec 2026 they were in the
    # Recycle Bin before anybody knew whether this script runs at all).
    if ($Window) {
      $ready = $true
      Say "ready"
      $until = $null
      while ($true) {
        $shut = -not $win -or $win.HasExited # asked first: a window that has closed has written its last word
        $word = Get-Word
        if ($word -eq "stop" -or ($shut -and -not $word)) { Say "The window did not go on. Nothing was changed."; return }
        if ($word -and -not $until) { $until = (Get-Date).AddSeconds($WaitSeconds) }
        if ($word -and ($shut -or (Get-Date) -gt $until)) { break } # one that stays open is seen below
        Start-Sleep -Milliseconds 200
      }
      $n = [int]($word -replace "\D", "")
      if ($n -gt 0) { $inBin = " Your $(if ($n -eq 1) { "vault is" } else { "$n vaults are" }) in the Recycle Bin." }
    }

    # Is this still the Elara that was to go? One installed while a box waits for Retry has a marker file of its own (until 25 Dec 2026 a late Retry took that one).
    $marker = Join-Path $baseDir "ELARA-RELEASES.json"
    function Get-Made { $f = Get-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue; if ($f) { return $f.LastWriteTimeUtc.Ticks } }
    $made = Get-Made
    function Is-Another {
      $now = Get-Made
      if (-not $now -or $now -eq $made) { return $false }
      Say "Another Elara was installed in $baseDir meanwhile. It stays."
      [void](Tell "Elara was installed again while this message was open. The new one stays as it is.$inBin" "Information")
      return $true
    }

    # 1b. Elara's own reset (the installed Elara.exe --elara-reset): disconnects every AI app per vault, forgets the vaults, removes Elara's files under ~/.ekv,
    # the hook backups and the app profile. A GUI exe does not block under `&`, so it runs through Start-Process with its output in temp files.
    $resetExe = Join-Path $baseDir "current\Elara.exe"
    $resetOk = $false
    $resetNote = ""
    $rlines = @()
    for ($try = 0; ; $try++) {
      if ($try -gt 0 -and (Is-Another)) { return }
      # Behind the window: once it has closed, does anything still run out of the folder (its helper programs end a moment later), or have something in it open? Asked before anything is
      # removed, or half of it goes. The second question only once: a program that never lets go must not stand in the way for good.
      $until = (Get-Date).AddSeconds([Math]::Min($WaitSeconds, 20))
      $running = @()
      $free = $true
      while ($Window) {
        $running = @(Get-Running $baseDir)
        $free = $running.Count -eq 0 -and ($try -gt 0 -or (Test-Free $baseDir))
        if ($free -or (Get-Date) -gt $until) { break }
        Start-Sleep -Milliseconds 400
      }
      if (-not $free) {
        Say "Still in use: $(if ($running.Count -gt 0) { (@($running | ForEach-Object { "$($_.ProcessName) pid $($_.Id)" })) -join ', ' } else { "something has a file or a folder open in $baseDir" }). Nothing was removed."
        if (Tell "Elara is not removed yet, because something still uses it. Quit your AI apps, then press Retry.$inBin" "Warning" -Again) { continue }
        $failed = $true
        return
      }
      $stuck = "" # what keeps the whole of it from going on, for the person
      if (Test-Path -LiteralPath $resetExe -PathType Leaf) {
        $so = Join-Path ([IO.Path]::GetTempPath()) ("elara-reset-" + [Guid]::NewGuid().ToString("N") + ".out")
        $se = "$so.err"
        $rargs = @("--elara-reset")
        if ($deleteVaults) { $rargs += "--delete-vaults" }
        if ($Keep) { $rargs += "--keep" }
        if ($dry) { $rargs += "--dry-run" }
        $oldRun = $env:ELECTRON_RUN_AS_NODE
        Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
        try {
          Say "$($pre)Run Elara's reset: $resetExe $($rargs -join ' ')"
          $rp = Start-Process -FilePath $resetExe -ArgumentList $rargs -Wait -PassThru -NoNewWindow -RedirectStandardOutput $so -RedirectStandardError $se
          $rcode = $rp.ExitCode
          $rlines = @()
          foreach ($f in @($so, $se)) { if (Test-Path -LiteralPath $f) { $rlines += @(Get-Content -LiteralPath $f -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -and $_.Trim() }) } }
          foreach ($l in $rlines) { Say "  $l" }
          if ($rcode -eq 0) { $resetOk = $true }
          else {
            $resetNote = "Elara's reset stopped with exit code $rcode."
            if ($rcode -eq 3) { $stuck = "notes of yours lie in a folder that goes with it. Move them somewhere else, then press Retry." }
            elseif (@($rlines | Where-Object { $_ -match "could not disconnect every AI app" }).Count -gt 0) { $stuck = "it could not be taken out of every AI app. Quit your AI apps, then press Retry." }
          }
        } catch { $resetNote = "Elara.exe could not run the reset ($($_.Exception.Message))." }
        finally {
          if ($null -ne $oldRun) { $env:ELECTRON_RUN_AS_NODE = $oldRun }
          Remove-Item -LiteralPath $so, $se -Force -ErrorAction SilentlyContinue
        }
      } else { $resetNote = "There is no installed Elara.exe to run the reset ($resetExe)." }
      if ($resetOk -or (-not $Window -and -not $stuck)) { break }
      Say $resetNote
      if ($rcode -eq 3) { Say "Nothing was removed. Move those notes out first, then run this uninstaller again." }
      elseif ($stuck) {
        Say "At least one vault could not be disconnected from its AI apps, so it is still registered and the Elara folder was NOT removed (Elara.exe is needed to retry)."
        Say "Close Claude Code, Cursor and Claude Desktop, mend the settings file if a line above says that one cannot be read, then run this uninstaller again."
      } else { $stuck = "its own clean-up did not run through. Press Retry to try it again." } # the ways below leave things for a person to do by hand: not behind a window
      if (Tell "Elara is not removed yet: $stuck$inBin" "Warning" -Again) { continue }
      $failed = $true
      return
    }
    if (-not $resetOk) { Say "$resetNote Removing the Elara entries from the AI apps' config files directly instead." }

    # 2. AI connections: only Elara and ekv* entries whose command or arguments point into the Elara folder.
    $home2 = $homeDir
    $files = @()
    if ($home2) {
      $files += [pscustomobject]@{ client = "Claude Code"; file = (Join-Path $home2 ".claude.json") }
      $files += [pscustomobject]@{ client = "Cursor"; file = (Join-Path $home2 ".cursor\mcp.json") }
      $files += [pscustomobject]@{ client = "Antigravity"; file = (Join-Path $home2 ".gemini\config\mcp_config.json") }
    }
    if ($appdata) { $files += [pscustomobject]@{ client = "Claude Desktop"; file = (Join-Path $appdata "Claude\claude_desktop_config.json") } }
    if ($env:LOCALAPPDATA) {
      $pk = Join-Path $env:LOCALAPPDATA "Packages"
      if (Test-Path -LiteralPath $pk) {
        foreach ($d in @(Get-ChildItem -LiteralPath $pk -Directory -Filter "Claude*" -ErrorAction SilentlyContinue)) {
          $files += [pscustomobject]@{ client = "Claude Desktop (Store app)"; file = (Join-Path $d.FullName "LocalCache\Roaming\Claude\claude_desktop_config.json") }
        }
      }
    }
    $changed = @()
    foreach ($f in $files) {
      $gone = @(Clean-JsonConfig $f.file $baseDir $dry)
      if ($gone.Count -gt 0) { $changed += $f.client; Say "$($pre)Remove $($gone -join ', ') from $($f.client): $($f.file)" }
    }

    # Codex keeps TOML: the installed runtime removes its entries (once per registered vault) when its config names the Elara folder.
    $codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } elseif ($home2) { Join-Path $home2 ".codex" } else { $null }
    $codexFile = if ($codexHome) { Join-Path $codexHome "config.toml" } else { $null }
    if ($codexFile -and (Test-Path -LiteralPath $codexFile -PathType Leaf)) {
      $toml = [IO.File]::ReadAllText($codexFile)
      if ($toml.IndexOf($baseDir, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or $toml.Replace("\\", "\").IndexOf($baseDir, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
        $ekvMjs = Join-Path $baseDir "runtime\ekv.mjs"
        $exe = Join-Path $baseDir "current\Elara.exe"
        if (-not (Test-Path -LiteralPath $exe)) { $exe = $null }
        $ok = $false
        if ($dry) { Say "Would remove the Elara entries from Codex: $codexFile"; $changed += "Codex"; $ok = $true }
        elseif ($exe -and (Test-Path -LiteralPath $ekvMjs) -and $manifests.Count -gt 0) {
          $ok = $true
          $oldRun = $env:ELECTRON_RUN_AS_NODE
          $env:ELECTRON_RUN_AS_NODE = "1"
          try {
            foreach ($m in $manifests) {
              & $exe $ekvMjs disconnect --client codex --manifest $m 2>&1 | Out-Null
              if ($LASTEXITCODE -ne 0) { $ok = $false }
            }
          } catch { $ok = $false } finally { if ($null -eq $oldRun) { Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue } else { $env:ELECTRON_RUN_AS_NODE = $oldRun } }
          if ($ok) { $changed += "Codex"; Say "Removed the Elara entries from Codex: $codexFile" }
        }
        if (-not $ok) { Say "Codex still has an Elara entry in $codexFile (the runtime could not remove it). Delete the [mcp_servers.ekv-...] tables that name $baseDir by hand." }
      }
    }
    if ($changed.Count -gt 0) { Say "$($pre)Changed AI apps: $((@($changed | Select-Object -Unique)) -join ', '). Restart them so the Elara connection disappears." }
    else { Say "No Elara connections found in the AI apps." }

    # 2b. Without Elara's own reset: Elara's Claude Code hooks (only commands that name the Elara folder; every other hook stays).
    if (-not $resetOk -and $homeDir) {
      $csDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $homeDir ".claude" }
      $csFile = Join-Path $csDir "settings.json"
      $nHooks = Clean-ClaudeHooks $csFile $baseDir $dry
      if ($nHooks -gt 0) { Say "$($pre)Remove $nHooks Elara hook(s) from Claude Code: $csFile" }
      if ($dry) { Say "Would leave (the reset could not run): the vault list and Elara's settings under $ekvHome, and the settings.json.ekv-bak-* backups next to $csFile." }
      else {
        Say "Left on this PC because Elara's own reset could not run: the vault list and Elara's settings under $ekvHome, the settings.json.ekv-bak-* backups next to $csFile."
        Say "They are small files; delete vaults.json, elara-settings.json and the rules folder in $ekvHome if you want a fully clean start."
      }
    }

    # 2c. A claude command on PATH: remove any ekv-* server it still lists for the Elara folder.
    $claudeCmd = $null
    if (-not $Window) { try { $claudeCmd = Get-Command claude -ErrorAction SilentlyContinue | Select-Object -First 1 } catch { } } # (it starts every server it lists; behind a window the reset has done this)
    if ($claudeCmd) {
      $listing = ""
      try { $listing = (& claude mcp list 2>&1 | Out-String) } catch { }
      foreach ($ln in @($listing -split "\r?\n")) {
        if ($ln -match "^\s*(ekv-[A-Za-z0-9_-]+):" -and $ln.IndexOf($baseDir, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
          $nm = $Matches[1]
          if ($dry) { Say "Would run: claude mcp remove $nm -s user"; continue }
          try { & claude mcp remove $nm -s user 2>&1 | Out-Null; Say "Removed $nm from Claude Code (claude mcp remove)." } catch { }
        }
      }
    }

    # 2d. The app profile. Elara's reset runs inside Electron, which may hold files in it on Windows. With -Keep only what is made anew goes, the caches and logs: what the person set (usage
    # reports off, the look) and the key of the paired PCs stay (until 24 Dec 2026 all of it went, and what was switched off was on again after the next install).
    $stood = ""
    if ($profileDir) {
      $pRoot = [IO.Path]::GetPathRoot($profileDir).TrimEnd("\", "/")
      $docs = [Environment]::GetFolderPath("MyDocuments")
      $unsafeProfile = ($profileDir -ieq $pRoot) -or ($homeDir -and (Is-Under $homeDir $profileDir)) -or ($docs -and (Is-Under $docs $profileDir)) -or (Is-Under $profileDir $baseDir) -or (Is-Under $baseDir $profileDir)
      if ((Test-Path -LiteralPath $profileDir -PathType Container) -and -not $unsafeProfile) {
        Say "$($pre)Remove $(if ($Keep) { "the caches and logs in " })the Elara app profile: $profileDir"
        $parts = if ($Keep) { @(Get-ChildItem -LiteralPath $profileDir -Force | Where-Object { $_.Name -match "cache$|^(blob_storage|logs)$" } | ForEach-Object { $_.FullName }) } else { @($profileDir) }
        foreach ($p in $parts) {
          if ($dry) { continue }
          try { Remove-Whole $p }
          catch { Say "Could not remove $p ($($_.Exception.Message)). Delete that folder by hand."; if (-not $Keep) { $stood += "`n`nThis folder could not be deleted, because something still uses it. Delete it yourself:`n$p" } }
        }
      }
    }

    # 3. The Elara folder: what Elara puts there, by its name. Anything else in it is somebody's own (notes of a vault that is not on the list, or listed through a link): it stays, with the
    # folder, and is named. (Of a link only the link goes, never what it leads to.) The marker goes last, so an uninstaller that is run again still knows the folder.
    $own = "^(ELARA-RELEASES\.json|Elara\.cmd|app-.+|current|downloads|logs|runtime|repair|previous\.txt|(lease|notes|pending|bad|bad-at|starting|relaunch|relaunch-ready)\.json)([.~].*)?$"
    $strange = @()
    $half = ""
    Say "$($pre)Remove the Elara folder: $baseDir"
    while (-not $dry) {
      try {
        foreach ($i in @(Get-ChildItem -LiteralPath $baseDir -Force | Sort-Object { $_.Name -eq "ELARA-RELEASES.json" })) { if ($i.Name -match $own -or ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)) { Remove-Whole $i.FullName } }
        $strange = @(Get-ChildItem -LiteralPath $baseDir -Force | ForEach-Object { $_.Name })
        if ($strange.Count -eq 0) { Remove-Whole $baseDir } else { Say "Left in it, for Elara did not put it there: $($strange -join ', ')" }
        $half = ""
        break
      } catch {
        $half = "could not remove everything in $baseDir ($($_.Exception.Message))"
        Say $half
        if (Tell "Elara is taken out, but its folder is still in use. Close what uses it, then press Retry, or delete the folder yourself later:`n`n$baseDir$(if ($inBin) { "`n`n$($inBin.Trim())" })" "Warning" -Again) { if (Is-Another) { return }; continue }
        break
      }
    }

    # 4. Start Menu shortcut, once there is nothing left for it to open (same folder rule as Elara's installer: an explicit base needs ELARA_SHORTCUT_DIR).
    $lnkDir = $null
    if ($env:ELARA_SHORTCUT_DIR) { $lnkDir = $env:ELARA_SHORTCUT_DIR }
    elseif (-not $explicit -and $appdata) { $lnkDir = Join-Path $appdata "Microsoft\Windows\Start Menu\Programs" }
    if ($lnkDir) {
      $lnk = Join-Path $lnkDir "Elara.lnk"
      if ((Test-Path -LiteralPath $lnk -PathType Leaf) -and ($dry -or -not (Test-Path -LiteralPath $resetExe))) {
        Say "$($pre)Remove the Start Menu shortcut: $lnk"
        if (-not $dry) { Remove-Item -LiteralPath $lnk -Force }
      }
    }
    if ($dry -or -not (Test-Path -LiteralPath $resetExe)) { Remove-InstalledEntry $baseDir $dry $pre }
    if ($half) {
      if (-not $Window) { throw "$half. Close anything using it and run this again" }
      $failed = $true # the box has said it
      return
    }

    # 5/6. Done.
    if ($dry) { Say "Dry run finished: nothing was changed." }
    elseif ($deleteVaults -and $resetOk) { Say "Elara is removed. Your vault folders were deleted as you asked (see the lines above for any it kept)." }
    elseif ($deleteVaults) { Say "Elara is removed. Your vault folders could not be deleted because Elara's reset did not run: your notes were not touched." }
    else {
      Say "Elara is removed. Your notes were not touched."
      # what the reset could not take out, in its own words
      $left = @($rlines | Where-Object { $_ -match "Still there, and starting nothing" } | ForEach-Object { "`n`n" + ($_ -replace "^.*?(?=Still there, )", "") }) -join ""
      $where = $inBin
      $left += $stood
      $dirs = @($dirs | Where-Object { Is-There $_ }) # not the ones the window has moved
      if ($dirs.Count -gt 0) { $where += if ($Keep) { " Your vaults are back when you install it again. They are still here:`n`n" } else { " These notes are still here:`n`n" }; $where += $dirs -join "`n" }
      # A folder of Elara's that still holds something: somebody's own files in the program's folder, a plugin the person added where everything was to go
      $held = @()
      if ($strange.Count -gt 0) { $held += $baseDir }
      if (-not $Keep -and $ekvHome -and @(Get-ChildItem -LiteralPath $ekvHome -Recurse -Force -File -ErrorAction SilentlyContinue | Select-Object -First 1).Count -gt 0) { $held += $ekvHome }
      foreach ($f in $held) { $left += "`n`nThis folder is still there too, because it holds things that are not Elara's own:`n$f" }
      [void](Tell "Elara is removed.$where$left" "Information")
    }
  } catch {
    $failed = $true
    $why = "$($_.Exception.Message)"
    if ($Window) {
      Say "Elara was NOT fully removed: $why"
      [void](Tell "Elara is not fully removed: $($why.TrimEnd(".")).$inBin" "Warning")
    } else {
      Write-Host ""
      Write-Host "Elara was NOT fully removed: $why" -ForegroundColor Red
    }
  } finally {
    if ($Window -and -not $ready) { Say "no: $why" }
    # Under `irm | iex` there is no script path: do not close the user's window; as a file, report failure to the caller.
    if ($failed -and $PSCommandPath) { $script:exitCode = 1 }
  }
}
if ($script:exitCode) { exit $script:exitCode }

<#
compact-wsl.ps1 (version 2)
One run does: decide, wait for the fleet to be quiet, stop WSL, back up to D:, verify the copy,
compact, start and check, then delete older backups. Meant for Task Scheduler, elevated.

It never starts a WSL distro and never runs docker itself: both would give user-writable code
administrator rights. Those steps go to the helper task, which runs with limited rights.

Result log  : C:\WSL\compact.log      (compactions and failures only)
On failure  : C:\WSL\compact.FAILED   (the 'shogun' function in ~/.bashrc shows it in red)
Last status : compact.status next to this script
State       : last-*.txt, running-*.txt, helper-mode.txt next to this script (administrators only)

Inputs written without administrator rights, so not trusted:
  C:\WSL\wsl-state.txt  "<used bytes> <quiet since> <written at>"  (digits only)
  C:\WSL\resume.txt     "ok <time>" after the disk, the tools and (on resume) the fleet were checked,
                        otherwise "ng <time> <why>"
  C:\WSL\idle.txt       seconds since the last key or mouse input, measured by the helper

A backup whose disk was never checked afterwards (verified-*.txt) blocks further backups,
so a repeating failure cannot fill D:. A person has to look and release it.

Manual use (administrator window):
  -Check   reads only: shows every judgment and writes, stops and deletes nothing
  -Force   ignores the time window and the need judgment; every other guard stays
#>
param([switch]$Force, [switch]$Check)

$ErrorActionPreference = 'Stop'
$Log        = 'C:\WSL\compact.log'
$FailMark   = 'C:\WSL\compact.FAILED'
$StateFile  = 'C:\WSL\wsl-state.txt'
$ResumeFile = 'C:\WSL\resume.txt'
$IdleFile   = 'C:\WSL\idle.txt'
$BackupDir  = 'D:\WslCompactBackup'   # directly under D:\ so nobody can swap a parent folder
$HelperTask = 'WSL-compact-helper'
$Distro     = 'Ubuntu'
$WslExe     = 'C:\Windows\System32\wsl.exe'
$Diskpart   = 'C:\Windows\System32\diskpart.exe'
$StateDir   = $PSScriptRoot
$Status     = Join-Path $StateDir 'compact.status'

$MinReclaimGB   = 30    # compact when (vhdx size - used inside) is at least this
$RetryDays      = 7     # without an estimate, try an oversized disk this often
$MaxSkipDays    = 30    # even with an estimate, try an oversized disk this often
$UsedMaxDays    = 3     # an older used figure is ignored
$StopEveryDays  = 3     # stop a running fleet at most this often
$WindowStart    = 3     # local hour: the chain may start from here
$WindowEnd      = 6     # and not at or after this hour
$WaitQuietUntil = 5     # keep waiting for a quiet fleet until this hour
$QuietMinutes   = 30    # the fleet must have been quiet this long
$StaleMinutes   = 3     # an older state file means "not quiet"
$SpareGB        = 20    # free space to keep on D: after the backup
$IdleMinutes    = 30    # no key or mouse input on Windows for this long
$DockerEveryDays = 30   # the Docker disk alone stops the fleet at most this often

$Targets = @(
  @{ Name = 'wsl';    Path = 'C:\WSL\Ubuntu\ext4.vhdx';                                       LimitGB = 70 },
  @{ Name = 'docker'; Path = 'C:\Users\user\AppData\Local\Docker\wsl\disk\docker_data.vhdx'; LimitGB = 30 }
)

# Do not follow a link that someone without administrator rights may have put in place.
function Test-Link([string]$p) {
  (Test-Path -LiteralPath $p) -and
    (((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}
function Write-Log([string]$m) {
  if (Test-Link $Log) { return }
  "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m" | Add-Content -LiteralPath $Log -Encoding UTF8
}
function Set-FailMark([string]$m) {
  if (Test-Link $FailMark) { return }
  "$(Get-Date -Format 's') $m" | Set-Content -LiteralPath $FailMark -Encoding UTF8
}
function Get-SizeGB([string]$p) {
  [math]::Round((Get-Item -LiteralPath $p).Length / 1GB, 1)
}
function Test-Free([string]$p) {
  try {
    $h = [System.IO.File]::Open($p, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
    $h.Dispose()
    return $true
  }
  catch [System.IO.IOException] { return $false }
}
# Returns the three numbers of the state file, or $null if missing, odd or too old.
function Read-State([double]$maxMinutes) {
  try {
    if (-not (Test-Path -LiteralPath $StateFile -PathType Leaf)) { return $null }
    if (Test-Link $StateFile) { return $null }
    $f = Get-Item -LiteralPath $StateFile
    if (((Get-Date) - $f.LastWriteTime).TotalMinutes -gt $maxMinutes) { return $null }
    $buf = New-Object byte[] 65
    $s = [System.IO.File]::OpenRead($f.FullName)
    try { $n = $s.Read($buf, 0, 65) } finally { $s.Dispose() }
    if ($n -gt 64) { return $null }
    $text = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n).Trim()
    if ($text -notmatch '^([0-9]{1,15}) ([0-9]{1,12}) ([0-9]{1,12})$') { return $null }
    return @{ Used = [double]$Matches[1]; Since = [long]$Matches[2]; At = [long]$Matches[3] }
  }
  catch { return $null }
}
function Test-Quiet {
  $q = Read-State $StaleMinutes
  if ($null -eq $q -or $q.Since -le 0) { return $false }
  return (($q.At - $q.Since) -ge ($QuietMinutes * 60))
}
function Get-AgeDays([string]$name) {
  $p = Join-Path $StateDir $name
  if (-not (Test-Path -LiteralPath $p)) { return [double]::PositiveInfinity }
  return ((Get-Date) - (Get-Item -LiteralPath $p).LastWriteTime).TotalDays
}
# Returns @{ Go; Why } from size and history (not from what is running).
function Get-Decision($t, [double]$size, [bool]$wslGoing) {
  if ($Force) { return @{ Go = $true; Why = 'forced' } }
  if ($size -le $t.LimitGB) { return @{ Go = $false; Why = 'under limit' } }
  $days = Get-AgeDays "last-$($t.Name).txt"
  if ($days -lt 1) { return @{ Go = $false; Why = 'cooldown' } }
  if ($t.Name -ne 'wsl') {
    if ($days -ge $DockerEveryDays) { return @{ Go = $true; Why = "no attempt for $DockerEveryDays days" } }
    if ($wslGoing -and $days -ge $RetryDays) { return @{ Go = $true; Why = 'together with Ubuntu' } }
    return @{ Go = $false; Why = 'waits for an Ubuntu run' }
  }
  else {
    $q = Read-State ($UsedMaxDays * 24 * 60)
    if ($null -ne $q -and ($q.Used / 1GB) -ge 1 -and ($q.Used / 1GB) -le $size) {
      $gain = [math]::Round($size - $q.Used / 1GB, 1)
      if ($gain -ge $MinReclaimGB) { return @{ Go = $true; Why = "estimated gain $gain GB" } }
      if ($days -ge $MaxSkipDays) { return @{ Go = $true; Why = "no attempt for $MaxSkipDays days" } }
      return @{ Go = $false; Why = "estimated gain $gain GB" }
    }
  }
  if ($days -ge $RetryDays) { return @{ Go = $true; Why = "no attempt for $RetryDays days" } }
  return @{ Go = $false; Why = 'no estimate, tried recently' }
}
function Test-WslRunning {
  $list = ((& $WslExe -l --running -q) -join "`n") -replace "`0", ''
  return ($list -match [regex]::Escape($Distro))
}
function Test-DockerRunning { [bool](Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue) }
# $null when the backup folder is safe to put a disk with secret keys into.
function Get-BackupProblem([double]$needGB) {
  if ((Get-Volume -DriveLetter $BackupDir.Substring(0, 1)).FileSystem -ne 'NTFS') { return 'the drive is not NTFS' }
  if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) { return 'the backup folder is missing' }
  if (Test-Link $BackupDir) { return 'the backup folder is a link' }
  $allowed = 'S-1-5-18', 'S-1-5-32-544'
  $acl = Get-Acl -LiteralPath $BackupDir
  $sid = [System.Security.Principal.SecurityIdentifier]
  if ($allowed -notcontains $acl.GetOwner($sid).Value) { return 'the backup folder has another owner' }
  foreach ($r in $acl.GetAccessRules($true, $true, $sid)) {
    if ($allowed -notcontains $r.IdentityReference.Value) { return "the backup folder lets $($r.IdentityReference.Value) in" }
  }
  $free = (Get-PSDrive -Name $BackupDir.Substring(0, 1)).Free / 1GB
  if ($free -lt $needGB + $SpareGB) { return "not enough space ($([math]::Round($free)) GB free, $([math]::Round($needGB)) GB needed)" }
  return $null
}
function Start-Helper([string]$mode) {
  $mode | Set-Content -LiteralPath (Join-Path $StateDir 'helper-mode.txt') -Encoding ASCII
  Start-ScheduledTask -TaskName $HelperTask
}
# Asks the helper (limited rights) how long ago someone used the keyboard or mouse.
function Test-Idle {
  $since = Get-Date
  Start-Helper 'idle'
  $end = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $end) {
    if ((Test-Path -LiteralPath $IdleFile -PathType Leaf) -and -not (Test-Link $IdleFile) -and
        ((Get-Item -LiteralPath $IdleFile).LastWriteTime -gt $since)) {
      $line = [string](Get-Content -LiteralPath $IdleFile -TotalCount 1)
      if ($line -match '^[0-9]{1,9}$') { return ([long]$line -ge ($IdleMinutes * 60)) }
    }
    Start-Sleep -Seconds 5
  }
  throw 'the helper did not say when the keyboard was last used'
}
# Names of the newest backup of each disk when the disk was never checked after it.
function Get-Unverified {
  foreach ($t in $Targets) {
    $ok = ''
    $mark = Join-Path $StateDir "verified-$($t.Name).txt"
    if (Test-Path -LiteralPath $mark) { $ok = ([string](Get-Content -LiteralPath $mark -TotalCount 1)).Trim() }
    Get-ChildItem -LiteralPath $BackupDir -File |
      Where-Object { $_.Name -match "^$($t.Name)-[0-9]{8}-[0-9]{6}\.vhdx$" } |
      Sort-Object Name -Descending | Select-Object -First 1 |
      Where-Object { $_.Name -ne $ok } | ForEach-Object { $_.Name }
  }
}
# Waits for one complete line from the helper and returns it without its newline ('' when none came).
# An empty, cut-off or odd file, or one that cannot be opened yet, is not an answer: keep waiting.
function Wait-Resume([datetime]$since, [int]$minutes) {
  $end = (Get-Date).AddMinutes($minutes)
  while ((Get-Date) -lt $end) {
    try {
      if ((Test-Path -LiteralPath $ResumeFile -PathType Leaf) -and -not (Test-Link $ResumeFile) -and
          ((Get-Item -LiteralPath $ResumeFile).LastWriteTime -gt $since)) {
        $buf = New-Object byte[] 129
        # ReadWrite sharing, so that reading never blocks the writer.
        $s = [System.IO.File]::Open($ResumeFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try { $n = $s.Read($buf, 0, 129) } finally { $s.Dispose() }
        $text = [System.Text.Encoding]::ASCII.GetString($buf, 0, $n)
        if ($n -le 128 -and $text -cmatch '\A(ok [0-9]{1,12}|ng [0-9]{1,12} [A-Za-z0-9 .:-]{1,80})\n\z') { return $Matches[1] }
      }
    }
    catch { }
    Start-Sleep -Seconds 15
  }
  return ''
}
function Wait-Free([string]$p) {
  foreach ($i in 1..24) {
    if (Test-Free $p) { return $true }
    Start-Sleep -Seconds 5
  }
  return $false
}
# Copy, compare size and hash, then give the copy its final name.
function Backup-Disk($t, [string]$stamp) {
  $final = Join-Path $BackupDir "$($t.Name)-$stamp.vhdx"
  $part = "$final.partial"
  Copy-Item -LiteralPath $t.Path -Destination $part
  if ((Get-Item -LiteralPath $part).Length -ne (Get-Item -LiteralPath $t.Path).Length) { throw "[$($t.Name)] backup size differs" }
  if ((Get-FileHash -Algorithm SHA256 -LiteralPath $part).Hash -ne (Get-FileHash -Algorithm SHA256 -LiteralPath $t.Path).Hash) {
    throw "[$($t.Name)] backup hash differs"
  }
  Rename-Item -LiteralPath $part -NewName (Split-Path -Leaf $final)
}
# Keeps the newest verified backup of this disk and deletes the older ones.
function Remove-OldBackup([string]$name) {
  Get-ChildItem -LiteralPath $BackupDir -File |
    Where-Object { $_.Name -match "^$name-[0-9]{8}-[0-9]{6}\.vhdx$" } |
    Sort-Object Name -Descending | Select-Object -Skip 1 |
    ForEach-Object { Remove-Item -LiteralPath $_.FullName }
}
function Invoke-Diskpart([string[]]$lines) {
  # The command file lives next to the script, where only administrators can change it.
  $dp = Join-Path $StateDir 'diskpart.txt'
  $lines | Set-Content -LiteralPath $dp -Encoding ASCII
  try {
    $out = & $Diskpart /s $dp 2>&1
    return @{ Code = $LASTEXITCODE; Out = ($out -join ' ') }
  }
  finally { Remove-Item -LiteralPath $dp -ErrorAction SilentlyContinue }
}
function Dismount-Disk([string]$path) {
  try { $null = Invoke-Diskpart @("select vdisk file=`"$path`"", 'detach vdisk') } catch { }
}

$report = @()
$code = 0
$mutex = $null
$stoppedFleet = $false
$startDocker = $false
$dockerStopped = $false
try {
  foreach ($t in $Targets) {
    if (-not (Test-Path -LiteralPath $t.Path)) { throw "not found: $($t.Path)" }
    if ((Test-Link $t.Path) -or (Test-Link (Split-Path -Parent $t.Path))) { throw "a link in the path: $($t.Path)" }
  }

  if ($Check) {
    $need = 0
    $wslGoing = $false
    foreach ($t in $Targets) {
      $size = Get-SizeGB $t.Path
      $d = Get-Decision $t $size $wslGoing
      if ($t.Name -eq 'wsl') { $wslGoing = $d.Go }
      if ($d.Go) { $need += $size }
      "check $($t.Name): size=$size GB, file free=$(Test-Free $t.Path), worth it=$($d.Go) ($($d.Why))"
    }
    "check running: WSL=$(Test-WslRunning), Docker Desktop=$(Test-DockerRunning)"
    "check fleet: quiet=$(Test-Quiet), state file read=$($null -ne (Read-State $StaleMinutes))"
    $p = Get-BackupProblem $need
    if ($null -eq $p) { $p = 'none' }
    "check backup folder: problem=$p, needed=$need GB"
    if ($p -eq 'none') { "check unverified backups: $(@(Get-Unverified) -join ', ')" }
    "check helper task: present=$([bool](Get-ScheduledTask -TaskName $HelperTask -ErrorAction SilentlyContinue))"
    exit 0
  }

  $mutex = New-Object System.Threading.Mutex($false, 'Global\compact-wsl')
  try { $mine = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
  if (-not $mine) { $mutex = $null; exit 0 }

  # 0. A half-made backup is never usable. Only one run holds the mutex, so none is being written now.
  if ((Test-Path -LiteralPath $BackupDir -PathType Container) -and -not (Test-Link $BackupDir)) {
    Get-ChildItem -LiteralPath $BackupDir -File |
      Where-Object { $_.Name -match '^(wsl|docker)-[0-9]{8}-[0-9]{6}\.vhdx\.partial$' } |
      ForEach-Object { Remove-Item -LiteralPath $_.FullName; Write-Log "removed a half-made backup: $($_.Name)" }
  }

  # 1. Clean up after a run that was killed or lost power. Do not continue in the same run.
  $broken = @($Targets | Where-Object { Test-Path -LiteralPath (Join-Path $StateDir "running-$($_.Name).txt") })
  if ($broken.Count -gt 0) {
    foreach ($t in $broken) {
      $marker = Join-Path $StateDir "running-$($t.Name).txt"
      $step = Get-Content -LiteralPath $marker -TotalCount 1
      Dismount-Disk $t.Path
      Remove-Item -LiteralPath $marker
      Write-Log "FAIL: [$($t.Name)] the previous run was interrupted while: $step"
      Set-FailMark "[$($t.Name)] the previous run was interrupted while: $step"
    }
    throw 'recovered from an interrupted run; nothing else done'
  }

  # 2. Time window and need.
  $hour = (Get-Date).Hour
  if (-not $Force -and ($hour -lt $WindowStart -or $hour -ge $WindowEnd)) { $report += 'outside the time window'; exit 0 }
  $todo = @()
  $wslGoing = $false
  foreach ($t in $Targets) {
    $size = Get-SizeGB $t.Path
    $d = Get-Decision $t $size $wslGoing
    if ($t.Name -eq 'wsl') { $wslGoing = $d.Go }
    $report += "$($t.Name) size=$size GB worth it=$($d.Go) ($($d.Why))"
    if ($d.Go) { $todo += $t }
  }
  if ($todo.Count -eq 0) { exit 0 }

  # 3. The backup folder must be safe before anything is stopped.
  $need = ($todo | ForEach-Object { Get-SizeGB $_.Path } | Measure-Object -Sum).Sum
  $p = Get-BackupProblem $need
  if ($null -ne $p) { throw "backup not possible: $p" }
  $left = @(Get-Unverified)
  if ($left.Count -gt 0) { throw "no new backup: $($left -join ', ') was never checked; look at it first" }

  # 4. A running fleet is stopped only when it says it has been quiet, twice, three minutes apart.
  if (Test-WslRunning) {
    if (-not $Force -and (Get-AgeDays 'last-stop.txt') -lt $StopEveryDays) { $report += 'skip: stopped recently'; exit 0 }
    while (-not (Test-Quiet)) {
      if ((Get-Date).Hour -ge $WaitQuietUntil -or $Force) { $report += 'skip: the fleet is not quiet'; exit 0 }
      Start-Sleep -Seconds 300
    }
    $first = (Read-State $StaleMinutes).Since
    Start-Sleep -Seconds 180
    if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) { $report += 'skip: work started again'; exit 0 }
    if (-not $Force) {
      if (-not (Test-Idle)) { $report += 'skip: someone used the keyboard or mouse'; exit 0 }
      if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) { $report += 'skip: work started again'; exit 0 }
    }
    if (Test-DockerRunning) {
      $startDocker = $true
      $dockerStopped = $true
      Start-Helper 'stop-docker'
      foreach ($i in 1..24) { if (-not (Test-DockerRunning)) { break }; Start-Sleep -Seconds 5 }
      if (Test-DockerRunning) { throw 'Docker Desktop did not stop' }
      if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) {
        $report += 'skip: work started again'
        Start-Helper 'start-docker'
        $dockerStopped = $false
        exit 0
      }
    }
    'attempt' | Set-Content -LiteralPath (Join-Path $StateDir 'last-stop.txt')
    $stoppedFleet = $true
    & $WslExe --shutdown
  }
  elseif (Test-DockerRunning) {
    # Ubuntu is down but someone is using Docker: leave it alone.
    $report += 'skip: Docker Desktop is in use'; exit 0
  }
  elseif (-not $Force -and -not (Test-Idle)) {
    # WSL was shut down by hand, perhaps for a game: do not load the disks under the player.
    $report += 'skip: someone used the keyboard or mouse'; exit 0
  }

  # 5. Back up, compare, compact. One disk at a time.
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  foreach ($t in $todo) {
    $name = $t.Name
    if (-not (Wait-Free $t.Path)) { throw "[$name] vhdx is still in use" }
    $marker = Join-Path $StateDir "running-$name.txt"
    'attempt' | Set-Content -LiteralPath (Join-Path $StateDir "last-$name.txt")
    # The marker survives only if this process is killed; an ordinary error removes it.
    try {
      'backup' | Set-Content -LiteralPath $marker
      Backup-Disk $t $stamp
      'compact' | Set-Content -LiteralPath $marker
      $before = Get-SizeGB $t.Path
      $r = Invoke-Diskpart @(
        "select vdisk file=`"$($t.Path)`"",
        'attach vdisk readonly',
        'compact vdisk',
        'detach vdisk'
      )
      if ($r.Code -ne 0) {
        Dismount-Disk $t.Path
        throw "[$name] diskpart failed (exit $($r.Code)): $($r.Out)"
      }
    }
    finally { Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue }
    $after = Get-SizeGB $t.Path
    Write-Log "compact ${name}: $before GB -> $after GB"
    $report += "$name $before GB -> $after GB"
  }

  # 6. Start and check, then delete older backups. A failed check keeps every backup.
  $since = Get-Date
  $mode = 'verify'
  if ($stoppedFleet) { $mode = 'resume'; if ($startDocker) { $mode = 'resume-docker' } }
  $stoppedFleet = $false
  $dockerStopped = $false
  Start-Helper $mode
  $answer = Wait-Resume $since 15
  if ($answer -cnotmatch '\Aok [0-9]{1,12}\z') {
    $why = 'no answer'
    if ($answer -match '^ng [0-9]{1,12} ([A-Za-z0-9 .:-]{1,80})$') { $why = $Matches[1] }
    throw "the check after compaction failed ($why); all backups are kept"
  }
  foreach ($t in $todo) {
    "$($t.Name)-$stamp.vhdx" | Set-Content -LiteralPath (Join-Path $StateDir "verified-$($t.Name).txt") -Encoding ASCII
    Remove-OldBackup $t.Name
  }
  Remove-Item -LiteralPath $FailMark -ErrorAction SilentlyContinue
}
catch {
  $code = 1
  $report += "FAIL: $($_.Exception.Message)"
  if (-not $Check) {
    Write-Log "FAIL: $($_.Exception.Message)"
    Set-FailMark $_.Exception.Message
  }
}
finally {
  # If we stopped something and then gave up, ask the helper to start it again.
  try {
    if ($stoppedFleet) { if ($startDocker) { Start-Helper 'resume-docker' } else { Start-Helper 'resume' } }
    elseif ($dockerStopped) { Start-Helper 'start-docker' }
  }
  catch { Write-Log "FAIL: could not start the helper: $($_.Exception.Message)" }
  if ($null -ne $mutex) {
    @("$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')") + $report |
      Set-Content -LiteralPath $Status -Encoding UTF8 -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex()
  }
}
if ($Check -and $code -ne 0) { $report }
exit $code

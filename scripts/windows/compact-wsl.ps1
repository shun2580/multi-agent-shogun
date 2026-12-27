<#
compact-wsl.ps1 (version 2)
One run does: decide, wait for the fleet to be quiet, trim the Ubuntu file system, stop WSL,
back up to D:, verify the copy, compact, start and check, then delete older backups. Meant for Task Scheduler, elevated.
With -Force -Shrink (by hand only) the Ubuntu virtual disk is shrunk between the verified copy and
the compaction. A shrink that is cut in the middle can break the file system, so it is never
stopped: when it does not answer in time, everything is left exactly as it is.

It never starts a WSL distro and never runs docker itself: both would give user-writable code
administrator rights. Those steps go to the helper task, which runs with limited rights.
The trim needs root inside Ubuntu, so it is the helper's too: one fixed command, no input.

Result log  : C:\WSL\compact.log      (compactions and failures only)
On failure  : C:\WSL\compact.FAILED   (the 'shogun' function in ~/.bashrc shows it in red)
Last status : compact.status next to this script
State       : last-*.txt, gain-*.txt, running-*.txt, helper-mode.txt next to this script
              (administrators only). gain-*.txt is what the last compaction gave back, in bytes.

Inputs written without administrator rights, so not trusted:
  C:\WSL\wsl-state.txt  "<used bytes> <quiet since> <written at>"  (digits only)
                        used bytes = the 1 MiB slots of the Ubuntu file system that are not all free
  C:\WSL\resume.txt     "ok <time>" after the disk, the tools and (on resume) the fleet were checked,
                        otherwise "ng <time> <why>"
  C:\WSL\idle.txt       seconds since the last key or mouse input, measured by the helper

A backup whose disk was never checked afterwards (verified-*.txt) blocks further backups,
so a repeating failure cannot fill D:. A person has to look and release it.

Manual use (administrator window):
  -Check   reads only: shows every judgment and writes, stops and deletes nothing
  -Force   ignores the time window and the need judgment; every other guard stays
  -Shrink  only together with -Force: shrink the Ubuntu virtual disk to 256 GB before compacting
#>
param([switch]$Force, [switch]$Check, [switch]$Shrink)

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

$MinReclaimGB   = 30    # compact when (vhdx size - used 1 MiB slots inside) is at least this
$SmallGainGB    = 10    # a compaction that gave back less than this was not worth a stop
$SmallRetryDays = 30    # after such a run, an estimate alone is not trusted again for this long
$SmallProbeDays = 90    # after such a run, the attempts without an estimate wait this long
$FstrimMinutes  = 10    # wait this long for the trim before a stop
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
$ShrinkGB       = 256   # -Shrink: the size the helper shrinks the Ubuntu disk to (written there too)
$ShrinkMinutes  = 180   # wait this long for the shrink; it is never stopped

$Targets = @(
  @{ Name = 'wsl';    Path = 'C:\WSL\Ubuntu\ext4.vhdx';                                       LimitGB = 100 },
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
# What the last compaction of this disk gave back, or $null when it was never measured.
function Get-LastGainGB([string]$name) {
  $p = Join-Path $StateDir "gain-$name.txt"
  if (-not (Test-Path -LiteralPath $p)) { return $null }
  $line = [string](Get-Content -LiteralPath $p -TotalCount 1)
  if ($line -notmatch '^-?[0-9]{1,15}$') { return $null }
  return [math]::Round([double]$line / 1GB, 1)
}
# Returns @{ Go; Why } from size and history (not from what is running).
function Get-Decision($t, [double]$size, [bool]$wslGoing) {
  if ($Force) { return @{ Go = $true; Why = 'forced' } }
  if ($size -le $t.LimitGB) { return @{ Go = $false; Why = 'under limit' } }
  $days = Get-AgeDays "last-$($t.Name).txt"
  if ($days -lt 1) { return @{ Go = $false; Why = 'cooldown' } }
  # A disk that gave little back the last time is left alone longer, so that it is not stopped
  # again and again for nothing.
  $last = Get-LastGainGB $t.Name
  $small = ($null -ne $last) -and ($last -lt $SmallGainGB)
  $retry = $RetryDays
  $maxSkip = $MaxSkipDays
  $dockerEvery = $DockerEveryDays
  $together = $RetryDays
  if ($small) {
    $retry = $SmallProbeDays
    $maxSkip = $SmallProbeDays
    $dockerEvery = $SmallProbeDays
    $together = $SmallRetryDays
  }
  if ($t.Name -ne 'wsl') {
    if ($days -ge $dockerEvery) { return @{ Go = $true; Why = "no attempt for $dockerEvery days" } }
    if ($wslGoing -and $days -ge $together) { return @{ Go = $true; Why = 'together with Ubuntu' } }
    return @{ Go = $false; Why = 'waits for an Ubuntu run' }
  }
  else {
    $q = Read-State ($UsedMaxDays * 24 * 60)
    # The used slots can exceed the file size (parts of the file system were never written to the
    # disk), so a negative estimate is an answer too: nothing to gain.
    if ($null -ne $q -and ($q.Used / 1GB) -ge 1) {
      $gain = [math]::Round($size - $q.Used / 1GB, 1)
      if ($gain -ge $MinReclaimGB) {
        if ($small -and $days -lt $SmallRetryDays) {
          return @{ Go = $false; Why = "estimated gain $gain GB, but the last run gave back $last GB" }
        }
        return @{ Go = $true; Why = "estimated gain $gain GB" }
      }
      if ($days -ge $maxSkip) { return @{ Go = $true; Why = "no attempt for $maxSkip days" } }
      return @{ Go = $false; Why = "estimated gain $gain GB" }
    }
  }
  if ($days -ge $retry) { return @{ Go = $true; Why = "no attempt for $retry days" } }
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
# Asks the helper to trim the Ubuntu file system and waits for it. Returns '' when it worked, else
# why not. The result comes from Task Scheduler, not from a file that could be written by others.
function Invoke-Trim {
  try {
    $since = (Get-Date).AddSeconds(-2)
    Start-Helper 'trim'
    $end = (Get-Date).AddMinutes($FstrimMinutes)
    while ((Get-Date) -lt $end) {
      Start-Sleep -Seconds 5
      $i = Get-ScheduledTaskInfo -TaskName $HelperTask
      $state = (Get-ScheduledTask -TaskName $HelperTask).State
      # 267009: running. 267045: accepted but not started yet (the state is then Queued).
      if ($i.LastRunTime -ge $since -and $i.LastTaskResult -ne 267009 -and $i.LastTaskResult -ne 267045 -and
          $state -ne 'Running' -and $state -ne 'Queued') {
        if ($i.LastTaskResult -eq 0) { return '' }
        return "result $($i.LastTaskResult)"
      }
    }
    Stop-ScheduledTask -TaskName $HelperTask
    return "not done within $FstrimMinutes minutes"
  }
  catch { return "$($_.Exception.Message)" }
}
# Waits up to 2 minutes until no run of the helper task is left. The task says Running while any of
# its runs is alive, so a shrink asked on top of a stuck one would never be seen to end.
function Wait-Helper {
  foreach ($i in 1..24) {
    if ((Get-ScheduledTask -TaskName $HelperTask).State -eq 'Ready') { return $true }
    Start-Sleep -Seconds 5
  }
  return $false
}
# The virtual size of a disk in GB (not the size of the file), or $null when Windows cannot tell.
function Get-VirtualGB([string]$p) {
  try {
    $size = (Get-DiskImage -ImagePath $p).Size
    if ($size -gt 0) { return [math]::Round($size / 1GB, 1) }
  }
  catch { }
  return $null
}
function Test-HelperShrink {
  [bool](Select-String -LiteralPath (Join-Path $StateDir 'wsl-helper.ps1') -SimpleMatch "'shrink'" -Quiet -ErrorAction SilentlyContinue)
}
# Asks the helper to shrink the Ubuntu disk and waits. Returns the helper's code (0, 30, 31, 32),
# or -1: no answer in time, or the task ended some other way, so the shrink may still be running.
# It never stops the task and never touches WSL.
function Invoke-Shrink {
  $since = (Get-Date).AddSeconds(-2)
  Start-Helper 'shrink'
  $end = (Get-Date).AddMinutes($ShrinkMinutes)
  while ((Get-Date) -lt $end) {
    Start-Sleep -Seconds 15
    try {
      $i = Get-ScheduledTaskInfo -TaskName $HelperTask
      $state = (Get-ScheduledTask -TaskName $HelperTask).State
    }
    catch { continue }
    # Only 'Ready' counts as ended: Running, Queued and anything unknown keep waiting.
    if ($i.LastRunTime -ge $since -and $i.LastTaskResult -ne 267009 -and $i.LastTaskResult -ne 267045 -and
        $state -eq 'Ready') {
      if (@(0, 30, 31, 32) -contains $i.LastTaskResult) { return [int]$i.LastTaskResult }
      return -1
    }
  }
  return -1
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
$trimNote = ''
$shrinkPending = $false   # true while a shrink may be running: then nothing may be touched
$shrinkError = ''
if ($Shrink -and -not $Force) { '-Shrink needs -Force; nothing was done'; exit 1 }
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
    $wslPath = ($Targets | Where-Object { $_.Name -eq 'wsl' }).Path
    $v = Get-VirtualGB $wslPath
    $vs = 'unknown'
    if ($null -ne $v) { $vs = "$v GB" }
    $m = Join-Path $StateDir 'running-wsl.txt'
    $left = (Test-Path -LiteralPath $m) -and ([string](Get-Content -LiteralPath $m -TotalCount 1) -eq 'shrink')
    "check shrink: virtual size=$vs, target=$ShrinkGB GB, would shrink=$($null -eq $v -or $v -gt $ShrinkGB), helper ready=$(Test-HelperShrink), unfinished=$left"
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
      if ($step -eq 'shrink') {
        # The shrink is never stopped, so it may still be running. Leave the disk and the marker.
        throw "[$($t.Name)] a shrink was left unfinished; do not shut WSL down. Look at it, then delete running-$($t.Name).txt"
      }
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
  if ($Shrink -and -not (Test-HelperShrink)) { throw 'the helper has no shrink mode; copy the new wsl-helper.ps1 first' }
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
    # Trim while Ubuntu is still up: freed pieces smaller than the discard of one deletion are
    # handed down only by this. A nightly run that cannot trim stops nothing.
    $why = Invoke-Trim
    if ($why -ne '') {
      if (-not $Force) { throw "the trim failed ($why); nothing was stopped" }
      Write-Log "the trim failed ($why); going on without it"
      $trimNote = ", trim failed"
    }
    $report += "trim: $(if ($why -eq '') { 'done' } else { $why })"
    # The trim can raise the 5 minute load and so end the quiet period. Give the state file time to
    # show it, then wait for a new quiet period of the same length instead of accepting less.
    Start-Sleep -Seconds 90
    if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) {
      $end = (Get-Date).AddMinutes($QuietMinutes + 15)
      while (-not (Test-Quiet)) {
        if ((Get-Date) -ge $end -or (-not $Force -and (Get-Date).Hour -ge $WindowEnd)) {
          $report += 'skip: the fleet did not get quiet again after the trim'; exit 0
        }
        Start-Sleep -Seconds 60
      }
      $first = (Read-State $StaleMinutes).Since
      Start-Sleep -Seconds 180
      if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) { $report += 'skip: work started again'; exit 0 }
    }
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
      $before = Get-SizeGB $t.Path
      $beforeBytes = (Get-Item -LiteralPath $t.Path).Length
      if ($Shrink -and $name -eq 'wsl') {
        # A size that cannot be read is not a reason to give up: the same size again moves nothing,
        # and the stop and the backup are already behind us.
        $virtual = Get-VirtualGB $t.Path
        $from = 'unknown'
        if ($null -ne $virtual) { $from = "$virtual GB" }
        if ($null -ne $virtual -and $virtual -le $ShrinkGB) { $report += "shrink: not needed, the virtual size is $virtual GB" }
        elseif (-not (Wait-Helper)) { $shrinkError = 'the helper task is still busy' }
        else {
          'shrink' | Set-Content -LiteralPath $marker
          foreach ($attempt in 1..2) {
            $shrinkPending = $true
            $result = Invoke-Shrink
            if ($result -lt 0) {
              throw "[$name] the shrink gave no answer and may still be running; do not shut WSL down, do not turn the PC off"
            }
            $shrinkPending = $false
            & $WslExe --shutdown
            if (-not (Wait-Free $t.Path)) { throw "[$name] vhdx is still in use after the shrink" }
            if ($result -ne 30) { break }
          }
          if ($result -ne 0) { $shrinkError = "helper result $result" }
          else {
            Write-Log "shrink ${name}: virtual size $from -> $ShrinkGB GB"
            $report += "shrink: $from -> $ShrinkGB GB"
          }
        }
        # A failed shrink: no compaction, no further disk. Start, check and keep every backup.
        if ($shrinkError -ne '') { break }
      }
      'compact' | Set-Content -LiteralPath $marker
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
    finally {
      if (-not $shrinkPending) { Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue }
    }
    $after = Get-SizeGB $t.Path
    "$($beforeBytes - (Get-Item -LiteralPath $t.Path).Length)" |
      Set-Content -LiteralPath (Join-Path $StateDir "gain-$name.txt") -Encoding ASCII
    $note = ''
    if ($name -eq 'wsl') { $note = $trimNote }
    Write-Log "compact ${name}: $before GB -> $after GB$note"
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
    $alsoShrink = ''
    if ($shrinkError -ne '') { $alsoShrink = "; the shrink had failed too ($shrinkError)" }
    throw "the check after compaction failed ($why); all backups are kept$alsoShrink"
  }
  if ($shrinkError -ne '') {
    throw "the shrink failed ($shrinkError); the check after it passed, nothing was compacted and all backups are kept"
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
    if ($shrinkPending) { Write-Log 'the helper was not asked to start anything: a shrink may still be running' }
    elseif ($stoppedFleet) { if ($startDocker) { Start-Helper 'resume-docker' } else { Start-Helper 'resume' } }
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

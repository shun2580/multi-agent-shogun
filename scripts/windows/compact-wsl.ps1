<#
compact-wsl.ps1 (version 3)
One run does: decide, wait for the fleet to be quiet, clean up and trim the Ubuntu file system,
stop WSL, back up to D:, verify the copy, repack (shrink the Ubuntu disk close to what it holds
and grow it back), compact, start and check, then delete older backups. Meant for Task Scheduler,
elevated. A resize that is cut in the middle can break the file system, so it is never stopped;
when resize2fs fails after it had started, nothing is started again: the disk has to be restored.
Before the real disk is ever resized, a small test distribution is repacked twice (-SelfTest);
the run goes on only when that passed for the WSL version that is installed now.
What a test that did not pass left (registration, disk, copies) is never removed by this tool: the
next test stops there until a person has removed it.

It never starts a WSL distro and never runs docker itself: both would give user-writable code
administrator rights. Those steps go to the helper task, which runs with limited rights.
The trim needs root inside Ubuntu, so it is the helper's too: one fixed command, no input.

Result log  : C:\WSL\compact.log      (compactions and failures only)
On failure  : C:\WSL\compact.FAILED   (the 'shogun' function in ~/.bashrc shows it in red)
Last status : compact.status next to this script
State       : last-*.txt, gain-*.txt, running-*.txt, helper-mode.txt next to this script
              (administrators only). gain-*.txt is what the last compaction gave back, in bytes.

Inputs written without administrator rights, so not trusted:
  C:\WSL\wsl-state.txt  "<used bytes> <quiet since> <written at>" (digits only), followed by
                        "<target GB> <bytes the disk would take after a repack>" when it knows
  C:\WSL\resume.txt     "ok <time>", at times followed by " root_gb=<size of / in GB>", after the
                        disk, the tools and (on resume) the fleet were checked,
                        otherwise "ng <time> <why>"
  C:\WSL\idle.txt       seconds since the last key or mouse input, measured by the helper
  C:\WSL\resize-min.txt the minimum size a refused resize named (digits only, for the log)
  C:\WSL\shrinktest     the self test's own folder and its test disk

A backup whose disk was never checked afterwards (verified-*.txt) blocks further backups,
so a repeating failure cannot fill D:. A person has to look and release it.

Manual use (administrator window):
  -Check     reads only: shows every judgment and writes, stops and deletes nothing
  -SelfTest  stops WSL and Docker, repacks a small test distribution twice, then restores it
             from a copy the way a backup would be restored, and starts them again.
             Never touches the Ubuntu disk. Exit 0: passed.
  -Force     ignores the time window and the need judgment; every other guard stays
#>
param([switch]$Force, [switch]$Check, [switch]$SelfTest)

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

$MinReclaimGB   = 10    # stop when the Ubuntu disk file would get at least this much smaller
$SmallGainGB    = 5     # a compaction that gave back less than this was not worth a stop
$SmallRetryDays = 30    # after such a run, an estimate alone is not trusted again for this long
$SmallProbeDays = 90    # after such a run, the Docker attempts wait this long
$FstrimMinutes  = 10    # wait this long for the trim before a stop
$RetryDays      = 7     # the Docker disk goes along with an Ubuntu run this often at most
$UsedMaxDays    = 3     # an older used figure is ignored
$StopEveryDays  = 3     # stop a running fleet at most this often
$WindowStart    = 3     # local hour: the chain may start from here
$WindowEnd      = 6     # and not at or after this hour
$WaitQuietUntil = 5     # keep waiting for a quiet fleet until this hour
$StopUntil      = 5     # nothing is stopped at or after this hour
$QuietMinutes   = 30    # the fleet must have been quiet this long
$StaleMinutes   = 3     # an older state file means "not quiet"
$SpareGB        = 20    # free space to keep on D: after the backup
$IdleMinutes    = 30    # no key or mouse input on Windows for this long
$DockerEveryDays = 30   # the Docker disk alone stops the fleet at most this often
$GrowGB         = 256   # the virtual size of the Ubuntu disk after a repack
$RegrowGB       = 257   # one more than that: certainly the growing direction after a failed grow
$RootMinGB      = 200   # a / smaller than this was not grown back: the next run only grows it
$MinFactor      = 1.05  # a refused size names the minimum; ask for that and this much room
$Ladder         = 1.12, 1.3, 1.5, 1.8   # when it names nothing believable: these times the first size
$StepGainGB     = 2     # the second shrink is left out unless it takes at least this much off
$GrowTries      = 2     # nights in a row the file system may fail to grow back before it is left alone
$TargetMinGB    = 16    # a target outside these two is not believed: compact only
$TargetMaxGB    = 200
$ResizeMinutes  = 180   # wait this long for a resize; it is never stopped
$ForceMinutes   = 60    # with -Force after the stop hour, wait this long for the clean up
$TestDir        = 'C:\WSL\shrinktest'
$TestDisk       = 'C:\WSL\shrinktest\ext4.vhdx'
$TestGB         = 16    # the virtual size of the test disk
$TestAskGB      = 1     # the first size asked for on the test disk: refused, so the refusal is read
# What a round writes into the test disk: this many pairs of a file that is removed again and one
# that stays. Every 1 MiB block of the virtual disk keeps one small file, so that compacting alone
# gives back almost nothing.
$TestDropKB     = 896
$TestKeepKB     = 128
$TestPairs      = 8192
$TestGainGB     = 0.25  # a repack must give back more than compacting alone, by more than this
$TestFreeGB     = 30    # free space needed on C: for the test disk
$TestMinutes    = 90    # wait this long for one step of the test (nobody has timed a real one)
$MinFile        = 'C:\WSL\resize-min.txt'   # digits only, written by the helper
$WslProgram     = 'C:\Program Files\WSL\wsl.exe'   # its file version is the WSL version
$AlertText      = 'WSL disk resize failed. Do NOT open shogun or Ubuntu until the disk is restored. Read C:\WSL\wsl-restore.md'

$Targets = @(
  @{ Name = 'wsl';    Path = 'C:\WSL\Ubuntu\ext4.vhdx';                                       LimitGB = 0 },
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
# Returns the numbers of the state file, or $null if missing, odd or too old. Target and After are
# $null when the writer could not work out a repack.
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
    if ($text -notmatch '^([0-9]{1,15}) ([0-9]{1,12}) ([0-9]{1,12})( ([0-9]{1,4}) ([0-9]{1,15}))?$') { return $null }
    $q = @{ Used = [double]$Matches[1]; Since = [long]$Matches[2]; At = [long]$Matches[3]; Target = $null; After = $null }
    if ($Matches[4]) { $q.Target = [int]$Matches[5]; $q.After = [double]$Matches[6] }
    return $q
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
# One line of digits in a file of this folder, or $null.
function Read-Number([string]$path) {
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  if (Test-Link $path) { return $null }
  $line = [string](Get-Content -LiteralPath $path -TotalCount 1)
  if ($line -notmatch '^[0-9]{1,15}$') { return $null }
  return [double]$line
}
# The size of / in GB that the last check reported, or $null when it never did.
function Get-RootGB { Read-Number (Join-Path $StateDir 'root-wsl.txt') }
function Test-GrowOnly {
  $r = Get-RootGB
  return ($null -ne $r -and $r -lt $RootMinGB)
}
# Nights in a row on which growing back failed.
function Get-GrowFails {
  $n = Read-Number (Join-Path $StateDir 'grow-fails.txt')
  if ($null -eq $n) { return 0 }
  return [int]$n
}
function Add-GrowFail { "$((Get-GrowFails) + 1)" | Set-Content -LiteralPath (Join-Path $StateDir 'grow-fails.txt') -Encoding ASCII }
function Set-Grown([int]$gb) {
  "$gb" | Set-Content -LiteralPath (Join-Path $StateDir 'root-wsl.txt') -Encoding ASCII
  '0' | Set-Content -LiteralPath (Join-Path $StateDir 'grow-fails.txt') -Encoding ASCII
}
# What the Ubuntu disk file would give back, in GB, or $null when the state file cannot say.
function Get-Estimate([double]$size) {
  $q = Read-State ($UsedMaxDays * 24 * 60)
  if ($null -eq $q -or $null -eq $q.Target -or ($q.Used / 1GB) -lt 1) { return $null }
  return [math]::Round($size - $q.After / 1GB, 1)
}
# Returns @{ Go; Why; Reason } from size and history (not from what is running).
function Get-Decision($t, [double]$size, [bool]$wslGoing) {
  if ($Force) { return @{ Go = $true; Why = 'forced'; Reason = 'done' } }
  # A file system left small after a failed grow comes before every other judgment.
  if ($t.Name -eq 'wsl' -and (Test-GrowOnly)) {
    if ((Get-GrowFails) -ge $GrowTries) {
      return @{ Go = $false; Why = "the file system was not grown back and growing failed $GrowTries nights; a person has to look"; Reason = 'grow-stopped' }
    }
    return @{ Go = $true; Why = 'the file system was not grown back'; Reason = 'done' }
  }
  if ($t.LimitGB -gt 0 -and $size -le $t.LimitGB) { return @{ Go = $false; Why = 'under limit'; Reason = 'below-line' } }
  $days = Get-AgeDays "last-$($t.Name).txt"
  if ($days -lt 1) { return @{ Go = $false; Why = 'cooldown'; Reason = 'cooldown' } }
  # A disk that gave little back the last time is left alone longer, so that it is not stopped
  # again and again for nothing.
  $last = Get-LastGainGB $t.Name
  $small = ($null -ne $last) -and ($last -lt $SmallGainGB)
  $dockerEvery = $DockerEveryDays
  $together = $RetryDays
  if ($small) {
    $dockerEvery = $SmallProbeDays
    $together = $SmallRetryDays
  }
  if ($t.Name -ne 'wsl') {
    if ($days -ge $dockerEvery) { return @{ Go = $true; Why = "no attempt for $dockerEvery days"; Reason = 'done' } }
    if ($wslGoing -and $days -ge $together) { return @{ Go = $true; Why = 'together with Ubuntu'; Reason = 'done' } }
    return @{ Go = $false; Why = 'waits for an Ubuntu run'; Reason = 'below-line' }
  }
  # Without an estimate nothing is stopped for the Ubuntu disk.
  $gain = Get-Estimate $size
  if ($null -eq $gain) { return @{ Go = $false; Why = 'no estimate'; Reason = 'no-estimate' } }
  if ($gain -lt $MinReclaimGB) { return @{ Go = $false; Why = "estimated gain $gain GB"; Reason = 'below-line' } }
  if ($small -and $days -lt $SmallRetryDays) {
    return @{ Go = $false; Why = "estimated gain $gain GB, but the last run gave back $last GB"; Reason = 'small-last' }
  }
  return @{ Go = $true; Why = "estimated gain $gain GB"; Reason = 'done' }
}
# The target of the repack in GB, or $null when there is nothing to repack to.
function Get-Target {
  $q = Read-State ($UsedMaxDays * 24 * 60)
  if ($null -eq $q -or $null -eq $q.Target) { return $null }
  if ($q.Target -lt $TargetMinGB -or $q.Target -gt $TargetMaxGB) { return $null }
  return [int]$q.Target
}
function Get-WslVersion {
  try { return [string](Get-Item -LiteralPath $WslProgram).VersionInfo.FileVersion }
  catch { return '' }
}
function Read-Mark([string]$name) {
  $p = Join-Path $StateDir $name
  if (-not (Test-Path -LiteralPath $p)) { return '' }
  return ([string](Get-Content -LiteralPath $p -TotalCount 1)).Trim()
}
# 'passed', 'failed' or 'untested' for the WSL version installed now.
function Get-SelfTestState {
  $v = Get-WslVersion
  if ($v -eq '') { return 'failed' }
  if ((Read-Mark 'selftest.ok') -eq $v) { return 'passed' }
  if ((Read-Mark 'selftest.ng') -eq $v) { return 'failed' }
  return 'untested'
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
function Test-HelperCurrent {
  [bool](Select-String -LiteralPath (Join-Path $StateDir 'wsl-helper.ps1') -SimpleMatch 'helper-version: 3' -Quiet -ErrorAction SilentlyContinue)
}
# Asks the helper for one mode and waits until $end. Returns its exit code, or -1 when it did not
# end in time. It never stops the task.
function Invoke-HelperMode([string]$mode, [datetime]$end) {
  $since = (Get-Date).AddSeconds(-2)
  Start-Helper $mode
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
      # How long each step takes is measured here, on the real machine.
      Write-Log "helper ${mode}: code $($i.LastTaskResult) after $([int]((Get-Date) - $since).TotalSeconds) s"
      return [int]$i.LastTaskResult
    }
  }
  Write-Log "helper ${mode}: no end after $([int]((Get-Date) - $since).TotalSeconds) s"
  return -1
}
# Asks the helper to resize a disk. Returns its code (0 done, 30 stopped at the file system check,
# 31 failed after resize2fs had started or nobody can tell, 32 ended before it started, 33 refused
# as too small), or -1: no answer in time, or the task ended some other way, so the resize may still
# be running. It never stops the task and never touches WSL.
function Invoke-Resize([string]$mode, [int]$minutes) {
  $result = Invoke-HelperMode $mode ((Get-Date).AddMinutes($minutes))
  if (@(0, 30, 31, 32, 33) -contains $result) { return $result }
  return -1
}
# One resize of the Ubuntu disk, with the marker, the second try after a stop at the check, and
# WSL shut down again after it. Sets $script:shrinkPending while it may be running.
function Invoke-Step([string]$path, [string]$marker, [string]$step, [int]$gb) {
  if (-not (Wait-Helper)) { return 32 }
  $step | Set-Content -LiteralPath $marker
  foreach ($attempt in 1..2) {
    $script:shrinkPending = $true
    $result = Invoke-Resize "resize $gb" $ResizeMinutes
    if ($result -lt 0) {
      throw "[wsl] the $step to $gb GB gave no answer and may still be running; do not shut WSL down, do not turn the PC off"
    }
    $script:shrinkPending = $false
    if ($result -eq 31) {
      $script:holdDown = $true
      throw "[wsl] the $step to $gb GB failed after resize2fs had started; do NOT open shogun or Ubuntu: restore the disk (C:\WSL\wsl-restore.md)"
    }
    # From here / is this small until it is grown back: a run that stops in between must know it.
    if ($result -eq 0 -and $step -ne 'grow') {
      "$gb" | Set-Content -LiteralPath (Join-Path $StateDir 'root-wsl.txt') -Encoding ASCII
    }
    $null = & $WslExe --shutdown
    if (-not (Wait-Free $path)) {
      $script:failReason = 'disk-busy'
      throw "[wsl] vhdx is still in use after the $step"
    }
    if ($result -eq 33) {
      # Kept for the record only: the sizes asked for do not depend on it.
      $min = Read-Number $MinFile
      if ($null -ne $min) { Write-Log "resize minimum reported for ${gb} GB: $min blocks" }
    }
    if ($result -ne 30) { break }
  }
  Write-Log "$step wsl: $gb GB, code $result"
  return $result
}
# One ask of a resize. $real is $null for the test disk, else @{ Path; Marker } of the real one.
function Invoke-Ask($real, [int]$step, [int]$gb) {
  if ($null -eq $real) { return Invoke-TestResize $gb }
  return Invoke-Step $real.Path $real.Marker "shrink$step" $gb
}
# The sizes to try after the first one was refused: what the refusal named plus some room, or, when
# it named nothing believable (more than was asked for, less than the disk has), up a ladder.
function Get-NextSizes([int]$ask, [double]$now) {
  $blocks = Read-Number $MinFile
  if ($null -ne $blocks) {
    $min = $blocks * 4096 / 1GB
    if ($min -gt $ask -and $min -lt $now) { return @([int][math]::Ceiling($min * $MinFactor)) }
  }
  return @($Ladder | ForEach-Object { [int][math]::Ceiling($ask * $_) } | Sort-Object -Unique)
}
# One shrink step. The tool decides how far: a size refused as too small changes nothing. Returns
# @{ Code; Size }: 0 it went to Size, 33 nothing was accepted or worth asking, else the failure.
function Invoke-Stage($real, [int]$step, [int]$ask, [double]$now) {
  # A size at or above the virtual size would make WSL grow instead: it is never asked for.
  $largest = $now - 0.1
  if ($step -eq 2) { $largest = $now - $StepGainGB }
  if ($ask -gt $largest) { return @{ Code = 33; Size = 0 } }
  $r = Invoke-Ask $real $step $ask
  if ($r -eq 0) { return @{ Code = 0; Size = $ask } }
  if ($r -ne 33) { return @{ Code = $r; Size = 0 } }
  foreach ($gb in (Get-NextSizes $ask $now)) {
    if ($gb -le $ask -or $gb -gt $largest) { continue }
    $r = Invoke-Ask $real $step $gb
    if ($r -eq 0) { return @{ Code = 0; Size = $gb } }
    if ($r -ne 33) { return @{ Code = $r; Size = 0 } }
  }
  return @{ Code = 33; Size = 0 }
}
# Shrinks the disk close to what it holds, in two steps, and grows it back. Returns @{ Error; Kind;
# Done; Why }: Error is '' unless a step failed with the contents intact; Why is the RESULT word when
# nothing was resized and nothing failed, else ''.
function Invoke-Repack([string]$path, [string]$marker, [int]$ask) {
  $virtual = Get-VirtualGB $path
  # Without the virtual size a shrink cannot be told from a grow.
  if ($null -eq $virtual) { return @{ Error = ''; Kind = ''; Done = 'the virtual size cannot be read, compacting only'; Why = 'size-unknown' } }
  $real = @{ Path = $path; Marker = $marker }
  $now = $virtual
  $shrunk = 0
  $script:stage1 = '-'
  $script:stage2 = '-'
  foreach ($step in 1, 2) {
    $s = Invoke-Stage $real $step $ask $now
    if ($s.Code -eq 33) { break }
    if ($s.Code -ne 0) { return @{ Error = "shrink${step}: helper code $($s.Code)"; Kind = 'shrink-check'; Done = '' } }
    $shrunk = $s.Size
    $now = $s.Size
    Set-Variable -Scope Script -Name "stage$step" -Value "$shrunk"
  }
  if ($shrunk -eq 0) { return @{ Error = ''; Kind = ''; Done = 'no smaller size was accepted, compacting only'; Why = 'refused' } }
  $r = Invoke-Step $path $marker 'grow' $GrowGB
  if ($r -ne 0) { Add-GrowFail; return @{ Error = "grow: helper code $r"; Kind = 'grow'; Done = '' } }
  Set-Grown $GrowGB
  return @{ Error = ''; Kind = ''; Done = "to $shrunk GB and back to $GrowGB GB"; Why = '' }
}
# A window with fixed words that stays on the screen.
function Show-Alert {
  Start-Process -FilePath 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' -ArgumentList '-NoProfile', '-NoExit', '-Command', "Write-Host -ForegroundColor Red '$AlertText'"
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
        if ($n -le 128 -and $text -cmatch '\A(ok [0-9]{1,12}( root_gb=[0-9]{1,6})?|ng [0-9]{1,12} [A-Za-z0-9 .:-]{1,80})\n\z') { return $Matches[1] }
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
  # 5.1 turns one line on stderr into an error when 'Stop' meets 2>&1.
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $Diskpart /s $dp 2>&1
    return @{ Code = $LASTEXITCODE; Out = ($out -join ' ') }
  }
  finally { Remove-Item -LiteralPath $dp -ErrorAction SilentlyContinue }
}
function Dismount-Disk([string]$path) {
  try { $null = Invoke-Diskpart @("select vdisk file=`"$path`"", 'detach vdisk') } catch { }
}
function Compact-Disk([string]$path) {
  try {
    $r = Invoke-Diskpart @(
      "select vdisk file=`"$path`"",
      'attach vdisk readonly',
      'compact vdisk',
      'detach vdisk'
    )
  }
  catch { Dismount-Disk $path; throw }
  if ($r.Code -ne 0) { Dismount-Disk $path }
  return $r
}

# ---- the self test ----
# Functions whose value is used throw away what the outside commands print ($null = ...).
function Say([string]$m) { Write-Host "selftest: $m" }
function Write-Mark([string]$name, [string]$value) { $value | Set-Content -LiteralPath (Join-Path $StateDir $name) -Encoding ASCII }
# One step of the test through the helper; '' when it worked.
function Invoke-TestStep([string]$mode) {
  $r = Invoke-HelperMode $mode ((Get-Date).AddMinutes($TestMinutes))
  if ($r -eq 0) { return '' }
  if ($r -eq 40) { return "${mode}: an earlier test left its disk behind; remove it by hand (unregister shogun-shrinktest with wsl.exe, then delete the folder $TestDir)" }
  return "${mode}: helper result $r"
}
function Stop-TestVm {
  $null = & $WslExe --shutdown
  if (-not (Wait-Free $TestDisk)) { return 'the test disk is still in use' }
  return ''
}
function Invoke-TestResize([int]$gb) {
  foreach ($attempt in 1..2) {
    $r = Invoke-Resize "test-resize $gb" $TestMinutes
    if ($r -ge 0) { $why = Stop-TestVm; if ($why -ne '') { throw $why } }
    if ($r -ne 30) { break }
  }
  return $r
}
function Invoke-TestCompact {
  $r = Compact-Disk $TestDisk
  if ($r.Code -ne 0) { throw "diskpart failed on the test disk (exit $($r.Code))" }
  return (Get-Item -LiteralPath $TestDisk).Length
}
function Get-TestProblem {
  if (-not (Test-HelperCurrent)) { return 'the helper is old; copy the new wsl-helper.ps1 first' }
  if ((Get-WslVersion) -eq '') { return 'the WSL version cannot be read' }
  if ((Get-PSDrive -Name C).Free / 1GB -lt $TestFreeGB) { return "less than $TestFreeGB GB free on C:" }
  return ''
}
# A disk file copied by an administrator may be owned by Administrators. WSL starts it as the user
# and must be able to add rights to it, so: owner first, then full control. Throws when either fails.
function Set-DiskOwner([string]$path, [string]$user) {
  if (-not $user) { throw "no user name to own $path" }
  if ($user -match '^S-1-') { $user = "*$user" }
  & 'C:\Windows\System32\icacls.exe' $path /setowner $user | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "icacls /setowner ended with $LASTEXITCODE for $path" }
  & 'C:\Windows\System32\icacls.exe' $path /grant "$($user):F" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "icacls /grant ended with $LASTEXITCODE for $path" }
}
# The way back, on the test disk: copy it as an administrator, compare, give it to the user, put it
# in place of the original, start it and read the kept files. Returns '' when that worked.
function Test-Restore {
  $copy = "$TestDisk.restore"
  $aside = "$TestDisk.before"
  foreach ($p in $copy, $aside) {
    if (Test-Link $p) { return 'a link in the path of the test disk' }
    if (Test-Path -LiteralPath $p) { return "an earlier test left $p behind; remove it by hand" }
  }
  Copy-Item -LiteralPath $TestDisk -Destination $copy
  if ((Get-FileHash -Algorithm SHA256 -LiteralPath $copy).Hash -ne (Get-FileHash -Algorithm SHA256 -LiteralPath $TestDisk).Hash) {
    return 'the copy of the test disk differs'
  }
  Set-DiskOwner $copy ([string](Get-ScheduledTask -TaskName $HelperTask).Principal.UserId)
  Rename-Item -LiteralPath $TestDisk -NewName (Split-Path -Leaf $aside)
  Rename-Item -LiteralPath $copy -NewName (Split-Path -Leaf $TestDisk)
  $why = Invoke-TestStep 'test-verify'
  if ($why -eq '') { $why = Stop-TestVm }
  if ($why -ne '') { return "the restored test disk did not come back ($why)" }
  Remove-Item -LiteralPath $aside
  Say 'restore: the copy started and the kept files are unchanged'
  Write-Log 'selftest restore: the copy started and the kept files are unchanged'
  return ''
}
# Two rounds on the test distribution: what compacting alone leaves, then what a repack leaves.
# WSL must already be down and the test file system in place. Returns '' when both rounds passed.
function Invoke-TestRounds {
  try {
    if ((Test-Link $TestDir) -or (Test-Link $TestDisk)) { throw 'a link in the path of the test disk' }
    # The pass mark means only "the last test passed": it goes before anything is built, so that what a
    # cut or failed test leaves is never removed. With the mark, the helper may clear what a clean up left.
    $import = 'test-import'
    $mark = Join-Path $StateDir 'selftest.ok'
    if (Test-Path -LiteralPath $mark) {
      $import = 'test-import passed'
      Remove-Item -LiteralPath $mark
    }
    $why = Invoke-TestStep $import
    if ($why -eq '') { $why = Stop-TestVm }
    if ($why -ne '') { throw $why }
    # A newly imported disk has the default virtual size: bring it down first. Not counted.
    $r = Invoke-TestResize $TestGB
    if ($r -ne 0) { throw "the first resize to $TestGB GB: result $r" }
    # The real run tells a shrink from a grow by this reading: try it on this machine.
    $read = Get-VirtualGB $TestDisk
    if ($null -eq $read) { throw 'the virtual size of the test disk cannot be read' }
    if ([math]::Abs($read - $TestGB) -ge 0.5) { throw "the virtual size of the test disk reads as $read GB, not $TestGB GB" }
    $short = @()
    foreach ($round in 1, 2) {
      $why = Invoke-TestStep "test-fill $round $TestDropKB $TestKeepKB $TestPairs"
      if ($why -eq '') { $why = Invoke-TestStep 'test-trim' }
      if ($why -eq '') { $why = Stop-TestVm }
      if ($why -ne '') { throw $why }
      $alone = Invoke-TestCompact
      # The same two steps and grow back as on the real disk.
      $now = $TestGB
      $to = '-', '-'
      foreach ($step in 1, 2) {
        $s = Invoke-Stage $null $step $TestAskGB $now
        if ($s.Code -eq 33) { break }
        if ($s.Code -ne 0) { throw "round ${round}, shrink ${step}: result $($s.Code)" }
        $now = $s.Size
        $to[$step - 1] = "$now"
      }
      $r = Invoke-TestResize $TestGB
      if ($r -ne 0) { throw "round ${round}, grow to $TestGB GB: result $r" }
      $packed = Invoke-TestCompact
      $why = Invoke-TestStep 'test-verify'
      if ($why -eq '') { $why = Stop-TestVm }
      if ($why -ne '') { throw $why }
      $gain = ($alone - $packed) / 1GB
      $line = "round ${round}: shrunk to $($to[0]) then $($to[1]) GB, compact only $([math]::Round($alone / 1MB)) MB, repacked $([math]::Round($packed / 1MB)) MB, " +
        "gain $('{0:0.00}' -f $gain) GB, kept files unchanged"
      Say $line
      Write-Log "selftest $line"
      # Both rounds run before the judgment, so that both figures are on record.
      if ($gain -le $TestGainGB) { $short += "$round" }
    }
    if ($short.Count -gt 0) { return "the repack gave back no more than compacting alone in round $($short -join ' and ')" }
    return Test-Restore
  }
  catch { return "$($_.Exception.Message)" }
}
# Keeps the result for this WSL version. The test distribution is removed only after a pass.
function Complete-SelfTest([string]$why) {
  $v = Get-WslVersion
  if ($why -eq '') {
    Write-Mark 'selftest.ok' $v
    Remove-Item -LiteralPath (Join-Path $StateDir 'selftest.ng') -ErrorAction SilentlyContinue
    Write-Log "selftest passed for WSL $v"
    $r = Invoke-TestStep 'test-remove'
    if ($r -ne '') { Write-Log "selftest: the test distribution was not removed ($r)" }
  }
  else {
    Write-Mark 'selftest.ng' $v
    Remove-Item -LiteralPath (Join-Path $StateDir 'selftest.ok') -ErrorAction SilentlyContinue
    Write-Log "selftest failed for WSL ${v}: $why"
  }
}
# -SelfTest by hand: stops what runs, tests, starts it again. Sets $script:selfCode.
function Invoke-SelfTest {
  $script:selfCode = 1
  $why = ''
  if (@(Get-ChildItem -LiteralPath $StateDir -Filter 'running-*.txt').Count -gt 0) { $why = 'a run was left unfinished; look at it first' }
  if ($why -eq '') { $why = Get-TestProblem }
  if ($why -ne '') { Say "FAIL - $why"; return }
  $wasUp = Test-WslRunning
  $hadDocker = Test-DockerRunning
  $dockerDown = $false
  $stopped = $false
  try {
    Say 'preparing the test file system'
    $why = Invoke-TestStep 'test-tar'
    if ($why -eq '') {
      if ($hadDocker) {
        Say 'stopping Docker Desktop'
        $dockerDown = $true
        Start-Helper 'stop-docker'
        foreach ($i in 1..24) { if (-not (Test-DockerRunning)) { break }; Start-Sleep -Seconds 5 }
        if (Test-DockerRunning) { throw 'Docker Desktop did not stop' }
      }
      Say 'stopping WSL'
      $stopped = $true
      $null = & $WslExe --shutdown
      Say 'testing: two rounds on a small test disk'
      $why = Invoke-TestRounds
      Complete-SelfTest $why
    }
  }
  catch { $why = "$($_.Exception.Message)" }
  try {
    if ($wasUp -and $stopped) {
      Say 'starting WSL and the fleet again'
      $since = Get-Date
      $mode = 'resume'
      if ($dockerDown) { $mode = 'resume-docker' }
      Start-Helper $mode
      $answer = Wait-Resume $since 15
      if ($answer -cnotmatch '\Aok [0-9]{1,12}( root_gb=[0-9]{1,6})?\z') {
        $why = "the fleet check after the test failed ($answer) $why"
      }
    }
    else {
      # WSL was down when we came: leave it down.
      if (-not $wasUp) { $null = & $WslExe --shutdown }
      if ($dockerDown) { Start-Helper 'start-docker' }
    }
  }
  catch { $why = "could not start again: $($_.Exception.Message) $why" }
  if ($why -eq '') { $script:selfCode = 0; Say 'PASS' }
  else { Set-FailMark "selftest: $why"; Say "FAIL - $why" }
}

# ---- the run ----
# Waits for the clean up in Ubuntu until the stop hour. Returns its exit code, -1 when still running.
function Invoke-Cleanup {
  $end = (Get-Date).Date.AddHours($StopUntil)
  if ((Get-Date) -ge $end) { $end = (Get-Date).AddMinutes($ForceMinutes) }
  return Invoke-HelperMode 'cleanup' $end
}
# Which disks are worth it right now. Returns @{ Todo; Lines; Reason; Estimate }.
function Get-Todo {
  $todo = @()
  $lines = @()
  $reason = ''
  $estimate = $null
  $wslGoing = $false
  foreach ($t in $Targets) {
    $size = Get-SizeGB $t.Path
    $d = Get-Decision $t $size $wslGoing
    if ($t.Name -eq 'wsl') { $wslGoing = $d.Go; $reason = $d.Reason; $estimate = Get-Estimate $size }
    $lines += "$($t.Name) size=$size GB worth it=$($d.Go) ($($d.Why))"
    if ($d.Go) { $todo += $t }
  }
  return @{ Todo = $todo; Lines = $lines; Reason = $reason; Estimate = $estimate }
}
function Format-GB($x) {
  if ($null -eq $x) { return '-' }
  return ('{0:0.0}' -f [double]$x)
}
# The one line about this run that the Linux side reads.
function Write-Result([string]$status, [string]$reason) {
  if ($Check -or $SelfTest) { return }
  $free = $null
  if ($sizeAfter.Count -gt 0) { try { $free = (Get-PSDrive -Name C).Free / 1GB } catch { } }
  Write-Log ("RESULT $status reason=$reason est=$(Format-GB $est)" +
    " ubuntu=$(Format-GB $sizeBefore['wsl'])/$(Format-GB $sizeAfter['wsl'])" +
    " docker=$(Format-GB $sizeBefore['docker'])/$(Format-GB $sizeAfter['docker'])" +
    " cfree=$(Format-GB $cfreeBefore)/$(Format-GB $free)" +
    $(if ($stage1 -ne '') { " stage1=$stage1 stage2=$stage2" } else { '' }))
  $script:resultLine = $true
}
function Get-SkipReason {
  $last = [string](@($report | Where-Object { $_ -like 'skip:*' }) | Select-Object -Last 1)
  switch -wildcard ($last) {
    '*stopped recently' { return 'too-soon' }
    '*keyboard or mouse' { return 'in-use' }
    '*Docker Desktop is in use' { return 'in-use' }
    '*stop hour' { return 'too-late' }
    '*clean up did not end in time' { return 'cleanup-late' }
    '*fell below the line' { return 'below-line' }
    '*quiet*' { return 'not-quiet' }
    '*work started again' { return 'not-quiet' }
  }
  return $skip
}
$report = @()
$code = 0
$mutex = $null
$stoppedFleet = $false
$startDocker = $false
$dockerStopped = $false
$trimNote = ''
$shrinkPending = $false   # true while a resize may be running: then nothing may be touched
$holdDown = $false        # true after resize2fs failed part way: then nothing is started
$shrinkError = ''
$shrinkKind = ''
$noRepack = 'compact-only' # why this run did not repack Ubuntu (the RESULT word), '' when it did
$growBackOnly = $false    # an unchecked backup is waiting: only Ubuntu is grown back
$stage1 = ''              # the size each shrink step went to, '-' when it was not done
$stage2 = ''
$skip = 'below-line'      # why this run did nothing, for the RESULT line
$skipStatus = 'skip'
$failReason = 'error'     # the RESULT reason when this run throws
$resultLine = $false
$inWindow = $false
$est = $null
$sizeBefore = @{}
$sizeAfter = @{}
$cfreeBefore = $null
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
    "check helper task: present=$([bool](Get-ScheduledTask -TaskName $HelperTask -ErrorAction SilentlyContinue)), current=$(Test-HelperCurrent)"
    $wslPath = ($Targets | Where-Object { $_.Name -eq 'wsl' }).Path
    $v = Get-VirtualGB $wslPath
    $target = Get-Target
    $e = Get-Estimate (Get-SizeGB $wslPath)
    $shown = @{ e = $e; a = $target; v = $v; r = Get-RootGB }
    foreach ($k in @($shown.Keys)) { if ($null -eq $shown[$k]) { $shown[$k] = 'unknown' } }
    "check repack: estimate=$($shown.e) GB, first ask=$($shown.a) GB, virtual=$($shown.v) GB, root=$($shown.r) GB"
    "check selftest: state=$(Get-SelfTestState), passed for WSL $(Read-Mark 'selftest.ok'), WSL now $(Get-WslVersion)"
    $names = @($Targets | ForEach-Object { $_.Name } | Where-Object { Test-Path -LiteralPath (Join-Path $StateDir "running-$_.txt") } |
      ForEach-Object { "$_ ($(Read-Mark "running-$_.txt"))" })
    if ($names.Count -eq 0) { $names = @('none') }
    "check unfinished: $($names -join ', ')"
    exit 0
  }

  $mutex = New-Object System.Threading.Mutex($false, 'Global\compact-wsl')
  try { $mine = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
  if (-not $mine) {
    $mutex = $null
    if ($SelfTest) { 'selftest: FAIL - another run is going on'; exit 1 }
    exit 0
  }
  if ($SelfTest) { $null = Invoke-SelfTest; exit $script:selfCode }
  $hour = (Get-Date).Hour
  $inWindow = ($Force -or ($hour -ge $WindowStart -and $hour -lt $WindowEnd))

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
      if ($step -in 'shrink', 'shrink1', 'shrink2', 'grow') {
        # A resize is never stopped, so it may still be running, or it failed part way. Leave the
        # disk and the marker.
        $failReason = 'interrupted'
        throw "[$($t.Name)] a shrink was left unfinished ($step); do not shut WSL down. Look at it, then delete running-$($t.Name).txt"
      }
      Dismount-Disk $t.Path
      Remove-Item -LiteralPath $marker
      Write-Log "FAIL: [$($t.Name)] the previous run was interrupted while: $step"
      Set-FailMark "[$($t.Name)] the previous run was interrupted while: $step"
    }
    $failReason = 'interrupted'
    throw 'recovered from an interrupted run; nothing else done'
  }

  # 2. Time window and need.
  if (-not $inWindow) { $report += 'outside the time window'; exit 0 }
  try { $cfreeBefore = (Get-PSDrive -Name C).Free / 1GB } catch { }
  foreach ($t in $Targets) { $sizeBefore[$t.Name] = Get-SizeGB $t.Path }
  $plan = Get-Todo
  $todo = @($plan.Todo)
  $report += $plan.Lines
  $est = $plan.Estimate
  if ($todo.Count -eq 0) {
    $skip = $plan.Reason
    if ($skip -eq 'grow-stopped') { $skipStatus = 'fail' }
    exit 0
  }

  # 3. The backup folder must be safe before anything is stopped.
  $need = ($todo | ForEach-Object { Get-SizeGB $_.Path } | Measure-Object -Sum).Sum
  $p = Get-BackupProblem $need
  if ($null -ne $p) { $failReason = 'backup-place'; throw "backup not possible: $p" }
  if (-not (Test-HelperCurrent)) { $failReason = 'helper'; throw 'the helper is old; copy the new wsl-helper.ps1 first' }
  $wslIn = @($todo | Where-Object { $_.Name -eq 'wsl' }).Count -gt 0
  $left = @(Get-Unverified)
  if ($left.Count -gt 0) {
    # A / left small is grown back even so: the night that failed to grow it left its backup unchecked,
    # and / would fill up. Nothing else is done, and growing still stops after $GrowTries nights.
    if (-not ($wslIn -and (Test-GrowOnly))) {
      $failReason = 'unverified'; throw "no new backup: $($left -join ', ') was never checked; look at it first"
    }
    $growBackOnly = $true
    $todo = @($todo | Where-Object { $_.Name -eq 'wsl' })
    $report += "never checked: $($left -join ', '); Ubuntu is grown back even so"
  }
  # No repack without a test that passed for this WSL version: run it in this stop if there is none.
  $needTest = $wslIn -and -not (Test-GrowOnly) -and $null -ne (Get-Target) -and (Get-SelfTestState) -eq 'untested'

  # 4. A running fleet is stopped only when it says it has been quiet, twice, three minutes apart.
  if (Test-WslRunning) {
    # A file system left small fills up within a day or two: that night is not held back.
    $growFirst = $wslIn -and (Test-GrowOnly)
    if (-not $Force -and -not $growFirst -and (Get-AgeDays 'last-stop.txt') -lt $StopEveryDays) { $report += 'skip: stopped recently'; exit 0 }
    while (-not (Test-Quiet)) {
      if ((Get-Date).Hour -ge $WaitQuietUntil -or $Force) { $report += 'skip: the fleet is not quiet'; exit 0 }
      Start-Sleep -Seconds 300
    }
    if (-not $Force -and (Get-Date).Hour -ge $StopUntil) { $report += 'skip: past the stop hour'; exit 0 }
    $first = (Read-State $StaleMinutes).Since
    Start-Sleep -Seconds 180
    if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) { $report += 'skip: work started again'; exit 0 }
    if (-not $Force) {
      if (-not (Test-Idle)) { $report += 'skip: someone used the keyboard or mouse'; exit 0 }
      if (-not (Test-Quiet) -or (Read-State $StaleMinutes).Since -ne $first) { $report += 'skip: work started again'; exit 0 }
    }
    # Clean up, and build the test file system, while Ubuntu is still up and before the trim: the
    # quiet period is looked at again after the trim.
    if ($wslIn) {
      $failReason = 'helper'
      $c = Invoke-Cleanup
      if ($c -lt 0) { $report += 'skip: the clean up did not end in time'; exit 0 }
      if ($c -ne 0) { Write-Log "the clean up failed (code $c); going on" }
      $report += "clean up: code $c"
      if ($needTest) {
        $failReason = 'selftest'
        $why = Invoke-TestStep 'test-tar'
        if ($why -ne '') { throw "the self test could not be prepared ($why); nothing was stopped" }
      }
    }
    $failReason = 'trim-failed'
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
    if (-not $Force) {
      # The clean up and the trim changed the picture: judge again before anything is stopped.
      $plan = Get-Todo
      $todo = @($plan.Todo)
      if ($growBackOnly) { $todo = @($todo | Where-Object { $_.Name -eq 'wsl' }) }
      $est = $plan.Estimate
      if ($todo.Count -eq 0) { $report += 'skip: the estimate fell below the line'; exit 0 }
      if ((Get-Date).Hour -ge $StopUntil) { $report += 'skip: past the stop hour'; exit 0 }
    }
    $failReason = 'error'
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

  # 5. The test disk first, when this WSL version has not passed yet. The real disks are untouched.
  if ($needTest -and @($todo | Where-Object { $_.Name -eq 'wsl' }).Count -gt 0) {
    $failReason = 'selftest'
    $why = Get-TestProblem
    if ($why -ne '') { throw "the self test cannot run ($why)" }
    if (-not $stoppedFleet) {
      $why = Invoke-TestStep 'test-tar'
      if ($why -ne '') { throw "the self test could not be prepared ($why)" }
      $null = & $WslExe --shutdown
    }
    $why = Invoke-TestRounds
    Complete-SelfTest $why
    if ($why -ne '') { throw "the self test failed ($why); the Ubuntu disk was not touched" }
    $report += 'selftest: passed'
    # The test takes its own time: the real disk is not started on past the stop hour. The next night
    # does it, so the guard against stopping often must not hold that night back.
    if (-not $Force -and (Get-Date).Hour -ge $StopUntil) {
      Remove-Item -LiteralPath (Join-Path $StateDir 'last-stop.txt') -ErrorAction SilentlyContinue
      $report += 'skip: the self test ran past the stop hour'
      exit 0
    }
  }

  # 6. Back up, compare, repack, compact. One disk at a time.
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  foreach ($t in $todo) {
    $name = $t.Name
    if (-not (Wait-Free $t.Path)) { $failReason = 'disk-busy'; throw "[$name] vhdx is still in use" }
    $marker = Join-Path $StateDir "running-$name.txt"
    'attempt' | Set-Content -LiteralPath (Join-Path $StateDir "last-$name.txt")
    # The marker survives only if this process is killed; an ordinary error removes it.
    $growOnly = $false
    try {
      'backup' | Set-Content -LiteralPath $marker
      $failReason = 'backup'
      Backup-Disk $t $stamp
      $before = Get-SizeGB $t.Path
      $beforeBytes = (Get-Item -LiteralPath $t.Path).Length
      if ($name -eq 'wsl') {
        $failReason = 'shrink'
        if (Test-GrowOnly) {
          # The file system was left small: grow it, nothing else.
          $growOnly = $true
          $r = Invoke-Step $t.Path $marker 'grow' $RegrowGB
          if ($r -eq 0) {
            Set-Grown $RegrowGB
            $noRepack = ''
            $report += "grow: to $RegrowGB GB"
          }
          else { Add-GrowFail; $shrinkError = "grow: helper code $r"; $shrinkKind = 'grow' }
        }
        else {
          $target = Get-Target
          if ((Get-SelfTestState) -ne 'passed') {
            $noRepack = 'selftest'
            $report += 'repack: the self test has not passed, compacting only'
          }
          elseif ($null -eq $target) {
            $noRepack = 'no-target'
            $report += 'repack: no target, compacting only'
          }
          else {
            $done = Invoke-Repack $t.Path $marker $target
            $shrinkError = $done.Error
            $shrinkKind = $done.Kind
            if ($shrinkError -eq '') { $noRepack = $done.Why }
            $report += "repack: $($done.Done)"
          }
        }
        # A failed shrink: no compaction, no further disk. Start, check and keep every backup.
        if ($shrinkError -ne '') { break }
      }
      'compact' | Set-Content -LiteralPath $marker
      $failReason = 'compact'
      $r = Compact-Disk $t.Path
      if ($r.Code -ne 0) { throw "[$name] diskpart failed (exit $($r.Code)): $($r.Out)" }
    }
    finally {
      if (-not $shrinkPending -and -not $holdDown) { Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue }
    }
    $after = Get-SizeGB $t.Path
    # Growing back gives nothing back by design: its figure must not hold back the next runs.
    if (-not $growOnly) {
      "$($beforeBytes - (Get-Item -LiteralPath $t.Path).Length)" |
        Set-Content -LiteralPath (Join-Path $StateDir "gain-$name.txt") -Encoding ASCII
    }
    $note = ''
    if ($name -eq 'wsl') { $note = $trimNote }
    Write-Log "compact ${name}: $before GB -> $after GB$note"
    $sizeAfter[$name] = $after
    $report += "$name $before GB -> $after GB"
  }

  # 7. Start and check, then delete older backups. A failed check keeps every backup.
  # The line about this run is written before anything is started.
  # 'ok reason=done' is only for a night the repack went through.
  if ($shrinkError -ne '') { Write-Result 'fail' $shrinkKind }
  elseif ($noRepack -eq '') { Write-Result 'ok' 'done' }
  elseif ($noRepack -in 'refused', 'compact-only') { Write-Result 'ok' $noRepack }
  else { Write-Result 'fail' $noRepack }
  $since = Get-Date
  $mode = 'verify'
  if ($stoppedFleet) { $mode = 'resume'; if ($startDocker) { $mode = 'resume-docker' } }
  $stoppedFleet = $false
  $dockerStopped = $false
  Start-Helper $mode
  $answer = Wait-Resume $since 15
  if ($answer -cnotmatch '\Aok [0-9]{1,12}( root_gb=[0-9]{1,6})?\z') {
    $why = 'no answer'
    if ($answer -match '^ng [0-9]{1,12} ([A-Za-z0-9 .:-]{1,80})$') { $why = $Matches[1] }
    $alsoShrink = ''
    if ($shrinkError -ne '') { $alsoShrink = "; the shrink had failed too ($shrinkError)" }
    $failReason = 'check'
    throw "the check after compaction failed ($why); all backups are kept$alsoShrink"
  }
  if ($answer -match ' root_gb=([0-9]{1,6})$') {
    $Matches[1] | Set-Content -LiteralPath (Join-Path $StateDir 'root-wsl.txt') -Encoding ASCII
  }
  if ($shrinkError -ne '') {
    $failReason = $shrinkKind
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
    if ($inWindow -and (-not $resultLine -or $failReason -eq 'check')) { Write-Result 'fail' $failReason }
  }
}
finally {
  # If we stopped something and then gave up, ask the helper to start it again.
  try {
    if ($holdDown) {
      # Nothing is started, Docker included: its WSL integration would boot the broken disk.
      Write-Log 'nothing was started: the Ubuntu disk has to be restored first'
      try { Start-Helper 'alert' } catch { Show-Alert }
    }
    elseif ($shrinkPending) {
      # The helper is still busy, so the window is opened from here.
      Write-Log 'the helper was not asked to start anything: a shrink may still be running'
      Show-Alert
    }
    elseif ($stoppedFleet) { if ($startDocker) { Start-Helper 'resume-docker' } else { Start-Helper 'resume' } }
    elseif ($dockerStopped) { Start-Helper 'start-docker' }
  }
  catch { Write-Log "FAIL: could not start the helper: $($_.Exception.Message)" }
  if ($null -ne $mutex) {
    if ($code -eq 0 -and $inWindow -and -not $resultLine) { Write-Result $skipStatus (Get-SkipReason) }
    @("$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')") + $report |
      Set-Content -LiteralPath $Status -Encoding UTF8 -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex()
  }
}
if ($Check -and $code -ne 0) { $report }
exit $code

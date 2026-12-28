<#
install.ps1
Run once by hand in an administrator window, from the folder that only administrators can write:
  C:\Program Files\WslCompact\install
It may be run again at any time; it ends in the same state.

Order: check (nothing changes) -> put the scripts in place -> register the two tasks -> ask before
anything is stopped -> compact-wsl.ps1 -SelfTest (it stops WSL and starts it again) -> only when
that passed, enable the daily task.
When anything fails after the daily task was touched, the daily task stays disabled.

It never starts a WSL distro itself: that is the helper task's job, with limited rights.
Exit code: 0 done, 1 stopped with a reason, 2 not confirmed.
#>
#Requires -RunAsAdministrator

$ErrorActionPreference = 'Stop'
$env:PSModulePath = 'C:\Windows\System32\WindowsPowerShell\v1.0\Modules'

$App        = 'C:\Program Files\WslCompact'
$WslDir     = 'C:\WSL'
$StateFile  = 'C:\WSL\wsl-state.txt'
$ResumeFile = 'C:\WSL\resume.txt'
$IdleFile   = 'C:\WSL\idle.txt'
$Vhdx       = 'C:\WSL\Ubuntu\ext4.vhdx'
$BackupDir  = 'D:\WslCompactBackup'
$WslExe     = 'C:\Windows\System32\wsl.exe'
$PsExe      = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
$Icacls     = 'C:\Windows\System32\icacls.exe'
$MainScript = 'C:\Program Files\WslCompact\compact-wsl.ps1'
$Docs       = [Environment]::GetFolderPath('MyDocuments')
$Task       = 'WSL-compact'
$HelperTask = 'WSL-compact-helper'
$Distro     = 'Ubuntu'
$WindowStart = 3
$WindowEnd   = 6

# SHA-256 of the files this install puts in place (the values of the files on the main branch).
$Expected = [ordered]@{
  'compact-wsl.ps1' = '666007479A6D0C73E3565E954BFFCE7174133DA4B294C5A639A43054253F8BFB'
  'wsl-helper.ps1'  = '58A2DC1FD7D73D48FB37F280F304B934C04BA740309F96CF3AD4B23D59EEDB56'
  'restore-wsl.ps1' = 'F7B52AE53F4198FDA82258BDFE38DF19E18F2BE483020BE8885231F6DA3EFC36'
  'wsl-restore.md'  = 'C5DBF322674845C25319F50CB8943815269FC61C665EB7AAAD8014BE04689DDD'
}

# Owners and writers that are allowed on the administrators' folder.
$Owners  = 'S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
$Writers = $Owners + 'S-1-3-0'
# write data, append, write attributes, delete, change permissions, take ownership, generic write/all
$WriteMask = 2 -bor 4 -bor 16 -bor 64 -bor 256 -bor 65536 -bor 262144 -bor 524288 -bor 0x40000000 -bor 0x10000000

function Say([string]$m) { Write-Host $m }
function Test-Link([string]$p) {
  (Test-Path -LiteralPath $p) -and
    (((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}
function Test-Free([string]$p) {
  try {
    $h = [System.IO.File]::Open($p, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
    $h.Dispose()
    return $true
  }
  catch [System.IO.IOException] { return $false }
}
function Test-WslRunning {
  $list = ((& $WslExe -l --running -q) -join "`n") -replace "`0", ''
  return ($list -match [regex]::Escape($Distro))
}
# $null when only administrators, SYSTEM and TrustedInstaller can change $p.
function Get-WriteProblem([string]$p) {
  if (Test-Link $p) { return "$p is a link" }
  $sid = [System.Security.Principal.SecurityIdentifier]
  $acl = Get-Acl -LiteralPath $p
  if ($Owners -notcontains $acl.GetOwner($sid).Value) { return "$p has another owner" }
  foreach ($r in $acl.GetAccessRules($true, $true, $sid)) {
    if ("$($r.AccessControlType)" -ne 'Allow') { continue }
    if (([int]$r.FileSystemRights -band $WriteMask) -ne 0 -and $Writers -notcontains $r.IdentityReference.Value) {
      return "$p can be changed by $($r.IdentityReference.Value)"
    }
  }
  return $null
}
# The backup folder holds whole disks with secret keys: nobody but SYSTEM and administrators, not even to read.
function Get-BackupFolderProblem {
  if (Test-Link $BackupDir) { return 'the backup folder is a link' }
  $allowed = 'S-1-5-18', 'S-1-5-32-544'
  $sid = [System.Security.Principal.SecurityIdentifier]
  $acl = Get-Acl -LiteralPath $BackupDir
  if ($allowed -notcontains $acl.GetOwner($sid).Value) { return 'the backup folder has another owner' }
  foreach ($r in $acl.GetAccessRules($true, $true, $sid)) {
    if ($allowed -notcontains $r.IdentityReference.Value) { return "the backup folder lets $($r.IdentityReference.Value) in" }
  }
  return $null
}
function Set-AdminOwner {
  & $Icacls $App /setowner '*S-1-5-32-544' /T | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "icacls could not set the owner of $App" }
}
function Assert-AdminOnly {
  foreach ($p in @($App) + @(Get-ChildItem -LiteralPath $App -Recurse -Force | ForEach-Object FullName)) {
    $why = Get-WriteProblem $p
    if ($why) { throw $why }
  }
}
function Get-Sha([string]$p) { (Get-FileHash -Algorithm SHA256 -LiteralPath $p).Hash }
function Get-OneTask([string]$name) {
  $t = @(Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)
  if ($t.Count -gt 1) { throw "there are $($t.Count) tasks named $name; look at them in Task Scheduler first" }
  if ($t.Count -eq 1) { return $t[0] }
  return $null
}
# Runs the helper once and waits for a new line in $file that matches $pattern.
function Invoke-Helper([string]$mode, [string]$file, [string]$pattern, [int]$minutes) {
  $since = Get-Date
  $mode | Set-Content -LiteralPath (Join-Path $App 'helper-mode.txt') -Encoding ASCII
  Start-ScheduledTask -TaskName $HelperTask
  $end = (Get-Date).AddMinutes($minutes)
  while ((Get-Date) -lt $end) {
    Start-Sleep -Seconds 5
    try {
      if ((Test-Path -LiteralPath $file -PathType Leaf) -and -not (Test-Link $file) -and
          ((Get-Item -LiteralPath $file).LastWriteTime -gt $since)) {
        $line = [string](Get-Content -LiteralPath $file -TotalCount 1)
        if ($line -cmatch '^ng ') { throw "helper check: $line" }
        if ($line -cmatch $pattern) { return $line }
      }
    }
    catch [System.IO.IOException] { }
  }
  throw "the helper task gave no answer for '$mode' within $minutes minutes"
}
# Runs compact-wsl.ps1 as the task does, shows every line and returns the lines and the exit code.
function Invoke-Main([string]$what) {
  $command = "`$env:PSModulePath = 'C:\Windows\System32\WindowsPowerShell\v1.0\Modules'; `$global:LASTEXITCODE = 1; & '$MainScript' $what; exit `$LASTEXITCODE"
  $lines = New-Object System.Collections.Generic.List[string]
  & $PsExe -NoProfile -ExecutionPolicy Bypass -Command $command | ForEach-Object { Write-Host "  $_"; $lines.Add("$_") }
  return @{ Code = $LASTEXITCODE; Lines = $lines.ToArray() }
}

$code = 1
$touched = $false     # true once the daily task may have been changed
try {
  # ---- 1. checks; nothing is changed ----
  Say '[1/6] checking (nothing is changed yet)'
  $install = Join-Path $App 'install'
  if ($PSScriptRoot -ne $install) { throw "run this from $install (now: $PSScriptRoot)" }
  $hour = (Get-Date).Hour
  if ($hour -ge $WindowStart -and $hour -lt $WindowEnd) { throw "do not install between $WindowStart and $WindowEnd o'clock" }
  if ($Docs -and (Test-Path -LiteralPath (Join-Path $Docs 'WindowsPowerShell'))) {
    throw 'the folder Documents\WindowsPowerShell exists; scripts there could run with administrator rights'
  }
  $env:WSL_UTF8 = '1'
  $version = [string](@(((& $WslExe --version) -join "`n") -replace "`0", '' -split "`n")[0])
  Say "  $version"
  if ($version -notmatch '2\.7\.3\.') { throw 'the WSL version is not 2.7.3, which these scripts were written for' }
  foreach ($name in $Expected.Keys) {
    $p = Join-Path $PSScriptRoot $name
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "missing file: $p" }
    if (Test-Link $p) { throw "a link: $p" }
    $sha = Get-Sha $p
    if ($sha -ne $Expected[$name]) { throw "SHA-256 differs for ${name}: $sha" }
    Say "  SHA-256 ok: $name"
  }
  # The PowerShell that runs this must be able to read all three scripts; restore-wsl.ps1 would
  # otherwise be read for the first time on the day it is needed.
  foreach ($name in 'compact-wsl.ps1', 'wsl-helper.ps1', 'restore-wsl.ps1') {
    $tokens = $null
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $name), [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) {
      throw "this PowerShell cannot read ${name} (line $($errors[0].Extent.StartLineNumber)): $($errors[0].Message)"
    }
    Say "  syntax ok: $name"
  }
  if (-not (Select-String -LiteralPath (Join-Path $PSScriptRoot 'compact-wsl.ps1') -SimpleMatch '$SelfTest' -Quiet)) {
    throw 'this compact-wsl.ps1 has no -SelfTest'
  }
  Set-AdminOwner
  Assert-AdminOnly
  Say "  only administrators can change $App"
  foreach ($n in 'wsl', 'docker') {
    if (Test-Path -LiteralPath (Join-Path $App "running-$n.txt")) {
      throw "running-$n.txt is there: a run was cut off. Do not shut WSL down; look at C:\WSL\compact.log first"
    }
  }
  $daily = Get-OneTask $Task
  $helper = Get-OneTask $HelperTask
  if (($daily -and "$($daily.State)" -eq 'Running') -or ($helper -and "$($helper.State)" -ne 'Ready' -and "$($helper.State)" -ne 'Disabled')) {
    throw 'one of the two tasks is running now; wait until it ends'
  }
  if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) {
    New-Item -ItemType Directory -Path $BackupDir | Out-Null
    & $Icacls $BackupDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls could not close $BackupDir" }
    & $Icacls $BackupDir /setowner '*S-1-5-32-544' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls could not set the owner of $BackupDir" }
    Say "  made $BackupDir"
  }
  $why = Get-BackupFolderProblem
  if ($why) { throw $why }
  Say "  only SYSTEM and administrators can open $BackupDir"
  foreach ($n in 'wsl', 'docker') {
    $newest = Get-ChildItem -LiteralPath $BackupDir -File | Where-Object { $_.Name -match "^$n-[0-9]{8}-[0-9]{6}\.vhdx$" } |
      Sort-Object Name -Descending | Select-Object -First 1
    if ($newest) {
      $ok = ''
      $mark = Join-Path $App "verified-$n.txt"
      if (Test-Path -LiteralPath $mark) { $ok = ([string](Get-Content -LiteralPath $mark -TotalCount 1)).Trim() }
      if ($newest.Name -ne $ok) { throw "the backup $($newest.Name) was never checked; look at it first" }
    }
  }

  # ---- 2. put the scripts in place ----
  Say '[2/6] stopping the daily task and copying the scripts'
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  foreach ($t in @($daily, $helper)) {
    if ($t) {
      Export-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath |
        Set-Content -LiteralPath (Join-Path $App "task-$($t.TaskName)-before-$stamp.xml") -Encoding Unicode
    }
  }
  $touched = $true
  if ($daily) { Disable-ScheduledTask -TaskName $Task -TaskPath $daily.TaskPath | Out-Null }
  foreach ($name in 'compact-wsl.ps1', 'wsl-helper.ps1', 'restore-wsl.ps1') {
    $from = Join-Path $PSScriptRoot $name
    $to = Join-Path $App $name
    if (Test-Path -LiteralPath $to) {
      if ((Get-Sha $to) -eq $Expected[$name]) { continue }
      Rename-Item -LiteralPath $to -NewName ($name -replace '\.ps1$', ".old-$stamp.ps1")
    }
    Copy-Item -LiteralPath $from -Destination $to
    if ((Get-Sha $to) -ne $Expected[$name]) { throw "the copy of $name differs" }
    Say "  installed $name"
  }
  Set-AdminOwner
  Assert-AdminOnly
  $doc = Join-Path $WslDir 'wsl-restore.md'
  if ((Test-Link $WslDir) -or (Test-Link $doc)) { throw "a link at $doc" }
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'wsl-restore.md') -Destination $doc -Force
  Say "  the paper for restoring is at $doc"

  # ---- 3. the two tasks ----
  Say '[3/6] registering the two tasks'
  $user = ''
  if ($daily) { $user = $daily.Principal.UserId }
  elseif ($helper) { $user = $helper.Principal.UserId }
  if (-not $user) { $user = "$env:USERDOMAIN\$env:USERNAME" }
  $ha = New-ScheduledTaskAction -Execute $PsExe -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$App\wsl-helper.ps1`""
  $hp = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
  $hs = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances Parallel
  Register-ScheduledTask -TaskName $HelperTask -Action $ha -Principal $hp -Settings $hs -Force | Out-Null

  $argument = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"`$env:PSModulePath = 'C:\Windows\System32\WindowsPowerShell\v1.0\Modules'; `$global:LASTEXITCODE = 1; & '$MainScript'; exit `$LASTEXITCODE`""
  $a = New-ScheduledTaskAction -Execute $PsExe -Argument $argument
  $tr = @((New-ScheduledTaskTrigger -Daily -At '03:00'), (New-ScheduledTaskTrigger -AtLogOn -User $user))
  $p = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
  if ($daily) {
    $s = $daily.Settings
    # $daily was read before it was disabled; writing that back would enable it again.
    $s.Enabled = $false
    $s.ExecutionTimeLimit = 'PT12H'
    $s.StartWhenAvailable = $false
    Set-ScheduledTask -TaskName $Task -TaskPath $daily.TaskPath -Action $a -Trigger $tr -Principal $p -Settings $s | Out-Null
  }
  else {
    $s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours 12) -Disable
    Register-ScheduledTask -TaskName $Task -Action $a -Trigger $tr -Principal $p -Settings $s | Out-Null
  }
  $daily = Get-OneTask $Task
  if ("$($daily.State)" -ne 'Disabled') { throw "the daily task should be disabled now, but it is $($daily.State)" }
  if ("$($daily.Principal.RunLevel)" -ne 'Highest' -or "$($daily.Principal.LogonType)" -ne 'Interactive') {
    throw 'the daily task does not have the rights it needs (Interactive, Highest)'
  }
  Say "  both tasks are registered for $user; the daily one is disabled for now"

  # ---- 4. checks that stop nothing ----
  Say '[4/6] checking without stopping anything'
  $null = Invoke-Helper 'verify' $ResumeFile '^ok [0-9]' 3
  Say '  the helper can check Ubuntu'
  $null = Invoke-Helper 'idle' $IdleFile '^[0-9]{1,9}$' 2
  Say '  the helper can see the keyboard idle time'
  $wslWasRunning = Test-WslRunning
  if ($wslWasRunning) {
    if (Test-Free $Vhdx) { throw 'the Ubuntu disk looks free while WSL is running; a run could not tell that it is in use' }
    if (-not (Test-Path -LiteralPath $StateFile) -or ((Get-Date) - (Get-Item -LiteralPath $StateFile).LastWriteTime).TotalMinutes -gt 3) {
      throw "the fleet's watcher is not writing $StateFile"
    }
  }
  $check = Invoke-Main '-Check'
  if ($check.Code -ne 0) { throw "compact-wsl.ps1 -Check ended with $($check.Code)" }
  $bad = @($check.Lines | Where-Object { $_ -match 'present=False|current=False|state file read=False|problem=(?!none)' })
  if ($bad.Count -gt 0) { throw "compact-wsl.ps1 -Check says: $($bad[0])" }
  # A disk that WSL is using may not tell its virtual size. The self-test checks that reading with
  # WSL stopped, and enables nothing when it fails.
  if (@($check.Lines | Where-Object { $_ -match 'virtual=unknown' }).Count -gt 0) {
    Say '  the virtual size cannot be read while the disk is in use; the self-test checks it after WSL is stopped'
  }

  # ---- 5. the self-test ----
  Say ''
  Say '[5/6] NEXT: the self-test on a small throwaway WSL.'
  Say '  * Ubuntu (WSL) and Docker Desktop WILL BE STOPPED. All shogun windows and VS Code connections close.'
  Say '  * Save your work first. The fleet is started again at the end, pass or fail.'
  Say '  * Do not close this window, do not let the PC sleep, do not sign out, do not type wsl.'
  Say '  * Expect 10 to 30 minutes (never measured on this PC). About 15 GB of C: is used for a while.'
  $answer = Read-Host 'Type YES and press Enter to go on (anything else stops here)'
  if ($answer -cne 'YES') { $code = 2; throw 'not confirmed; the scripts are in place and nothing was stopped' }

  $passed = $false
  $why = ''
  try {
    $test = Invoke-Main '-SelfTest'
    $last = [string](@($test.Lines | Where-Object { $_.Trim() -ne '' } | Select-Object -Last 1))
    if ($test.Code -ne 0 -or $last -cne 'selftest: PASS') { $why = "exit $($test.Code), last line '$last'" }
    elseif (-not (Test-Path -LiteralPath (Join-Path $App 'selftest.ok'))) { $why = 'selftest.ok was not written' }
    else { $passed = $true }
  }
  catch { $why = $_.Exception.Message }
  # The self-test starts the fleet again by itself. If it did not, ask the helper to.
  if ($wslWasRunning -and -not (Test-WslRunning)) {
    if (Test-Path -LiteralPath (Join-Path $App 'running-wsl.txt')) {
      throw "a run was cut off (running-wsl.txt). Do not open WSL; read C:\WSL\wsl-restore.md. $why"
    }
    Say '  Ubuntu is still stopped; starting the fleet'
    try { $null = Invoke-Helper 'resume' $ResumeFile '^ok [0-9]' 15 }
    catch { Say "  WARNING: the fleet did not start: $($_.Exception.Message). Open Ubuntu and type: shogun" }
  }
  if (-not $passed) { throw "the self-test did not pass ($why). The daily task stays disabled" }

  # ---- 6. enable ----
  Say '[6/6] the self-test passed; enabling the daily task'
  Get-ScheduledTask -TaskName $Task | Enable-ScheduledTask | Out-Null
  $hour = (Get-Date).Hour
  if ($hour -ge $WindowStart -and $hour -lt $WindowEnd) {
    Say '  it is inside the night window now, so the task was not started by hand'
  }
  else {
    # One run by hand: outside the window it must do nothing and say so.
    $status = Join-Path $App 'compact.status'
    $since = Get-Date
    Start-ScheduledTask -TaskName $Task -TaskPath $daily.TaskPath
    $seen = ''
    foreach ($i in 1..24) {
      Start-Sleep -Seconds 5
      if ((Test-Path -LiteralPath $status) -and (Get-Item -LiteralPath $status).LastWriteTime -gt $since) {
        $seen = (Get-Content -LiteralPath $status) -join ' / '
        break
      }
    }
    if ($seen -notmatch 'outside the time window|outside-window') {
      Get-ScheduledTask -TaskName $Task | Disable-ScheduledTask | Out-Null
      throw "the first run of the daily task did not end as expected: '$seen'. It is disabled again"
    }
    Say "  the task runs: $seen"
  }
  Say ''
  Say 'PASS: installed. The daily task is enabled; it works only on a quiet night (3 to 6 o''clock).'
  $code = 0
}
catch {
  Say ''
  Say "STOPPED: $($_.Exception.Message)"
  if ($touched) {
    try {
      Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue | Disable-ScheduledTask | Out-Null
      Say 'The daily task is disabled. It is safe to leave it so.'
    }
    catch { Say "WARNING: could not disable the daily task: $($_.Exception.Message)" }
  }
  else { Say 'The tasks were not changed.' }
}
exit $code

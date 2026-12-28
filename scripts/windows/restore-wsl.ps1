<#
restore-wsl.ps1
Puts a virtual disk back from the backup that compact-wsl.ps1 made on D:. Run it by hand in an
administrator window, only when WSL does not work after a run. The Japanese paper for it is
C:\WSL\wsl-restore.md.

  restore-wsl.ps1                 restore the Ubuntu disk from the newest backup
  restore-wsl.ps1 -Docker         restore the Docker disk (quit Docker Desktop first)
  restore-wsl.ps1 -Backup <name>  use this backup file instead of the newest

It never deletes a disk: the current one is renamed to <name>.broken-<time> and stays on C:.
A backup has its final name only after its SHA-256 matched the disk it was copied from, so every
name without .partial is a compared copy.
It starts nothing itself: WSL is started by the helper task, which runs with limited rights.
Exit code: 0 done, 1 stopped with a reason, 2 not confirmed.
#>
#Requires -RunAsAdministrator
param([switch]$Docker, [string]$Backup)

$ErrorActionPreference = 'Stop'
$env:PSModulePath = 'C:\Windows\System32\WindowsPowerShell\v1.0\Modules'

$App        = 'C:\Program Files\WslCompact'
$BackupDir  = 'D:\WslCompactBackup'
$ResumeFile = 'C:\WSL\resume.txt'
$WslExe     = 'C:\Windows\System32\wsl.exe'
$Task       = 'WSL-compact'
$HelperTask = 'WSL-compact-helper'
$Distro     = 'Ubuntu'
$SpareBytes = 10GB

if ($Docker) {
  $Name = 'docker'
  $Disk = 'C:\Users\user\AppData\Local\Docker\wsl\disk\docker_data.vhdx'
  $StartMode = 'resume-docker'
}
else {
  $Name = 'wsl'
  $Disk = 'C:\WSL\Ubuntu\ext4.vhdx'
  $StartMode = 'resume'
}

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
# The user the disk belongs to: the one the helper task runs as. Without that task, the owner of the
# disk that was here before. '' when neither tells (Administrators or SYSTEM is not an answer).
function Get-DiskUser($task, [string]$oldDisk) {
  if ($task -and $task.Principal.UserId) { return [string]$task.Principal.UserId }
  if (-not $oldDisk) { return '' }
  try { $owner = (Get-Acl -LiteralPath $oldDisk).GetOwner([System.Security.Principal.SecurityIdentifier]).Value }
  catch { return '' }
  if (@('S-1-5-18', 'S-1-5-32-544') -contains $owner) { return '' }
  return $owner
}
# The lines to type when the owner could not be put on the copy here.
function Show-ByHand([string]$part, [string]$leaf, [string]$user) {
  # icacls takes a numbered user only with a * before it.
  if ($user -match '^S-1-') { $user = "*$user" }
  Say "The good copy is left at $part"
  Say 'Do not open WSL yet. Type these lines in this window, one by one; if one shows an error, stop there:'
  Say "  icacls `"$part`" /setowner `"$user`""
  Say "  icacls `"$part`" /grant `"$($user):F`""
  Say "  Rename-Item -LiteralPath `"$part`" -NewName `"$leaf`""
}
# Waits for a new complete line from the helper ('' when none came).
function Wait-Resume([datetime]$since, [int]$minutes) {
  $end = (Get-Date).AddMinutes($minutes)
  while ((Get-Date) -lt $end) {
    try {
      if ((Test-Path -LiteralPath $ResumeFile -PathType Leaf) -and -not (Test-Link $ResumeFile) -and
          ((Get-Item -LiteralPath $ResumeFile).LastWriteTime -gt $since)) {
        $line = [string](Get-Content -LiteralPath $ResumeFile -TotalCount 1)
        if ($line.Length -le 128 -and $line -cmatch '^(ok|ng) [0-9]{1,12}( [A-Za-z0-9 _=.:-]{1,80})?$') { return $line }
      }
    }
    catch { }
    Start-Sleep -Seconds 15
  }
  return ''
}

$code = 1
$mutex = $null
try {
  # The nightly run uses the same name, so it cannot touch a disk while this one does.
  $mutex = New-Object System.Threading.Mutex($false, 'Global\compact-wsl')
  try { $mine = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mine = $true }
  if (-not $mine) { $mutex = $null; throw 'a compaction run is going on now; wait until it ends, then run this again' }

  if (Get-ScheduledTask -TaskName $Task -ErrorAction SilentlyContinue) {
    Get-ScheduledTask -TaskName $Task | Disable-ScheduledTask | Out-Null
    Say "the daily task $Task is now disabled (run install.ps1 again after everything works)"
  }
  $helper = Get-ScheduledTask -TaskName $HelperTask -ErrorAction SilentlyContinue
  if ($helper -and "$($helper.State)" -ne 'Ready') {
    throw 'the helper task is still working (a shrink may be running). Do not turn the PC off. Wait, then run this again'
  }

  # 1. Which copy.
  $pattern = "^$Name-[0-9]{8}-[0-9]{6}\.vhdx$"
  $all = @(Get-ChildItem -LiteralPath $BackupDir -File | Where-Object { $_.Name -match $pattern } | Sort-Object Name -Descending)
  if ($all.Count -eq 0) { throw "no backup of $Name in $BackupDir" }
  $checked = ''
  $mark = Join-Path $App "verified-$Name.txt"
  if (Test-Path -LiteralPath $mark) { $checked = ([string](Get-Content -LiteralPath $mark -TotalCount 1)).Trim() }
  Say "backups of ${Name}:"
  foreach ($f in $all) {
    $note = ''
    if ($f.Name -eq $checked) { $note = '   (the disk started well after this one)' }
    Say ('  {0}  {1:N1} GB{2}' -f $f.Name, ($f.Length / 1GB), $note)
  }
  $pick = $all[0]
  if ($Backup) {
    $pick = $all | Where-Object { $_.Name -eq $Backup } | Select-Object -First 1
    if (-not $pick) { throw "no such backup: $Backup" }
  }
  Say "chosen: $($pick.Name)"

  # 2. Everything that can be checked before anything changes.
  foreach ($p in @($Disk, (Split-Path -Parent $Disk), (Split-Path -Parent (Split-Path -Parent $Disk)), $pick.FullName)) {
    if (Test-Link $p) { throw "a link in the path: $p" }
  }
  if (-not (Test-Path -LiteralPath (Split-Path -Parent $Disk) -PathType Container)) { throw "the disk folder is missing: $(Split-Path -Parent $Disk)" }
  $free = (Get-PSDrive -Name C).Free
  if ($free -lt $pick.Length + $SpareBytes) {
    throw ('not enough space on C: ({0:N0} GB free, {1:N0} GB needed). Nothing was changed' -f ($free / 1GB), (($pick.Length + $SpareBytes) / 1GB))
  }
  if ($Docker -and (Get-Process -Name 'Docker Desktop' -ErrorAction SilentlyContinue)) {
    throw 'Docker Desktop is running. Quit it (icon at the bottom right), then run this again'
  }
  $marker = Join-Path $App "running-$Name.txt"
  $step = ''
  if (Test-Path -LiteralPath $marker) { $step = ([string](Get-Content -LiteralPath $marker -TotalCount 1)).Trim() }

  Say ''
  Say "This puts $Name back to the state in $($pick.Name)."
  Say 'Work done after that time is not in the copy. The disk that is here now is kept (renamed), not deleted.'
  Say 'WSL will be shut down: every Ubuntu window and VS Code connection closes.'
  $answer = Read-Host 'Type RESTORE and press Enter to go on (anything else stops)'
  if ($answer -cne 'RESTORE') { $code = 2; throw 'not confirmed; only the daily task was disabled' }

  # 3. Nobody may be using the disk.
  if (Test-Path -LiteralPath $Disk) {
    if (($step -like 'shrink*' -or $step -eq 'grow') -and -not (Test-Free $Disk)) {
      throw "a resize may still be running (marker: $step) and the disk is in use. Do not shut WSL down, do not turn the PC off. Wait, then run this again"
    }
  }
  & $WslExe --shutdown
  $ok = $false
  foreach ($i in 1..24) {
    if (-not (Test-WslRunning) -and (-not (Test-Path -LiteralPath $Disk) -or (Test-Free $Disk))) { $ok = $true; break }
    Start-Sleep -Seconds 5
  }
  if (-not $ok) { throw 'WSL did not stop, or the disk is still in use. Nothing was renamed' }
  Say 'WSL is stopped'

  # 4. Copy next to the disk first: a half copy never has the disk's name.
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $leaf = Split-Path -Leaf $Disk
  $part = "$Disk.restore-partial"
  if (Test-Path -LiteralPath $part) { Rename-Item -LiteralPath $part -NewName "$leaf.badcopy-$stamp" }
  if (Test-Path -LiteralPath $Disk) {
    Rename-Item -LiteralPath $Disk -NewName "$leaf.broken-$stamp"
    Say "the old disk is now $leaf.broken-$stamp (in $(Split-Path -Parent $Disk))"
  }
  if (Test-Path -LiteralPath $part) { throw "something is already at $part" }
  Say 'copying the backup (this takes a long time; keep this window open)'
  Copy-Item -LiteralPath $pick.FullName -Destination $part
  Say 'comparing SHA-256'
  if ((Get-Item -LiteralPath $part).Length -ne $pick.Length -or
      (Get-FileHash -Algorithm SHA256 -LiteralPath $part).Hash -ne (Get-FileHash -Algorithm SHA256 -LiteralPath $pick.FullName).Hash) {
    throw "the copy does not match the backup. Nothing was put in place; do not open WSL. The copy is left at $part"
  }
  if (Test-Path -LiteralPath $Disk) { throw "a new file appeared at $Disk; the good copy is left at $part" }
  # WSL starts the disk as the user: the copy gets its owner and rights before it gets the disk's name.
  $old = Get-ChildItem -LiteralPath (Split-Path -Parent $Disk) -File | Where-Object { $_.Name -like "$leaf.broken-*" } |
    Sort-Object Name -Descending | Select-Object -First 1
  $user = Get-DiskUser $helper $(if ($old) { $old.FullName } else { '' })
  if (-not $user) {
    Show-ByHand $part $leaf 'NAME'
    Say 'NAME is the Windows user who runs Ubuntu (the command whoami shows it).'
    throw 'cannot tell which user the disk belongs to; the disk was not put in place'
  }
  try { Set-DiskOwner $part $user }
  catch {
    Show-ByHand $part $leaf $user
    throw "$($_.Exception.Message). The disk was not put in place"
  }
  Say "owner and rights: $user"
  Rename-Item -LiteralPath $part -NewName $leaf
  Say 'the copy matches and is in place'
  if (Test-Path -LiteralPath $marker) {
    Remove-Item -LiteralPath $marker
    Say "removed the marker of the broken run ($step)"
  }

  # 5. Start and check, with limited rights.
  if (-not $helper) {
    Say 'The helper task is missing. Open a normal PowerShell window and type:  wsl -d Ubuntu --exec echo ok'
    throw 'the disk is back but it was not started or checked here'
  }
  $since = Get-Date
  $StartMode | Set-Content -LiteralPath (Join-Path $App 'helper-mode.txt') -Encoding ASCII
  Start-ScheduledTask -TaskName $HelperTask
  Say 'starting WSL and checking it (up to 15 minutes)'
  $result = Wait-Resume $since 15
  if ($result -cnotmatch '^ok ') {
    if ($result -eq '') { $result = 'no answer' }
    throw "the disk is back but the check did not pass: $result. Do not run this again before someone has looked"
  }
  $pick.Name | Set-Content -LiteralPath $mark -Encoding ASCII
  Say 'PASS: WSL started and the check passed.'
  Say "Delete $leaf.broken-$stamp by hand only after you have seen that everything works."
  $code = 0
}
catch {
  Say "STOPPED: $($_.Exception.Message)"
}
finally {
  if ($null -ne $mutex) { $mutex.ReleaseMutex() }
}
exit $code

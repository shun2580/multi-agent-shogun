<#
wsl-helper.ps1
helper-version: 3
Started by compact-wsl.ps1 through the task 'WSL-compact-helper', with LIMITED rights.
It does the steps that must not run elevated: stop or start Docker Desktop, start WSL, clean up and
trim the Ubuntu file system, resize its virtual disk, run the small test distribution of the self
test, show a warning window, and measure how long ago the keyboard or mouse was used.
The mode is read from helper-mode.txt next to this script (only administrators can write it).
#>
$ErrorActionPreference = 'Stop'
# A step that throws must not count as done.
trap { exit 1 }
$WslExe   = 'C:\Windows\System32\wsl.exe'
$Docker   = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
$Desktop  = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'
$PsExe    = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
$IdleFile = 'C:\WSL\idle.txt'
$MinFile  = 'C:\WSL\resize-min.txt'
$TestDir  = 'C:\WSL\shrinktest'
$TestName = 'shogun-shrinktest'   # the only distribution this script ever unregisters
$Repo     = '$HOME/projects/multi-agent-shogun'                                    # expanded inside Ubuntu
$Resume   = 'exec bash $HOME/projects/multi-agent-shogun/scripts/wsl_resume.sh'   # expanded inside Ubuntu
$AlertText = 'WSL disk resize failed. Do NOT open shogun or Ubuntu until the disk is restored. Read C:\WSL\wsl-restore.md'

# The task runs hidden; the fleet gets a window of its own that stays visible.
function Start-Fleet {
  Start-Process -FilePath $WslExe -ArgumentList "-d Ubuntu --exec bash -lc `"$Resume resume`""
}
function Write-Idle {
  # Add-Type writes temporary files, so it must stay on this side and never in the elevated script.
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class LastInput {
  [StructLayout(LayoutKind.Sequential)] struct Info { public uint Size; public uint Time; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref Info info);
  public static int Seconds() {
    Info i = new Info();
    i.Size = 8;
    if (!GetLastInputInfo(ref i)) return -1;
    return (int)(unchecked((uint)Environment.TickCount - i.Time) / 1000);
  }
}
'@
  $s = [LastInput]::Seconds()
  if ($s -ge 0) { "$s" | Set-Content -LiteralPath $IdleFile -Encoding ASCII }
}
# What a finished resize means, from the exit code of wsl.exe and what it printed (e2fsck and
# resize2fs write there). 0 done, 30 stopped at the file system check (may be tried once more),
# 32 known to have ended before anything started, 33 refused as too small (nothing was changed),
# 31 everything else: resize2fs had started, or nobody can tell.
function Get-ResizeCode([int]$status, [string]$out) {
  if ($status -eq 0) { return 0 }
  if ($out -match 'New size smaller than minimum' -and $out -notmatch 'No space left|abort') { return 33 }
  if ($out -match 'resize2fs') { return 31 }
  if ($out -match 'e2fsck') { return 30 }
  if ($out -match 'WSL_E_DISTRO_NOT_STOPPED|WSL_E_DISTRO_NOT_FOUND|WSL_E_WSL2_NEEDED|E_INVALIDARG') { return 32 }
  return 31
}
# The only place that resizes a disk. 'Continue', because a line on stderr must not end this script
# while the resize is running. The exit code is the only answer compact-wsl.ps1 acts on.
function Resize-Disk([string]$distro, [int]$gb) {
  $ErrorActionPreference = 'Continue'
  $code = 31
  try {
    '' | Set-Content -LiteralPath $MinFile -Encoding ASCII
    $env:WSL_UTF8 = '1'
    $global:LASTEXITCODE = -1
    $lines = & $WslExe --manage $distro --resize "${gb}GB" 2>&1 | ForEach-Object { "$_" }
    $status = $LASTEXITCODE
    $out = ($lines -join "`n") -replace "`0", ''
    $code = Get-ResizeCode $status $out
    # For the record only.
    if ($code -eq 33 -and $out -match 'minimum \(([0-9]{1,15})\)') {
      $Matches[1] | Set-Content -LiteralPath $MinFile -Encoding ASCII
    }
  }
  catch { }
  return $code
}
function Invoke-InTest([string[]]$command) {
  & $WslExe -d $TestName --exec @command
}
# The names of the registered distributions.
function Get-DistroNames {
  $env:WSL_UTF8 = '1'
  return @((& $WslExe -l -q) | ForEach-Object { ($_ -replace "`0", '').Trim() })
}
# Anything a test left behind: its registration, its disk or a copy of the disk.
function Test-Leftover {
  if ((Get-DistroNames) -contains $TestName) { return $true }
  return (Test-Path -Path "$TestDir\ext4.vhdx*")
}
function Remove-TestDistro {
  if ((Get-DistroNames) -contains $TestName) {
    & $WslExe --unregister $TestName
    if ($LASTEXITCODE -ne 0) { throw "could not unregister $TestName" }
  }
}

$mode = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'helper-mode.txt') -TotalCount 1).Trim()
$number = 0
$fill = @()
$passed = $false
# Said by compact-wsl.ps1 when the last test passed, after it has taken that mark away.
if ($mode -eq 'test-import passed') {
  $mode = 'test-import'
  $passed = $true
}
if ($mode -match '^(resize|test-resize) ([0-9]{1,3})$') {
  $mode = $Matches[1]
  $number = [int]$Matches[2]
}
# test-fill <round> <KB of the removed file> <KB of the kept file> <pairs>
elseif ($mode -match '^test-fill ([12]) ([0-9]{1,4}) ([0-9]{1,4}) ([0-9]{1,5})$') {
  $mode = 'test-fill'
  $fill = $Matches[1], $Matches[2], $Matches[3], $Matches[4]
}
switch ($mode) {
  'idle'          { Write-Idle }
  # The clean up runs as the normal user of Ubuntu.
  'cleanup'       { & $WslExe -d Ubuntu --exec bash -lc "exec bash $Repo/scripts/wsl_cleanup.sh"; exit $LASTEXITCODE }
  # The only command run as root in Ubuntu: fixed words, nothing is taken from a file or an argument.
  # --exec starts no shell, so no profile of the user runs as root.
  'trim'          { & $WslExe -d Ubuntu -u root --exec /usr/sbin/fstrim -v /; exit $LASTEXITCODE }
  # Sizes outside these are refused before wsl.exe is called.
  'resize' {
    if ($number -lt 16 -or $number -gt 400) { exit 32 }
    exit (Resize-Disk 'Ubuntu' $number)
  }
  'test-resize' {
    if ($number -lt 1 -or $number -gt 16) { exit 32 }
    exit (Resize-Disk $TestName $number)
  }
  # The test file system is built in Ubuntu while it is still up.
  # 40: an earlier test that did not pass left something. Nothing is made or removed. The pass mark
  # stays when only the clean up after a pass failed.
  'test-tar' {
    if ((Test-Leftover) -and -not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'selftest.ok'))) { exit 40 }
    $null = New-Item -ItemType Directory -Force -Path $TestDir
    & $WslExe -d Ubuntu --exec bash -lc "exec bash $Repo/scripts/windows/mkrootfs.sh /mnt/c/WSL/shrinktest/rootfs.tar"
    exit $LASTEXITCODE
  }
  'test-import' {
    if ((Test-Leftover) -and -not $passed) { exit 40 }
    Remove-TestDistro
    # A disk left behind without a registration would stop the import.
    if (Test-Path -LiteralPath "$TestDir\ext4.vhdx") { Remove-Item -LiteralPath "$TestDir\ext4.vhdx" }
    & $WslExe --import $TestName $TestDir "$TestDir\rootfs.tar" --version 2
    exit $LASTEXITCODE
  }
  # The test distribution has only root, and only the files mkrootfs.sh put there.
  'test-fill' {
    # One round must fit on the small test disk.
    if (([int]$fill[1] + [int]$fill[2]) * [int]$fill[3] -gt 10 * 1024 * 1024) { exit 1 }
    Invoke-InTest (@('/bin/sh', '/test/fill.sh') + $fill)
    exit $LASTEXITCODE
  }
  'test-trim'     { Invoke-InTest '/usr/sbin/fstrim', '/'; exit $LASTEXITCODE }
  'test-verify'   { Invoke-InTest '/bin/sh', '/test/verify.sh'; exit $LASTEXITCODE }
  # After a pass: the registration, the tar and the empty folder, nothing else.
  'test-remove' {
    Remove-TestDistro
    if (Test-Path -LiteralPath "$TestDir\rootfs.tar") { Remove-Item -LiteralPath "$TestDir\rootfs.tar" }
    if ((Test-Path -LiteralPath $TestDir) -and @(Get-ChildItem -LiteralPath $TestDir -Force).Count -eq 0) {
      Remove-Item -LiteralPath $TestDir
    }
  }
  'stop-docker'   { & $Docker desktop stop }
  'start-docker'  { Start-Process -FilePath $Desktop }
  'verify'        { & $WslExe -d Ubuntu --exec bash -lc "$Resume verify" }
  'resume'        { Start-Fleet }
  'resume-docker' { Start-Process -FilePath $Desktop; Start-Fleet }
  # A window that stays on the screen, with fixed words.
  'alert'         { Start-Process -FilePath $PsExe -ArgumentList '-NoProfile', '-NoExit', '-Command', "Write-Host -ForegroundColor Red '$AlertText'" }
  default         { throw "unknown mode: $mode" }
}

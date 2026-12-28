# Runs scripts/windows/compact-wsl.ps1 against a pretend Windows. Dot-source it from a test.
# The script is copied with its fixed Windows paths pointed into a throwaway folder, and every
# outside command (wsl, diskpart, scheduled tasks, volumes, ACL, processes) is a function here
# that records the order of the calls. Meant for a container: it never touches a real disk.
# Sizes: the copy divides by 1KB where the script divides by 1GB, so a 150 KB file is "150 GB".
# The minimum a refused resize names is in 4 KB blocks, so here it comes in steps of 4 "GB".

$script:Real = @{
  Source = if ($env:COMPACT_SRC) { $env:COMPACT_SRC } else { Join-Path $PSScriptRoot '../../scripts/windows/compact-wsl.ps1' }
  Helper = Join-Path $PSScriptRoot '../../scripts/windows/wsl-helper.ps1'
}
$global:Sim = $null

function Add-Call([string]$m) { $global:Sim.Calls.Add($m) }
function Get-Epoch { [long](($global:Sim.Now - [datetime]'1970-01-01').TotalSeconds) }
function Set-At([string]$path, [datetime]$when) { [IO.File]::SetLastWriteTime($path, $when) }
function New-Blob([string]$path, [int]$kb) {
  $b = New-Object byte[] ($kb * 1KB)
  (New-Object System.Random 7).NextBytes($b)
  [IO.File]::WriteAllBytes($path, $b)
}
# The fleet's watcher rewrites the state file all the time; so does the pretend one.
function Update-World {
  $s = $global:Sim
  if (-not $s.WriteState) { return }
  $since = if ($s.Quiet) { $s.QuietSince } else { Get-Epoch }
  $p = "$($s.Root)/C/WSL/wsl-state.txt"
  $more = ''
  if ($s.AskGB) { $more = " $($s.AskGB) $([long]($s.AfterGB * 1KB))" }
  [IO.File]::WriteAllText($p, "$($s.UsedGB * 1KB) $since $(Get-Epoch)$more`n")
  Set-At $p $s.Now
}

function New-Sim([hashtable]$with = @{}) {
  $root = Join-Path ([IO.Path]::GetTempPath()) ("sim-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
  foreach ($d in 'C/WSL/Ubuntu', 'C/Docker', 'D/WslCompactBackup', 'state') { $null = New-Item -ItemType Directory -Path "$root/$d" }
  $global:Sim = @{
    Root = $root; Now = [datetime]'2030-01-10T03:30:00'; Calls = [System.Collections.Generic.List[string]]::new()
    WslGB = 150; DockerGB = 20; UsedGB = 60; FreeGB = 600; VirtualGB = 256; IdleSeconds = 3600
    Quiet = $true; QuietSince = 0; QuietFor = 3600; WriteState = $true
    WslRunning = $true; DockerRunning = $true
    # wsl-state.txt: the first size to ask for and what the disk would take after a repack.
    AskGB = 80; AfterGB = 100
    # The pretend resize2fs: it refuses less than MinGB and names it; after a shrink the minimum
    # is MinAfterGB. Codes forces the answers of the next asks ('ok' = as the model says).
    MinGB = 100; MinAfterGB = 88; NoMin = $false; BogusMin = 0; Codes = @(); ResizeHangs = $false
    CleanupResult = 0; CleanupHangs = $false
    TrimResult = 0; CompactExit = 0; DiskpartStderr = $false; DiskpartThrows = $false
    CorruptBackup = $false; Answer = 'ok 1 root_gb=251'
    WslVersion = '2.7.3.0'; Passed = '2.7.3.0'
    IcaclsFails = ''; RestoreVerifyResult = 0; CorruptRestore = $false; User = 'PC\user'
    TestMinGB = 4; TestShrunk = $false; TestGain = $true; TarResult = 0; FillResult = 0; VerifyResult = 0
    TestVirtualGB = 1024; TestReadGB = 0; FillSeconds = 0
    # What an earlier test left: Leftover is what the helper sees, LeftCopy a copy of the test disk.
    Leftover = $false; LeftCopy = $false; OkAtImport = $null
    LastRun = [datetime]'2000-01-01'; LastResult = 0; TaskState = 'Ready'
    OldBackup = 'wsl-20290101-000000.vhdx'; StartedWithResult = $null
  }
  foreach ($k in $with.Keys) { $global:Sim[$k] = $with[$k] }
  $s = $global:Sim
  $s.QuietSince = (Get-Epoch) - $s.QuietFor
  New-Blob "$root/C/WSL/Ubuntu/ext4.vhdx" $s.WslGB
  New-Blob "$root/C/Docker/docker_data.vhdx" $s.DockerGB
  New-Blob "$root/D/WslCompactBackup/$($s.OldBackup)" 8
  Set-Content -LiteralPath "$root/state/verified-wsl.txt" -Value $s.OldBackup
  if ($s.Passed) { Set-Content -LiteralPath "$root/state/selftest.ok" -Value $s.Passed }
  Set-Content -LiteralPath "$root/wslprog" -Value 'wsl'
  Copy-Item -LiteralPath $script:Real.Helper -Destination "$root/state/wsl-helper.ps1"

  $text = [IO.File]::ReadAllText($script:Real.Source)
  $map = [ordered]@{
    'C:\Users\user\AppData\Local\Docker\wsl\disk\docker_data.vhdx' = "$root/C/Docker/docker_data.vhdx"
    'C:\WSL\Ubuntu\ext4.vhdx'        = "$root/C/WSL/Ubuntu/ext4.vhdx"
    'C:\WSL\shrinktest\ext4.vhdx'    = "$root/C/WSL/shrinktest/ext4.vhdx"
    'C:\Program Files\WSL\wsl.exe'   = "$root/wslprog"
    'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' = 'Fake-PowerShell'
    'C:\WSL\'                         = "$root/C/WSL/"
    'D:\WslCompactBackup'             = "$root/D/WslCompactBackup"
    'C:\Windows\System32\wsl.exe'     = 'Fake-Wsl'
    'C:\Windows\System32\diskpart.exe' = 'Fake-Diskpart'
    'C:\Windows\System32\icacls.exe' = 'Fake-Icacls'
    '/ 1GB'                           = '/ 1KB'
  }
  foreach ($k in $map.Keys) {
    if (-not $text.Contains($k)) { throw "harness: the script no longer contains '$k'; update the harness" }
    $text = $text.Replace($k, $map[$k])
  }
  # A Windows path the table does not know must stop the test, not be run half faked.
  $tk = $null; $er = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$tk, [ref]$er)
  $left = @($ast.FindAll({ param($n) $n.GetType().Name -like '*StringConstantExpressionAst' -and $n.Value -match '^[A-Za-z]:\\' }, $true))
  if ($left.Count -gt 0) { throw "harness: unmapped Windows path $($left[0].Value)" }
  [IO.File]::WriteAllText("$root/state/compact-wsl.ps1", $text)
  Update-World
  return $s
}

# History the script reads: when the disk was last tried and what it gave back.
function Set-History([string]$name, [double]$daysAgo) {
  $p = "$($global:Sim.Root)/state/$name"
  Set-Content -LiteralPath $p -Value 'attempt'
  Set-At $p $global:Sim.Now.AddDays(-$daysAgo)
}

function Invoke-Compact([switch]$Force, [switch]$Check, [switch]$SelfTest) {
  $global:LASTEXITCODE = -999
  $out = & "$($global:Sim.Root)/state/compact-wsl.ps1" -Force:$Force -Check:$Check -SelfTest:$SelfTest 6>&1
  $r = "$($global:Sim.Root)/state/compact.status"
  $status = if (Test-Path -LiteralPath $r) { [IO.File]::ReadAllText($r) } else { '' }
  return @{ Code = $global:LASTEXITCODE; Out = @($out); Status = $status; Calls = @($global:Sim.Calls) }
}
# The last RESULT line of the log without its time, or ''.
function Get-Result {
  $l = @((Get-Text 'C/WSL/compact.log') -split "`n" | Where-Object { $_ -cmatch ' RESULT ' }) | Select-Object -Last 1
  return ([string]$l -creplace '^.* RESULT ', '').Trim()
}
function Get-Backups { @(Get-ChildItem -LiteralPath "$($global:Sim.Root)/D/WslCompactBackup" -File | Sort-Object Name | ForEach-Object Name) }
function Get-Text([string]$rel) {
  $p = "$($global:Sim.Root)/$rel"
  if (Test-Path -LiteralPath $p) { [IO.File]::ReadAllText($p) } else { '' }
}

# ---- the pretend Windows ----
function Get-Date {
  param([string]$Format)
  if ($Format) { return $global:Sim.Now.ToString($Format) }
  return $global:Sim.Now
}
function Start-Sleep {
  param([int]$Seconds)
  $global:Sim.Now = $global:Sim.Now.AddSeconds($Seconds)
  Update-World
}
function Fake-Wsl {
  $a = "$args"
  $global:LASTEXITCODE = 0
  if ($a -eq '-l --running -q') { if ($global:Sim.WslRunning) { 'Ubuntu' }; return }
  Add-Call "wsl $a"
  if ($a -eq '--shutdown') { $global:Sim.WslRunning = $false }
}
function Fake-PowerShell { }
function Start-Process { param($FilePath, $ArgumentList) Add-Call "window $("$ArgumentList" -replace '.*-Command ', '')" }
function Get-Item {
  [CmdletBinding()] param([string]$LiteralPath, [switch]$Force)
  if ($LiteralPath -eq "$($global:Sim.Root)/wslprog") {
    if (-not $global:Sim.WslVersion) { throw 'no such file' }
    return [pscustomobject]@{ VersionInfo = [pscustomobject]@{ FileVersion = $global:Sim.WslVersion } }
  }
  Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath -Force:$Force
}
function Fake-Diskpart {
  $lines = [IO.File]::ReadAllLines([string]$args[1])
  if ($lines[0] -notmatch '^select vdisk file="(.+)"$') { throw "harness: unknown diskpart file: $($lines[0])" }
  $disk = $Matches[1]
  $leaf = Split-Path -Leaf $disk
  if ($disk -like '*/shrinktest/*') { $leaf = 'test' }
  if ($lines -contains 'compact vdisk') {
    Add-Call "diskpart compact $leaf"
    if ($global:Sim.DiskpartThrows) { throw 'diskpart blew up' }
    # Windows PowerShell 5.1 makes an error of a line on stderr; under 'Stop' it ends the script.
    if ($global:Sim.DiskpartStderr) { Write-Error 'one line on stderr' }
    $global:LASTEXITCODE = $global:Sim.CompactExit
    if ($global:Sim.CompactExit -eq 0) {
      if ($leaf -eq 'test') {
        $kb = 6
        if ($global:Sim.TestShrunk -and $global:Sim.TestGain) { $kb = 1 }
        New-Blob $disk $kb
      }
      else { New-Blob $disk ([int]((Microsoft.PowerShell.Management\Get-Item -LiteralPath $disk).Length / 1KB * 0.7)) }
    }
  }
  else { Add-Call "diskpart detach $leaf"; $global:LASTEXITCODE = 0 }
}
# The answer of the pretend resize2fs for one ask: the exit code of the helper.
function Resize-Pretend([int]$gb, [string]$which) {
  $s = $global:Sim
  $min = "$($s.Root)/C/WSL/resize-min.txt"
  Set-Content -LiteralPath $min -Value ''
  $code = 'ok'
  if ($s.Codes.Count -gt 0) {
    $code = "$($s.Codes[0])"
    if ($s.Codes.Count -gt 1) { $s.Codes = $s.Codes[1..($s.Codes.Count - 1)] } else { $s.Codes = @() }
  }
  if ($code -ne 'ok') { return [int]$code }
  $floor = if ($which -eq 'test') { $s.TestMinGB } else { $s.MinGB }
  $virtual = if ($which -eq 'test') { $s.TestVirtualGB } else { $s.VirtualGB }
  if ($gb -ge $virtual) {
    if ($which -eq 'test') { $s.TestVirtualGB = $gb } else { $s.VirtualGB = $gb }
    return 0
  }
  if ($gb -lt $floor) {
    if (-not $s.NoMin) {
      $blocks = [long][math]::Ceiling($floor * 1024 / 4096)
      if ($s.BogusMin) { $blocks = $s.BogusMin }
      Set-Content -LiteralPath $min -Value "$blocks"
    }
    return 33
  }
  if ($which -eq 'test') { $s.TestVirtualGB = $gb; if ($gb -lt 16) { $s.TestShrunk = $true } }
  else { $s.VirtualGB = $gb; $s.MinGB = $s.MinAfterGB }
  return 0
}
function Start-ScheduledTask {
  param([string]$TaskName)
  $s = $global:Sim
  $mode = ([IO.File]::ReadAllText("$($s.Root)/state/helper-mode.txt")).Trim()
  Add-Call "helper $mode"
  $s.LastRun = $s.Now; $s.LastResult = 0; $s.TaskState = 'Ready'
  $test = "$($s.Root)/C/WSL/shrinktest"
  switch -regex ($mode) {
    '^idle$' {
      $p = "$($s.Root)/C/WSL/idle.txt"
      [IO.File]::WriteAllText($p, "$($s.IdleSeconds)`n"); Set-At $p $s.Now.AddSeconds(1)
    }
    '^trim$' { $s.LastResult = $s.TrimResult }
    '^cleanup$' {
      if ($s.CleanupHangs) { $s.TaskState = 'Running'; $s.LastResult = 267009 }
      else { $s.LastResult = $s.CleanupResult }
    }
    '^resize (\d+)$' {
      if ($s.ResizeHangs) { $s.TaskState = 'Running'; $s.LastResult = 267009 }
      else { $s.LastResult = Resize-Pretend ([int]($mode -split ' ')[1]) 'real' }
    }
    '^test-resize (\d+)$' { $s.LastResult = Resize-Pretend ([int]($mode -split ' ')[1]) 'test' }
    '^test-tar$' {
      if ($s.Leftover) { $s.LastResult = 40 }
      else { $null = New-Item -ItemType Directory -Force -Path $test; $s.LastResult = $s.TarResult }
    }
    '^test-import( passed)?$' {
      $s.OkAtImport = (Test-Path -LiteralPath "$($s.Root)/state/selftest.ok")
      New-Blob "$test/ext4.vhdx" 6; $s.TestVirtualGB = 1024
      if ($s.LeftCopy) { New-Blob "$test/ext4.vhdx.before" 3 }
    }
    '^test-fill \d \d+ \d+ \d+$' { $s.TestShrunk = $false; $s.LastResult = $s.FillResult; $s.Now = $s.Now.AddSeconds($s.FillSeconds) }
    '^test-trim$' { }
    '^test-verify$' {
      $s.LastResult = $s.VerifyResult
      # After the restore check put the copy in place, the original lies aside.
      if (Test-Path -LiteralPath "$test/ext4.vhdx.before") { $s.LastResult = $s.RestoreVerifyResult }
    }
    '^test-remove$' { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $test -Recurse }
    '^stop-docker$' { $s.DockerRunning = $false }
    '^(start-docker)$' { $s.DockerRunning = $true }
    '^(verify|resume|resume-docker)$' {
      $s.StartedWithResult = Get-Result
      if ($s.Answer) {
        $p = "$($s.Root)/C/WSL/resume.txt"
        [IO.File]::WriteAllText($p, "$($s.Answer)`n"); Set-At $p $s.Now.AddSeconds(1)
      }
    }
    '^alert$' { }
    default { throw "harness: unknown helper mode $mode" }
  }
}
function Stop-ScheduledTask { param([string]$TaskName) Add-Call 'helper STOPPED' }
function Get-ScheduledTask { [CmdletBinding()] param([string]$TaskName) [pscustomobject]@{ State = $global:Sim.TaskState; Principal = [pscustomobject]@{ UserId = $global:Sim.User } } }
function Fake-Icacls {
  $verb = $args[1]
  Add-Call "icacls $(Split-Path -Leaf $args[0]) $verb $($args[2])"
  $global:LASTEXITCODE = 0
  if ($global:Sim.IcaclsFails -eq $verb) { $global:LASTEXITCODE = 5 }
}
function Get-ScheduledTaskInfo { param([string]$TaskName) [pscustomobject]@{ LastRunTime = $global:Sim.LastRun; LastTaskResult = $global:Sim.LastResult } }
function Get-Process { [CmdletBinding()] param([string]$Name) if ($global:Sim.DockerRunning) { [pscustomobject]@{ Name = $Name } } }
function Get-Volume { param($DriveLetter) [pscustomobject]@{ FileSystem = 'NTFS' } }
function Get-PSDrive { param($Name) [pscustomobject]@{ Free = [double]$global:Sim.FreeGB * 1KB } }
# The test disk has its own virtual size. VirtualGB = 0 is a machine that cannot tell it at all;
# TestReadGB is a machine that tells a wrong one.
function Get-DiskImage {
  param($ImagePath)
  $gb = $global:Sim.VirtualGB
  if ($gb -ne 0 -and "$ImagePath" -like '*/shrinktest/*') {
    $gb = $global:Sim.TestVirtualGB
    if ($global:Sim.TestReadGB) { $gb = $global:Sim.TestReadGB }
  }
  [pscustomobject]@{ Size = [double]$gb * 1KB }
}
# Makes the disk look in use while $when holds: the script's own Wait-Free is given that line first.
function Set-Busy([string]$when) {
  $src = "$($global:Sim.Root)/state/compact-wsl.ps1"
  $text = [IO.File]::ReadAllText($src)
  $at = 'function Wait-Free([string]$p) {'
  if (-not $text.Contains($at)) { throw 'harness: Wait-Free is gone; update the harness' }
  [IO.File]::WriteAllText($src, $text.Replace($at, "$at`n  if ($when) { return `$false }"))
}
function Get-Acl {
  param($LiteralPath)
  $o = [pscustomobject]@{}
  $o | Add-Member -MemberType ScriptMethod -Name GetOwner -Value { param($t) [pscustomobject]@{ Value = 'S-1-5-32-544' } }
  $o | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value {
    param($a, $b, $t)
    [pscustomobject]@{ IdentityReference = [pscustomobject]@{ Value = 'S-1-5-18' } }
  }
  return $o
}
function Copy-Item {
  [CmdletBinding()] param([string]$LiteralPath, [string]$Destination)
  Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination
  if ($Destination -like '*.restore') {
    Add-Call 'copy test disk'
    if ($global:Sim.CorruptRestore) {
      $b = [IO.File]::ReadAllBytes($Destination); $b[0] = $b[0] -bxor 1; [IO.File]::WriteAllBytes($Destination, $b)
    }
  }
  if ($Destination -like '*.partial') {
    Add-Call "backup $(Split-Path -Leaf $LiteralPath)"
    if ($global:Sim.CorruptBackup) {
      $b = [IO.File]::ReadAllBytes($Destination); $b[0] = $b[0] -bxor 1; [IO.File]::WriteAllBytes($Destination, $b)
    }
  }
}
function Remove-Item {
  [CmdletBinding()] param([string]$LiteralPath)
  if ($LiteralPath -like '*/WslCompactBackup/*') { Add-Call "delete $(Split-Path -Leaf $LiteralPath)" }
  Microsoft.PowerShell.Management\Remove-Item -LiteralPath $LiteralPath
}

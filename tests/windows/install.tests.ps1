# install.ps1 and restore-wsl.ps1 against a pretend Windows. Meant for the container of run.sh:
# it never touches a real disk. Sizes: the copies divide by 1KB where the scripts divide by 1GB.
# INSTALL_SRC and RESTORE_SRC point at another copy of a script (for breaking a guard on purpose).
. (Join-Path $PSScriptRoot 'harness.ps1')
$script:Pass = 0
$script:Fail = 0
function Check([string]$name, [bool]$ok, $detail = '') {
  if ($ok) { $script:Pass++; "ok   $name" }
  else { $script:Fail++; "NOT OK $name  $detail" }
}
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$installSrc = if ($env:INSTALL_SRC) { $env:INSTALL_SRC } else { "$repo/scripts/windows/install.ps1" }
$restoreSrc = if ($env:RESTORE_SRC) { $env:RESTORE_SRC } else { "$repo/scripts/windows/restore-wsl.ps1" }
$shipped = @{
  'compact-wsl.ps1' = "$repo/scripts/windows/compact-wsl.ps1"
  'wsl-helper.ps1'  = "$repo/scripts/windows/wsl-helper.ps1"
  'restore-wsl.ps1' = "$repo/scripts/windows/restore-wsl.ps1"
  'wsl-restore.md'  = "$repo/docs/factory/wsl-restore.md"
}

# ---- the files to install match the table in install.ps1 ----
$text = [IO.File]::ReadAllText("$repo/scripts/windows/install.ps1")
foreach ($n in $shipped.Keys) {
  $sha = (Microsoft.PowerShell.Utility\Get-FileHash -Algorithm SHA256 -LiteralPath $shipped[$n]).Hash
  Check "table: SHA-256 of $n is the file in the repo" ($text -match "'$([regex]::Escape($n))'\s+= '$sha'") "write this into install.ps1: $sha"
}

# The real -Check of the main script in this tree, to feed to install.ps1.
$null = New-Sim
$realCheck = @((Invoke-Compact -Check).Out)

# ---- rewriting a script into the throwaway folder ----
function Convert-Script([string]$src, [string]$root) {
  $t = [IO.File]::ReadAllText($src)
  if (-not $t.Contains('#Requires -RunAsAdministrator')) { throw 'harness: the script does not require an administrator' }
  $t = $t.Replace('#Requires -RunAsAdministrator', '')
  $map = [ordered]@{
    'C:\Windows\System32\WindowsPowerShell\v1.0\Modules'        = "$PSHOME/Modules"
    'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' = 'Fake-PowerShell'
    'C:\Windows\System32\icacls.exe'                             = 'Fake-Icacls'
    'C:\Windows\System32\wsl.exe'                                = 'Fake-Wsl'
    'C:\Program Files\WslCompact\compact-wsl.ps1'                 = "$root/App/compact-wsl.ps1"
    'C:\Program Files\WslCompact'                                = "$root/App"
    'C:\Users\user\AppData\Local\Docker\wsl\disk\docker_data.vhdx' = "$root/C/Docker/disk/docker_data.vhdx"
    'C:\WSL\Ubuntu\ext4.vhdx'                                    = "$root/C/WSL/Ubuntu/ext4.vhdx"
    'C:\WSL\'                                                    = "$root/C/WSL/"
    "'C:\WSL'"                                                   = "'$root/C/WSL'"
    'D:\WslCompactBackup'                                        = "$root/D/WslCompactBackup"
    "[Environment]::GetFolderPath('MyDocuments')"                = "'$root/Docs'"
    '/ 1GB'                                                      = '/ 1KB'
    '10GB'                                                       = '10KB'
  }
  foreach ($k in $map.Keys) { $t = $t.Replace($k, $map[$k]) }
  $tk = $null; $er = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseInput($t, [ref]$tk, [ref]$er)
  $left = @($ast.FindAll({ param($n) $n.GetType().Name -like '*StringConstantExpressionAst' -and $n.Value -match '^[A-Za-z]:\\' }, $true))
  if ($left.Count -gt 0) { throw "harness: unmapped Windows path $($left[0].Value)" }
  return $t
}

# Writes the SHA-256 of the (changed) main script into the copy of install.ps1.
function Set-Pin([string]$root) {
  $sha = (Microsoft.PowerShell.Utility\Get-FileHash -Algorithm SHA256 -LiteralPath "$root/App/install/compact-wsl.ps1").Hash
  $i = "$root/App/install/install.ps1"
  [IO.File]::WriteAllText($i, ([IO.File]::ReadAllText($i) -replace "('compact-wsl\.ps1' = ')[0-9A-F]{64}", "`${1}$sha"))
}

function Lock-Disk {
  $s = $global:Sim
  if (-not $s.Lock -and -not $s.FreeWhileRunning -and (Test-Path -LiteralPath "$($s.Root)/C/WSL/Ubuntu/ext4.vhdx")) {
    $s.Lock = [IO.File]::Open("$($s.Root)/C/WSL/Ubuntu/ext4.vhdx", 'Open', 'Read', 'None')
  }
}
function Unlock-Disk { $s = $global:Sim; if ($s.Lock) { $s.Lock.Dispose(); $s.Lock = $null } }
function Set-Running([bool]$on) { $global:Sim.WslRunning = $on; if ($on) { Lock-Disk } else { Unlock-Disk } }
function New-Task([string]$name, [string]$state, [string]$level, [string]$logon = 'Interactive') {
  [pscustomobject]@{
    TaskName = $name; TaskPath = '\'; State = $state
    Principal = [pscustomobject]@{ UserId = 'PC\lord'; LogonType = $logon; RunLevel = $level }
    Settings = [pscustomobject]@{ ExecutionTimeLimit = 'PT72H'; StartWhenAvailable = $true; MultipleInstances = 'IgnoreNew'; Enabled = ($state -ne 'Disabled') }
    Actions = $null; Triggers = @()
  }
}

# One pretend PC. $with overrides what a test needs.
function New-Pc([hashtable]$with = @{}) {
  if ($global:Sim -and $global:Sim.ContainsKey('Lock')) { Unlock-Disk }
  $root = Join-Path ([IO.Path]::GetTempPath()) ("pc-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
  foreach ($d in 'App/install', 'C/WSL/Ubuntu', 'C/Docker/disk', 'D/WslCompactBackup', 'Docs') { $null = New-Item -ItemType Directory -Path "$root/$d" -Force }
  $global:Sim = @{
    Root = $root; Now = [datetime]'2030-01-10T12:00:00'; Calls = [System.Collections.Generic.List[string]]::new()
    WriteState = $false; DockerRunning = $false; FreeGB = 600
    WslRunning = $true; FreeWhileRunning = $false; Lock = $null; ShutdownWorks = $true
    Version = 'WSL version: 2.7.3.0'; Answer = 'ok 1'; Idle = '3'; Reply = 'YES'; Prompts = @()
    CheckLines = $realCheck; CheckExit = 0
    TestExit = 0; TestLines = @('selftest: round 1', 'selftest: PASS'); TestOk = $true; TestLeaves = 'running'; TestMarker = $false
    FirstRun = 'outside the time window'; Acl = @{}; CorruptCopy = $false; Tasks = @{}
    OldOwner = ''; OldUnreadable = $false; IcaclsFail = ''; CorruptInstall = ''; AppearAtDisk = $false
  }
  foreach ($k in $with.Keys) { $global:Sim[$k] = $with[$k] }
  $s = $global:Sim
  New-Blob "$root/C/WSL/Ubuntu/ext4.vhdx" 150
  New-Blob "$root/C/Docker/disk/docker_data.vhdx" 20
  New-Blob "$root/D/WslCompactBackup/wsl-20290101-000000.vhdx" 100
  New-Blob "$root/D/WslCompactBackup/wsl-20290201-000000.vhdx" 110
  New-Blob "$root/D/WslCompactBackup/docker-20290201-000000.vhdx" 12
  [IO.File]::WriteAllText("$root/App/verified-wsl.txt", "wsl-20290201-000000.vhdx`r`n")
  [IO.File]::WriteAllText("$root/App/verified-docker.txt", "docker-20290201-000000.vhdx`r`n")
  [IO.File]::WriteAllText("$root/C/WSL/wsl-state.txt", "1 2 3`n")
  Set-At "$root/C/WSL/wsl-state.txt" $s.Now
  foreach ($n in $shipped.Keys) { Microsoft.PowerShell.Management\Copy-Item -LiteralPath $shipped[$n] -Destination "$root/App/install/$n" }
  [IO.File]::WriteAllText("$root/App/install/install.ps1", (Convert-Script $installSrc $root))
  # A main script without -SelfTest (before the other half is merged) gets a marker so it can be tried.
  $main = "$root/App/install/compact-wsl.ps1"
  if (-not ([IO.File]::ReadAllText($main)).Contains('$SelfTest')) {
    Add-Content -LiteralPath $main -Value '# stand-in: $SelfTest'
    Set-Pin $root
  }
  [IO.File]::WriteAllText("$root/App/restore-run.ps1", (Convert-Script $restoreSrc $root))
  $env:USERDOMAIN = 'PC'; $env:USERNAME = 'lord'
  if ($s.WslRunning) { Lock-Disk }
  return $s
}
# The PC as it is after the earlier paper: both tasks exist, older scripts are in place.
function New-OldPc([hashtable]$with = @{}) {
  $s = New-Pc $with
  $s.Tasks['WSL-compact'] = New-Task 'WSL-compact' 'Ready' 'Highest'
  $s.Tasks['WSL-compact-helper'] = New-Task 'WSL-compact-helper' 'Ready' 'Limited'
  [IO.File]::WriteAllText("$($s.Root)/App/compact-wsl.ps1", 'old main')
  [IO.File]::WriteAllText("$($s.Root)/App/wsl-helper.ps1", 'old helper')
  return $s
}
function Run-Script([string]$path, [hashtable]$p = @{}) {
  $global:LASTEXITCODE = -999
  $out = @(& $path @p 6>&1 | ForEach-Object { "$_" })
  return @{ Code = $global:LASTEXITCODE; Out = ($out -join "`n"); Calls = @($global:Sim.Calls) }
}
function Invoke-Install { Run-Script "$($global:Sim.Root)/App/install/install.ps1" }
function Invoke-Restore([hashtable]$p = @{}) { Run-Script "$($global:Sim.Root)/App/restore-run.ps1" $p }
function Has($r, [string]$like) { @($r.Calls | Where-Object { $_ -like $like }).Count }
function Exact($r, [string]$call) { @($r.Calls | Where-Object { $_ -ceq $call }).Count }
function At($r, [string]$like) { $i = 0; foreach ($c in $r.Calls) { if ($c -like $like) { return $i }; $i++ }; return -1 }
function Daily { if ($global:Sim.Tasks['WSL-compact']) { "$($global:Sim.Tasks['WSL-compact'].State)" } else { 'none' } }
function Line($r) { "[code=$($r.Code)] $($r.Calls -join ' > ') || $($r.Out -replace '\r?\n', ' / ')" }
function File-Sha([string]$rel) { if ($rel -like '*ext4.vhdx') { Unlock-Disk }; (Microsoft.PowerShell.Utility\Get-FileHash -Algorithm SHA256 -LiteralPath "$($global:Sim.Root)/$rel").Hash }

# ---- the pretend Windows (on top of harness.ps1) ----
function Fake-Wsl {
  $a = "$args"
  $global:LASTEXITCODE = 0
  if ($a -eq '--version') { $global:Sim.Version; 'Kernel version: x'; return }
  if ($a -eq '-l --running -q') { if ($global:Sim.WslRunning) { 'Ubuntu' }; return }
  Add-Call "wsl $a"
  if ($a -eq '--shutdown') { if ($global:Sim.ShutdownWorks) { Set-Running $false } }
  elseif ($a -notmatch '^--') { throw "harness: the script started a distro with rights: wsl $a" }
}
function Fake-Icacls {
  $leaf = Split-Path -Leaf $args[0]
  # For the restored copy the user is part of the record.
  if ($leaf -like '*.restore-partial') { Add-Call "icacls $leaf $($args[1]) $($args[2])" }
  else { Add-Call "icacls $leaf $($args[1])" }
  $global:LASTEXITCODE = if ($global:Sim.IcaclsFail -eq $args[1]) { 5 } else { 0 }
}
function Fake-PowerShell {
  $command = [string]$args[-1]
  $s = $global:Sim
  if ($command -notmatch "& '([^']+)' (-Check|-SelfTest); exit") { throw "harness: unknown command: $command" }
  if ($Matches[1] -ne "$($s.Root)/App/compact-wsl.ps1") { throw "harness: the wrong script was called: $($Matches[1])" }
  $what = $Matches[2]
  Add-Call "main $what"
  if ($what -eq '-Check') { $global:LASTEXITCODE = $s.CheckExit; $s.CheckLines; return }
  Set-Running ($s.TestLeaves -eq 'running')
  if ($s.TestOk) { [IO.File]::WriteAllText("$($s.Root)/App/selftest.ok", "2.7.3.0`n") }
  if ($s.TestMarker) { [IO.File]::WriteAllText("$($s.Root)/App/running-wsl.txt", "shrink1`n") }
  $global:LASTEXITCODE = $s.TestExit
  $s.TestLines
}
function Read-Host {
  param([string]$Prompt)
  $global:Sim.Prompts += $Prompt
  Add-Call 'ask'
  return $global:Sim.Reply
}
function Get-Acl {
  param($LiteralPath)
  $key = ([string]$LiteralPath).Substring($global:Sim.Root.Length + 1)
  $backup = $key -like 'D/*'
  $owner = 'S-1-5-32-544'
  $rules = @(@('S-1-5-18', 2032127), @('S-1-5-32-544', 2032127))
  # Program Files: users may read and run, and inherit-only generic read (a negative number).
  if (-not $backup) { $rules += , @('S-1-5-32-545', 1179817); $rules += , @('S-1-5-32-545', -1610612736); $rules += , @('S-1-3-0', 268435456) }
  # The disk that was renamed away during a restore.
  if ($key -like '*.broken-*') {
    if ($global:Sim.OldUnreadable) { throw 'access is denied' }
    if ($global:Sim.OldOwner) { $owner = $global:Sim.OldOwner }
  }
  $change = $global:Sim.Acl[$key]
  if ($change) {
    if ($change.Owner) { $owner = $change.Owner }
    if ($change.Rule) { $rules += , $change.Rule }
  }
  $o = [pscustomobject]@{ O = $owner; R = $rules }
  $o | Add-Member -MemberType ScriptMethod -Name GetOwner -Value { param($t) [pscustomobject]@{ Value = $this.O } }
  $o | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value {
    param($a, $b, $t)
    foreach ($r in $this.R) {
      [pscustomobject]@{ IdentityReference = [pscustomobject]@{ Value = $r[0] }; FileSystemRights = $r[1]; AccessControlType = 'Allow' }
    }
  }
  return $o
}
function Copy-Item {
  [CmdletBinding()] param([string]$LiteralPath, [string]$Destination, [switch]$Force)
  Microsoft.PowerShell.Management\Copy-Item -LiteralPath $LiteralPath -Destination $Destination -Force:$Force
  Add-Call "copy $(Split-Path -Leaf $LiteralPath)"
  if (($global:Sim.CorruptCopy -and $Destination -like '*.restore-partial') -or
      ($global:Sim.CorruptInstall -and $Destination -eq "$($global:Sim.Root)/App/$($global:Sim.CorruptInstall)")) {
    $b = [IO.File]::ReadAllBytes($Destination); $b[0] = $b[0] -bxor 1; [IO.File]::WriteAllBytes($Destination, $b)
  }
  if ($global:Sim.AppearAtDisk -and $Destination -like '*.restore-partial') {
    [IO.File]::WriteAllText(($Destination -replace '\.restore-partial$', ''), 'somebody else')
  }
}
function Rename-Item {
  [CmdletBinding()] param([string]$LiteralPath, [string]$NewName)
  Add-Call "rename $(Split-Path -Leaf $LiteralPath) $NewName"
  Microsoft.PowerShell.Management\Rename-Item -LiteralPath $LiteralPath -NewName $NewName
}
function New-ScheduledTaskAction { param($Execute, $Argument) [pscustomobject]@{ Execute = $Execute; Argument = $Argument } }
function New-ScheduledTaskPrincipal { param($UserId, $LogonType, $RunLevel) [pscustomobject]@{ UserId = $UserId; LogonType = $LogonType; RunLevel = $RunLevel } }
function New-ScheduledTaskSettingsSet {
  param($ExecutionTimeLimit, $MultipleInstances, [switch]$Disable)
  [pscustomobject]@{ ExecutionTimeLimit = $ExecutionTimeLimit; StartWhenAvailable = $false; MultipleInstances = $MultipleInstances; Enabled = -not $Disable }
}
function New-ScheduledTaskTrigger {
  param([switch]$Daily, $At, [switch]$AtLogOn, $User)
  if ($Daily) { "daily $At" } else { "logon $User" }
}
function Register-ScheduledTask {
  param($TaskName, $Action, $Trigger, $Principal, $Settings, [switch]$Force)
  if ($global:Sim.Tasks[$TaskName] -and -not $Force) { throw "harness: $TaskName exists already" }
  Add-Call "register $TaskName"
  $state = if ($Settings.Enabled) { 'Ready' } else { 'Disabled' }
  $global:Sim.Tasks[$TaskName] = [pscustomobject]@{ TaskName = $TaskName; TaskPath = '\'; State = $state; Principal = $Principal; Settings = $Settings; Actions = $Action; Triggers = @($Trigger) }
}
function Set-ScheduledTask {
  param($TaskName, $TaskPath, $Action, $Trigger, $Principal, $Settings)
  Add-Call "set $TaskName"
  $t = $global:Sim.Tasks[$TaskName]
  $t.Actions = $Action; $t.Triggers = @($Trigger); $t.Principal = $Principal; $t.Settings = $Settings
  # As Windows does: the settings that are written back decide whether the task is enabled.
  $t.State = if ($Settings.Enabled) { 'Ready' } else { 'Disabled' }
}
# A snapshot, as Windows gives it: later changes to the task do not show in an object already read.
function Get-ScheduledTask {
  [CmdletBinding()] param([string]$TaskName)
  $t = $global:Sim.Tasks[$TaskName]
  if (-not $t) { return }
  $c = $t.PSObject.Copy()
  $c.Settings = $t.Settings.PSObject.Copy()
  return $c
}
function Disable-ScheduledTask {
  param([Parameter(ValueFromPipeline = $true)]$InputObject, $TaskName, $TaskPath)
  process {
    $n = if ($InputObject) { $InputObject.TaskName } else { $TaskName }
    Add-Call "disable $n"
    $global:Sim.Tasks[$n].State = 'Disabled'; $global:Sim.Tasks[$n].Settings.Enabled = $false
  }
}
function Enable-ScheduledTask {
  param([Parameter(ValueFromPipeline = $true)]$InputObject)
  process {
    Add-Call "enable $($InputObject.TaskName)"
    $global:Sim.Tasks[$InputObject.TaskName].State = 'Ready'; $global:Sim.Tasks[$InputObject.TaskName].Settings.Enabled = $true
  }
}
function Export-ScheduledTask { param($TaskName, $TaskPath) Add-Call "export $TaskName"; "<Task>$TaskName</Task>" }
function Start-ScheduledTask {
  param([string]$TaskName, [string]$TaskPath)
  $s = $global:Sim
  if ($TaskName -eq 'WSL-compact') {
    Add-Call 'start WSL-compact'
    [IO.File]::WriteAllText("$($s.Root)/App/compact.status", "$($s.FirstRun)`n"); Set-At "$($s.Root)/App/compact.status" $s.Now.AddSeconds(1)
    return
  }
  $mode = ([IO.File]::ReadAllText("$($s.Root)/App/helper-mode.txt")).Trim()
  Add-Call "helper $mode"
  if ($mode -eq 'idle') {
    $p = "$($s.Root)/C/WSL/idle.txt"
    [IO.File]::WriteAllText($p, "$($s.Idle)`n"); Set-At $p $s.Now.AddSeconds(1)
  }
  elseif ($mode -in 'verify', 'resume', 'resume-docker') {
    if ($s.Answer) {
      $p = "$($s.Root)/C/WSL/resume.txt"
      [IO.File]::WriteAllText($p, "$($s.Answer)`n"); Set-At $p $s.Now.AddSeconds(1)
      if ($mode -ne 'verify' -and $s.Answer -like 'ok *') { Set-Running $true }
    }
  }
  else { throw "harness: unknown helper mode $mode" }
}

# ==== install.ps1 ====
$null = New-Pc
$r = Invoke-Install
Check 'fresh PC: PASS, daily task enabled' ($r.Code -eq 0 -and (Daily) -eq 'Ready' -and $r.Out -match 'PASS: installed') (Line $r)
$order = @('register WSL-compact-helper', 'register WSL-compact', 'helper verify', 'helper idle', 'main -Check', 'ask', 'main -SelfTest', 'enable WSL-compact', 'start WSL-compact')
$at = @($order | ForEach-Object { At $r $_ })
Check 'fresh PC: register, check, ask, self-test, enable in this order' (($at -notcontains -1) -and (($at -join ',') -eq (($at | Sort-Object) -join ','))) (Line $r)
$m = $global:Sim.Tasks['WSL-compact']; $h = $global:Sim.Tasks['WSL-compact-helper']
Check 'fresh PC: daily task is Interactive and Highest' ($m.Principal.RunLevel -eq 'Highest' -and $m.Principal.LogonType -eq 'Interactive' -and $m.Principal.UserId -eq 'PC\lord')
Check 'fresh PC: daily triggers are 03:00 and logon' (($m.Triggers -join ';') -eq 'daily 03:00;logon PC\lord')
Check 'fresh PC: daily action keeps the module path, exit code and the script' ($m.Actions.Argument -like "*-Command `"`$env:PSModulePath = '*'; `$global:LASTEXITCODE = 1; & '*/App/compact-wsl.ps1'; exit `$LASTEXITCODE`"") $m.Actions.Argument
Check 'fresh PC: helper is Limited, unlimited time, parallel' ($h.Principal.RunLevel -eq 'Limited' -and $h.Principal.LogonType -eq 'Interactive' -and $h.Settings.ExecutionTimeLimit -eq [TimeSpan]::Zero -and $h.Settings.MultipleInstances -eq 'Parallel' -and $h.Actions.Argument -like '*-File "*/App?wsl-helper.ps1"')
Check 'fresh PC: the three scripts are installed, the paper is in C:\WSL' ((File-Sha 'App/compact-wsl.ps1') -eq (File-Sha 'App/install/compact-wsl.ps1') -and (File-Sha 'App/wsl-helper.ps1') -eq (File-Sha 'App/install/wsl-helper.ps1') -and (File-Sha 'App/restore-wsl.ps1') -eq (File-Sha 'App/install/restore-wsl.ps1') -and (File-Sha 'C/WSL/wsl-restore.md') -eq (File-Sha 'App/install/wsl-restore.md'))
Check 'fresh PC: says before stopping that WSL will be stopped' ($r.Out -match 'WILL BE STOPPED')

$null = New-OldPc
$r = Invoke-Install
Check 'old PC: PASS' ($r.Code -eq 0 -and (Daily) -eq 'Ready') (Line $r)
Check 'old PC: tasks exported before anything changes' ((At $r 'export WSL-compact') -ge 0 -and (At $r 'export WSL-compact') -lt (At $r 'disable WSL-compact') -and @(Get-ChildItem "$($global:Sim.Root)/App" -Filter 'task-*-before-*.xml').Count -eq 2) (Line $r)
Check 'old PC: daily disabled before a script is replaced' ((At $r 'disable WSL-compact') -lt (At $r 'rename compact-wsl.ps1 *')) (Line $r)
Check 'old PC: old scripts kept under another name' (@(Get-ChildItem "$($global:Sim.Root)/App" -Filter '*.old-*.ps1').Count -eq 2)
Check 'old PC: existing daily task changed, not registered twice' ((Has $r 'set WSL-compact') -eq 1 -and (Has $r 'register WSL-compact') -eq 0) (Line $r)
$m = $global:Sim.Tasks['WSL-compact']
Check 'old PC: 12 hours, no start when available' ($m.Settings.ExecutionTimeLimit -eq 'PT12H' -and $m.Settings.StartWhenAvailable -eq $false)
$global:Sim.Calls.Clear()
$r = Invoke-Install
Check 'second run: same end, nothing renamed again' ($r.Code -eq 0 -and (Daily) -eq 'Ready' -and (Has $r 'rename *') -eq 0 -and @(Get-ChildItem "$($global:Sim.Root)/App" -Filter '*.old-*.ps1').Count -eq 2) (Line $r)

# Stops before anything is changed: no task call, no copy, no shutdown.
function Untouched($r) { (Has $r 'disable *') -eq 0 -and (Has $r 'register *') -eq 0 -and (Has $r 'set *') -eq 0 -and (Has $r 'copy *') -eq 0 -and (Has $r 'main *') -eq 0 -and (Has $r 'wsl *') -eq 0 }
function Stops-Early([string]$name, [string]$say, [scriptblock]$setup, [hashtable]$with = @{}) {
  $null = New-OldPc $with
  & $setup $global:Sim
  $r = Invoke-Install
  Check "stop early: $name" ($r.Code -eq 1 -and (Untouched $r) -and ((Daily) -eq 'Ready' -or (Daily) -eq 'Running') -and $r.Out -match $say) (Line $r)
}
Stops-Early 'inside the night window' 'do not install between' { } @{ Now = [datetime]'2030-01-10T03:00:00' }
Stops-Early 'last hour of the window' 'do not install between' { } @{ Now = [datetime]'2030-01-10T05:59:00' }
Stops-Early 'Documents\WindowsPowerShell exists' 'could run with administrator rights' { param($s) $null = New-Item -ItemType Directory -Path "$($s.Root)/Docs/WindowsPowerShell" }
Stops-Early 'another WSL version' 'not 2\.7\.3' { } @{ Version = 'WSL version: 2.6.1.0' }
foreach ($n in 'compact-wsl.ps1', 'wsl-helper.ps1', 'restore-wsl.ps1', 'wsl-restore.md') {
  Stops-Early "changed file $n" "SHA-256 differs for $([regex]::Escape($n))" { param($s) Add-Content -LiteralPath "$($s.Root)/App/install/$n" -Value '# x' }
}
Stops-Early 'a file is missing' 'missing file' { param($s) Microsoft.PowerShell.Management\Remove-Item -LiteralPath "$($s.Root)/App/install/wsl-helper.ps1" }
Stops-Early 'the main script has no -SelfTest' 'has no -SelfTest' {
  param($s)
  $p = "$($s.Root)/App/install/compact-wsl.ps1"
  [IO.File]::WriteAllText($p, 'param([switch]$Check)')
  Set-Pin $s.Root
}
Stops-Early 'users may change the admin folder' 'can be changed by' { } @{ Acl = @{ 'App' = @{ Rule = @('S-1-5-32-545', 2) } } }
Stops-Early 'users may change a script in it' 'can be changed by' { } @{ Acl = @{ 'App/wsl-helper.ps1' = @{ Rule = @('S-1-5-32-545', 1073741824) } } }
Stops-Early 'another owner of the admin folder' 'another owner' { } @{ Acl = @{ 'App/install' = @{ Owner = 'S-1-5-21-1-2-3-1001' } } }
Stops-Early 'a cut-off run left its marker' 'a run was cut off' { param($s) [IO.File]::WriteAllText("$($s.Root)/App/running-wsl.txt", "shrink1`n") }
Stops-Early 'the helper is running' 'is running now' { param($s) $s.Tasks['WSL-compact-helper'].State = 'Running' }
Stops-Early 'the daily task is running' 'is running now' { param($s) $s.Tasks['WSL-compact'].State = 'Running' }
Stops-Early 'users may read the backup folder' 'the backup folder lets' { } @{ Acl = @{ 'D/WslCompactBackup' = @{ Rule = @('S-1-5-32-545', 1179817) } } }
Stops-Early 'another owner of the backup folder' 'backup folder has another owner' { } @{ Acl = @{ 'D/WslCompactBackup' = @{ Owner = 'S-1-5-21-1-2-3-1001' } } }
Stops-Early 'the newest backup was never checked' 'was never checked' { param($s) New-Blob "$($s.Root)/D/WslCompactBackup/wsl-20290301-000000.vhdx" 5 }

foreach ($n in 'compact-wsl.ps1', 'wsl-helper.ps1', 'restore-wsl.ps1') {
  Stops-Early "a script this PowerShell cannot read: $n" "cannot read $([regex]::Escape($n)) \(line [0-9]+\)" {
    param($s)
    # The pin is made to match, so that only the syntax check can stop it.
    $p = "$($s.Root)/App/install/$n"
    Add-Content -LiteralPath $p -Value 'if ($x) {'
    $sha = (Microsoft.PowerShell.Utility\Get-FileHash -Algorithm SHA256 -LiteralPath $p).Hash
    $i = "$($s.Root)/App/install/install.ps1"
    [IO.File]::WriteAllText($i, ([IO.File]::ReadAllText($i) -replace "('$([regex]::Escape($n))'\s+= ')[0-9A-F]{64}", "`${1}$sha"))
  }
}

$null = New-OldPc
$p = "$($global:Sim.Root)/D/WslCompactBackup"
Microsoft.PowerShell.Management\Remove-Item -LiteralPath $p -Recurse
$r = Invoke-Install
Check 'no backup folder: made and closed before the tasks change' ($r.Code -eq 0 -and (Test-Path -LiteralPath $p) -and (Has $r 'icacls WslCompactBackup /inheritance:r') -eq 1 -and (At $r 'icacls WslCompactBackup *') -lt (At $r 'disable *')) (Line $r)

# Stops after the copy: the daily task stays disabled and the self-test never runs.
function Stops-Checking([string]$name, [string]$say, [hashtable]$with, [scriptblock]$setup = { }) {
  $null = New-OldPc $with
  & $setup $global:Sim
  $r = Invoke-Install
  Check "stop at the checks: $name" ($r.Code -eq 1 -and (Daily) -eq 'Disabled' -and (Has $r 'main -SelfTest') -eq 0 -and (Has $r 'enable *') -eq 0 -and (Has $r 'wsl --shutdown') -eq 0 -and $r.Out -match $say) (Line $r)
}
Stops-Checking 'the helper says ng' 'helper check' @{ Answer = 'ng 1 disk check failed' }
Stops-Checking 'the helper says nothing' 'gave no answer' @{ Answer = '' }
Stops-Checking 'the disk looks free while WSL runs' 'looks free' @{ FreeWhileRunning = $true }
Stops-Checking 'the watcher stopped writing' 'watcher is not writing' @{ } { param($s) Set-At "$($s.Root)/C/WSL/wsl-state.txt" $s.Now.AddMinutes(-10) }
Stops-Checking '-Check ends with 1' 'ended with 1' @{ CheckExit = 1 }
Stops-Checking '-Check: bad backup folder' 'problem=not NTFS' @{ CheckLines = @('check backup folder: problem=the drive is not NTFS, needed=1 GB', 'problem=not NTFS') }
Stops-Checking '-Check: helper not there' 'present=False' @{ CheckLines = @('check helper task: present=False, current=True') }
Stops-Checking '-Check: helper is old' 'current=False' @{ CheckLines = @('check helper task: present=True, current=False') }
Stops-Checking '-Check: state file not read' 'state file read=False' @{ CheckLines = @('check fleet: quiet=False, state file read=False') }

$null = New-OldPc @{ CheckLines = @('check repack: estimate=50 GB, first ask=80 GB, virtual=unknown GB, root=unknown GB') }
$r = Invoke-Install
Check '-Check: virtual size unknown does not stop' ($r.Code -eq 0 -and (Has $r 'main -SelfTest') -eq 1 -and (Daily) -eq 'Ready') (Line $r)
Check '-Check: virtual size unknown is said' ($r.Out -match 'virtual size cannot be read while the disk is in use') (Line $r)

$null = New-OldPc @{ CheckLines = @('check repack: estimate=50 GB, first ask=80 GB, virtual=256 GB, root=unknown GB') }
$r = Invoke-Install
Check '-Check: a readable virtual size says nothing about it' ($r.Code -eq 0 -and $r.Out -notmatch 'virtual size cannot be read') (Line $r)

$null = New-OldPc @{ Reply = 'no' }
$r = Invoke-Install
Check 'not confirmed: exit 2, nothing stopped, daily stays disabled' ($r.Code -eq 2 -and (Has $r 'main -SelfTest') -eq 0 -and (Has $r 'wsl --shutdown') -eq 0 -and $global:Sim.WslRunning -and (Daily) -eq 'Disabled') (Line $r)
$null = New-OldPc @{ Reply = 'yes' }
$r = Invoke-Install
Check 'small yes is not YES' ($r.Code -eq 2 -and (Has $r 'main -SelfTest') -eq 0) (Line $r)

function Fails-Test([string]$name, [hashtable]$with) {
  $null = New-OldPc $with
  $r = Invoke-Install
  Check "self-test fails: $name" ($r.Code -eq 1 -and (Daily) -eq 'Disabled' -and (Has $r 'enable *') -eq 0 -and $r.Out -match 'did not pass' -and $global:Sim.WslRunning) (Line $r)
  return $r
}
$r = Fails-Test 'exit 1' @{ TestExit = 1; TestLines = @('selftest: FAIL - round 2') } ; $r[0]
$r = Fails-Test 'exit 1 although the line says PASS' @{ TestExit = 1 } ; $r[0]
$r = Fails-Test 'exit 0 without the PASS line' @{ TestLines = @('outside the time window') } ; $r[0]
$r = Fails-Test 'no selftest.ok' @{ TestOk = $false } ; $r[0]
$r = @(Fails-Test 'it left WSL stopped' @{ TestExit = 1; TestLeaves = 'stopped' }); $r[0]
Check 'left stopped: the helper starts the fleet' ((Has $r[1] 'helper resume') -eq 1) (Line $r[1])

$null = New-OldPc @{ TestLeaves = 'stopped' }
$r = Invoke-Install
Check 'passed but stopped: fleet started, task enabled' ($r.Code -eq 0 -and (Has $r 'helper resume') -eq 1 -and $global:Sim.WslRunning) (Line $r)

$null = New-OldPc @{ TestExit = 1; TestLeaves = 'stopped'; TestMarker = $true }
$r = Invoke-Install
Check 'marker left behind: WSL is not started' ($r.Code -eq 1 -and (Has $r 'helper resume') -eq 0 -and -not $global:Sim.WslRunning -and $r.Out -match 'Do not open WSL' -and (Daily) -eq 'Disabled') (Line $r)

$null = New-OldPc @{ WslRunning = $false; TestLeaves = 'stopped' }
$r = Invoke-Install
Check 'WSL was off before: stays off, installed' ($r.Code -eq 0 -and (Has $r 'helper resume') -eq 0 -and -not $global:Sim.WslRunning) (Line $r)

$null = New-OldPc @{ FirstRun = 'wsl size=1 GB' }
$r = Invoke-Install
Check 'first run of the task does something else: disabled again' ($r.Code -eq 1 -and (Daily) -eq 'Disabled' -and $r.Out -match 'did not end as expected') (Line $r)

# The copies are compared after they are written.
foreach ($n in 'compact-wsl.ps1', 'wsl-helper.ps1', 'restore-wsl.ps1') {
  $null = New-OldPc @{ CorruptInstall = $n }
  $r = Invoke-Install
  Check "the installed copy of $n differs: stops, disabled, no self-test" ($r.Code -eq 1 -and $r.Out -match "the copy of $([regex]::Escape($n)) differs" -and (Daily) -eq 'Disabled' -and (Has $r 'main *') -eq 0 -and (Has $r 'register *') -eq 0) (Line $r)
}

Stops-Early 'a file to install is a link' 'a link:' {
  param($s)
  $p = "$($s.Root)/App/install/wsl-helper.ps1"
  Microsoft.PowerShell.Management\Rename-Item -LiteralPath $p -NewName 'helper.real'
  $null = New-Item -ItemType SymbolicLink -Path $p -Target "$($s.Root)/App/install/helper.real"
}

$null = New-OldPc
$w = "$($global:Sim.Root)/C/WSL"
Unlock-Disk
Microsoft.PowerShell.Management\Rename-Item -LiteralPath $w -NewName 'WSL.real'
$null = New-Item -ItemType SymbolicLink -Path $w -Target "$($global:Sim.Root)/C/WSL.real"
$r = Invoke-Install
Check 'C:\WSL is a link: the paper is not written there, stops' ($r.Code -eq 1 -and $r.Out -match 'a link at' -and -not (Test-Path -LiteralPath "$w/wsl-restore.md") -and (Daily) -eq 'Disabled' -and (Has $r 'main *') -eq 0) (Line $r)

# Whatever fails after the daily task was touched, it is disabled once more at the end.
$null = New-OldPc
function Read-Host { param([string]$Prompt) $global:Sim.Tasks['WSL-compact'].State = 'Ready'; Add-Call 'ask'; return 'no' }
$r = Invoke-Install
Check 'something enabled the daily task in between: disabled again at the end' ($r.Code -eq 2 -and (Daily) -eq 'Disabled') (Line $r)
function Read-Host { param([string]$Prompt) $global:Sim.Prompts += $Prompt; Add-Call 'ask'; return $global:Sim.Reply }

# ==== restore-wsl.ps1 ====
function Broken { @(Get-ChildItem "$($global:Sim.Root)/C/WSL/Ubuntu" -Filter 'ext4.vhdx.broken-*') }
function Disk-Is([string]$backup) { (Test-Path -LiteralPath "$($global:Sim.Root)/C/WSL/Ubuntu/ext4.vhdx") -and (File-Sha 'C/WSL/Ubuntu/ext4.vhdx') -eq (File-Sha "D/WslCompactBackup/$backup") }
function New-Broken([hashtable]$with = @{}) {
  $all = @{ Reply = 'RESTORE'; WslRunning = $false }
  foreach ($k in $with.Keys) { $all[$k] = $with[$k] }
  $s = New-OldPc $all
  [IO.File]::WriteAllText("$($s.Root)/App/running-wsl.txt", "shrink1`n")
  $script:OldSha = File-Sha 'C/WSL/Ubuntu/ext4.vhdx'
  return $s
}
$null = New-Broken
$r = Invoke-Restore
Check 'restore: PASS with the newest backup' ($r.Code -eq 0 -and (Disk-Is 'wsl-20290201-000000.vhdx') -and $r.Out -match 'PASS') (Line $r)
Check 'restore: the old disk is kept under another name' (@(Broken).Count -eq 1 -and (File-Sha "C/WSL/Ubuntu/$((Broken)[0].Name)") -eq $script:OldSha)
Check 'restore: marker removed, daily task disabled, started by the helper' ((-not (Test-Path "$($global:Sim.Root)/App/running-wsl.txt")) -and (Daily) -eq 'Disabled' -and (Has $r 'helper resume') -eq 1) (Line $r)
Check 'restore: every backup is still there' (@(Get-ChildItem "$($global:Sim.Root)/D/WslCompactBackup").Count -eq 3)

$null = New-Broken @{ Reply = 'restore' }
$r = Invoke-Restore
Check 'restore not confirmed: exit 2, nothing renamed' ($r.Code -eq 2 -and (Has $r 'rename *') -eq 0 -and (Has $r 'wsl *') -eq 0 -and (Has $r 'copy *') -eq 0) (Line $r)

$null = New-Broken @{ FreeGB = 115 }
$r = Invoke-Restore
Check 'restore, C: too full (110 + 10 needed): nothing changed' ($r.Code -eq 1 -and $r.Out -match 'not enough space' -and (Has $r 'rename *') -eq 0 -and (Has $r 'wsl *') -eq 0 -and (Has $r 'ask') -eq 0 -and (File-Sha 'C/WSL/Ubuntu/ext4.vhdx') -eq $script:OldSha) (Line $r)

$null = New-Broken @{ CorruptCopy = $true }
$r = Invoke-Restore
Check 'restore, bad copy: nothing at the disk name, old disk kept, not started' ($r.Code -eq 1 -and $r.Out -match 'does not match' -and -not (Test-Path "$($global:Sim.Root)/C/WSL/Ubuntu/ext4.vhdx") -and @(Broken).Count -eq 1 -and (Has $r 'helper *') -eq 0 -and (Test-Path "$($global:Sim.Root)/App/running-wsl.txt")) (Line $r)
$global:Sim.CorruptCopy = $false
$global:Sim.Calls.Clear()
$r = Invoke-Restore
Check 'restore again after a bad copy: works, both left-overs kept' ($r.Code -eq 0 -and (Disk-Is 'wsl-20290201-000000.vhdx') -and @(Broken).Count -eq 1 -and @(Get-ChildItem "$($global:Sim.Root)/C/WSL/Ubuntu" -Filter '*.badcopy-*').Count -eq 1) (Line $r)

$null = New-Broken
Lock-Disk
$r = Invoke-Restore
Check 'restore, resize marker and disk in use: no shutdown, nothing renamed' ($r.Code -eq 1 -and $r.Out -match 'may still be running' -and (Has $r 'wsl *') -eq 0 -and (Has $r 'rename *') -eq 0) (Line $r)

$null = New-Broken @{ ShutdownWorks = $false }
$global:Sim.WslRunning = $true
$r = Invoke-Restore
Check 'restore, WSL does not stop: nothing renamed' ($r.Code -eq 1 -and $r.Out -match 'did not stop' -and (Has $r 'rename *') -eq 0) (Line $r)

$null = New-Broken
$global:Sim.Tasks['WSL-compact-helper'].State = 'Running'
$r = Invoke-Restore
Check 'restore, helper still working: stops before asking' ($r.Code -eq 1 -and $r.Out -match 'still working' -and (Has $r 'ask') -eq 0 -and (Has $r 'rename *') -eq 0) (Line $r)

$null = New-Broken @{ Answer = 'ng 1 git cannot read HEAD' }
[IO.File]::WriteAllText("$($global:Sim.Root)/App/verified-wsl.txt", "wsl-20290101-000000.vhdx`n")
$r = Invoke-Restore
Check 'restore, the check after start fails: exit 1, not marked as checked' ($r.Code -eq 1 -and $r.Out -match 'did not pass' -and ([IO.File]::ReadAllText("$($global:Sim.Root)/App/verified-wsl.txt")).Trim() -eq 'wsl-20290101-000000.vhdx') (Line $r)

$null = New-Broken
New-Blob "$($global:Sim.Root)/D/WslCompactBackup/wsl-20290301-000000.vhdx" 90
New-Blob "$($global:Sim.Root)/D/WslCompactBackup/wsl-20290401-000000.vhdx.partial" 90
$r = Invoke-Restore
Check 'restore: newest compared copy, never a .partial; marked as checked after start' ($r.Code -eq 0 -and (Disk-Is 'wsl-20290301-000000.vhdx') -and ([IO.File]::ReadAllText("$($global:Sim.Root)/App/verified-wsl.txt")).Trim() -eq 'wsl-20290301-000000.vhdx') (Line $r)

$null = New-Broken
$r = Invoke-Restore @{ Backup = 'wsl-20290101-000000.vhdx' }
Check 'restore -Backup: the named one' ($r.Code -eq 0 -and (Disk-Is 'wsl-20290101-000000.vhdx')) (Line $r)
$null = New-Broken
$r = Invoke-Restore @{ Backup = 'docker-20290201-000000.vhdx' }
Check 'restore -Backup with a name of the other disk: stops' ($r.Code -eq 1 -and $r.Out -match 'no such backup' -and (Has $r 'rename *') -eq 0) (Line $r)

$null = New-Broken @{ DockerRunning = $true }
$r = Invoke-Restore @{ Docker = $true }
Check 'restore -Docker while Docker Desktop runs: stops' ($r.Code -eq 1 -and $r.Out -match 'Quit it' -and (Has $r 'rename *') -eq 0) (Line $r)
$null = New-Broken
$r = Invoke-Restore @{ Docker = $true }
Check 'restore -Docker: the Docker disk, started with Docker' ($r.Code -eq 0 -and (File-Sha 'C/Docker/disk/docker_data.vhdx') -eq (File-Sha 'D/WslCompactBackup/docker-20290201-000000.vhdx') -and (Has $r 'helper resume-docker') -eq 1 -and (File-Sha 'C/WSL/Ubuntu/ext4.vhdx') -eq $script:OldSha) (Line $r)

$null = New-Broken
$u = "$($global:Sim.Root)/C/WSL/Ubuntu"
Microsoft.PowerShell.Management\Rename-Item -LiteralPath $u -NewName 'real'
$null = New-Item -ItemType SymbolicLink -Path $u -Target "$($global:Sim.Root)/C/WSL/real"
$r = Invoke-Restore
Check 'restore, the disk folder is a link: stops' ($r.Code -eq 1 -and $r.Out -match 'a link in the path' -and (Has $r 'rename *') -eq 0) (Line $r)

# ---- the owner and rights of the restored disk ----
$part = 'ext4.vhdx.restore-partial'
$null = New-Broken
$r = Invoke-Restore
$order = @('copy wsl-20290201-000000.vhdx', "icacls $part /setowner PC\lord", "icacls $part /grant PC\lord:F", "rename $part ext4.vhdx", 'helper resume')
$at = @($order | ForEach-Object { At $r $_ })
Check 'restore: copy, owner, rights, then the disk name, then start' ($r.Code -eq 0 -and ($at -notcontains -1) -and (($at -join ',') -eq (($at | Sort-Object) -join ','))) (Line $r)

$null = New-Broken @{ CorruptCopy = $true }
$r = Invoke-Restore
Check 'restore: a copy that does not match gets no owner' ($r.Code -eq 1 -and (Has $r 'icacls *') -eq 0) (Line $r)

foreach ($step in '/setowner', '/grant') {
  $null = New-Broken @{ IcaclsFail = $step }
  $r = Invoke-Restore
  Check "restore: $step fails: nothing at the disk name, not started, the lines to type" ($r.Code -eq 1 -and $r.Out -match "icacls $step ended with 5" -and $r.Out -match 'Rename-Item -LiteralPath' -and $r.Out -match '/grant "PC\\lord:F"' -and -not (Test-Path "$($global:Sim.Root)/C/WSL/Ubuntu/ext4.vhdx") -and (Test-Path "$($global:Sim.Root)/C/WSL/Ubuntu/$part") -and (Has $r "rename $part *") -eq 0 -and (Has $r 'helper *') -eq 0 -and (Test-Path "$($global:Sim.Root)/App/running-wsl.txt")) (Line $r)
}
Check 'restore: /setowner fails: /grant is not tried' $(
  $null = New-Broken @{ IcaclsFail = '/setowner' }; $r = Invoke-Restore; (Has $r "icacls $part /grant *") -eq 0) (Line $r)

# ---- without the helper task ----
$user = 'S-1-5-21-1-2-3-1001'
function New-NoHelper([hashtable]$with = @{}) {
  $s = New-Broken $with
  $s.Tasks.Remove('WSL-compact-helper')
  return $s
}
$null = New-NoHelper @{ OldOwner = $user }
$r = Invoke-Restore
Check 'no helper: disk put back with the old owner, not started, exit 1, what to type' ($r.Code -eq 1 -and (Disk-Is 'wsl-20290201-000000.vhdx') -and (Exact $r "icacls $part /setowner *$user") -eq 1 -and (Exact $r "icacls $part /grant *$($user):F") -eq 1 -and (Has $r 'helper *') -eq 0 -and (Has $r 'start *') -eq 0 -and $r.Out -match 'wsl -d Ubuntu --exec echo ok' -and $r.Out -match 'not started or checked' -and ([IO.File]::ReadAllText("$($global:Sim.Root)/App/verified-wsl.txt")).Trim() -eq 'wsl-20290201-000000.vhdx') (Line $r)

foreach ($case in @(@{ N = 'the old owner is Administrators'; W = @{} }, @{ N = 'the old owner cannot be read'; W = @{ OldOwner = $user; OldUnreadable = $true } })) {
  $null = New-NoHelper $case.W
  $r = Invoke-Restore
  Check "no helper, $($case.N): stops before the disk name, shows what to type" ($r.Code -eq 1 -and $r.Out -match 'cannot tell which user' -and $r.Out -match '/setowner "NAME"' -and $r.Out -match 'whoami' -and (Has $r 'icacls *') -eq 0 -and (Has $r "rename $part *") -eq 0 -and -not (Test-Path "$($global:Sim.Root)/C/WSL/Ubuntu/ext4.vhdx") -and (Test-Path "$($global:Sim.Root)/C/WSL/Ubuntu/$part")) (Line $r)
}

foreach ($step in '/setowner', '/grant') {
  $null = New-NoHelper @{ OldOwner = $user; IcaclsFail = $step }
  $r = Invoke-Restore
  Check "no helper, $step fails: the lines to type carry the * before the number" ($r.Code -eq 1 -and $r.Out.Contains("/setowner `"*$user`"") -and $r.Out.Contains("/grant `"*$($user):F`"")) (Line $r)
}

# A second run finds no disk under its name; the owner comes from the one renamed earlier.
$null = New-NoHelper @{ OldOwner = $user; CorruptCopy = $true }
$r = Invoke-Restore
$global:Sim.CorruptCopy = $false
$global:Sim.Calls.Clear()
$r = Invoke-Restore
Check 'no helper, second run: the owner of the disk renamed earlier' ((Disk-Is 'wsl-20290201-000000.vhdx') -and (Exact $r "icacls $part /setowner *$user") -eq 1) (Line $r)

$null = New-Broken
$r = Invoke-Restore @{ Docker = $true }
Check 'restore -Docker: owner and rights too' ((Has $r 'icacls docker_data.vhdx.restore-partial /setowner PC\lord') -eq 1 -and (Has $r 'icacls docker_data.vhdx.restore-partial /grant PC\lord:F') -eq 1) (Line $r)

$null = New-Broken @{ AppearAtDisk = $true }
$r = Invoke-Restore
Check 'restore: a new file appears at the disk name: left alone, the copy kept, not started' ($r.Code -eq 1 -and $r.Out -match 'a new file appeared' -and ([IO.File]::ReadAllText("$($global:Sim.Root)/C/WSL/Ubuntu/ext4.vhdx")) -eq 'somebody else' -and (Test-Path "$($global:Sim.Root)/C/WSL/Ubuntu/$part") -and (Has $r 'icacls *') -eq 0 -and (Has $r 'helper *') -eq 0) (Line $r)

# The nightly run holds the lock: a restore must not begin.
$null = New-Broken
$got = New-Object System.Threading.ManualResetEventSlim
$let = New-Object System.Threading.ManualResetEventSlim
$other = [powershell]::Create()
$null = $other.AddScript({
  param($got, $let)
  $m = New-Object System.Threading.Mutex($false, 'Global\compact-wsl')
  if ($m.WaitOne(0)) { $got.Set(); $null = $let.Wait(60000); $m.ReleaseMutex() }
}).AddArgument($got).AddArgument($let)
$run = $other.BeginInvoke()
$held = $got.Wait(30000)
# Without the lock check the script fails at the end; that must show as a failed check, not as a crash.
$r = try { Invoke-Restore } catch { @{ Code = -1; Out = "$_"; Calls = @($global:Sim.Calls) } }
$let.Set(); $null = $other.EndInvoke($run); $other.Dispose()
Check 'restore while a run holds the lock: stops, nothing touched' ($held -and $r.Code -eq 1 -and $r.Out -match 'a compaction run is going on' -and (Has $r 'disable *') -eq 0 -and (Has $r 'ask') -eq 0 -and (Has $r 'wsl *') -eq 0 -and (Has $r 'rename *') -eq 0 -and (Has $r 'copy *') -eq 0 -and (Daily) -eq 'Ready') (Line $r)

Unlock-Disk
"result: pass=$script:Pass fail=$script:Fail skip=0"
exit [int]($script:Fail -gt 0)

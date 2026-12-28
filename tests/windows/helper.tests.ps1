# wsl-helper.ps1 against a pretend wsl.exe: what each mode calls and how a resize is judged.
$script:Pass = 0
$script:Fail = 0
function Check([string]$name, [bool]$ok, $detail = '') {
  if ($ok) { $script:Pass++; "ok   $name" }
  else { $script:Fail++; "NOT OK $name  $detail" }
}
$root = Join-Path ([IO.Path]::GetTempPath()) ("helper-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path "$root/C/WSL", "$root/state"
$source = if ($env:HELPER_SRC) { $env:HELPER_SRC } else { Join-Path $PSScriptRoot '../../scripts/windows/wsl-helper.ps1' }
$text = [IO.File]::ReadAllText($source)
$map = [ordered]@{
  'C:\Windows\System32\wsl.exe' = 'Fake-Wsl'
  'C:\Program Files\Docker\Docker\resources\bin\docker.exe' = 'Fake-Docker'
  'C:\Program Files\Docker\Docker\Docker Desktop.exe' = 'DockerDesktop'
  'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' = 'PowerShellExe'
  'C:\WSL\idle.txt' = "$root/C/WSL/idle.txt"
  'C:\WSL\resize-min.txt' = "$root/C/WSL/resize-min.txt"
  "`$TestDir  = 'C:\WSL\shrinktest'" = "`$TestDir  = '$root/C/WSL/shrinktest'"
  '$TestDir\' = '$TestDir/'
}
foreach ($k in $map.Keys) {
  if (-not $text.Contains($k)) { throw "harness: the helper no longer contains '$k'; update the harness" }
  $text = $text.Replace($k, $map[$k])
}
[IO.File]::WriteAllText("$root/state/wsl-helper.ps1", $text)

function Fake-Wsl {
  $a = "$args"
  if ($a -eq '-l -q') { $global:LASTEXITCODE = 0; $global:Names; return }
  $global:Calls.Add("wsl $a")
  $global:LASTEXITCODE = $global:Status
  if ($global:Throws) { throw 'wsl.exe blew up' }
  # e2fsck and resize2fs write to stderr; under 'Stop' that would end the script in 5.1.
  foreach ($line in $global:Errs) { Write-Error $line }
  if ($a -match '^--unregister ') { $global:Names = @($global:Names | Where-Object { $_ -ne $args[1] }) }
}
function Fake-Docker { $global:Calls.Add("docker $args"); $global:LASTEXITCODE = 0 }
function Start-Process { param($FilePath, $ArgumentList) $global:Calls.Add("start $FilePath $ArgumentList") }
function Invoke-Helper([string]$mode, [hashtable]$with = @{}) {
  $global:Calls = [System.Collections.Generic.List[string]]::new()
  $global:Status = 0; $global:Errs = @(); $global:Throws = $false; $global:Names = @('Ubuntu', 'docker-desktop')
  foreach ($k in $with.Keys) { Set-Variable -Scope Global -Name $k -Value $with[$k] }
  Set-Content -LiteralPath "$root/state/helper-mode.txt" -Value $mode
  $global:LASTEXITCODE = 0
  $failed = $false
  try { $null = & "$root/state/wsl-helper.ps1" 2>&1 } catch { $failed = $true }
  $code = $global:LASTEXITCODE
  if ($failed) { $code = 1 }
  return @{ Code = $code; Calls = @($global:Calls) }
}
function Get-Min { if (Test-Path "$root/C/WSL/resize-min.txt") { ([IO.File]::ReadAllText("$root/C/WSL/resize-min.txt")).Trim() } else { '' } }

# ---- a resize: what the exit code means ----
$fsck = 'e2fsck 1.47.0 (5-Feb-2023)'
$r2fs = 'resize2fs 1.47.0 (5-Feb-2023)'
$lost = 'Failed to resize disk.'
$small = 'resize2fs: New size smaller than minimum (26214400)'
foreach ($c in @(
    @{ n = 'done'; status = 0; out = @($fsck, $r2fs); code = 0 },
    @{ n = 'stopped at the check'; status = 1; out = @($fsck, $lost); code = 30 },
    @{ n = 'failed after resize2fs started'; status = 1; out = @($fsck, $r2fs, 'resize2fs: Input/output error', $lost); code = 31 },
    @{ n = 'ended before anything started'; status = 1; out = @('Error code: Wsl/Service/WSL_E_DISTRO_NOT_STOPPED'); code = 32 },
    @{ n = 'refused as too small'; status = 1; out = @($fsck, $r2fs, $small, $lost); code = 33 },
    @{ n = 'too small but no space left'; status = 1; out = @($r2fs, $small, 'No space left on device'); code = 31 },
    @{ n = 'too small but aborted'; status = 1; out = @($r2fs, $small, 'e2fsck: aborted'); code = 31 },
    @{ n = 'nothing printed'; status = 1; out = @(); code = 31 },
    @{ n = 'only the last sentence'; status = -1; out = @($lost); code = 31 })) {
  $r = Invoke-Helper 'resize 108' @{ Status = $c.status; Errs = $c.out }
  Check "resize, $($c.n): $($c.code)" ($r.Code -eq $c.code -and ($r.Calls -join ',') -eq 'wsl --manage Ubuntu --resize 108GB') "$($r.Code) $($r.Calls -join ',')"
}
$r = Invoke-Helper 'resize 108' @{ Throws = $true }
Check 'resize, wsl.exe throws: 31' ($r.Code -eq 31) "$($r.Code)"
$r = Invoke-Helper 'resize 108' @{ Status = 1; Errs = @($r2fs, $small) }
Check 'refusal: the minimum is kept' ((Get-Min) -eq '26214400') (Get-Min)
$r = Invoke-Helper 'resize 256'
Check 'next resize: the old minimum is gone' ($r.Code -eq 0 -and (Get-Min) -eq '') (Get-Min)
foreach ($m in 'resize 8', 'resize 401', 'test-resize 17', 'resize 100 --force', 'resize abc', 'format', 'test-fill 3 896 128 8192', 'test-fill 1', 'test-fill 1 9999 9999 99999', 'test-fill 1 896 128 8192;x') {
  $r = Invoke-Helper $m
  Check "refused without calling wsl: $m" ($r.Code -ne 0 -and $r.Calls.Count -eq 0) "$($r.Code) $($r.Calls -join ',')"
}

# ---- the other modes ----
function Calls-Are([string]$mode, [string[]]$want, [hashtable]$with = @{}) {
  $r = Invoke-Helper $mode $with
  Check "${mode}: calls" (($r.Calls -join ' ; ') -ceq ($want -join ' ; ') -and $r.Code -eq 0) "$($r.Code) $($r.Calls -join ' ; ')"
  "trace helper $mode | $($r.Calls -join ' ; ')"
}
Calls-Are 'cleanup' 'wsl -d Ubuntu --exec bash -lc exec bash $HOME/projects/multi-agent-shogun/scripts/wsl_cleanup.sh'
$r = Invoke-Helper 'cleanup' @{ Status = 1 }
Check 'cleanup: its exit code is passed on' ($r.Code -eq 1) "$($r.Code)"
Calls-Are 'trim' 'wsl -d Ubuntu -u root --exec /usr/sbin/fstrim -v /'
Calls-Are 'test-resize 5' 'wsl --manage shogun-shrinktest --resize 5GB'
Calls-Are 'test-tar' 'wsl -d Ubuntu --exec bash -lc exec bash $HOME/projects/multi-agent-shogun/scripts/windows/mkrootfs.sh /mnt/c/WSL/shrinktest/rootfs.tar'
$t = "$root/C/WSL/shrinktest"
Calls-Are 'test-import' "wsl --import shogun-shrinktest $t $t/rootfs.tar --version 2"

# ---- what an earlier test left ----
$mark = "$root/state/selftest.ok"
$registered = @{ Names = @('Ubuntu', 'shogun-shrinktest') }
function Left-Alone([string]$mode, [string]$name, [string]$file, [hashtable]$with = @{}) {
  if ($file) { Set-Content "$t/$file" 'left over' }
  $r = Invoke-Helper $mode $with
  Check "${mode}, ${name}: 40, nothing made or removed" ($r.Code -eq 40 -and $r.Calls.Count -eq 0 -and (-not $file -or (Test-Path "$t/$file"))) "$($r.Code) $($r.Calls -join ' ; ')"
  if ($file) { Microsoft.PowerShell.Management\Remove-Item -LiteralPath "$t/$file" }
}
foreach ($m in 'test-tar', 'test-import') {
  Left-Alone $m 'a disk without a pass' 'ext4.vhdx'
  Left-Alone $m 'a registration without a pass' '' $registered
  Left-Alone $m 'a copy of the disk without a pass' 'ext4.vhdx.before'
}
# A test that was cut after an earlier pass: the mark was taken away before it built anything.
Left-Alone 'test-import' 'a disk and registration, not told of a pass' 'ext4.vhdx' $registered
# After a pass whose clean up failed, whatever the version of that pass.
Set-Content $mark '2.6.0.0'
Set-Content "$t/ext4.vhdx" 'left over'
Calls-Are 'test-tar' 'wsl -d Ubuntu --exec bash -lc exec bash $HOME/projects/multi-agent-shogun/scripts/windows/mkrootfs.sh /mnt/c/WSL/shrinktest/rootfs.tar' $registered
Left-Alone 'test-import' 'the mark alone does not say so' 'ext4.vhdx.before'
Set-Content "$t/ext4.vhdx" 'left over'
Microsoft.PowerShell.Management\Remove-Item -LiteralPath $mark
Calls-Are 'test-import passed' 'wsl --unregister shogun-shrinktest', "wsl --import shogun-shrinktest $t $t/rootfs.tar --version 2" $registered
Check 'test-import after a pass whose clean up failed: the old disk is removed' (-not (Test-Path "$t/ext4.vhdx"))
Calls-Are 'test-fill 2 896 128 8192' 'wsl -d shogun-shrinktest --exec /bin/sh /test/fill.sh 2 896 128 8192'
Calls-Are 'test-trim' 'wsl -d shogun-shrinktest --exec /usr/sbin/fstrim /'
Calls-Are 'test-verify' 'wsl -d shogun-shrinktest --exec /bin/sh /test/verify.sh'
Set-Content "$t/rootfs.tar" 'tar'; Set-Content "$t/other.txt" 'not ours'
Calls-Are 'test-remove' 'wsl --unregister shogun-shrinktest' @{ Names = @('Ubuntu', 'shogun-shrinktest') }
Check 'test-remove: the tar goes, other files and the folder stay' (-not (Test-Path "$t/rootfs.tar") -and (Test-Path "$t/other.txt"))
Microsoft.PowerShell.Management\Remove-Item -LiteralPath "$t/other.txt"
Calls-Are 'test-remove' @()
Check 'test-remove: the empty folder goes; Ubuntu is never unregistered' (-not (Test-Path $t))
Calls-Are 'stop-docker' 'docker desktop stop'
Calls-Are 'start-docker' 'start DockerDesktop '
Calls-Are 'verify' 'wsl -d Ubuntu --exec bash -lc exec bash $HOME/projects/multi-agent-shogun/scripts/wsl_resume.sh verify'
Calls-Are 'resume' 'start Fake-Wsl -d Ubuntu --exec bash -lc "exec bash $HOME/projects/multi-agent-shogun/scripts/wsl_resume.sh resume"'
Calls-Are 'resume-docker' 'start DockerDesktop ', 'start Fake-Wsl -d Ubuntu --exec bash -lc "exec bash $HOME/projects/multi-agent-shogun/scripts/wsl_resume.sh resume"'
Calls-Are 'alert' "start PowerShellExe -NoProfile -NoExit -Command Write-Host -ForegroundColor Red 'WSL disk resize failed. Do NOT open shogun or Ubuntu until the disk is restored. Read C:\WSL\wsl-restore.md'"

"result: pass=$script:Pass fail=$script:Fail skip=0"
exit [int]($script:Fail -gt 0)

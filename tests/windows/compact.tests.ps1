# The forks in the road of compact-wsl.ps1, run against the pretend Windows of harness.ps1.
. (Join-Path $PSScriptRoot 'harness.ps1')
$script:Pass = 0
$script:Fail = 0
function Check([string]$name, [bool]$ok, $detail = '') {
  if ($ok) { $script:Pass++; "ok   $name" }
  else { $script:Fail++; "NOT OK $name  $detail" }
}
function Line($r) { "[code=$($r.Code)] $($r.Calls -join ' > ') || $(Get-Result) || $($r.Status -replace '\r?\n', ' / ')" }
function Has($r, [string]$like) { @($r.Calls | Where-Object { $_ -like $like }).Count }
function Trace([string]$name, $r) { "trace $name | $(Get-Result) | $($r.Calls -join ' > ')" }
# The asks of the real disk, in order.
function Asks($r) { (@($r.Calls | Where-Object { $_ -match '^helper resize (\d+)$' } | ForEach-Object { ($_ -split ' ')[2] })) -join ',' }
# True when nothing that starts or touches anything came after this call.
function Nothing-After($r, [string]$call, [string[]]$allowed = @()) {
  $i = [array]::LastIndexOf([string[]]$r.Calls, $call)
  if ($i -lt 0) { return $false }
  $rest = @($r.Calls | Select-Object -Skip ($i + 1) | Where-Object { $p = $_; -not @($allowed | Where-Object { $p -like $_ }).Count })
  return ($rest.Count -eq 0)
}
$old = 'wsl-20290101-000000.vhdx'
$new = 'wsl-20300110-*.vhdx'
function Kept-All($r) { (Has $r 'delete *') -eq 0 -and (Get-Backups) -contains $old }

# ---- days it does not stop anything ----
function NoStop([string]$name, $r, [string]$status, [string]$reason, [string[]]$calls = @()) {
  $line = Get-Result
  $ok = (Has $r 'wsl --shutdown') -eq 0 -and (Has $r 'backup *') -eq 0 -and (Has $r 'helper resize*') -eq 0 -and
    (Has $r 'helper stop-docker') -eq 0 -and (($r.Calls -join ',') -eq ($calls -join ',')) -and
    ($(if ($status) { $line -like "$status reason=$reason *" } else { $line -eq '' }))
  Check "no stop: $name" $ok (Line $r)
  Trace $name $r
}
$null = New-Sim @{ AfterGB = 145 }
NoStop 'estimate below the line' (Invoke-Compact) 'skip' 'below-line'
$null = New-Sim @{ AskGB = 0 }
NoStop 'no estimate (3 fields)' (Invoke-Compact) 'skip' 'no-estimate'
$null = New-Sim @{ Now = [datetime]'2030-01-10T12:00:00' }
NoStop 'outside the window' (Invoke-Compact) '' ''
$null = New-Sim; Set-History 'last-wsl.txt' 0.5
NoStop 'cooldown' (Invoke-Compact) 'skip' 'cooldown'
$null = New-Sim; Set-History 'last-wsl.txt' 5; Set-Content "$($Sim.Root)/state/gain-wsl.txt" '100'
NoStop 'the last run gave little' (Invoke-Compact) 'skip' 'small-last'
$null = New-Sim; Set-History 'last-stop.txt' 1
NoStop 'stopped recently' (Invoke-Compact) 'skip' 'too-soon'
$null = New-Sim @{ Quiet = $false }
NoStop 'fleet never quiet' (Invoke-Compact) 'skip' 'not-quiet'
$null = New-Sim @{ Now = [datetime]'2030-01-10T04:56:00'; QuietFor = 300 }
NoStop 'quiet for 5 minutes only' (Invoke-Compact) 'skip' 'not-quiet'
$null = New-Sim @{ Now = [datetime]'2030-01-10T05:10:00' }
NoStop 'after the stop hour' (Invoke-Compact) 'skip' 'too-late'
$null = New-Sim @{ IdleSeconds = 60 }
NoStop 'keyboard in use' (Invoke-Compact) 'skip' 'in-use' 'helper idle'
$null = New-Sim @{ CleanupHangs = $true }
$r = Invoke-Compact
NoStop 'clean up not done by 5:00' $r 'skip' 'cleanup-late' 'helper idle', 'helper cleanup'
Check 'clean up late: the task is not stopped' ((Has $r 'helper STOPPED') -eq 0)
$null = New-Sim @{ TrimResult = 1 }
NoStop 'trim failed' (Invoke-Compact) 'fail' 'trim-failed' 'helper idle', 'helper cleanup', 'helper trim'
$null = New-Sim
Set-Content "$($Sim.Root)/state/wsl-helper.ps1" '# an old helper'
NoStop 'old helper' (Invoke-Compact) 'fail' 'helper'
$null = New-Sim
Set-Content "$($Sim.Root)/state/verified-wsl.txt" 'another.vhdx'
NoStop 'backup never checked' (Invoke-Compact) 'fail' 'unverified'
$null = New-Sim @{ FreeGB = 100 }
NoStop 'no room for the backup' (Invoke-Compact) 'fail' 'backup-place'

# ---- a day it runs ----
$s = New-Sim
$r = Invoke-Compact
Trace 'repack' $r
$want = 'helper idle,helper cleanup,helper trim,helper idle,helper stop-docker,wsl --shutdown,backup ext4.vhdx,' +
  'helper resize 80,wsl --shutdown,helper resize 105,wsl --shutdown,helper resize 80,wsl --shutdown,helper resize 93,wsl --shutdown,' +
  "helper resize 256,wsl --shutdown,diskpart compact ext4.vhdx,helper resume-docker,delete $old"
Check 'run: calls in this order' (($r.Calls -join ',') -eq $want) (Line $r)
Check 'run: RESULT ok with both steps' ((Get-Result) -match '^ok reason=done est=50\.0 ubuntu=150\.0/105\.0 docker=20\.0/- cfree=600\.0/600\.0 stage1=105 stage2=93$') (Get-Result)
Check 'run: RESULT written before the fleet is started' ($Sim.StartedWithResult -like 'ok reason=done*') "$($Sim.StartedWithResult)"
$b = @(Get-Backups)
Check 'run: only the new backup is left' ($b.Count -eq 1 -and $b[0] -like $new) "$b"
Check 'run: new backup marked checked' ((Get-Text 'state/verified-wsl.txt').Trim() -eq $b[0])
Check 'run: no failure mark, exit 0' ($r.Code -eq 0 -and (Get-Text 'C/WSL/compact.FAILED') -eq '') (Line $r)
Check 'run: gain recorded' ([double](Get-Text 'state/gain-wsl.txt') -gt 0)
Check 'run: no marker left' ((Get-Text 'state/running-wsl.txt') -eq '')
Check 'run: size of / kept from the answer' ((Get-Text 'state/root-wsl.txt').Trim() -eq '251')

$null = New-Sim @{ CleanupResult = 1 }
$r = Invoke-Compact
Check 'clean up failed: goes on' ($r.Code -eq 0 -and (Asks $r) -ne '' -and (Get-Text 'C/WSL/compact.log') -match 'clean up failed') (Line $r)

$null = New-Sim @{ WslRunning = $false; DockerRunning = $false }
$r = Invoke-Compact
Check 'WSL was down: no quiet wait, checked at the end' ($r.Code -eq 0 -and (Has $r 'helper verify') -eq 1 -and (Has $r 'helper resume*') -eq 0) (Line $r)
Trace 'WSL was down' $r

# ---- the sizes asked for ----
function Ask-Case([string]$name, [hashtable]$with, [string]$asks, [string]$stages) {
  $null = New-Sim $with
  $r = Invoke-Compact
  Check "sizes, ${name}: asks $asks" ((Asks $r) -eq $asks -and $r.Code -eq 0 -and (Get-Result) -like "ok *$stages") (Line $r)
  Trace $name $r
}
Ask-Case 'first size accepted' @{ MinGB = 50 } '80,256' 'stage1=80 stage2=-'
Ask-Case 'no minimum named: ladder' @{ NoMin = $true } '80,90,104,80,90,256' 'stage1=104 stage2=90'
Ask-Case 'unbelievable minimum: ladder' @{ BogusMin = 100000 } '80,90,104,80,90,256' 'stage1=104 stage2=90'
Ask-Case 'second step not 2 GB smaller' @{ MinAfterGB = 104 } '80,105,80,256' 'stage1=105 stage2=-'
Ask-Case 'minimum + 5 % refused: stage ends' @{ Codes = @('ok', 33) } '80,105' 'stage1=- stage2=-'
Ask-Case 'nothing accepted: five asks, compact only' @{ NoMin = $true; MinGB = 400 } '80,90,104,120,144' 'stage1=- stage2=-'
Ask-Case 'sizes at the virtual size are never asked' @{ NoMin = $true; MinGB = 400; VirtualGB = 100 } '80,90' 'stage1=- stage2=-'
Ask-Case 'already smaller than the first size' @{ VirtualGB = 70 } '' 'stage1=- stage2=-'

# ---- what the RESULT line says when nothing was repacked ----
# 'ok reason=done' is only for a night the repack went through.
function Result-Case([string]$name, [hashtable]$with, [string]$result, [scriptblock]$before = $null) {
  $null = New-Sim $with
  if ($before) { & $before }
  $r = Invoke-Compact
  Check "RESULT, ${name}: $result" ((Get-Result) -like "$result *") "$(Get-Result) || $(Line $r)"
  Trace $name $r
  return $r
}
$r = Result-Case 'every size refused' @{ NoMin = $true; MinGB = 400 } 'ok reason=refused'
$r = Result-Case 'already smaller than the first size' @{ VirtualGB = 70 } 'ok reason=refused'
$r = Result-Case 'virtual size unknown' @{ VirtualGB = 0 } 'fail reason=size-unknown'
Check 'virtual size unknown: nothing resized, still compacted and started' ((Asks $r) -eq '' -and (Has $r 'diskpart compact ext4.vhdx') -eq 1 -and (Has $r 'helper resume*') -eq 1) (Line $r)
$r = Result-Case 'self test failed for this version' @{} 'fail reason=selftest' { Set-Content "$($Sim.Root)/state/selftest.ng" '2.7.3.0'; Microsoft.PowerShell.Management\Remove-Item "$($Sim.Root)/state/selftest.ok" }
Check 'self test failed for this version: compacted and started, no failure mark' ($r.Code -eq 0 -and (Has $r 'diskpart compact ext4.vhdx') -eq 1 -and (Get-Text 'C/WSL/compact.FAILED') -eq '') (Line $r)
$r = Result-Case 'WSL version unreadable' @{ WslVersion = '' } 'fail reason=selftest'
$r = Result-Case 'no target (Ubuntu alone, forced history)' @{ AskGB = 500; AfterGB = 100 } 'fail reason=no-target'
$null = New-Sim @{ WslGB = 90; DockerGB = 40; AfterGB = 89 }; Set-History 'last-docker.txt' 40
$r = Invoke-Compact
Check 'RESULT, Docker alone: ok reason=compact-only' ((Get-Result) -like 'ok reason=compact-only *' -and (Has $r 'diskpart compact docker_data.vhdx') -eq 1 -and (Has $r 'diskpart compact ext4.vhdx') -eq 0) "$(Get-Result) || $(Line $r)"

# ---- the disk does not come free ----
$null = New-Sim
Set-Busy '-not (Test-Path -LiteralPath (Join-Path $StateDir "running-wsl.txt"))'
$r = Invoke-Compact
Check 'busy before anything: disk-busy, fleet started' ((Get-Result) -like 'fail reason=disk-busy *' -and (Asks $r) -eq '' -and (Has $r 'helper resume*') -eq 1) "$(Get-Result) || $(Line $r)"
$null = New-Sim @{ NoMin = $true; MinGB = 400 }
Set-Busy '(Get-Content -LiteralPath (Join-Path $StateDir "running-wsl.txt") -TotalCount 1 -ErrorAction SilentlyContinue) -eq "shrink1"'
$r = Invoke-Compact
Check 'busy after a refused ask: disk-busy, / not marked small' ((Get-Result) -like 'fail reason=disk-busy *' -and (Get-Text 'state/root-wsl.txt') -eq '') "$(Get-Result) || $(Line $r)"
foreach ($c in @(@{ n = 'first'; step = 'shrink1'; asks = '80,105'; left = '105' },
                 @{ n = 'second'; step = 'shrink2'; asks = '80,105,80,93'; left = '93' },
                 @{ n = 'grow'; step = 'grow'; asks = '80,105,80,93,256'; left = '93' })) {
  $null = New-Sim @{ Answer = 'ng 1 disk busy test' }
  Set-Busy "(Get-Content -LiteralPath (Join-Path `$StateDir 'running-wsl.txt') -TotalCount 1 -ErrorAction SilentlyContinue) -eq '$($c.step)' -and `$global:Sim.Calls[`$global:Sim.Calls.Count - 2] -eq 'helper resize $(($c.asks -split ',')[-1])'"
  $r = Invoke-Compact
  Trace "busy after the $($c.n) resize" $r
  Check "busy after the $($c.n) resize: / written down as $($c.left)" ((Asks $r) -eq $c.asks -and (Get-Text 'state/root-wsl.txt').Trim() -eq $c.left) "$(Get-Text 'state/root-wsl.txt') || $(Line $r)"
  Check "busy after the $($c.n) resize: RESULT disk-busy, fleet started" ((Get-Result) -like 'fail reason=disk-busy *' -and (Has $r 'helper resume*') -eq 1) "$(Get-Result) || $(Line $r)"
}

# ---- growing back, night after night in the same pretend Windows ----
function Next-Night {
  $s = $global:Sim
  # The script's own history files carry the real clock: give them the time of the night just run.
  Get-ChildItem -LiteralPath "$($s.Root)/state" -Filter 'last-*.txt' | Where-Object { $_.LastWriteTime.Year -lt 2029 } |
    ForEach-Object { Set-At $_.FullName $s.Now }
  $s.Calls.Clear(); $s.Now = ([datetime]$s.Now.Date).AddDays(1).AddHours(3.5)
  $s.WslRunning = $true; $s.DockerRunning = $true; $s.QuietSince = (Get-Epoch) - 3600
  Update-World
  $r = Invoke-Compact
  Trace 'next night' $r
  return $r
}
$null = New-Sim @{ Codes = @('ok', 'ok', 'ok', 'ok', 30, 30); Answer = 'ok 1 root_gb=91' }
$r = Invoke-Compact
Check 'night 1: growing fails, / is small' ((Get-Result) -like 'fail reason=grow *' -and (Get-Text 'state/root-wsl.txt').Trim() -eq '91') "$(Get-Result)"
$global:Sim.Answer = 'ok 1 root_gb=252'
$r = Next-Night
Check 'night 2: grown with 257 although night 1 left an unchecked backup' ((Asks $r) -eq '257' -and $r.Code -eq 0 -and (Get-Result) -like 'ok reason=done *') "$(Get-Result) || $(Line $r)"
Check 'night 2: a backup was taken before it' ([array]::IndexOf([string[]]$r.Calls, 'backup ext4.vhdx') -ge 0 -and [array]::IndexOf([string[]]$r.Calls, 'backup ext4.vhdx') -lt [array]::IndexOf([string[]]$r.Calls, 'helper resize 257')) (Line $r)
Check 'night 2: / is large again' ((Get-Text 'state/root-wsl.txt').Trim() -eq '252')

$null = New-Sim @{ Codes = @('ok', 'ok', 'ok', 'ok', 30, 30, 30, 30); Answer = 'ok 1 root_gb=91'; DockerGB = 40 }
Set-History 'last-docker.txt' 3
$r = Invoke-Compact
$r = Next-Night
Check 'two failed nights: night 2 asks 257 twice, Ubuntu only' ((Asks $r) -eq '257,257' -and (Has $r 'backup docker*') -eq 0 -and (Get-Result) -like 'fail reason=grow *') "$(Get-Result) || $(Line $r)"
$kept = @(Get-Backups).Count
$r = Next-Night
Check 'two failed nights: night 3 asks nothing, takes no backup' ((Asks $r) -eq '' -and (Has $r 'backup *') -eq 0 -and (Has $r 'wsl --shutdown') -eq 0 -and (Get-Result) -like 'fail reason=grow-stopped *' -and @(Get-Backups).Count -eq $kept) "$(Get-Result) || $(Line $r)"

$null = New-Sim @{ DockerGB = 40 }
Set-Content "$($Sim.Root)/state/verified-wsl.txt" 'another.vhdx'; Set-Content "$($Sim.Root)/state/root-wsl.txt" '105'
Set-History 'last-docker.txt' 40
$r = Invoke-Compact
Check 'unchecked backup on a grow night: Docker is left out' ((Asks $r) -eq '257' -and (Has $r 'backup docker*') -eq 0 -and (Has $r 'diskpart compact docker*') -eq 0 -and $r.Code -eq 0) (Line $r)
Check 'unchecked backup on a grow night: no checked mark for Docker' ((Get-Text 'state/verified-docker.txt') -eq '')

# WSL was down: there is no second judgment after the trim, so the first one alone must leave Docker out.
$null = New-Sim @{ DockerGB = 40; WslRunning = $false; DockerRunning = $false }
Set-Content "$($Sim.Root)/state/verified-wsl.txt" 'another.vhdx'; Set-Content "$($Sim.Root)/state/root-wsl.txt" '105'
Set-History 'last-docker.txt' 40
$r = Invoke-Compact
Check 'unchecked backup on a grow night, WSL down: Docker is left out' ((Asks $r) -eq '257' -and (Has $r 'backup docker*') -eq 0 -and (Has $r 'diskpart compact docker*') -eq 0 -and $r.Code -eq 0) (Line $r)

# ---- what an earlier test left is not removed ----
$null = New-Sim @{ Passed = ''; Leftover = $true }
$r = Invoke-Compact
Trace 'leftover at night' $r
Check 'leftover: nothing stopped, resized or backed up' ((Has $r 'wsl --shutdown') -eq 0 -and (Has $r 'helper resize*') -eq 0 -and (Has $r 'backup *') -eq 0 -and (Has $r 'helper test-import*') -eq 0) (Line $r)
Check 'leftover: RESULT selftest, the mark says how to remove it' ((Get-Result) -like 'fail reason=selftest *' -and (Get-Text 'C/WSL/compact.FAILED') -match 'earlier test left.*unregister shogun-shrinktest.*delete the folder') "$(Get-Result) || $(Get-Text 'C/WSL/compact.FAILED')"
Check 'leftover: not marked failed for this version, so it is tried again once removed' ((Get-Text 'state/selftest.ng') -eq '')
$global:Sim.Leftover = $false
$r = Next-Night
Check 'leftover removed by hand: the next night tests and repacks' ((Get-Result) -like 'ok reason=done *') "$(Get-Result) || $(Line $r)"
$null = New-Sim @{ Passed = ''; Leftover = $true }
$r = Invoke-Compact -SelfTest
Check 'leftover, -SelfTest: fails, nothing stopped' ($r.Code -eq 1 -and "$(@($r.Out)[-1])" -like 'selftest: FAIL - *earlier test left*' -and (Has $r 'wsl --shutdown') -eq 0 -and (Has $r 'helper stop-docker') -eq 0) "$($r.Out -join ' / ')"
$null = New-Sim @{ Passed = ''; LeftCopy = $true }
$r = Invoke-Compact -SelfTest
Check 'a copy left behind: fails and stays' ($r.Code -eq 1 -and "$(@($r.Out)[-1])" -like 'selftest: FAIL - *remove it by hand*' -and (Get-Text 'C/WSL/shrinktest/ext4.vhdx.before') -ne '' -and (Has $r 'copy test disk') -eq 0) "$($r.Out -join ' / ')"
$null = New-Sim
$r = Invoke-Compact -SelfTest
Check 'an old pass is gone before the new test builds, and the helper is told of it' ((Has $r 'helper test-import passed') -eq 1 -and $Sim.OkAtImport -eq $false -and $r.Code -eq 0 -and (Get-Text 'state/selftest.ok').Trim() -eq '2.7.3.0') "$($Sim.OkAtImport) $($r.Out -join ' / ')"
$null = New-Sim @{ Passed = '' }
$r = Invoke-Compact -SelfTest
Check 'never passed: the import is not told of a pass' ((Has $r 'helper test-import') -eq 1 -and (Has $r 'helper test-import passed') -eq 0) (Line $r)

# ---- a self test that ends late ----
$null = New-Sim @{ Passed = ''; FillSeconds = 3000 }
$r = Invoke-Compact
Trace 'self test past the stop hour' $r
Check 'self test past 5: passed, the real disk not started on' ((Get-Text 'state/selftest.ok').Trim() -eq '2.7.3.0' -and (Asks $r) -eq '' -and (Has $r 'backup *') -eq 0 -and (Has $r 'diskpart compact ext4.vhdx') -eq 0) (Line $r)
Check 'self test past 5: the fleet is started again, RESULT skip too-late' ((Has $r 'helper resume-docker') -eq 1 -and $r.Code -eq 0 -and (Get-Result) -like 'skip reason=too-late *') "$(Get-Result) || $(Line $r)"
$r = Next-Night
Check 'self test past 5: the next night repacks' ((Asks $r) -eq '80,105,80,93,256' -and (Get-Result) -like 'ok reason=done *') "$(Get-Result) || $(Line $r)"
$null = New-Sim @{ Passed = '' }
$r = Invoke-Compact
Check 'self test before 5: goes on the same night' ((Asks $r) -eq '80,105,80,93,256') (Line $r)

# ---- the self test reads the virtual size as the real run will ----
foreach ($c in @(@{ n = 'cannot be read'; with = @{ VirtualGB = 0 }; why = '*virtual size*cannot be read*' },
                 @{ n = 'reads wrong'; with = @{ TestReadGB = 15 }; why = '*virtual size*reads as 15 GB*' })) {
  $with = $c.with; $with.Passed = ''
  $null = New-Sim $with
  $r = Invoke-Compact -SelfTest
  Trace "-SelfTest size $($c.n)" $r
  Check "-SelfTest, size $($c.n): fails, fleet started, not marked passed" ($r.Code -eq 1 -and "$(@($r.Out)[-1])" -like "selftest: FAIL - $($c.why)" -and (Has $r 'helper resume-docker') -eq 1 -and (Get-Text 'state/selftest.ok') -eq '' -and (Has $r 'helper test-fill*') -eq 0) "$($r.Out -join ' / ')"
  $global:Sim.Calls.Clear()
  $r = Invoke-Compact
  Check "-SelfTest, size $($c.n): the night after says selftest, not done" ((Get-Result) -like 'fail reason=selftest *' -and (Asks $r) -eq '') "$(Get-Result) || $(Line $r)"
}

# ---- the helper's answers ----
$null = New-Sim @{ Codes = @(30) }
$r = Invoke-Compact
Check '30 once: asked again, goes on' ((Asks $r) -eq '80,80,105,80,93,256' -and $r.Code -eq 0) (Line $r)
foreach ($c in @(@{ n = '30 twice'; codes = @(30, 30); asks = '80,80' }, @{ n = '32'; codes = @(32); asks = '80' })) {
  $null = New-Sim @{ Codes = $c.codes }
  $r = Invoke-Compact
  Trace "shrink $($c.n)" $r
  Check "$($c.n): no more asks, no compact" ((Asks $r) -eq $c.asks -and (Has $r 'diskpart compact*') -eq 0 -and $r.Code -eq 1) (Line $r)
  Check "$($c.n): fleet started and checked" ((Has $r 'helper resume*') -eq 1) (Line $r)
  Check "$($c.n): every backup kept, mark says why" ((Kept-All $r) -and (Get-Text 'C/WSL/compact.FAILED') -match 'the shrink failed') (Line $r)
  Check "$($c.n): RESULT shrink-check" ((Get-Result) -like 'fail reason=shrink-check *') (Get-Result)
}
foreach ($c in @(@{ n = '31 at the first shrink'; codes = @(31); asks = '80' },
                 @{ n = '31 at the second shrink'; codes = @('ok', 'ok', 31); asks = '80,105,80' },
                 @{ n = '31 at the grow'; codes = @('ok', 'ok', 'ok', 'ok', 31); asks = '80,105,80,93,256' })) {
  $null = New-Sim @{ Codes = $c.codes }
  $r = Invoke-Compact
  Trace $c.n $r
  Check "$($c.n): asks $($c.asks), never retried" ((Asks $r) -eq $c.asks -and $r.Code -eq 1) (Line $r)
  Check "$($c.n): nothing is started, not even Docker" ((Has $r 'helper resume*') -eq 0 -and (Has $r 'helper start-docker') -eq 0 -and (Has $r 'helper verify') -eq 0) (Line $r)
  Check "$($c.n): a window warns, nothing else after" (Nothing-After $r "helper resize $(($c.asks -split ',')[-1])" 'helper alert') (Line $r)
  Check "$($c.n): alert asked" ((Has $r 'helper alert') -eq 1) (Line $r)
  Check "$($c.n): no compact, every backup kept" ((Has $r 'diskpart compact*') -eq 0 -and (Kept-All $r)) (Line $r)
  Check "$($c.n): marker and mark left" ((Get-Text 'state/running-wsl.txt') -match 'shrink|grow' -and (Get-Text 'C/WSL/compact.FAILED') -match 'do NOT open') (Line $r)
  Check "$($c.n): RESULT shrink" ((Get-Result) -like 'fail reason=shrink *') (Get-Result)
  $global:Sim.Calls.Clear(); $global:Sim.Now = $global:Sim.Now.AddDays(1); Update-World
  $r = Invoke-Compact
  Check "$($c.n): next night touches nothing" ($r.Code -eq 1 -and $r.Calls.Count -eq 0 -and (Get-Result) -like 'fail reason=interrupted *') (Line $r)
}
foreach ($c in @(@{ n = 'no answer in time'; with = @{ ResizeHangs = $true } }, @{ n = 'an unknown exit code'; with = @{ Codes = @(1) } })) {
  $null = New-Sim $c.with
  $r = Invoke-Compact
  Trace $c.n $r
  Check "$($c.n): nothing touched after the ask, window shown" ((Nothing-After $r 'helper resize 80' 'window *') -and (Has $r 'window *Do NOT open*') -eq 1) (Line $r)
  Check "$($c.n): task not stopped, marker left" ((Has $r 'helper STOPPED') -eq 0 -and (Get-Text 'state/running-wsl.txt').Trim() -eq 'shrink1') (Line $r)
  $global:Sim.Calls.Clear()
  $r = Invoke-Compact -Force
  Check "$($c.n): next run stops without touching" ($r.Code -eq 1 -and $r.Calls.Count -eq 0 -and $r.Status -match 'left unfinished') (Line $r)
}

# ---- growing back ----
$null = New-Sim @{ Codes = @('ok', 'ok', 'ok', 'ok', 30, 30) }
$r = Invoke-Compact
Trace 'grow failed' $r
Check 'grow 30 twice: fleet started, RESULT grow' ((Has $r 'helper resume*') -eq 1 -and (Get-Result) -like 'fail reason=grow *' -and (Kept-All $r)) (Line $r)
Check 'grow 30 twice: counted' ((Get-Text 'state/grow-fails.txt').Trim() -eq '1')

$null = New-Sim @{ AfterGB = 150 }
Set-Content "$($Sim.Root)/state/root-wsl.txt" '105'; Set-History 'last-stop.txt' 1
$r = Invoke-Compact
Trace 'grow only' $r
Check 'grow only: 257 and nothing else, despite the 3 day guard' ((Asks $r) -eq '257' -and $r.Code -eq 0 -and (Get-Result) -like 'ok *') (Line $r)
Check 'grow only: backup first' ([array]::IndexOf([string[]]$r.Calls, 'backup ext4.vhdx') -lt [array]::IndexOf([string[]]$r.Calls, 'helper resize 257')) (Line $r)
Check 'grow only: no gain figure from it' ((Get-Text 'state/gain-wsl.txt') -eq '')

$null = New-Sim
Set-Content "$($Sim.Root)/state/root-wsl.txt" '105'; Set-Content "$($Sim.Root)/state/grow-fails.txt" '2'
$r = Invoke-Compact
NoStop 'growing failed two nights' $r 'fail' 'grow-stopped'

# ---- the copy does not match, compact fails, the check fails ----
$null = New-Sim @{ CorruptBackup = $true }
$r = Invoke-Compact
Trace 'bad backup' $r
Check 'bad backup: no resize, no compact' ((Asks $r) -eq '' -and (Has $r 'diskpart compact*') -eq 0) (Line $r)
Check 'bad backup: fleet started, old backup kept' ((Has $r 'helper resume*') -eq 1 -and (Kept-All $r)) (Line $r)
Check 'bad backup: RESULT backup' ($r.Code -eq 1 -and (Get-Result) -like 'fail reason=backup *') (Get-Result)

$null = New-Sim @{ DiskpartStderr = $true }
$r = Invoke-Compact
Check 'diskpart writes to stderr: still compacts' ($r.Code -eq 0 -and (Get-Result) -like 'ok *') (Line $r)
foreach ($c in @(@{ n = 'diskpart throws'; with = @{ DiskpartThrows = $true } }, @{ n = 'diskpart exit 1'; with = @{ CompactExit = 1 } })) {
  $null = New-Sim $c.with
  $r = Invoke-Compact
  Trace $c.n $r
  Check "$($c.n): the disk is detached, fleet started" ((Has $r 'diskpart detach ext4.vhdx') -ge 1 -and (Has $r 'helper resume*') -eq 1 -and (Get-Result) -like 'fail reason=compact *' -and (Kept-All $r)) (Line $r)
}
foreach ($case in @(@{ n = 'says ng'; a = 'ng 1 disk check failed' }, @{ n = 'no answer'; a = '' })) {
  $null = New-Sim @{ Answer = $case.a }
  $r = Invoke-Compact
  Trace "check $($case.n)" $r
  Check "check $($case.n): old backup not deleted" (Kept-All $r) "$(Get-Backups)"
  Check "check $($case.n): checked mark not moved" ((Get-Text 'state/verified-wsl.txt').Trim() -eq $old)
  Check "check $($case.n): failure mark" ($r.Code -eq 1 -and (Get-Text 'C/WSL/compact.FAILED') -match 'all backups are kept') (Line $r)
  Check "check $($case.n): last RESULT is check" ((Get-Result) -like 'fail reason=check *') (Get-Result)
  $global:Sim.Calls.Clear()
  $global:Sim.Now = $global:Sim.Now.AddDays(5)
  $global:Sim.WslRunning = $true; $global:Sim.VirtualGB = 256; $global:Sim.MinGB = 100
  Update-World
  $r = Invoke-Compact -Force
  Check "check $($case.n): next run makes no new backup" ($r.Code -eq 1 -and (Has $r 'backup *') -eq 0 -and $r.Status -match 'was never checked') (Line $r)
}

# ---- the self test inside a run ----
$null = New-Sim @{ Passed = '' }
$r = Invoke-Compact
Trace 'untested: self test then repack' $r
$round = 'helper test-fill {0} 896 128 8192,helper test-trim,wsl --shutdown,diskpart compact test,helper test-resize 1,wsl --shutdown,helper test-resize 5,wsl --shutdown,' +
  'helper test-resize 1,wsl --shutdown,helper test-resize 16,wsl --shutdown,diskpart compact test,helper test-verify,wsl --shutdown,'
$back = 'copy test disk,icacls ext4.vhdx.restore /setowner PC\user,icacls ext4.vhdx.restore /grant PC\user:F,helper test-verify,wsl --shutdown,'
$want = 'helper idle,helper cleanup,helper test-tar,helper trim,helper idle,helper stop-docker,wsl --shutdown,' +
  'helper test-import,wsl --shutdown,helper test-resize 16,wsl --shutdown,' + ($round -f 1) + ($round -f 2) + $back + 'helper test-remove,backup ext4.vhdx,'
Check 'untested: two rounds, then the real disk' (($r.Calls -join ',').StartsWith($want) -and $r.Code -eq 0 -and (Asks $r) -eq '80,105,80,93,256') (Line $r)
Check 'untested: pass recorded for this version' ((Get-Text 'state/selftest.ok').Trim() -eq '2.7.3.0')
Check 'untested: how long the steps took is logged' ((Get-Text 'C/WSL/compact.log') -match 'helper test-fill 1 896 128 8192: code 0 after [0-9]+ s')
Check 'the second shrink step shrinks too' ((Asks $r) -eq '80,105,80,93,256' -and (Get-Result) -like '* stage1=105 stage2=93') (Line $r)
foreach ($c in @(@{ n = 'the owner cannot be set'; with = @{ IcaclsFails = '/setowner' } }, @{ n = 'the right cannot be given'; with = @{ IcaclsFails = '/grant' } },
                 @{ n = 'the restored disk does not start'; with = @{ RestoreVerifyResult = 1 } }, @{ n = 'the copy differs'; with = @{ CorruptRestore = $true } },
                 @{ n = 'no user name'; with = @{ User = '' } })) {
  $with = $c.with; $with.Passed = ''
  $null = New-Sim $with
  $r = Invoke-Compact
  Trace "restore check: $($c.n)" $r
  Check "restore check, $($c.n): self test fails, real disk not touched" ($r.Code -eq 1 -and (Get-Result) -like 'fail reason=selftest *' -and
    (Asks $r) -eq '' -and (Has $r 'backup *') -eq 0 -and (Has $r 'helper resume*') -eq 1 -and (Get-Text 'state/selftest.ok') -eq '') (Line $r)
}

$null = New-Sim @{ Passed = '2.6.0.0' }
$r = Invoke-Compact
Check 'WSL updated: tested again, the old pass lets what a clean up left be cleared' ((Has $r 'helper test-import passed') -eq 1 -and $r.Code -eq 0) (Line $r)

$null = New-Sim @{ Passed = ''; TestGain = $false }
$r = Invoke-Compact
$log = Get-Text 'C/WSL/compact.log'
Check 'self test short of the line: both rounds run, both figures logged' ((Has $r 'helper test-fill *') -eq 2 -and
  $log -match 'selftest round 1: shrunk to 5 then - GB, .* gain 0\.00 GB' -and $log -match 'selftest round 2: shrunk to 5 then - GB, .* gain 0\.00 GB' -and
  $log -match 'in round 1 and 2') $log
foreach ($c in @(@{ n = 'no gain'; with = @{ TestGain = $false } }, @{ n = 'files differ'; with = @{ VerifyResult = 1 } },
                 @{ n = 'fill fails'; with = @{ FillResult = 1 } }, @{ n = 'tar fails after stop'; with = @{ WslRunning = $false; DockerRunning = $false; TarResult = 1 } })) {
  $with = $c.with; $with.Passed = ''
  $null = New-Sim $with
  $r = Invoke-Compact
  Trace "self test $($c.n)" $r
  Check "self test $($c.n): the real disk is not touched" ((Asks $r) -eq '' -and (Has $r 'backup *') -eq 0 -and (Has $r 'diskpart compact ext4.vhdx') -eq 0) (Line $r)
  Check "self test $($c.n): RESULT selftest, exit 1" ($r.Code -eq 1 -and (Get-Result) -like 'fail reason=selftest *') (Line $r)
  Check "self test $($c.n): fleet as before" ((Has $r 'helper resume*') -eq $(if ($with.ContainsKey('WslRunning')) { 0 } else { 1 })) (Line $r)
  Check "self test $($c.n): no pass recorded" ((Get-Text 'state/selftest.ok') -eq '')
}
$null = New-Sim @{ Passed = '' }
Set-Content "$($Sim.Root)/state/selftest.ng" '2.7.3.0'
$r = Invoke-Compact
Check 'failed earlier for this version: compact only, not tested again' ((Asks $r) -eq '' -and (Has $r 'helper test-*') -eq 0 -and (Has $r 'diskpart compact ext4.vhdx') -eq 1) (Line $r)
$null = New-Sim @{ WslVersion = '' }
$r = Invoke-Compact
Check 'version unreadable: no repack' ((Asks $r) -eq '' -and (Has $r 'helper test-*') -eq 0) (Line $r)

# ---- -SelfTest by hand ----
$null = New-Sim @{ Passed = '' }
$r = Invoke-Compact -SelfTest
Trace '-SelfTest pass' $r
Check '-SelfTest: exit 0, last line PASS' ($r.Code -eq 0 -and "$(@($r.Out)[-1])" -eq 'selftest: PASS') "$($r.Code) $($r.Out -join ' / ')"
Check '-SelfTest: stops Docker and WSL, starts them again' ((Has $r 'helper stop-docker') -eq 1 -and (Has $r 'helper resume-docker') -eq 1) (Line $r)
Check '-SelfTest: the real disk is not touched' ((Asks $r) -eq '' -and (Has $r 'backup *') -eq 0 -and (Has $r 'diskpart compact ext4.vhdx') -eq 0) (Line $r)
Check '-SelfTest: no RESULT line' ((Get-Result) -eq '')
$null = New-Sim @{ Passed = ''; TestGain = $false }
$r = Invoke-Compact -SelfTest
Check '-SelfTest fail: exit 1, fleet started, mark' ($r.Code -eq 1 -and "$(@($r.Out)[-1])" -like 'selftest: FAIL - *' -and (Has $r 'helper resume-docker') -eq 1 -and (Get-Text 'C/WSL/compact.FAILED') -match 'selftest') "$($r.Out -join ' / ')"
Check '-SelfTest fail: the test distribution is kept' ((Has $r 'helper test-remove') -eq 0)
$null = New-Sim @{ Passed = ''; WslRunning = $false; DockerRunning = $false }
$r = Invoke-Compact -SelfTest
Check '-SelfTest with WSL down: left down' ($r.Code -eq 0 -and (Has $r 'helper resume*') -eq 0 -and (Has $r 'helper start-docker') -eq 0) (Line $r)
$null = New-Sim @{ Passed = ''; FreeGB = 20 }
$r = Invoke-Compact -SelfTest
Check '-SelfTest without room: nothing done' ($r.Code -eq 1 -and $r.Calls.Count -eq 0) (Line $r)
$null = New-Sim @{ Passed = '' }
Set-Content "$($Sim.Root)/state/running-wsl.txt" 'grow'
$r = Invoke-Compact -SelfTest
Check '-SelfTest with an unfinished run: nothing done' ($r.Code -eq 1 -and $r.Calls.Count -eq 0) (Line $r)

# ---- -Check writes, stops and deletes nothing ----
$null = New-Sim
$r = Invoke-Compact -Check
Check '-Check: no calls, exit 0' ($r.Code -eq 0 -and $r.Calls.Count -eq 0 -and (Get-Result) -eq '') (Line $r)
Check '-Check: the repack and self test lines' (($r.Out -join "`n") -match 'check repack: estimate=50 GB, first ask=80 GB, virtual=256 GB, root=unknown GB' -and ($r.Out -join "`n") -match 'check selftest: state=passed') "$($r.Out -join ' / ')"
"check-output $($r.Out -join ' | ')"

"result: pass=$script:Pass fail=$script:Fail skip=0"
exit [int]($script:Fail -gt 0)

# Parses the Windows scripts and counts what Windows PowerShell 5.1 cannot run.
# Runs under PowerShell 7, so it is a check on the syntax tree, not a run under 5.1.
param([string]$Dir = (Join-Path $PSScriptRoot '../../scripts/windows'))
$ErrorActionPreference = 'Stop'

function Get-Ps7Only($ast, $tokens) {
  $found = @()
  $all = $ast.FindAll({ param($n) $true }, $true)
  foreach ($n in $all) {
    $type = $n.GetType().Name
    $what = $null
    if ($type -eq 'TernaryExpressionAst') { $what = 'ternary' }
    elseif ($type -eq 'PipelineChainAst') { $what = '&& or ||' }
    elseif ($type -eq 'BinaryExpressionAst' -and "$($n.Operator)" -eq 'QuestionQuestion') { $what = '??' }
    elseif ($type -eq 'AssignmentStatementAst' -and "$($n.Operator)" -eq 'QuestionQuestionEquals') { $what = '??=' }
    elseif ($n.PSObject.Properties['NullConditional'] -and $n.NullConditional) { $what = '?. or ?[]' }
    elseif ($type -eq 'PipelineAst' -and $n.PSObject.Properties['Background'] -and $n.Background) { $what = 'background &' }
    elseif ($type -eq 'CommandParameterAst' -and
      $n.ParameterName -in 'Parallel', 'AsHashtable', 'AsByteStream', 'SkipCertificateCheck', 'AdditionalChildPath', 'NoProxy') {
      $what = "-$($n.ParameterName)"
    }
    elseif ($type -eq 'StringConstantExpressionAst' -and $n.Value -in 'utf8NoBOM', 'utf8BOM') { $what = "encoding $($n.Value)" }
    elseif ($type -eq 'VariableExpressionAst' -and $n.VariablePath.UserPath -in 'IsLinux', 'IsWindows', 'IsMacOS', 'IsCoreCLR') {
      $what = "`$$($n.VariablePath.UserPath)"
    }
    elseif ($type -eq 'CommandAst' -and $n.GetCommandName() -eq 'Join-Path') {
      $plain = @($n.CommandElements | Select-Object -Skip 1 | Where-Object { $_.GetType().Name -ne 'CommandParameterAst' })
      if ($plain.Count -gt 2) { $what = 'Join-Path with 3 or more paths' }
    }
    if ($what) { $found += "line $($n.Extent.StartLineNumber): $what" }
  }
  foreach ($t in $tokens) { if ($t.Text -match '`u\{') { $found += "line $($t.Extent.StartLineNumber): unicode escape" } }
  return $found
}

$bad = 0
# The detector must see each construct in a sample, or a count of 0 means nothing.
$sample = @'
$a = $true ? 1 : 2
$b = $c ?? 3
$c ??= 4
cmd1 && cmd2
${x}?.Name
1..2 | ForEach-Object -Parallel { $_ }
Join-Path a b c
if ($IsLinux) { "`u{41}" }
Set-Content f -Encoding utf8NoBOM
'@
$tk = $null; $er = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($sample, [ref]$tk, [ref]$er)
$n = @(Get-Ps7Only $ast $tk).Count
"detector sample: $n found (parse errors $($er.Count))"
if ($n -lt 9 -or $er.Count -ne 0) { $bad++ }

foreach ($f in Get-ChildItem -LiteralPath $Dir -Filter *.ps1 | Sort-Object Name) {
  $tk = $null; $er = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tk, [ref]$er)
  $only = @(Get-Ps7Only $ast $tk)
  $bytes = [IO.File]::ReadAllBytes($f.FullName)
  $high = @($bytes | Where-Object { $_ -gt 127 }).Count
  $bom = ($bytes.Count -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
  "$($f.Name): parse errors=$($er.Count), PowerShell 7 only=$($only.Count), non-ASCII bytes=$high, BOM=$bom"
  $er | ForEach-Object { "  error line $($_.Extent.StartLineNumber): $($_.Message)" }
  $only | ForEach-Object { "  $_" }
  # 5.1 reads a file without BOM in the ANSI code page, so non-ASCII text needs a BOM.
  if ($er.Count -ne 0 -or $only.Count -ne 0 -or ($high -gt 0 -and -not $bom)) { $bad++ }
}
"compat: $(if ($bad -eq 0) { 'PASS' } else { "FAIL ($bad)" })"
exit $bad

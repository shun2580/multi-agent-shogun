<#
wsl-helper.ps1
Started by compact-wsl.ps1 through the task 'WSL-compact-helper', with LIMITED rights.
It does the steps that must not run elevated: stop or start Docker Desktop, start WSL,
trim the Ubuntu file system, shrink its virtual disk, and measure how long ago the keyboard or
mouse was used.
The mode is read from helper-mode.txt next to this script (only administrators can write it).
#>
$ErrorActionPreference = 'Stop'
$WslExe   = 'C:\Windows\System32\wsl.exe'
$Docker   = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
$Desktop  = 'C:\Program Files\Docker\Docker\Docker Desktop.exe'
$IdleFile = 'C:\WSL\idle.txt'
$Resume   = 'exec bash $HOME/projects/multi-agent-shogun/scripts/wsl_resume.sh'   # expanded inside Ubuntu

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

$mode = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'helper-mode.txt') -TotalCount 1).Trim()
switch ($mode) {
  'idle'          { Write-Idle }
  # The only command run as root: fixed words, nothing is taken from a file or an argument.
  # --exec starts no shell, so no profile of the user runs as root.
  'trim'          { & $WslExe -d Ubuntu -u root --exec /usr/sbin/fstrim -v /; exit $LASTEXITCODE }
  # Shrinks the virtual disk of Ubuntu. Command and size are fixed words here. The exit code is
  # the only answer compact-wsl.ps1 reads: 0 done, 30 stopped at the file system check (may be
  # tried once more), 31 resize2fs had started (never tried again), 32 any other failure.
  # 'Continue', because a line on stderr must not end this script while the shrink is running.
  'shrink' {
    $ErrorActionPreference = 'Continue'
    $code = 32
    try {
      $env:WSL_UTF8 = '1'
      $lines = & $WslExe --manage Ubuntu --resize 256GB 2>&1 | ForEach-Object { "$_" }
      $status = $LASTEXITCODE
      $out = ($lines -join "`n") -replace "`0", ''
      if ($status -eq 0) { $code = 0 }
      elseif ($out -match 'resize2fs') { $code = 31 }
      elseif ($out -match 'e2fsck') { $code = 30 }
    }
    catch { }
    exit $code
  }
  'stop-docker'   { & $Docker desktop stop }
  'start-docker'  { Start-Process -FilePath $Desktop }
  'verify'        { & $WslExe -d Ubuntu --exec bash -lc "$Resume verify" }
  'resume'        { Start-Fleet }
  'resume-docker' { Start-Process -FilePath $Desktop; Start-Fleet }
  default         { throw "unknown mode: $mode" }
}

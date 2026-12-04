# Shirokiy Player CLI — Windows x64 One-Line Installer
# Usage:
#   irm https://raw.githubusercontent.com/bablic961/shirokiy-cli/main/install.ps1 | iex

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = 'bablic961/shirokiy-cli'
$AssetName = 'shirokiy-cli-win-x64.zip'
$DownloadUrl = "https://github.com/$Repo/releases/latest/download/$AssetName"
$InstallDir = Join-Path $env:LOCALAPPDATA 'ShirokiyCLI'
$TempZip = Join-Path $env:TEMP "shirokiy-cli-install-$([Guid]::NewGuid().ToString('N').Substring(0,8)).zip"

Write-Host ''
Write-Host '  SHIROKIY PLAYER CLI — Installer (Windows x64)' -ForegroundColor Cyan
Write-Host "  Target: $InstallDir" -ForegroundColor DarkGray
Write-Host ''

try {
    Write-Host '[1/4] Downloading latest release from GitHub...' -ForegroundColor Yellow
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $TempZip -UseBasicParsing

    if (-not (Test-Path $TempZip) -or ((Get-Item $TempZip).Length -lt 1048576)) {
        throw "Downloaded archive looks invalid or incomplete."
    }

    Write-Host '[2/4] Extracting runtime bundle...' -ForegroundColor Yellow
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

    $exePath = Join-Path $InstallDir 'shirokiy.exe'
    if (Test-Path $exePath) {
        $bak = "$exePath.old"
        if (Test-Path $bak) { Remove-Item -Force $bak -ErrorAction SilentlyContinue }
        try { Move-Item -Force $exePath $bak -ErrorAction Stop } catch {}
    }

    Expand-Archive -Path $TempZip -DestinationPath $InstallDir -Force
    Remove-Item -Force (Join-Path $InstallDir 'shirokiy.exe.old') -ErrorAction SilentlyContinue

    if (-not (Test-Path $exePath)) {
        throw "shirokiy.exe was not found after extraction."
    }

    Write-Host '[3/4] Adding Shirokiy CLI to User PATH...' -ForegroundColor Yellow
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ([string]::IsNullOrWhiteSpace($userPath)) { $userPath = '' }
    $parts = $userPath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $alreadyInPath = $false
    foreach ($p in $parts) {
        if ($p.TrimEnd('\').Equals($InstallDir.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) {
            $alreadyInPath = $true
            break
        }
    }
    if (-not $alreadyInPath) {
        $newUserPath = if ($parts.Count -gt 0) { ($parts + $InstallDir) -join ';' } else { $InstallDir }
        [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
    }
    if (-not (($env:PATH -split ';') -contains $InstallDir)) {
        $env:PATH = "$InstallDir;$env:PATH"
    }

    Write-Host '[4/4] Verifying installation...' -ForegroundColor Yellow
    $ver = & $exePath --version
    Write-Host "  OK: $ver" -ForegroundColor Green
    Write-Host ''
    Write-Host '  Done! Run "shirokiy" in your terminal to launch Studio TUI.' -ForegroundColor Cyan
    Write-Host '  Tip: Use "shirokiy --terminal" for Discord screen-share audio.' -ForegroundColor DarkGray
    Write-Host ''
}
finally {
    if (Test-Path $TempZip) {
        Remove-Item -Force $TempZip -ErrorAction SilentlyContinue
    }
}

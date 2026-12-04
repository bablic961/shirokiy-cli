# Shirokiy Player CLI — Windows x64 One-Line Installer
# Usage:
#   irm https://raw.githubusercontent.com/bablic961/shirokiy-cli/main/install.ps1 | iex

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = 'bablic961/shirokiy-cli'
$AssetName = 'shirokiy-cli-win-x64.zip'
$DownloadUrl = "https://github.com/$Repo/releases/latest/download/$AssetName"
$InstallRoot = Join-Path $env:LOCALAPPDATA 'ShirokiyCLI'
$BinDir = Join-Path $InstallRoot 'bin'
$TempZip = Join-Path $env:TEMP "shirokiy-cli-install-$([Guid]::NewGuid().ToString('N').Substring(0,8)).zip"

Write-Host ''
Write-Host '  SHIROKIY PLAYER CLI — Installer (Windows x64)' -ForegroundColor Cyan
Write-Host "  Target: $InstallRoot" -ForegroundColor DarkGray
Write-Host ''

try {
    Write-Host '[1/4] Downloading latest release from GitHub...' -ForegroundColor Yellow
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $TempZip -UseBasicParsing

    if (-not (Test-Path $TempZip) -or ((Get-Item $TempZip).Length -lt 1048576)) {
        throw 'Downloaded archive looks invalid or incomplete.'
    }

    Write-Host '[2/4] Extracting runtime bundle (bin + lib)...' -ForegroundColor Yellow
    New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null

    # Clean up legacy v1.0.0 flat files in root if present
    foreach ($legacy in @('shirokiy.exe', 'shirokiy.exe.old', 'libmpv-2.dll', 'sqlite3.dll', 'yt-dlp.exe', 'ffmpeg.exe', 'ffprobe.exe')) {
        $legacyPath = Join-Path $InstallRoot $legacy
        if (Test-Path $legacyPath) {
            try { Remove-Item -Force $legacyPath -ErrorAction Stop } catch {}
        }
    }

    $exePath = Join-Path $BinDir 'shirokiy.exe'
    if (Test-Path $exePath) {
        $bak = "$exePath.old"
        if (Test-Path $bak) { Remove-Item -Force $bak -ErrorAction SilentlyContinue }
        try { Move-Item -Force $exePath $bak -ErrorAction Stop } catch {}
    }

    Expand-Archive -Path $TempZip -DestinationPath $InstallRoot -Force
    Remove-Item -Force (Join-Path $BinDir 'shirokiy.exe.old') -ErrorAction SilentlyContinue

    if (-not (Test-Path $exePath)) {
        throw "shirokiy.exe was not found in $BinDir after extraction."
    }
    if (-not (Test-Path (Join-Path $InstallRoot 'lib\sqlite3.dll'))) {
        throw "lib\sqlite3.dll was not found after extraction."
    }

    Write-Host '[3/4] Adding Shirokiy CLI to User PATH...' -ForegroundColor Yellow
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ([string]::IsNullOrWhiteSpace($userPath)) { $userPath = '' }
    $parts = @($userPath -split ';' | Where-Object {
        -not [string]::IsNullOrWhiteSpace($_) -and
        -not $_.TrimEnd('\').Equals($InstallRoot.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)
    })
    $alreadyInPath = $false
    foreach ($p in $parts) {
        if ($p.TrimEnd('\').Equals($BinDir.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) {
            $alreadyInPath = $true
            break
        }
    }
    $newUserPath = if ($alreadyInPath) {
        $parts -join ';'
    } elseif ($parts.Count -gt 0) {
        ($parts + $BinDir) -join ';'
    } else {
        $BinDir
    }
    [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')

    $envParts = @($env:PATH -split ';' | Where-Object {
        -not [string]::IsNullOrWhiteSpace($_) -and
        -not $_.TrimEnd('\').Equals($InstallRoot.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)
    })
    if (-not ($envParts -contains $BinDir)) {
        $env:PATH = "$BinDir;" + ($envParts -join ';')
    }

    Write-Host '[4/4] Verifying SQLite + libmpv runtime...' -ForegroundColor Yellow
    $ver = & $exePath --version
    Write-Host "  OK: $ver" -ForegroundColor Green
    & $exePath specs | Out-Null
    Write-Host '  OK: SQLite + libmpv-2.dll initialized cleanly.' -ForegroundColor Green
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

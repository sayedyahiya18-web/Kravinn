# Builds the Windows desktop app, packages it, and writes the manifest the
# download page reads.
#
# The page shows the file size and the SHA-256 checksum. Neither is typed by
# hand: the page previously advertised "9.5 MB" for a build that did not exist,
# which is the kind of number that goes stale the moment anything changes. This
# script is the only thing that writes them.
#
# Run from the desktop_website folder:
#   powershell -ExecutionPolicy Bypass -File scripts\package-desktop.ps1

$ErrorActionPreference = 'Stop'

$websiteRoot = Split-Path -Parent $PSScriptRoot
$desktopApp  = Join-Path (Split-Path -Parent $websiteRoot) 'desktop_app'
$downloads   = Join-Path $websiteRoot 'public\downloads'
$manifest    = Join-Path $websiteRoot 'src\download-manifest.json'

# --- The app must not be running -------------------------------------------
# The linker cannot overwrite a locked executable, and the desktop app is
# usually running because it serves telemetry on port 8080. Saying so plainly
# beats a LNK1168 four minutes into a build.
$running = Get-Process Kravinn -ErrorAction SilentlyContinue
if ($running) {
    Write-Host ''
    Write-Host 'The Kravinn desktop app is running (PID ' -NoNewline
    Write-Host $running.Id -NoNewline
    Write-Host ').'
    Write-Host 'Close it and run this again - the build cannot overwrite a locked exe.'
    exit 1
}

# --- Version, read from the app rather than restated here ------------------
$pubspec = Get-Content (Join-Path $desktopApp 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)') {
    throw 'Could not read the version from desktop_app/pubspec.yaml'
}
$version = $Matches[1]
Write-Host "Building Kravinn desktop $version ..."

# --- Build ------------------------------------------------------------------
Push-Location $desktopApp
try {
    & flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}

$releaseDir = Join-Path $desktopApp 'build\windows\x64\runner\Release'
if (-not (Test-Path (Join-Path $releaseDir 'Kravinn.exe'))) {
    throw "No Kravinn.exe at $releaseDir"
}

# --- Package ----------------------------------------------------------------
# A single setup exe, not a zip. Somebody downloads one file, runs it, and
# Kravinn is installed with a Start Menu entry and an uninstaller. A zip means
# handing them a folder and asking them to keep it intact and not to run the
# exe on its own, which is exactly how a Flutter build gets broken.
if (-not (Test-Path $downloads)) { New-Item -ItemType Directory -Force $downloads | Out-Null }

$iscc = @(
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $iscc) {
    throw "Inno Setup not found. Install it with: winget install JRSoftware.InnoSetup"
}

$setupName = "kravinn-setup-$version.exe"
$setupPath = Join-Path $downloads $setupName
if (Test-Path $setupPath) { Remove-Item $setupPath -Force }

Write-Host "Building $setupName ..."
$iss = Join-Path $desktopApp 'installer\kravinn.iss'
& $iscc "/DAppVersion=$version" "/DSourceDir=$releaseDir" "/DOutputDir=$downloads" $iss | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed ($LASTEXITCODE)" }
if (-not (Test-Path $setupPath)) { throw "No installer produced at $setupPath" }

# --- And a zip, as a fallback -----------------------------------------------
# Browsers block a bare .exe download far harder than a .zip. Edge will discard
# an unrecognised installer outright unless the person finds the "Keep" button,
# which most will not - so the zip exists for people whose browser refuses the
# installer. It is the same build, just not wrapped in setup.
$zipName = "kravinn-desktop-$version-windows-x64.zip"
$zipPath = Join-Path $downloads $zipName
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }

Write-Host "Packaging $zipName ..."
$staging = Join-Path $env:TEMP "kravinn-zip-$version"
if (Test-Path $staging) { Remove-Item $staging -Recurse -Force }
New-Item -ItemType Directory -Force (Join-Path $staging 'Kravinn') | Out-Null
# The Store package is built into the same Release folder by `dart run
# msix:create`. It is a second copy of the whole app, so copying it in here
# doubled the installer: 10.6 MB became 26.1 MB.
Copy-Item (Join-Path $releaseDir '*') (Join-Path $staging 'Kravinn') -Recurse -Exclude '*.msix'
Compress-Archive -Path (Join-Path $staging 'Kravinn') -DestinationPath $zipPath
Remove-Item $staging -Recurse -Force

# --- Checksum ---------------------------------------------------------------
# Published beside the download so somebody can prove the file they got is the
# file that was built. For a product whose whole claim is "your code never
# leaves your machine", a tampered installer is the one attack that would undo
# all of it, and the checksum is what makes that checkable.
$hash  = (Get-FileHash $setupPath -Algorithm SHA256).Hash.ToLower()
$bytes = (Get-Item $setupPath).Length
$sizeMb = [math]::Round($bytes / 1MB, 1)

$zipHash  = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLower()
$zipBytes = (Get-Item $zipPath).Length
$zipSizeMb = [math]::Round($zipBytes / 1MB, 1)

# --- Manifest ---------------------------------------------------------------
$payload = [ordered]@{
    version    = $version
    windows    = [ordered]@{
        available = $true
        file      = "downloads/$setupName"
        sizeBytes = $bytes
        sizeLabel = "$sizeMb MB"
        sha256    = $hash
        builtOn   = (Get-Date).ToString('yyyy-MM-dd')
    }
    windowsZip = [ordered]@{
        available = $true
        file      = "downloads/$zipName"
        sizeBytes = $zipBytes
        sizeLabel = "$zipSizeMb MB"
        sha256    = $zipHash
    }
    macos      = [ordered]@{ available = $false }
    linux      = [ordered]@{ available = $false }
}
# Written without a byte order mark. Windows PowerShell's -Encoding utf8 adds
# one, and a BOM at the start of a JSON file is tolerated by some parsers and
# rejected by others - not something to leave to chance in a build artefact.
$json = $payload | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($manifest, $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ''
Write-Host "Done."
Write-Host "  installer $setupName ($sizeMb MB)"
Write-Host "  zip       $zipName ($zipSizeMb MB)"
Write-Host "  size      $sizeMb MB ($bytes bytes)"
Write-Host "  sha256    $hash"
Write-Host "  manifest  src\download-manifest.json"
Write-Host ''
Write-Host "The installer is unsigned, so Windows SmartScreen will warn on first run."

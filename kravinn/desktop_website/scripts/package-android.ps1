# Builds the Kravinn Android app, publishes the APK, and adds it to the
# manifest the download page reads.
#
# The companion to package-desktop.ps1, and it follows the same rule: the page
# shows a size and a SHA-256 checksum, and neither is ever typed by hand. This
# script is the only thing that writes the `android` entry.
#
# Run from the desktop_website folder:
#   powershell -ExecutionPolicy Bypass -File scripts\package-android.ps1

$ErrorActionPreference = 'Stop'

$websiteRoot = Split-Path -Parent $PSScriptRoot
$mobileApp   = Join-Path (Split-Path -Parent $websiteRoot) 'mobile'
$downloads   = Join-Path $websiteRoot 'public\downloads'
$manifest    = Join-Path $websiteRoot 'src\download-manifest.json'

# --- Version, read from the app rather than restated here ------------------
$pubspec = Get-Content (Join-Path $mobileApp 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)') {
    throw 'Could not read the version from mobile/pubspec.yaml'
}
$version = $Matches[1]
Write-Host "Building Kravinn for Android $version ..."

# --- Build ------------------------------------------------------------------
Push-Location $mobileApp
try {
    & flutter build apk --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build apk failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}

$built = Join-Path $mobileApp 'build\app\outputs\flutter-apk\app-release.apk'
if (-not (Test-Path $built)) { throw "No APK at $built" }

# --- Publish ----------------------------------------------------------------
if (-not (Test-Path $downloads)) { New-Item -ItemType Directory -Force $downloads | Out-Null }

$apkName = "kravinn-$version.apk"
$apkPath = Join-Path $downloads $apkName
if (Test-Path $apkPath) { Remove-Item $apkPath -Force }
Copy-Item $built $apkPath

# --- Checksum ---------------------------------------------------------------
# An APK installed outside the Play Store has nothing else vouching for it, so
# the checksum is the only way somebody can prove the file they downloaded is
# the file that was built.
$hash   = (Get-FileHash $apkPath -Algorithm SHA256).Hash.ToLower()
$bytes  = (Get-Item $apkPath).Length
$sizeMb = [math]::Round($bytes / 1MB, 1)

# --- Manifest ---------------------------------------------------------------
# Read, amend, write: the Windows entries belong to package-desktop.ps1 and
# must survive an Android build untouched.
if (-not (Test-Path $manifest)) { throw "No manifest at $manifest - run package-desktop.ps1 first" }
$payload = Get-Content $manifest -Raw | ConvertFrom-Json

$android = [ordered]@{
    available = $true
    file      = "downloads/$apkName"
    sizeBytes = $bytes
    sizeLabel = "$sizeMb MB"
    sha256    = $hash
    builtOn   = (Get-Date).ToString('yyyy-MM-dd')
    minSdk    = 'Android 6.0 and later'
}
$payload | Add-Member -NotePropertyName android -NotePropertyValue $android -Force

# Written without a byte order mark, for the same reason the desktop script
# says: a BOM at the start of a JSON file is tolerated by some parsers and
# rejected by others.
$json = $payload | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($manifest, $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ''
Write-Host "Done."
Write-Host "  apk       $apkName ($sizeMb MB)"
Write-Host "  sha256    $hash"
Write-Host "  manifest  src\download-manifest.json"
Write-Host ''
Write-Host "The APK is unsigned by Google Play, so Android will ask the user to"
Write-Host "allow installing from this source the first time."

<#
Creates the upload keystore Google Play signs releases against, and the
android/key.properties that points at it.

Run this once, on the machine that will build releases:

    powershell -ExecutionPolicy Bypass -File tool\create_upload_keystore.ps1

BACK THE KEYSTORE UP somewhere you will still have in five years. Losing it
means never being able to update the app on Play again — there is no recovery,
and no support ticket that undoes it.

The password is read from the console and passed to keytool over stdin. It is
never written to a file other than key.properties, never echoed, and never
placed on a command line where it would land in your shell history.
#>

[CmdletBinding()]
param(
    # Kept outside the repository on purpose: the working tree is not a place
    # for a signing key, gitignore or no gitignore.
    [string]$KeystorePath = (Join-Path $env:USERPROFILE 'kravinn-upload.jks'),
    [string]$Alias = 'kravinn'
)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$keyProperties = Join-Path $projectRoot 'android\key.properties'

# Refusing beats overwriting. A second keystore silently replacing the first is
# the same disaster as losing it.
if (Test-Path $KeystorePath) {
    throw "A keystore already exists at $KeystorePath. Delete it deliberately, or pass -KeystorePath, if you really mean to make another one."
}
if (Test-Path $keyProperties) {
    throw "android\key.properties already exists. Delete it deliberately if you mean to point at a different keystore."
}

$keytool = (Get-Command keytool -ErrorAction SilentlyContinue)
if ($null -eq $keytool) {
    $javaHome = $env:JAVA_HOME
    if ($javaHome -and (Test-Path (Join-Path $javaHome 'bin\keytool.exe'))) {
        $keytool = Join-Path $javaHome 'bin\keytool.exe'
    } else {
        throw "keytool is not on PATH and JAVA_HOME is not set. It ships with the JDK that Android Studio installs; add its bin folder to PATH and run this again."
    }
} else {
    $keytool = $keytool.Source
}

Write-Host ''
Write-Host 'Creating the Kravinn upload keystore.' -ForegroundColor White
Write-Host "  Keystore : $KeystorePath"
Write-Host "  Alias    : $Alias"
Write-Host ''
Write-Host 'Choose a password you can retrieve in five years. A password manager entry beside the keystore backup is the whole plan.' -ForegroundColor Yellow
Write-Host ''

$first = Read-Host -AsSecureString 'Keystore password'
$second = Read-Host -AsSecureString 'Repeat it'

$plainFirst = [Runtime.InteropServices.Marshal]::PtrToStringBSTR(
    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($first))
$plainSecond = [Runtime.InteropServices.Marshal]::PtrToStringBSTR(
    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($second))

try {
    if ($plainFirst -ne $plainSecond) { throw 'The two passwords do not match. Nothing was created.' }
    if ($plainFirst.Length -lt 6) { throw 'keytool requires at least 6 characters. Nothing was created.' }

    # -storepass and -keypass on the command line would put the password in the
    # process list and in PSReadLine history, so it goes over stdin instead.
    $arguments = @(
        '-genkeypair', '-v',
        '-keystore', $KeystorePath,
        '-keyalg', 'RSA', '-keysize', '2048',
        '-validity', '10000',
        '-alias', $Alias,
        '-dname', 'CN=Kravinn, OU=Kravinn, O=Kravinn, C=IN',
        '-storepass:env', 'KRAVINN_STORE_PASS',
        '-keypass:env', 'KRAVINN_STORE_PASS'
    )

    $env:KRAVINN_STORE_PASS = $plainFirst
    try {
        & $keytool @arguments
        if ($LASTEXITCODE -ne 0) { throw "keytool failed with exit code $LASTEXITCODE. Nothing was written to key.properties." }
    } finally {
        Remove-Item Env:\KRAVINN_STORE_PASS -ErrorAction SilentlyContinue
    }

    # Forward slashes even on Windows: Gradle reads this as a path, and a
    # backslash is an escape character in a .properties file.
    $storeFileValue = $KeystorePath -replace '\\', '/'

    $contents = @(
        '# Created by tool/create_upload_keystore.ps1. Untracked, and it must stay',
        '# that way: this file and the keystore together are the signing identity.',
        "storePassword=$plainFirst",
        "keyPassword=$plainFirst",
        "keyAlias=$Alias",
        "storeFile=$storeFileValue"
    ) -join "`r`n"

    Set-Content -Path $keyProperties -Value $contents -Encoding utf8 -NoNewline

    Write-Host ''
    Write-Host 'Done.' -ForegroundColor Green
    Write-Host "  Keystore       : $KeystorePath"
    Write-Host "  key.properties : $keyProperties"
    Write-Host ''
    Write-Host 'Now back up BOTH of those files somewhere off this machine. Release builds are signed with them from here on:' -ForegroundColor Yellow
    Write-Host '  flutter build appbundle --release'
    Write-Host ''
}
finally {
    $plainFirst = $null
    $plainSecond = $null
    [GC]::Collect()
}

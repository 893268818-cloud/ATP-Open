$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1')
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Archive\Microsoft.PowerShell.Archive.psd1')

$sourcePath = Split-Path -Parent $PSScriptRoot
$installPath = Split-Path -Parent $sourcePath
$pythonDir = Join-Path $installPath 'python-3.13.16'
$pythonExe = Join-Path $pythonDir 'tools\python.exe'
$pythonZip = Join-Path $installPath 'python-3.13.16.zip'
$pythonSha256 = '95fad176338f1d6a799e45946488063f4aa61764e6cff2f132ddeffbf7a04c34'

if (!(Test-Path -LiteralPath $pythonExe -PathType Leaf)) {
    if (!(Test-Path -LiteralPath $pythonZip -PathType Leaf) -or
        (Get-FileHash -LiteralPath $pythonZip -Algorithm SHA256).Hash -ne $pythonSha256) {
        Write-Host 'Downloading Python 3.13.16...'
        $pythonUrl = 'https://api.nuget.org/v3-flatcontainer/python/3.13.16/python.3.13.16.nupkg'
        & curl.exe --fail --silent --show-error --location --retry 2 --proto '=https' --proto-redir '=https' --output $pythonZip $pythonUrl
        if ($LASTEXITCODE -ne 0) { throw 'Python download failed.' }
    }
    if ((Get-FileHash -LiteralPath $pythonZip -Algorithm SHA256).Hash -ne $pythonSha256) {
        throw 'The Python package did not match its pinned checksum.'
    }
    Expand-Archive -LiteralPath $pythonZip -DestinationPath $pythonDir -Force
}

Push-Location -LiteralPath $sourcePath
try {
    Write-Host 'Installing pinned ATP dependencies...'
    & (Join-Path $sourcePath 'Setup HLS Player.ps1') -Python $pythonExe -BuildDependencies
    Write-Host 'Building ATP.exe...'
    & (Join-Path $sourcePath '.venv\Scripts\python.exe') -B -m PyInstaller --noconfirm --log-level WARN ATP.spec
    if ($LASTEXITCODE -ne 0) { throw 'ATP packaging failed.' }
    $builtFile = Join-Path $sourcePath 'dist\ATP.exe'
    $installedFile = Join-Path $installPath 'ATP.exe'
    Move-Item -LiteralPath $builtFile -Destination $installedFile
    Write-Host "ATP installed at $installedFile"
    try {
        $programs = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
        $null = New-Item -ItemType Directory -Path $programs -Force
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut((Join-Path $programs 'ATP.lnk'))
        $shortcut.TargetPath = $installedFile
        $shortcut.WorkingDirectory = $installPath
        $shortcut.Save()
    } catch {
        Write-Warning "Could not create a Start menu shortcut. ATP is installed at $installedFile."
    }
} finally {
    Pop-Location
}

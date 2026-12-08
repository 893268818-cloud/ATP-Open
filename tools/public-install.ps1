$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1')
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Archive\Microsoft.PowerShell.Archive.psd1')

$sourcePath = Split-Path -Parent $PSScriptRoot
$installPath = Split-Path -Parent $sourcePath
$pythonDir = Join-Path $installPath 'python-3.13.16'
$pythonExe = Join-Path $pythonDir 'tools\python.exe'
$pythonZip = Join-Path $installPath 'python-3.13.16.zip'
$pythonSha256 = '95fad176338f1d6a799e45946488063f4aa61764e6cff2f132ddeffbf7a04c34'
$installedFile = Join-Path $installPath 'ATP.exe'
$pendingFile = Join-Path $installPath 'ATP.pending.exe'
$version = (Get-Content -LiteralPath (Join-Path $sourcePath 'VERSION') -Raw).Trim() + '.0'

function Get-ATPVersion([string]$File) {
    if (Test-Path -LiteralPath $File -PathType Leaf) {
        $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($File)
        if ($info.ProductName -eq 'ATP') { return $info.FileVersion }
    }
}

if ((Get-ATPVersion $pendingFile) -ne $version) {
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
        try {
            & (Join-Path $PSScriptRoot 'install-download-tools.ps1')
        } catch {
            Write-Warning "Optional download tools could not be installed. Playback is still available. $($_.Exception.Message)"
        }
        Write-Host "Building ATP.exe $version..."
        & (Join-Path $sourcePath '.venv\Scripts\python.exe') -B -m PyInstaller --noconfirm --log-level WARN ATP.spec
        $builtFile = Join-Path $sourcePath 'dist\ATP.exe'
        if ($LASTEXITCODE -ne 0 -or (Get-ATPVersion $builtFile) -ne $version) { throw 'ATP packaging failed.' }
        Move-Item -LiteralPath $builtFile -Destination $pendingFile -Force
    } finally {
        Pop-Location
    }
}

if (Test-Path -LiteralPath $installedFile -PathType Leaf) {
    try {
        $backup = Join-Path $installPath 'ATP.previous.exe'
        [IO.File]::Replace($pendingFile, $installedFile, $backup)
    } catch {
        throw "Could not update ATP. Close ATP and run the installer again. $($_.Exception.Message)"
    }
} else {
    Move-Item -LiteralPath $pendingFile -Destination $installedFile
}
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

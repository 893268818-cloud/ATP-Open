param(
    [string]$Python = 'python.exe',
    [string]$MpvArchive,
    [switch]$BuildDependencies
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$venv = Join-Path $root '.venv'
$venvPython = Join-Path $venv 'Scripts\python.exe'
$runtime = Join-Path $root 'runtime'
$mpvFolder = Join-Path $runtime 'mpv'
$mpvExe = Join-Path $mpvFolder 'mpv.exe'
$archiveName = 'mpv-x86_64-20261204-git-97f1d50712.7z'
$archiveUrl = "https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261204/$archiveName"
$archiveSha256 = '6C80424A11A5EFD1F08B2A444AF4111EEC2D480EE5EEF0992C2103D5058A9325'
$requirementsFile = if ($BuildDependencies) { 'requirements-build.txt' } else { 'requirements.txt' }
$work = Join-Path $root ('data\setup-' + [guid]::NewGuid())
$previousTemp = $env:TEMP
$previousTmp = $env:TMP

try {
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $env:TEMP = $work
    $env:TMP = $work

    if (!(Test-Path -LiteralPath $venvPython -PathType Leaf)) {
        & $Python -B -c "import sys, sysconfig; sys.exit(0 if (3, 10) <= sys.version_info[:2] <= (3, 14) and sysconfig.get_platform() == 'win-amd64' else 1)"
        if ($LASTEXITCODE -ne 0) {
            throw 'Install 64-bit Python 3.10 through 3.14, or pass its path with -Python.'
        }
        & $Python -B -m venv $venv
        if ($LASTEXITCODE -ne 0) {
            throw 'Could not create the project virtual environment.'
        }
    }

    $useLockedWheels = $false
    if ($BuildDependencies) {
        & $venvPython -B -c "import sys, sysconfig; sys.exit(0 if sys.version_info[:2] == (3, 13) and sysconfig.get_platform() == 'win-amd64' else 1)"
        $useLockedWheels = $LASTEXITCODE -eq 0
    }
    $pipOptions = @('--disable-pip-version-check', 'install', '--timeout', '60', '--retries', '8')
    if ($useLockedWheels) {
        $requirementsFile = 'requirements-windows-x64.txt'
        $pipOptions += @('--no-index', '--require-hashes', '--only-binary=:all:')
    }
    & $venvPython -B -m pip @pipOptions -r (Join-Path $root $requirementsFile)
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not download or install the Python dependencies. Run setup again to retry.'
    }

    if (!(Test-Path -LiteralPath $mpvExe -PathType Leaf)) {
        if (Test-Path -LiteralPath $mpvFolder) {
            throw "Existing mpv directory is incomplete: $mpvFolder"
        }
        $bundledArchive = Join-Path $root $archiveName
        if (!$MpvArchive -and (Test-Path -LiteralPath $bundledArchive -PathType Leaf)) {
            $MpvArchive = $bundledArchive
        }
        if ($MpvArchive) {
            $archive = (Resolve-Path -LiteralPath $MpvArchive).Path
        } else {
            $archive = Join-Path $work $archiveName
            Write-Host "Downloading $archiveName"
            & curl.exe --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --output $archive $archiveUrl
            if ($LASTEXITCODE -ne 0) {
                throw 'mpv download failed. Use -MpvArchive with the pinned archive if needed.'
            }
        }
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $archiveSha256) {
            throw 'The mpv archive does not match the pinned SHA-256.'
        }

        $extracted = Join-Path $work 'mpv'
        New-Item -ItemType Directory -Path $extracted | Out-Null
        & tar.exe -xf $archive -C $extracted
        if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath (Join-Path $extracted 'mpv.exe') -PathType Leaf)) {
            throw 'Could not extract the mpv runtime.'
        }
        New-Item -ItemType Directory -Path $runtime -Force | Out-Null
        Move-Item -LiteralPath $extracted -Destination $mpvFolder
    }
    Write-Host 'Setup complete. Run Start HLS Player.cmd.'
} finally {
    $env:TEMP = $previousTemp
    $env:TMP = $previousTmp
    if (Test-Path -LiteralPath $work -PathType Container) {
        $resolvedWork = (Resolve-Path -LiteralPath $work).Path
        $dataPrefix = (Join-Path $root 'data') + [IO.Path]::DirectorySeparatorChar
        if ($resolvedWork.StartsWith($dataPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolvedWork -Recurse -Force
        }
    }
}

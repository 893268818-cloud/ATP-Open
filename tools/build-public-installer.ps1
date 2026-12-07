$ErrorActionPreference = 'Stop'
$sourcePath = Split-Path -Parent $PSScriptRoot
$releaseDir = Join-Path $sourcePath 'build\public-release'
$null = New-Item -ItemType Directory -Path $releaseDir -Force
$sourceZip = Join-Path $releaseDir 'ATP.Source.zip'
$installer = Join-Path $releaseDir 'ATP-Setup.exe'
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'

& git -C $sourcePath archive --format=zip --output=$sourceZip HEAD
if ($LASTEXITCODE -ne 0) { throw 'Could not archive the committed ATP sources.' }
$compilerArgs = @(
    '/nologo', '/target:exe', '/platform:x64', '/optimize+',
    '/reference:System.IO.Compression.dll', '/reference:System.IO.Compression.FileSystem.dll',
    "/resource:$sourceZip,ATP.Source.zip", "/win32icon:$sourcePath\server\static\atp.ico",
    "/out:$installer", (Join-Path $PSScriptRoot 'public-installer.cs')
)
& $compiler @compilerArgs
if ($LASTEXITCODE -ne 0) { throw 'Could not build the Windows installer.' }
Get-Item -LiteralPath $installer

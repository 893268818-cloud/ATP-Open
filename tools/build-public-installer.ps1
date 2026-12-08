param([string]$Revision = 'HEAD')

$ErrorActionPreference = 'Stop'
$sourcePath = Split-Path -Parent $PSScriptRoot
$releaseDir = Join-Path $sourcePath 'build\public-release'
$null = New-Item -ItemType Directory -Path $releaseDir -Force
$sourceZip = Join-Path $releaseDir 'ATP.Source.zip'
$installer = Join-Path $releaseDir 'ATP-Setup.exe'
$assemblyInfo = Join-Path $releaseDir 'SetupVersion.cs'
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'

$version = & git -C $sourcePath show "${Revision}:VERSION"
if ($LASTEXITCODE -ne 0 -or $version -notmatch '^\d+\.\d+\.\d+$') { throw 'Could not read the ATP release version.' }
@"
using System.Reflection;
[assembly: AssemblyVersion("$version.0")]
[assembly: AssemblyFileVersion("$version.0")]
"@ | Set-Content -LiteralPath $assemblyInfo -Encoding ASCII
& git -C $sourcePath archive --format=zip --output=$sourceZip $Revision
if ($LASTEXITCODE -ne 0) { throw 'Could not archive the ATP sources.' }
$compilerArgs = @(
    '/nologo', '/target:exe', '/platform:x64', '/optimize+',
    '/reference:System.IO.Compression.dll', '/reference:System.IO.Compression.FileSystem.dll',
    "/resource:$sourceZip,ATP.Source.zip", "/win32icon:$sourcePath\server\static\atp.ico",
    "/out:$installer", $assemblyInfo, (Join-Path $PSScriptRoot 'public-installer.cs')
)
& $compiler @compilerArgs
if ($LASTEXITCODE -ne 0) { throw 'Could not build the Windows installer.' }
Get-Item -LiteralPath $installer

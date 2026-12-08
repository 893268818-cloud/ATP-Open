$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$cache = Join-Path $root 'build\download-tools'
$runtime = Join-Path $root 'runtime\download-tools'
$null = New-Item -ItemType Directory -Path $cache,$runtime -Force

function Install-DownloadTool($name, $url, $sha256, $files) {
    $target = Join-Path $runtime $name
    if (Test-Path -LiteralPath (Join-Path $target "$name.exe") -PathType Leaf) { return }
    $archive = Join-Path $cache ([IO.Path]::GetFileName($url))
    if (!(Test-Path -LiteralPath $archive -PathType Leaf) -or
        (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha256) {
        Write-Host "Downloading $name..."
        & curl.exe --fail --silent --show-error --location --retry 2 --proto '=https' --proto-redir '=https' --output $archive $url
        if ($LASTEXITCODE -ne 0) { throw "$name download failed." }
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha256) {
        throw "$name archive did not match its pinned checksum."
    }

    $stage = Join-Path $cache ([guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $stage
    & tar.exe -xf $archive -C $stage @files
    if ($LASTEXITCODE -ne 0) { throw "Could not extract $name." }
    $null = New-Item -ItemType Directory -Path $target -Force
    foreach ($file in $files) {
        Move-Item -LiteralPath (Join-Path $stage $file) -Destination $target -Force
    }
}

$aria2 = @{
    name = 'aria2c'
    url = 'https://github.com/aria2/aria2/releases/download/release-1.37.0/aria2-1.37.0-win-64bit-build1.zip'
    sha256 = '67D015301EEF0B612191212D564C5BB0A14B5B9C4796B76454276A4D28D9B288'
    files = @(
        'aria2-1.37.0-win-64bit-build1/COPYING', 'aria2-1.37.0-win-64bit-build1/LICENSE.OpenSSL',
        'aria2-1.37.0-win-64bit-build1/aria2c.exe'
    )
}
$ffmpeg = @{
    name = 'ffmpeg'
    url = 'https://www.gyan.dev/ffmpeg/builds/packages/ffmpeg-9.1-essentials_build.7z'
    sha256 = '835B9A733445BA7A56A37A26CF7BDE84E2F3CE7DA2A8EC984276BB2ABB1B922C'
    files = @('ffmpeg-9.1-essentials_build/LICENSE', 'ffmpeg-9.1-essentials_build/bin/ffmpeg.exe')
}
Install-DownloadTool @aria2
Install-DownloadTool @ffmpeg

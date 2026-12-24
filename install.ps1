# Windows client for the standalone server. No profile or registry changes.
[CmdletBinding()]
param(
    [string]$Prefix = (Join-Path $HOME '.local'),
    [string]$Binary = $env:MOIS_LSP_BINARY,
    [string]$Version = $env:MOIS_LSP_VERSION,
    [ValidateSet('linux-x86_64','linux-aarch64','native')]
    [string]$Platform = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'linux-aarch64' } else { 'linux-x86_64' }),
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
if (![IO.Path]::IsPathRooted($Prefix)) { throw 'Use an absolute prefix' }
$bin = Join-Path $Prefix 'bin'
$native = $Platform -eq 'native'
$name = if ($native) { 'mois-lsp.exe' } else { 'mois-lsp.cmd' }
$target = Join-Path $bin $name
if (Test-Path -LiteralPath $target) {
    $current = Get-Item -LiteralPath $target -Force
    if ($current.PSIsContainer -or ($current.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Refusing to replace a link or directory at $target"
    }
    if ($Uninstall) { Remove-Item -LiteralPath $target; return }
}
if ($Uninstall) { return }
if ($native -and !$Binary) { throw 'Supply a compatible Windows executable with -Binary' }
if ($Version -and $Binary) { throw 'Choose a binary or a version' }
if ($Version -and $Version -cnotmatch '\Av?[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?\z') {
    throw 'Invalid LSP version'
}
[IO.Directory]::CreateDirectory($bin) | Out-Null
$stage = Join-Path $bin ('.mois-lsp.' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    $candidate = Join-Path $stage $name
    $context = Join-Path $stage 'context'
    New-Item -ItemType Directory -Path $context | Out-Null
    $server = Join-Path $context 'server'
    if ($Binary) {
        if (!(Test-Path -LiteralPath $Binary -PathType Leaf)) { throw 'Invalid local binary' }
        Copy-Item -LiteralPath $Binary -Destination $server
    } else {
        $base = 'https://github.com/moislang/snova-lsp/releases'
        if ($Version) {
            $Version = $Version.TrimStart('v')
            $base += "/download/v$Version"
        } else { $base += '/latest/download' }
        $file = "mois-lsp-$Platform.tar.gz"
        $archive = Join-Path $stage $file
        $manifest = Join-Path $stage 'SHA256SUMS'
        Invoke-WebRequest -UseBasicParsing -Uri "$base/SHA256SUMS" -OutFile $manifest
        $rows = @(Get-Content -LiteralPath $manifest | Where-Object { ($_ -split '\s+')[-1] -ceq $file })
        if ($rows.Count -ne 1 -or $rows[0] -cnotmatch ('^([0-9a-f]{64})\s+' + [regex]::Escape($file) + '$')) {
            throw "Expected one checksum for $file. Use -Binary for a local build."
        }
        $digest = $Matches[1]
        Invoke-WebRequest -UseBasicParsing -Uri "$base/$file" -OutFile $archive
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $digest) { throw 'SHA-256 mismatch' }
        & tar.exe -xzf $archive -C $stage mois-lsp VERSION
        if ($LASTEXITCODE) { throw 'Invalid release archive' }
        if ($Version -and (Get-Content -LiteralPath (Join-Path $stage 'VERSION') -Raw).Trim() -cne $Version) {
            throw 'Wrong LSP version'
        }
        Copy-Item -LiteralPath (Join-Path $stage 'mois-lsp') -Destination $server
    }
    if ($native) {
        Copy-Item -LiteralPath $server -Destination $candidate
    } else {
        $arch = if ($Platform -eq 'linux-aarch64') { 'linux/arm64' } else { 'linux/amd64' }
        @'
FROM scratch
COPY --chmod=755 server /mois-lsp
ENTRYPOINT ["/mois-lsp"]
'@ | Set-Content -LiteralPath (Join-Path $context 'Dockerfile') -Encoding Ascii
        $image = & docker.exe build --network none --platform $arch -q $context
        if ($LASTEXITCODE -or $image -isnot [string] -or $image -cnotmatch '^sha256:[a-f0-9]{64}$') { throw 'Invalid Docker image' }
        & docker.exe tag $image ("mois-lsp:" + $image.Substring(7))
        if ($LASTEXITCODE) { throw 'Unable to retain server image' }
        "@echo off`r`ndocker.exe run --rm -i --network none --platform $arch $image %*" |
            Set-Content -LiteralPath $candidate -Encoding Ascii
    }
    & $candidate --self-test
    if ($LASTEXITCODE) { throw 'Server self-test failed' }
    if ([IO.File]::Exists($target)) { [IO.File]::Replace($candidate, $target, (Join-Path $stage 'previous')) }
    else { [IO.File]::Move($candidate, $target) }
    Write-Output "Installed $target"
} finally {
    if ((Split-Path $stage -Parent) -eq $bin -and (Split-Path $stage -Leaf) -match '^\.mois-lsp\.[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $stage -Recurse -Force
    }
}

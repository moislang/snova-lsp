# Run on Windows with a Linux server built for the selected Docker platform.
param(
    [Parameter(Mandatory)][string]$Binary,
    [ValidateSet('linux-x86_64','linux-aarch64')][string]$Platform = 'linux-x86_64'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$installer = Join-Path $root 'install.ps1'
$prefix = Join-Path ([IO.Path]::GetTempPath()) ('mois test ' + [guid]::NewGuid().ToString('N'))
$launcher = Join-Path $prefix 'bin/mois-lsp.cmd'
$settings = @{ Prefix = $prefix; Platform = $Platform }
try {
    & $installer @settings -Binary $Binary
    & $installer @settings -Binary $Binary
    $previous = (Get-FileHash -LiteralPath $launcher).Hash
    $failed = $false
    try { & $installer @settings -Binary $Binary -Version '1.0.0' }
    catch { $failed = $_.Exception.Message -like 'Choose a binary*' }
    if (!$failed -or (Get-FileHash -LiteralPath $launcher).Hash -ne $previous) {
        throw 'Expected conflicting inputs to preserve the installed server'
    }
    & $launcher --self-test
    if ($LASTEXITCODE) { throw 'Installed server failed' }
    & $installer @settings -Uninstall
    & $installer @settings -Uninstall
    if (Test-Path -LiteralPath $launcher) { throw 'Launcher still installed' }
} finally {
    if ((Split-Path $prefix -Leaf) -match '^mois test [a-f0-9]{32}$' -and (Test-Path -LiteralPath $prefix)) {
        Remove-Item -LiteralPath $prefix -Recurse -Force
    }
}

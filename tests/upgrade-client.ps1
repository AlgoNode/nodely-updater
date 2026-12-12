# Exercise the PowerShell preview against the running dev-mode node in upgrades.sh.
# Substitute the host-specific FUNC layout and follow the private ledger's clock.
param([string]$Config,[long]$LedgerTime)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
$probe=(Get-Command Get-RoundStatus).Definition
$clock='[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()'
Assert-That ($probe.Contains($clock)) 'Round clock changed'
Set-Item function:Get-RoundStatus ([ScriptBlock]::Create($probe.Replace($clock,'$LedgerTime')))
$path=Join-Path $root 'updater.ps1'
$text=[IO.File]::ReadAllText($path)
$drivePaths="`$p -match '^[A-Z]:[\\/]' -and [IO.Path]::GetFullPath(`$p).TrimEnd('\') -eq `$p.TrimEnd('\')"
Assert-That ($text.Contains($drivePaths)) 'Updater path check changed'
$ast=[Management.Automation.Language.Parser]::ParseInput($text.Replace($drivePaths,'$true'),$path,[ref]$null,[ref]$null)
foreach ($f in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$false)) {
    if ($f.Name -ceq 'Invoke-Update') { Set-Item function:Invoke-Update $f.Body.GetScriptBlock() }
    else { . ([ScriptBlock]::Create($f.Extent.Text)) }
}
function Test-DockerDataDirectory { }
function Test-Layout {
    $script:endpoint='http://'+[IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.net')).Trim()
    Assert-That ($script:endpoint -match '^http://127\.0\.0\.1:[0-9]+$') 'Expected loopback node'
}
$terminal=$false
$privileged=$false
$env:PROCESSOR_ARCHITECTURE='AMD64'
$Action='preview'
$localClient=New-HttpClient $false
try { Invoke-Update } finally { $localClient.Dispose() }

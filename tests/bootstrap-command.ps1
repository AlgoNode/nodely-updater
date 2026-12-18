# The documented Windows bootstrap command (B132) against goal output recorded on a private ledger by
# tests/gate-bootstrap.sh (tests/fixtures/goal-box-install.ps1.txt). NUP_GOAL is a stand-in that prints the
# recording and logs its arguments; the box value writes NUP_TEST_OUT. Runs on Windows PowerShell 5.1 and 7.
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$work=Join-Path ([IO.Path]::GetTempPath()) ('nodeup-bootstrap-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $fixture=Join-Path $root 'tests\fixtures\goal-box-install.ps1.txt'
    Set-Content -LiteralPath (Join-Path $work 'goal.cmd') -Encoding ASCII -Value "@echo %*> `"$work\args.txt`"`r`n@type `"$fixture`""
    $env:NUP_GOAL=Join-Path $work 'goal.cmd'
    $env:NUP_TEST_OUT=Join-Path $work 'ran.txt'
    # The command exactly as README.md shows it for the testnet gate.
    $readme=Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw
    $documented="iex ((& `$env:NUP_GOAL app box info --app-id 781362887 -n str:install.ps1) -match '^Value: str:' -replace '^Value: str:')"
    if (-not $readme.Contains($documented)) { throw 'README.md lacks the Windows bootstrap command' }
    Invoke-Expression $documented
    if (-not (Test-Path -LiteralPath $env:NUP_TEST_OUT)) { throw 'the box script did not run' }
    if ((Get-Content -LiteralPath $env:NUP_TEST_OUT -Raw).Trim() -ne 'bootstrap ran') { throw 'unexpected box script output' }
    if ((Get-Content -LiteralPath (Join-Path $work 'args.txt') -Raw).Trim() -ne 'app box info --app-id 781362887 -n str:install.ps1') { throw 'goal got other arguments' }
    # A value goal prints as b64: (not one printable line) runs nothing.
    Set-Content -LiteralPath (Join-Path $work 'b64.txt') -Value @('Name:  str:install.ps1','Value: b64:SGVsbG8K')
    Set-Content -LiteralPath $env:NUP_GOAL -Encoding ASCII -Value "@type `"$work\b64.txt`""
    Remove-Item -LiteralPath $env:NUP_TEST_OUT
    # Nothing matches: iex gets no command (it may stop with an empty-string error) and runs nothing.
    try { Invoke-Expression $documented } catch { Write-Output "b64: value refused: $($_.Exception.Message)" }
    if (Test-Path -LiteralPath $env:NUP_TEST_OUT) { throw 'a b64: value ran' }
    Write-Output "PASS the documented Windows bootstrap command runs the install.ps1 box value from goal and nothing for a b64: value (PowerShell $($PSVersionTable.PSVersion))"
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\NUP_GOAL,Env:\NUP_TEST_OUT -ErrorAction SilentlyContinue
}

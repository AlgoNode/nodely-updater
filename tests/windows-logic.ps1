# Runs without Windows services; exercises the production ledger, download and file primitives.
param([string]$Archive,[switch]$LiveSources)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
foreach ($p in 'updater.ps1','lib/windows.ps1','examples/windows/register.ps1') {
    $errors=$null; $tokens=$null
    [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $root $p),[ref]$tokens,[ref]$errors)
    if ($errors) { throw ($errors | Out-String) }
}
. (Join-Path $root 'lib/windows.ps1')
$tmp=Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($tmp)
function Expect-Failure([scriptblock]$Block,[string]$Pattern) {
    try { & $Block } catch { Assert-That ($_.Exception.Message -match $Pattern) $_.Exception.Message; return }
    throw "Expected $Pattern"
}
try {
    $downloadClient=New-HttpClient $true; $localClient=New-HttpClient $false
    $path=Join-Path $tmp plan
    Write-AtomicJson $path @{phase='stopping'}
    Write-AtomicJson $path @{phase='swapping'}
    Assert-That ((Read-JsonFile $path).phase -eq 'swapping') 'Atomic journal failed'
    $sum=Get-Sha $path; Copy-Item $path (Join-Path $tmp $sum)
    Assert-That ((Get-VerifiedFile $tmp $sum @('https://invalid.invalid') 4096) -eq (Join-Path $tmp $sum)) 'Offline cache failed'
    Expect-Failure { Test-DownloadUrl 'http://example.invalid' } 'HTTPS'
    $policy=Read-JsonFile (Join-Path $root 'release-sources.json')
    $rules=Get-SourceRules $policy 'windows-amd64-func' '5.1.1'
    $url='https://github.com/GalaxyPay/go-algo-win/releases/download/v5.1.1-stable/node.tar.gz'
    $published='ceb4571a8a07e11eeeefc6cd22c3400282347b43ddbc60172744b61c7d781e3b'
    $release=@{sha256=$published;urls=@($url)}
    Test-SourceList $release.urls $rules.assets
    foreach ($bad in @($url.Replace('GalaxyPay','other'),$url.Replace('stable','beta'),$url.Replace('node.tar.gz','../node.tar.gz'),($url+'?x=1'),$url.Replace('github.com','github.com:444'))) {
        Expect-Failure { Test-SourceList @($url,$bad) $rules.assets } 'whitelist'
    }
    Expect-Failure { Test-SourceList @('https://unlisted.invalid/node.sig') $rules.signatures } 'whitelist'
    Test-AssetRedirect ($rules.cdn+'a-b?sig=test') $rules.cdn
    foreach ($bad in @('https://example.invalid/x',($rules.cdn.Replace($rules.id,'999')+'a-b?sig=test'),($rules.cdn+'../x?sig=test'))) {
        Expect-Failure { Test-AssetRedirect $bad $rules.cdn } 'Redirect'
    }
    Expect-Failure { Test-AssetRedirect ($rules.cdn+'a-b?sig=test') '' } 'Redirect'
    $record=@{tag_name=$rules.tag;draft=$false;prerelease=$false;assets=@(@{state='uploaded';browser_download_url=$url;digest=('sha256:'+$published)})}
    Test-OfficialRecord $record $rules $release
    Expect-Failure { Test-OfficialRecord $record $rules @{urls=@($url);sha256=$sum} } 'official repository'
    $record.prerelease=$true
    Expect-Failure { Test-OfficialRecord $record $rules $release } 'published stable'
    if ($LiveSources) {
        Confirm-OfficialRelease $tmp $rules $release
        $Archive=Get-VerifiedFile $tmp $published $release.urls 512MB $rules.cdn
    }
    $bytes=[Text.Encoding]::ASCII.GetBytes('abc')
    $res=New-Object Net.Http.HttpResponseMessage
    $res.Content=New-Object Net.Http.ByteArrayContent(,$bytes)
    $outStream=New-Object IO.MemoryStream
    $cancel=New-Object Threading.CancellationTokenSource(5000)
    Copy-Bounded $res $outStream 3 $cancel
    Assert-That ($outStream.Length -eq 3) 'Incomplete transfer'
    Expect-Failure { Copy-Bounded $res $outStream 2 $cancel } 'exceeds'
    $res.Dispose(); $outStream.Dispose(); $cancel.Dispose()
    # Identical on-chain bytecode to the compiled repository programs.
    $approval='CCAFAAECIAMmAwV1bnRpbAZ0YXJnZXQIYXBwcm92YWwxIDIDEkQxGEEAyjEZIxJAAMMxGSQSQAC8MRkiEkQ2GgCABmNhbmNlbBJAAJ82GgEVJRJENhoAgARnYXRlEkAASTEAMgkSRDYaAIAGcmVtb3ZlEkAAKDYaAIAHYXBwcm92ZRJEMRshBBJENhoCFSUSRDYaATEXNhoCUGdCAFcxGyQSRDYaAWlCAEsxGyEEEkQ2GgFkSRWBQBJENQA2GgIVgQgSRDYaAhdJMgYNREkyBoGw6gEIDkQ1ASIoNAFmIik2GgFmIio0AGZCAAkiKWgiKmgiKGgjQw=='
    $cfg=@{app_id=1;creator='fixture';genesis_hash='test'}
    $t=[Convert]::ToBase64String((New-Object byte[] 32))
    $b=[Convert]::ToBase64String((New-Object byte[] 64))
    $address='A'*58; $script:until=15; $script:revoked=$false
    function Get-AlgodJson([string]$Route,[switch]$Optional) {
        switch -Wildcard ($Route) {
            '/versions' {return @{genesis_hash_b64='test';build=@{major=5;minor=1;build_number=1;channel='stable'}}}
            '/v2/status' {return @{'last-round'=10;'catchup-time'=0;'time-since-last-round'=10}}
            '/v2/blocks/*' {return @{block=@{rnd=10;ts=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}}}
            '/v2/applications/1' {
                $globalEntries=@()
                if (!$script:revoked) { $globalEntries+=@{key=$t;value=@{type=1;bytes=$b}} }
                return @{id=1;params=@{creator='fixture';'approval-program'=$approval;'clear-state-program'='CIEB';'global-state'=$globalEntries}}
            }
            '/v2/participation' {return ,@(@{address=$address;key=@{'vote-first-valid'=1;'vote-last-valid'=20}})}
            '/v2/accounts/*' {return @{round=10;'app-local-state'=@{id=1;'key-value'=@(
                @{key='dGFyZ2V0';value=@{type=1;bytes=$t}},@{key='YXBwcm92YWw=';value=@{type=1;bytes=$b}},
                @{key='dW50aWw=';value=@{type=2;uint=$script:until}})}}}
            default {throw $Route}
        }
    }
    Assert-That ((Get-Decision).target -ceq ('0'*64)) 'Gate lookup failed'
    $script:revoked=$true
    Assert-That ((Get-Decision).target -ceq '') 'Revoked target accepted'
    $script:revoked=$false; $script:until=9
    Assert-That ((Get-Decision).target -ceq '') 'Expired gate accepted'
    if ($Archive) {
        $stage=Join-Path $tmp stage; $null=[IO.Directory]::CreateDirectory($stage)
        Expand-NodeTools $Archive $stage
        Assert-That ((Get-Sha (Join-Path $stage algod.exe)) -ceq 'fcfc845918d303e650d30d978e0ddd24248eba684af1681e53062f7f2d8ee69b') 'Windows 5.1.1 fixture differs'
    }
    'PowerShell logic checks passed'
} finally { Remove-Item -Recurse -Force -LiteralPath $tmp }

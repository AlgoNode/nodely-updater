# Runs without Windows services; exercises the production ledger, download and file primitives.
param([string]$Archive,[switch]$LiveSources,[string]$DockerCli)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
foreach ($p in 'updater.ps1','lib/windows.ps1','lib/booking.ps1','lib/discovery.ps1','examples/windows/register.ps1','examples/windows/register-wsl.ps1') {
    $errors=$null; $tokens=$null
    [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $root $p),[ref]$tokens,[ref]$errors)
    if ($errors) { throw ($errors | Out-String) }
}
. (Join-Path $root 'lib/windows.ps1')
& (Join-Path $PSScriptRoot 'upgrader-events.ps1')
& (Join-Path $PSScriptRoot 'listener-scope.ps1')
& (Join-Path $PSScriptRoot 'enrollment-scope.ps1')
& (Join-Path $PSScriptRoot 'delegation-proof-window.ps1')
if ($env:OS -ne 'Windows_NT') { & (Join-Path $PSScriptRoot 'enrollment-kmd.ps1') }
& (Join-Path $PSScriptRoot 'algod-json.ps1')
& (Join-Path $PSScriptRoot 'stopped-binary-directory.ps1')
if ($env:OS -eq 'Windows_NT') { & (Join-Path $PSScriptRoot 'windows-discovery.ps1') }
$testParent=[IO.Path]::GetTempPath()
if ($env:OS -eq 'Windows_NT' -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { $testParent=$env:ProgramFiles }
$tmp=Join-Path $testParent ([Guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($tmp)
function Expect-Failure([scriptblock]$Block,[string]$Pattern) {
    try { & $Block } catch { Assert-That ($_.Exception.Message -match $Pattern) $_.Exception.Message; return }
    throw "Expected $Pattern"
}
try {
    & {
        . (Join-Path $root 'lib/delegation.ps1')
        function Get-AlgodJson($Route) { Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/reti-pool-display.json') }
        Assert-That ((Get-EnrollmentPoolNumber 100 2 10) -eq 3) 'Incorrect pool number'
        Assert-That ($null -eq (Get-EnrollmentPoolNumber 101 2 10)) 'Accepted a different pool app'
        Assert-That ($null -eq (Get-EnrollmentPoolNumber 100 1 10)) 'Accepted a different validator'
        Assert-That ($null -eq (Get-EnrollmentPoolNumber 100 2 11)) 'Accepted a different registry'
        function Get-AlgodJson($Route) { throw 'unavailable' }
        Assert-That ($null -eq (Get-EnrollmentPoolNumber 100 2 10)) 'Unavailable pool metadata produced a number'
    }
    & {
        function Show-OnboardingMenu($Status,$Focus,$Checked) { $frames.Add("$Focus/$Checked") }
        function Read-OnboardingKey { return $keys.Dequeue() }
        $frames=[Collections.Generic.List[string]]::new()
        $keys=[Collections.Generic.Queue[string]]::new()
        foreach ($key in 'DownArrow','Spacebar','Tab','Enter') { $keys.Enqueue($key) }
        Assert-That ((Read-OnboardingMenu 'disabled') -eq 'anon') 'Enable choice failed'
        Assert-That (($frames -join ',') -eq '0/False,1/False,1/True,2/True') 'Unexpected onboarding navigation'
        foreach ($key in 'Tab','Spacebar','Tab','Enter') { $keys.Enqueue($key) }
        Assert-That ((Read-OnboardingMenu 'Nodely enabled (public name)') -eq 'off') 'Disable choice failed'
        foreach ($key in 'UpArrow','LeftArrow','Enter') { $keys.Enqueue($key) }
        Assert-That ((Read-OnboardingMenu 'Nodely enabled (public name)') -eq 'keep') 'Unedited configuration changed'
        foreach ($key in 'Tab','Spacebar','Tab','Tab','Enter') { $keys.Enqueue($key) }
        Expect-Failure { Read-OnboardingMenu 'disabled' } 'cancelled'
    }
    Set-NodelyTelemetry $tmp 'anon'
    $loggingFile=Join-Path $tmp 'logging.config'
    $prior=Read-JsonFile $loggingFile
    Set-NodelyTelemetry $tmp 'off'
    $disabled=Read-JsonFile $loggingFile
    Assert-That (!$disabled.Enable -and $disabled.GUID -eq $prior.GUID -and $disabled.URI -eq $prior.URI) 'Disable changed telemetry identity'
    # B127: telemetry already on with the same settings needs no restart, and the step says so instead of the next
    # restart line; turning it on or changing its name keeps the next-restart line. The updater prints this line.
    $line=Update-NodelyTelemetry $tmp 'anon'
    Assert-That ($line -like '*next restart*' -and $line -notlike '*already on*') "Turning telemetry on did not say the next restart: $line"
    $line=Update-NodelyTelemetry $tmp 'anon'
    Assert-That ($line -like '*Nodely telemetry is already on: no restart needed.' -and $line -notlike '*next restart*') "Telemetry already on still says the next restart: $line"
    $line=Update-NodelyTelemetry $tmp '@MyNode'
    Assert-That ($line -like '*next restart*' -and $line -notlike '*already on*') "A new telemetry name did not say the next restart: $line"
    $updaterText=[IO.File]::ReadAllText((Join-Path $root 'updater.ps1'))
    Assert-That (!$updaterText.Contains('next restart') -and ([regex]::Matches($updaterText,'Update-NodelyTelemetry \$cfg\.data_dir \$name')).Count -eq 2) 'updater.ps1 reports telemetry without Update-NodelyTelemetry'
    Write-Output 'PASS Windows onboarding choices and telemetry settings, already on needs no restart'
    $clockGate=@{windows=@(@{start=300;end=600},@{start=900;end=1200});time=300}
    Assert-That (Test-BookingWindow $clockGate 300) 'Rejects exact booking start'
    Assert-That (!(Test-BookingWindow $clockGate 299)) 'Accepts early host clock'
    $clockGate.time=599
    Assert-That (Test-BookingWindow $clockGate 599) 'Rejects last valid second'
    Assert-That (!(Test-BookingWindow $clockGate 600)) 'Accepts exact window end'
    Assert-That (!(Test-BookingWindow $clockGate 950)) 'Combines separate booking windows'
    $clockGate.time=299
    Assert-That (!(Test-BookingWindow $clockGate 300)) 'Accepts early ledger'
    $downloadClient=New-HttpClient $true; $localClient=New-HttpClient $false
    if ($env:OS -eq 'Windows_NT') {
        if ($testParent -eq $env:ProgramFiles) {
            & (Join-Path $PSScriptRoot 'windows-trust.ps1') -Directory $tmp
            & (Join-Path $PSScriptRoot 'windows-managed-task.ps1') -Directory $tmp
        }
        & (Join-Path $PSScriptRoot 'windows-identity.ps1') -Directory $tmp
        if ($DockerCli) {
            Test-DockerDataDirectory $tmp $DockerCli ('npipe:////./pipe/nodeup-absent-'+[guid]::NewGuid())
            Assert-That ($ErrorActionPreference -eq 'Stop') 'Native command probe leaked its error preference'
            'PASS Docker CLI with unavailable local engine on Windows PowerShell'
        }
        Test-SchedulerTools @{}
        $oldPath=$env:Path
        try {
            $env:Path=$tmp
            Expect-Failure { Test-SchedulerTools @{require_signature=$true} } 'gpgv.exe'
            Copy-Item (Join-Path $env:SystemRoot 'System32/where.exe') (Join-Path $tmp 'gpgv.exe')
            Expect-Failure { Test-SchedulerTools @{release_keyring=(Join-Path $tmp 'absent')} } 'keyring'
            # Git for Windows' MSYS gpgv cannot read a keyring at a Windows path: refused by name.
            [IO.File]::WriteAllBytes((Join-Path $tmp 'msys-2.0.dll'),[byte[]]@())
            try { Expect-Failure { Test-SchedulerTools @{release_keyring=(Join-Path $tmp 'absent')} } 'MSYS build from Git for Windows' }
            finally { Remove-Item -LiteralPath (Join-Path $tmp 'msys-2.0.dll') }
        } finally { $env:Path=$oldPath }
        & {
            # Guard the real registration boundary. This test must never write a task.
            function New-ScheduledTaskAction { throw 'Registration reached task creation' }
            $profile=Join-Path $tmp 'node.json'
            $data=Join-Path $tmp 'data'
            Write-AtomicJson $profile @{adapter='func';controller='windows';creator=('A'*58);app_id=1
                genesis_hash=('A'*43+'=');data_dir=$data;binary_dir=$tmp;state_dir=(Join-Path $tmp 'state')
                token_file=(Join-Path $data 'algod.admin.token');manifest_mirrors=@('https://fixture.invalid')
                require_signature=$true;release_keyring=(Join-Path $tmp 'absent')}
            # A missing PID must go through preview without making an updater lock.
            $updater=Join-Path $root 'updater.ps1'
            $stdout=Join-Path $tmp 'dry.stdout'; $stderr=Join-Path $tmp 'dry.stderr'
            $dry=Start-Process powershell.exe -ArgumentList "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$updater`" apply `"$profile`" -Dry" -NoNewWindow -Wait -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
            Assert-That ($dry.ExitCode -eq 1 -and ([IO.File]::ReadAllText($stdout) -match 'Executable  ')) 'Dry option missed the preview path'
            Assert-That ((([IO.File]::ReadAllText($stderr) -replace '\s','') -match 'algod\.pid') -and !(Test-Path -LiteralPath (Join-Path $tmp 'state'))) 'Dry refusal changed state or missed PID check'
            Expect-Failure { & (Join-Path $root 'examples/windows/register.ps1') -Updater (Join-Path $root 'updater.ps1') -Config $profile -RemoteSigned } 'preflight failed|gpgv.exe|keyring'
            Assert-That (!(Test-Path -LiteralPath (Join-Path $tmp 'state'))) 'Preflight created runtime state'
        }
        Write-Output 'PASS Windows scheduler dependencies and refusal before task creation'
    }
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
    Test-AssetRedirect ($rules.cdn[0]+'a-b?sig=test') $rules.cdn
    $alternate='https://alternate.invalid/repo/'
    Test-AssetRedirect ($alternate+'a-b?sig=test') @($rules.cdn[0],$alternate)
    foreach ($bad in @('https://example.invalid/x',($rules.cdn[0].Replace($rules.id,'999')+'a-b?sig=test'),($rules.cdn[0]+'../x?sig=test'))) {
        Expect-Failure { Test-AssetRedirect $bad $rules.cdn } 'Redirect'
    }
    Expect-Failure { Test-AssetRedirect ($rules.cdn[0]+'a-b?sig=test') '' } 'Redirect'
    $record=@{tag_name=$rules.tag;draft=$false;prerelease=$false;assets=@(@{state='uploaded';browser_download_url=$url;digest=('sha256:'+$published)})}
    Test-OfficialRecord $record $rules $release
    Expect-Failure { Test-OfficialRecord $record $rules @{urls=@($url);sha256=$sum} } 'official repository'
    $record.prerelease=$true
    Expect-Failure { Test-OfficialRecord $record $rules $release } 'published stable'
    & {
        $base=$policy.release_channel
        $channelUrl="$base/stable/node.tar.gz"
        $localState=Join-Path $tmp 'channel-test'
        $blob=@{urls=@($channelUrl);sha256=$sum}
        foreach ($bad in "$base/stable/../node.tar.gz","$base/%2e%2e/node.tar.gz","$channelUrl?x=1","$base-old/stable/node.tar.gz","$base/stable/other.tar.gz") {
            Expect-Failure { Test-SourceList @($bad) $rules.assets $base } 'whitelist'
        }
        $bytes=Join-Path $localState cache
        $null=[IO.Directory]::CreateDirectory($bytes)
        Copy-Item $path (Join-Path $bytes $sum)
        function Receive-Artifact($Url,$Part,$Limit,$DeliveryBase) {
            if (!$online -or $Url -cne $channelUrl -or $DeliveryBase.Count -ne 0) { throw 'unavailable' }
            Copy-Item $path $Part
        }
        $online=$false
        Expect-Failure { Confirm-OfficialRelease $localState $rules $blob } 'could not verify'
        $online=$true; Confirm-OfficialRelease $localState $rules $blob
        $online=$false; Confirm-OfficialRelease $localState $rules $blob
        $blob.sha256='0'*64
        Expect-Failure { Confirm-OfficialRelease $localState $rules $blob } 'could not verify'
    }
    # Resolve an already-installed dev-labelled build from its exact stable tag.
    & {
        $state=Join-Path $tmp 'installed-proof'
        $dir=New-Item -ItemType Directory -Force (Join-Path $state 'official-records-v1')
        $file=Join-Path $dir.FullName ($rules.id+'-'+$rules.tag+'.json')
        Write-AtomicJson $file $record
        Expect-Failure { Confirm-OfficialRelease $state $rules } 'published stable'
        $record.prerelease=$false
        Write-AtomicJson $file $record
        $asset=Confirm-OfficialRelease $state $rules
        Assert-That ($asset.sha256 -ceq $published -and $asset.urls.Count -eq 1 -and $asset.urls[0] -ceq $url) 'Wrong installed release asset'
        $other=Join-Path $state 'current'
        function Get-VerifiedFile { return $path }
        function Expand-NodeTools($Archive,$Directory,[switch]$DaemonOnly) {
            Assert-That $DaemonOnly 'Expected daemon-only extraction'
            Copy-Item $Archive (Join-Path $Directory 'algod.exe')
        }
        $build=@{version='5.1.1';channel='dev'}
        Confirm-InstalledFuncBuild $build $sum 'windows-amd64-func' $other
        Expect-Failure { Confirm-InstalledFuncBuild $build ('0'*64) 'windows-amd64-func' $other } 'differs from published'
        $Config=$path
        $prev=New-Item -ItemType Directory (Join-Path $state previous)
        Write-AtomicJson (Join-Path $prev.FullName installed.json) @{native=2;phase='starting';target=$sum;version=$build.version;channel='dev';config=(Get-Sha $Config)}
        [IO.File]::Delete($file)
        function Request-ReleaseRecord { throw 'Release record unavailable' }
        Confirm-InstalledFuncBuild $build $sum 'windows-amd64-func' $other
        Expect-Failure { Confirm-InstalledFuncBuild $build ('0'*64) 'windows-amd64-func' $other } 'record unavailable'
        $build.channel='beta'
        Expect-Failure { Confirm-InstalledFuncBuild $build $sum 'windows-amd64-func' $other } 'build channel'
        Assert-That (!(Test-Path $other)) 'Installed proof scratch survived'
    }
    if ($LiveSources) {
        Confirm-OfficialRelease $tmp $rules $release
        $Archive=Get-VerifiedFile $tmp $published $release.urls 512MB $rules.cdn
    }
    # Exercise HTTP Range through the production HttpClient, including a scoped redirect.
    Add-Type -ReferencedAssemblies @(if ($PSVersionTable.PSEdition -eq 'Core') {
        (Get-ChildItem (Join-Path $PSHOME 'ref') -Filter '*.dll').FullName
    } else { 'System.Net.Http.dll' }) -TypeDefinition @'
using System;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Threading;
using System.Threading.Tasks;
public class RangeFixture : HttpMessageHandler {
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage req, CancellationToken token) {
        var res = new HttpResponseMessage();
        if ((req.RequestUri.AbsoluteUri == "https://first.example/versions" || req.RequestUri.AbsoluteUri == "https://second.example/versions") && !req.Headers.Contains("X-Algo-API-Token")) {
            res.Content = new StringContent("{\"genesis_id\":\"mainnet-v1.0\"}");
        } else if (req.RequestUri.Host == "canonical.invalid") {
            res.StatusCode = HttpStatusCode.Redirect;
            res.Headers.Location = new Uri("https://cdn.invalid/repo/asset?sig=yes");
        } else if (req.RequestUri.Host == "cdn.invalid" && req.Headers.Range.ToString() == "bytes=3-") {
            res.StatusCode = HttpStatusCode.PartialContent;
            res.Content = new ByteArrayContent(new byte[]{4,5,6});
            res.Content.Headers.ContentRange = new ContentRangeHeaderValue(3,5,6);
        } else { throw new Exception("Unexpected range or destination"); }
        return Task.FromResult(res);
    }
}
'@
    $realClient=$downloadClient
    $downloadClient=[Net.Http.HttpClient]::new([RangeFixture]::new())
    try {
        $policy.mainnet_recovery.algod_urls=@('https://first.example','https://second.example')
        foreach ($url in $policy.mainnet_recovery.algod_urls) {
            Assert-That ((Get-AlgodJson '/versions' -PublicEndpoint $url).genesis_id -ceq 'mainnet-v1.0') 'Unexpected public transport or credentials'
        }
        $full=Join-Path $tmp complete; [IO.File]::WriteAllBytes($full,[byte[]](1,2,3,4,5,6))
        $digest=Get-Sha $full
        [IO.File]::WriteAllBytes((Join-Path $tmp "$digest.part"),[byte[]](1,2,3))
        $downloaded=Get-VerifiedFile $tmp $digest @('https://canonical.invalid/asset') 6 @('https://cdn.invalid/repo/')
        Assert-That ((Get-Sha $downloaded) -ceq $digest) 'Resumed transfer differs'
        [IO.File]::SetLastWriteTimeUtc($downloaded,[DateTime]::UtcNow.AddDays(-40))
        Remove-StaleCache $tmp
        Assert-That (![IO.File]::Exists($downloaded)) 'Stale cache entry survived pruning'
    } finally { $downloadClient.Dispose(); $downloadClient=$realClient }
    $bytes=[Text.Encoding]::ASCII.GetBytes('abc')
    $res=New-Object Net.Http.HttpResponseMessage
    $res.Content=New-Object Net.Http.ByteArrayContent(,$bytes)
    $outStream=New-Object IO.MemoryStream
    $cancel=New-Object Threading.CancellationTokenSource(5000)
    Copy-Bounded $res $outStream 3 $cancel
    Assert-That ($outStream.Length -eq 3) 'Incomplete transfer'
    Expect-Failure { Copy-Bounded $res $outStream 2 $cancel } 'exceeds'
    $res.Dispose(); $outStream.Dispose(); $cancel.Dispose()
    # The shared legacy vectors use the v0.5.1 permit format.
    $programs=Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/v051-programs.json')
    $cfg=@{app_id=1;creator='fixture';genesis_hash='test'}
    foreach ($entry in (Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/source-urls.json'))) {
        if ($entry.allowed) { Test-SourceList $entry.urls $rules.assets }
        else { Expect-Failure { Test-SourceList $entry.urls $rules.assets } 'whitelist' }
    }
    $vectors=Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/gates.json')
    $script:fixtureRound=10; $script:catchupTime=0; $script:blockAge=0
    $suspended=Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/suspended-account.json')
    $firstOffline=$false; $accountStatus='Online'
    $script:publicCalls=@(); $script:publicRound=10; $script:publicGenesis='test'; $script:unsupported=$false
    $fixtureBalance=500000
    $fixtureTime=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $contractPins=Read-JsonFile (Join-Path $root 'lib/contract-pins.json')
    function Get-WordBytes([uint64]$Word) { $b=[BitConverter]::GetBytes($Word); [Array]::Reverse($b); return ,$b }
    # A gate outside the legacy pins (format 2) stores the vectors' boxes in its own layouts, as tests/gates.sh
    # format_boxes does: a kind byte at 112 in the permit, flags, version and platform mask after the release
    # binding, and a flags byte and one platform mask per digest in the proposal. Tier boxes are already built so.
    function ConvertTo-FormatBoxes($Boxes,$Served) {
        $code=Get-ProgramDigest $Served.'approval-program'
        if (@($contractPins.PSObject.Properties | Where-Object { $_.Name -cne 'approval-program' -and $_.Value -ceq $code }).Count) { return ,@($Boxes) }
        return ,@(foreach ($box in @($Boxes)) {
            if ($null -eq $box) { continue }
            if ($box.app -ne 1 -or $box.layout -ceq 'tiers') { $box; continue }
            $name=[Convert]::FromBase64String($box.name); $value=[Convert]::FromBase64String($box.value)
            switch ($box.role) {
                'permit' { if ($value.Length -gt 112) { $value=[byte[]]($value[0..111]+@([byte]0)+$value[112..($value.Length-1)]) } }
                'release' { if ($value.Length -eq 64) { $value=[byte[]]($value+(New-Object byte[] 25)+(Get-WordBytes 1)) } }
                'proposal' {
                    $name=[byte[]]($name+@([byte]0)); $count=($value.Length-24)/32
                    for ($i=0;$i -lt $count;$i++) { $value=[byte[]]($value+(Get-WordBytes ([uint64]1 -shl $i))) }
                }
            }
            [pscustomobject]@{app=$box.app;role=$box.role;name=[Convert]::ToBase64String($name);value=[Convert]::ToBase64String($value)}
        })
    }
    function Get-AlgodJson([string]$Route,[switch]$Optional,[string]$PublicEndpoint) {
        $script:requests+=$Route
        $r=$script:fixtureRound; $age=$script:blockAge; $catchup=$script:catchupTime; $g='test'; $stopped=$script:unsupported
        if ($PublicEndpoint) {
            $script:publicCalls+="$PublicEndpoint$Route"
            if ($firstOffline -and $PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[0]) { throw 'first endpoint unavailable' }
            $r=$script:publicRound; $g=$script:publicGenesis; $age=0; $catchup=0; $stopped=$false
            Assert-That ($Route -ne '/v2/participation') 'Remote participation inventory requested'
        }
        $hash='A'*52
        if ($PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[1]) {
            switch ($secondFault) {
                'offline' { throw 'second endpoint unavailable' }
                'round' { $r++ }
                'hash' { $hash='B'*52 }

            }
        }
        $view=$vector
        if ($secondView -and $PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[1]) { $view=$secondView }
        if ($Route -like '/v2/blocks/*/hash') { return @{blockHash=$hash} }
        # The releases listing: every box of the gate with a name prefix, at a pinned round, in two pages.
        if ($Route -cmatch '^/v2/applications/1/boxes\?include=values&limit=1000&round=([0-9]+)&prefix=b64:([^&]+)(&next=(.+))?$') {
            Assert-That (!$PublicEndpoint -and [uint64]$Matches[1] -eq $r) 'Box listing off the local node or round'
            $prefix=[Convert]::FromBase64String([uri]::UnescapeDataString($Matches[2])); $page=[int]($null -ne $Matches[4])
            $converted=ConvertTo-FormatBoxes $view.boxes $programs
            $listed=@($converted | Where-Object { $_.app -eq 1 -and [Convert]::FromBase64String($_.name)[0] -eq $prefix[0] })
            $half=[int][Math]::Ceiling($listed.Count/2)
            $result=@{round=$r;boxes=@($listed | Select-Object -Skip ($page*$half) -First $half | ForEach-Object { @{name=$_.name;value=$_.value} })}
            if (!$page -and $listed.Count -gt 1) { $result.'next-token'='page two' }
            return $result
        }
        if ($Route -cmatch '^/v2/applications/([0-9]+)/box\?name=b64:(.+)$') {
            $id=[int]$Matches[1]
            $name=[uri]::UnescapeDataString($Matches[2])
            $boxes=$view.boxes
            if ($PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[1] -and $secondFault -in 'expiry','revoked') { $boxes=$view.faultBoxes.$secondFault }
            $served=$programs
            if ($secondPrograms -and $PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[1]) { $served=$secondPrograms }
            $boxes=ConvertTo-FormatBoxes $boxes $served
            $script:boxRequests+=$name
            $entry=@($boxes | Where-Object { $_.app -eq $id -and $_.name -ceq $name })[0]
            if ($entry) { return @{round=$r;name=$name;value=$entry.value} }
            return $null
        }
        switch -Wildcard ($Route) {
            '/v2/ledger/supply' { return @{current_round=$r;'online-stake'=1000000000} }
            '/versions' {return @{genesis_hash_b64=$g;build=@{major=5;minor=1;build_number=1;channel='stable'}}}
            '/v2/status' {return @{'stopped-at-unsupported-round'=$stopped;'last-round'=$r;'catchup-time'=$catchup;'time-since-last-round'=10}}
            '/v2/blocks/*' {return @{block=@{rnd=$r;ts=$fixtureTime-$age}}}
            '/v2/applications/1' {
                $served=$programs
                if ($secondPrograms -and $PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[1]) { $served=$secondPrograms }
                return @{id=1;params=@{creator='fixture';'approval-program'=$served.'approval-program';'clear-state-program'=$served.'clear-state-program';'global-state'=$view.approved}}
            }
            '/v2/applications/2' {
                $registryPrograms=$vectors.upgrades.registry_programs
                if ($view.registry_programs) { $registryPrograms=$view.registry_programs }
                return @{id=2;params=@{'approval-program'=$registryPrograms.'approval-program';'clear-state-program'=$registryPrograms.'clear-state-program';'global-state'=$view.registry}}
            }
            '/v2/participation' { return ,$vector.keys }
            '/v2/accounts/*' {
                $addr=$Route.Split('/')[3].Split('?')[0]
                Assert-That (!$PublicEndpoint -or $Route -ceq "/v2/accounts/${addr}?exclude=all") 'Unsupported public subresource'
                $info=@{address=$addr;round=$r;amount=$fixtureBalance;status=$accountStatus}
                if ($view.accounts.$addr) { $info.participation=$view.registration }
                if ($view.accountStatus) { $info.status=$view.accountStatus }
                if ($accountStatus -eq 'Offline' -and $view.accounts.$addr) {
                    foreach ($field in $suspended.PSObject.Properties) { $info[$field.Name]=$field.Value }
                }
                if ($PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[1]) {
                    switch ($secondFault) {
                        'future' { $info.round++ }
                        'partial' { $info.Remove('address') }
                    }
                }
                return $info
            }
            default {throw $Route}
        }
    }
    . (Join-Path $root 'lib/discovery.ps1')
    $script:requests=@(); $secondPrograms=$null
    # Replace, add or (with a null value) remove global-state entries.
    function Set-StateEntries($Entries,$Patch) {
        $list=@($Entries | Where-Object { $null -ne $_ })
        if ($Patch) {
            foreach ($p in @($Patch.PSObject.Properties)) {
                $list=@($list | Where-Object { $_.key -cne $p.Name })
                if ($null -ne $p.Value) { $list+=[pscustomobject]@{key=$p.Name;value=$p.Value} }
            }
        }
        return ,$list
    }
    # The shared upgradable gate fixture defaults to format 2 and is bound to its registry.
    function Add-FollowChain($Vector,$Case) {
        $Vector.approved=Set-StateEntries (Set-StateEntries $Vector.approved $vectors.upgrades.state) $Case.state
        $Vector | Add-Member -Force -NotePropertyName registry -NotePropertyValue (Set-StateEntries (Set-StateEntries @() $vectors.upgrades.registry) $Case.registry)
    }
    $Action='preview'
    $vector=$vectors.base
    Assert-That ((Get-DiscoveryAccounts).active) 'Registered online key must be active in discovery'
    $accountStatus='Offline'
    Assert-That (!(Get-DiscoveryAccounts).active) 'Offline account must be inactive in discovery'
    $accountStatus='Online'
    $script:blockAge=300
    Assert-That ((Get-DiscoveryAccounts).unknown) 'Stale participation must be unknown in discovery'
    $script:blockAge=0
    & {
        $Action='scheduler-preflight'
        $vector=$vectors.base | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $addr=$vector.keys[0].address
        $grant=($vector.boxes | Where-Object role -eq 'grant')
        $cfg.delegation_grants=@(ConvertTo-Hex ([Convert]::FromBase64String($grant.name)))
        $vector.boxes=@($grant)
        $gate=Get-Decision
        Assert-That ($gate.enrolled.Count -eq 1 -and !$gate.target) 'Live scoped grant before booking was missed'
        $cfg.mainnet_recovery=$true
        $script:blockAge=300
        try { Expect-Failure { Get-Decision } 'Authorization requires a synced local node' }
        finally { $script:blockAge=0; $cfg.mainnet_recovery=$false }
        $vector.accounts=@{}
        Assert-That (!(Get-Decision).enrolled.Count) 'Missing participation registration accepted'
        $cfg.Remove('delegation_grants')
    }
    # The live v0.5.2 program keeps the calendar format under its legacy pin.
    foreach ($fixture in 'programs.json','v052-programs.json') { & {
        $programs=Read-JsonFile (Join-Path $PSScriptRoot "fixtures/$fixture")
        $vector=$vectors.base | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        Add-FollowChain $vector
        $permit=$vector.boxes | Where-Object role -eq 'permit'
        $data=[Convert]::FromBase64String($permit.value)
        $start=$fixtureTime-($fixtureTime%3600)+3600
        $offset=144
        foreach ($word in $start,($start+300),1000500) {
            $bytes=[BitConverter]::GetBytes([Net.IPAddress]::HostToNetworkOrder([long]$word))
            [Array]::Copy($bytes,0,$data,$offset,8)
            $offset+=8
        }
        $permit.value=[Convert]::ToBase64String($data)
        $fixtureBalance=499999
        Assert-That ((Get-Decision).target -ceq ('0'*64)) "Small validator one microAlgo below threshold was skipped ($fixture)"
        $fixtureBalance=500000
        Assert-That (!(Get-Decision).target) "Small validator at the exclusive threshold was accepted ($fixture)"
    } }
    # The current program installs only a binary listed in the proposal for the manifest version.
    $legacyProposalName=($vectors.base.boxes | Where-Object role -eq 'proposal').name
    # A format 2 gate reads the proposal of flags 0.
    $proposalName=[Convert]::ToBase64String([byte[]]([Convert]::FromBase64String($legacyProposalName)+@([byte]0)))
    foreach ($case in $vectors.proposals.cases) { & {
        $programs=Read-JsonFile (Join-Path $PSScriptRoot "fixtures/$($case.programs)")
        $vector=$vectors.base | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        Add-FollowChain $vector
        ($vector.boxes | Where-Object role -eq 'permit').value=$vectors.proposals.permit
        if ($case.PSObject.Properties.Name -ccontains 'proposal') {
            if ($null -eq $case.proposal) { $vector.boxes=@($vector.boxes | Where-Object role -ne 'proposal') }
            else { ($vector.boxes | Where-Object role -eq 'proposal').value=$case.proposal }
        }
        foreach ($stalled in $false,$true) {
            $script:unsupported=$stalled; $cfg.mainnet_recovery=$stalled
            $script:fixtureRound=if ($stalled) {5} else {10}
            $script:boxRequests=@()
            $gate=Get-Decision
            Assert-That ($gate.target -ceq ('0'*64)) "Proposal case $($case.name) lost the target"
            switch ($case.expect) {
                'pass' { Test-ReleaseProposal $gate $case.version }
                'error' { Expect-Failure { Test-ReleaseProposal $gate $case.version } "\A$([regex]::Escape($case.error))\z" }
                default { throw "Unknown proposal case $($case.name)" }
            }
            $read=$script:boxRequests -ccontains $proposalName
            if ($case.programs -ceq 'programs.json') { Assert-That $read "Current program skipped the proposal box ($($case.name))" }
            else { Assert-That (!$read -and $script:boxRequests -cnotcontains $legacyProposalName) "Older program read a proposal box ($($case.name))" }
        }
        # Both recovery endpoints must agree on the proposal.
        if ($case.name -ceq 'listed') {
            $script:unsupported=$true; $cfg.mainnet_recovery=$true; $script:fixtureRound=5
            $secondView=$vector | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            ($secondView.boxes | Where-Object role -eq 'proposal').value=($vectors.proposals.cases | Where-Object name -ceq 'listed_after_other_binary').proposal
            Expect-Failure { Get-Decision } 'disagree on validator authorization'
        }
    } }
    $script:unsupported=$false; $script:fixtureRound=10; $cfg.mainnet_recovery=$false; $secondView=$null
    Assert-That (@($vectors.proposals.cases).Count -ge 12) 'Missing proposal cases'
    # Run Invoke-Update from updater.ps1 in check mode against a gate on the current program.
    # Only the node probes are replaced; the base proposal names 5.1.2 and the zero digest.
    $updaterPath=Join-Path $root 'updater.ps1'
    $updaterText=[IO.File]::ReadAllText($updaterPath)
    if ($env:OS -ne 'Windows_NT') {
        # Off Windows, accept the POSIX test paths in place of drive-letter paths.
        $drivePaths="`$p -match '^[A-Z]:[\\/]' -and [IO.Path]::GetFullPath(`$p).TrimEnd('\') -eq `$p.TrimEnd('\')"
        Assert-That ($updaterText.Contains($drivePaths)) 'Updater path check changed'
        $updaterText=$updaterText.Replace($drivePaths,'$true')
    }
    $updaterAst=[Management.Automation.Language.Parser]::ParseInput($updaterText,$updaterPath,[ref]$null,[ref]$null)
    $updaterFunctions=@($updaterAst.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -cin 'Write-Step','Write-Result','Show-Upgrades','Invoke-Update'},$false))
    Assert-That ($updaterFunctions.Count -eq 4) 'Missing updater functions'
    $updateArch=switch ($env:PROCESSOR_ARCHITECTURE) { 'ARM64' {'arm64'} default {'amd64'} }
    $setArch=!$env:PROCESSOR_ARCHITECTURE
    if ($setArch) { $env:PROCESSOR_ARCHITECTURE='AMD64' }
    try {
        foreach ($release in @(@{version='5.1.3';error='release proposal mismatch'},@{version='5.1.2';error='Invalid source URL list'})) { & {
            $node=Join-Path $tmp ('proposal-'+$release.version)
            $profilePath=Join-Path $node 'node.json'
            $binDir=Join-Path $node 'bin'; $stateDir=Join-Path $node 'state'; $cacheDir=Join-Path $stateDir 'cache'
            $null=[IO.Directory]::CreateDirectory($binDir); $null=[IO.Directory]::CreateDirectory($cacheDir)
            $binary=Join-Path $binDir 'algod.exe'
            [IO.File]::WriteAllText($binary,'installed daemon')
            $installed=Get-Sha $binary
            $manifestFile=Join-Path $node 'manifest.json'
            $artifacts=@{}; $artifacts["windows-$updateArch-func"]=@{version=$release.version;channel='stable';algod_sha256=('0'*64);sha256=('1'*64)}
            [IO.File]::WriteAllText($manifestFile,(@{schema=1;artifacts=$artifacts} | ConvertTo-Json -Depth 5))
            $digest=Get-Sha $manifestFile
            Copy-Item -LiteralPath $manifestFile -Destination (Join-Path $cacheDir $digest)
            $digestBytes=[byte[]](0..31 | ForEach-Object { [Convert]::ToByte($digest.Substring(2*$_,2),16) })
            $binding=[byte[]]((New-Object byte[] 32)+$digestBytes)
            $record=[Convert]::FromBase64String($vectors.proposals.permit)
            $vector=$vectors.base | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            # The check prints every pending decision of a followed gate.
            Add-FollowChain $vector ($vectors.upgrades.cases | Where-Object name -ceq 'pending_all')
            ($vector.boxes | Where-Object role -eq 'permit').value=[Convert]::ToBase64String([byte[]]((New-Object byte[] 32)+$binding+$record[96..($record.Length-1)]))
            ($vector.boxes | Where-Object role -eq 'release').value=[Convert]::ToBase64String($binding)
            ($vector.boxes | Where-Object role -eq 'proposal').name=[Convert]::ToBase64String([byte[]](@([byte]0x70)+$digestBytes))
            $programs=Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/programs.json')
            $cfg.mainnet_recovery=$false
            $decided=Get-Decision
            Assert-That ($decided.target -ceq ('0'*64) -and $decided.binding -ceq (('0'*64)+$digest) -and $decided.proposal -cne '-') 'Proposal gate fixture failed'
            Write-AtomicJson $profilePath @{adapter='func';controller='windows';creator=('A'*58);app_id=1;genesis_hash=('A'*43+'=')
                data_dir=(Join-Path $node 'data');binary_dir=$binDir;state_dir=$stateDir;token_file=(Join-Path (Join-Path $node 'data') 'algod.admin.token')
                manifest_mirrors=@('https://fixture.invalid')}
            . (Join-Path $root 'lib/upgrader-events.ps1')
            # The helpers keep their parameters; Invoke-Update keeps the updater's script root.
            foreach ($f in $updaterFunctions) {
                if ($f.Name -ceq 'Invoke-Update') { Set-Item -Path "function:$($f.Name)" -Value $f.Body.GetScriptBlock() }
                else { . ([ScriptBlock]::Create($f.Extent.Text)) }
            }
            function Open-UpdateLock([string]$State) { return [IO.File]::Open((Join-Path $State 'lock'),'OpenOrCreate','ReadWrite','None') }
            function Test-DockerDataDirectory { }
            function Test-Layout { }
            function Get-NodelyTelemetry { 'disabled' }
            function Get-InstallationIdentity { 'fixture' }
            function Get-Decision { $decided }
            function Show-Layout { }
            function Show-Decision { }
            $Config=$profilePath; $privileged=$false; $terminal=$false
            $DataDir=Join-Path $node 'data'
            $null=[IO.Directory]::CreateDirectory($DataDir)
            [IO.File]::WriteAllText((Join-Path $DataDir 'algod.net'),'127.0.0.1:7654')
            & {
                $Action='configure'; $HealthTimeout=86400
                $AppId=1; $Creator='A'*58; $GenesisHash='A'*43+'='; $Mirror=@('https://fixture.invalid')
                $priorRoot=$env:FUNC_DATA_DIR
                try {
                    $env:FUNC_DATA_DIR=$node
                    $profileJson=Invoke-Update | ConvertFrom-Json
                    Assert-That ($profileJson.health_timeout -eq 86400) 'Configure lost health_timeout'
                } finally { $env:FUNC_DATA_DIR=$priorRoot }
            }
            $Action='telemetry'; $Off=$true
            Set-NodelyTelemetry $DataDir 'anon'
            $null=Invoke-Update
            Assert-That ((Read-JsonFile (Join-Path $DataDir 'logging.config')).Enable -eq $false) 'Telemetry -Off failed'
            $Off=$false
            $Action='preview'
            $originalProposal=$decided.proposal
            foreach ($variant in 'missing','target_not_listed','original') {
                $decided.proposal=switch ($variant) {
                    'missing' { '' }
                    'target_not_listed' { $originalProposal.Substring(0,48)+('f'*64)+$originalProposal.Substring(112) }
                    'original' { $originalProposal }
                }
                $message=''
                try { $preview=@(Invoke-Update) } catch { $message=$_.Exception.Message }
                if ($variant -eq 'original' -and $release.version -eq '5.1.2') {
                    Assert-That (!$message -and ($preview -match 'Planned actions')) "Valid preview failed: $message"
                } else {
                    Assert-That ($message -ceq 'release proposal mismatch') "Preview $variant $($release.version): $message"
                }
            }
            $Action='check'
            $message=''
            $printed=[Collections.Generic.List[string]]::new()
            try { Invoke-Update 2>$null | ForEach-Object { $printed.Add([string]$_) } } catch { $message=$_.Exception.Message }
            Assert-That ($message -ceq $release.error) "Invoke-Update $($release.version): $message"
            $pendingLines=@(($vectors.upgrades.cases | Where-Object name -ceq 'pending_all').lines)
            Assert-That ((@($printed | Where-Object { $pendingLines -ccontains $_ }) -join "`n") -ceq ($pendingLines -join "`n")) "Invoke-Update $($release.version) printed: $($printed -join ' | ')"
            Assert-That ((Get-Sha $binary) -ceq $installed -and !(Test-Path -LiteralPath (Join-Path $stateDir 'work')) -and !(Test-Path -LiteralPath (Join-Path $stateDir 'transaction.json'))) "Invoke-Update $($release.version) changed the installation"
            Assert-That (@(Get-ChildItem -LiteralPath $cacheDir).Count -eq 1) "Invoke-Update $($release.version) downloaded a release"
            # The same pass under apply sends one UpgradePending event per decision and lists them in the poll status.
            $Action='apply'
            $events=[Collections.Generic.List[string]]::new()
            function Get-UpdaterEventsNetwork { 'testnet-v1.0' }
            function Get-UpdaterBuild { @{tag='fixture';git_hash=('a'*40)} }
            function Send-DueHeartbeat { }
            function Get-NodelyTelemetry { 'Nodely enabled (anon)' }
            function Send-UpgradeEvent([string]$Phase,[string]$Code) { $events.Add("$Phase $Code $reportTarget"); return $true }
            $message=''
            try { $null=Invoke-Update 2>$null } catch { $message=$_.Exception.Message }
            Assert-That ($message -ceq $release.error) "Invoke-Update apply $($release.version): $message"
            $rows=@($decided.upgrades)
            $sent=@($events | Where-Object { $_ -clike 'UpgradePending *' })
            $wanted=@(foreach ($row in $rows) { $kind,$program,$null=$row -split "`t"; "UpgradePending $kind $program" })
            Assert-That ($rows.Count -eq 3 -and ($sent -join "`n") -ceq ($wanted -join "`n")) "Invoke-Update apply $($release.version) sent: $($events -join ' | ')"
            $poll=Read-JsonFile (Join-Path $stateDir 'last-poll.json')
            $listed=@($poll.pending_upgrades | ForEach-Object { "$($_.kind)`t$($_.program)`t$($_.ready)" })
            Assert-That ($poll.outcome -ceq 'failed' -and ($listed -join "`n") -ceq ($rows -join "`n")) "Invoke-Update apply $($release.version) poll status: $($listed -join ' | ')"
            $Action='check'
        } }
    } finally { if ($setArch) { Remove-Item Env:PROCESSOR_ARCHITECTURE } }
    'Release proposal checks passed'
    # Follow the chain: a gate outside the legacy pins is read by its interface
    # number ("format"), and its pending upgrade decisions are reported.
    function New-UpgradeVector($Case) {
        $v=$vectors.base | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        ($v.boxes | Where-Object role -eq 'permit').value=$vectors.proposals.permit
        Add-FollowChain $v $Case
        return $v
    }
    # The Windows client keeps its own wording for the shared error cases.
    function Get-WindowsError([string]$Text) {
        if ($Text -ceq 'unrecognized contract') { return 'Unrecognized application code' }
        return $Text.Substring(0,1).ToUpperInvariant()+$Text.Substring(1)
    }
    foreach ($case in $vectors.upgrades.cases) { & {
        $programs=$vectors.upgrades.programs
        if ($case.programs) { $programs=Read-JsonFile (Join-Path $PSScriptRoot "fixtures/$($case.programs)") }
        $vector=New-UpgradeVector $case
        foreach ($stalled in $false,$true) {
            $script:unsupported=$stalled; $cfg.mainnet_recovery=$stalled
            $script:fixtureRound=if ($stalled) {5} else {10}
            $script:requests=@(); $script:boxRequests=@()
            switch ($case.expect) {
                'pass' {
                    $gate=Get-Decision
                    Assert-That ($gate.target -ceq ('0'*64)) "Upgrade case $($case.name) lost the target"
                    Test-ReleaseProposal $gate
                    $lines=@(Format-UpgradeLines $gate.upgrades)
                    Assert-That (($lines -join "`n") -ceq (@($case.lines) -join "`n")) "Upgrade case $($case.name) printed: $($lines -join ' | ')"
                    if (!$stalled) {
                        Assert-That (($gate.gateFormat -ge 3) -eq $case.calendar -and $gate.proposals -eq $case.proposals) "Upgrade case $($case.name) modes: $($gate.gateFormat) $($gate.proposals)"
                    }
                    $registryRead=@($script:requests | Where-Object { $_ -ceq '/v2/applications/2' }).Count -gt 0
                    if ($case.proposals) {
                        Assert-That ($script:boxRequests -ccontains $proposalName) "Upgrade case $($case.name) skipped the proposal box"
                        Assert-That $registryRead "Upgrade case $($case.name) skipped the registry binding"
                    } else { Assert-That (!$registryRead) "Legacy case $($case.name) read the registry" }
                }
                'error' {
                    Expect-Failure { Get-Decision } "\A$([regex]::Escape((Get-WindowsError $case.error)))\z"
                    # An unknown interface stops before any other gate or account state is read.
                    if ($case.error -ceq 'unrecognized contract') {
                        Assert-That (!@($script:requests | Where-Object { $_ -cmatch '^/v2/accounts/|/box|^/v2/applications/2$' }).Count) "Upgrade case $($case.name) read state after an unknown interface"
                    }
                }
                default { throw "Unknown upgrade case $($case.name)" }
            }
        }
    } }
    Assert-That (@($vectors.upgrades.cases).Count -ge 19) 'Missing upgrade cases'
    $script:unsupported=$false; $script:fixtureRound=10; $cfg.mainnet_recovery=$false
    # Both recovery endpoints must report the same program and the same pending decisions.
    & {
        $programs=$vectors.upgrades.programs
        $vector=New-UpgradeVector $null
        $script:unsupported=$true; $cfg.mainnet_recovery=$true; $script:fixtureRound=5
        $secondPrograms=$vectors.upgrades.changed_programs
        Expect-Failure { Get-Decision } '\AMainnet recovery endpoints disagree on the gate program at round 10\z'
        $secondPrograms=$null
        $secondView=New-UpgradeVector ($vectors.upgrades.cases | Where-Object name -ceq 'pending_gate')
        Expect-Failure { Get-Decision } '\AMainnet recovery endpoints disagree on pending upgrades at round 10\z'
        $secondView=$null
        Assert-That ((Get-Decision).program -ceq "$(Get-ProgramDigest $programs.'approval-program') 2 $(Get-ProgramDigest $vectors.upgrades.registry_programs.'approval-program') 1") 'Agreeing recovery endpoints refused'
    }
    $script:unsupported=$false; $script:fixtureRound=10; $cfg.mainnet_recovery=$false
    # The program seen at the first decision must hold for every staging re-read.
    & {
        $programs=$vectors.upgrades.programs
        $vector=New-UpgradeVector $null
        $staged=Get-Decision
        Assert-That ($staged.target -ceq ('0'*64)) 'Staging fixture lost the target'
        $null=Wait-StagedBooking $staged
        # A registry upgrade between the first decision and the stop also ends the pass.
        $vector | Add-Member -Force -NotePropertyName registry_programs -NotePropertyValue $vectors.upgrades.changed_registry_programs
        Expect-Failure { Wait-StagedBooking $staged } '\AGate program changed during this pass; the next pass starts fresh\z'
        $vector.PSObject.Properties.Remove('registry_programs')
        $null=Wait-StagedBooking $staged
        $programs=$vectors.upgrades.changed_programs
        Expect-Failure { Wait-StagedBooking $staged } '\AGate program changed during this pass; the next pass starts fresh\z'
    }
    'PASS Follow-the-chain gate checks'
    # Release tiers on format 2 and 3 gates: the cases of tests/fixtures/gates.json "tiers", built as tests/gates.sh
    # tier_case builds them: permit kinds 0-3, the 97-byte release record, the early record and the level record.
    function ConvertTo-Bytes([string]$Byte,[int]$Count=32) { return ,(ConvertFrom-Hex ($Byte*$Count)) }
    function Get-Field($Object,[string]$Name,$Default) {
        if ($null -ne $Object -and $Object.PSObject.Properties.Name -ccontains $Name) { return $Object.$Name }
        return $Default
    }
    function New-TierVector($Case) {
        $v=$vectors.base | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $manifest=ConvertFrom-Hex $vectors.tiers.manifest
        $version=[byte[]]((Get-WordBytes 5)+(Get-WordBytes 1)+(Get-WordBytes 2))
        $permit=$v.boxes | Where-Object role -eq 'permit'
        $grant=$v.boxes | Where-Object role -eq 'grant'
        $legacy=[Convert]::FromBase64String($vectors.proposals.permit)
        if ($Case.immediate) {
            $start=[uint64]4102444799
            $legacy=[byte[]]($legacy[0..143]+(Get-WordBytes $start)+(Get-WordBytes ($start+$Case.immediate))+(Get-WordBytes 1000000)+$legacy[168..($legacy.Length-1)])
        }
        # grant_expiry: the expiry round of the grant; grant_revoked: the grant is no longer active.
        $expiry=Get-Field $Case 'grant_expiry' $null
        if ($null -ne $expiry -or (Get-Field $Case 'grant_revoked' $false)) {
            $record=[Convert]::FromBase64String($grant.value)
            if ($null -ne $expiry) { [Array]::Copy((Get-WordBytes ([uint64]$expiry)),0,$record,96,8) }
            if (Get-Field $Case 'grant_revoked' $false) { $record[104]=0 }
            $grant=[pscustomobject]@{app=$grant.app;role='grant';name=$grant.name;value=[Convert]::ToBase64String($record)}
        }
        # permit_cycle: the cycle stored in the permit (by default the gate's cycle 0).
        $permitCycle=Get-Field $Case 'permit_cycle' $null
        if ($null -ne $permitCycle) { $legacy=[byte[]]($legacy[0..103]+(Get-WordBytes ([uint64]$permitCycle))+$legacy[112..($legacy.Length-1)]) }
        $list=[Collections.Generic.List[object]]::new()
        $list.Add($grant)
        function Add-TierBox([byte[]]$Name,[byte[]]$Value) {
            $list.Add([pscustomobject]@{app=1;layout='tiers';name=[Convert]::ToBase64String($Name);value=[Convert]::ToBase64String($Value)})
        }
        $release=Get-Field $Case 'release' $null; $early=Get-Field $Case 'early' $null
        $flags=if ($release) { $release.flags } else { Get-Field $early 'flags' 0 }
        $zero=New-Object byte[] 32
        if ($Case.kind -eq 1) {
            $id=$zero; if (Get-Field $Case 'binding_id' $null) { $id=ConvertTo-Bytes $Case.binding_id }
            $binding=[byte[]]($id+$manifest)
        } else { $binding=[byte[]]((ConvertTo-Bytes '22')+$manifest) }
        $key=[Convert]::FromBase64String($permit.name)
        # window: the booking's start and end (an ended one, for example).
        $window=Get-Field $Case 'window' $null
        if ($window) { $legacy=[byte[]]($legacy[0..143]+(Get-WordBytes ([uint64]$window[0]))+(Get-WordBytes ([uint64]$window[1]))+$legacy[160..($legacy.Length-1)]) }
        # no_permit: the validator has no booking box; extra_grant: a second live grant (same record) under another ID.
        if (!(Get-Field $Case 'no_permit' $false)) {
            Add-TierBox $key ([byte[]]($legacy[0..31]+$binding+$legacy[96..111]+@([byte]$Case.kind)+$legacy[112..($legacy.Length-1)]))
        }
        if (Get-Field $Case 'receipt' $false) { Add-TierBox ([byte[]](@([byte]0x62)+$key)) (New-Object byte[] 16) }
        $extra=Get-Field $Case 'extra_grant' $null
        if ($extra) { $list.Add([pscustomobject]@{app=$grant.app;role='grant';name=[Convert]::ToBase64String((ConvertTo-Bytes $extra));value=$grant.value}) }
        if ($release) {
            Add-TierBox ([byte[]](@([byte]0x74)+$zero)) ([byte[]]((ConvertTo-Bytes (Get-Field $release 'id' '22'))+(ConvertTo-Bytes (Get-Field $release 'manifest' '11'))+@([byte]$release.flags)+$version+(Get-WordBytes ([uint64](Get-Field $release 'mask' 16)))))
        }
        if ($early) {
            # early.target: the digest the early record is stored under (by default the base case's all-zero target).
            $earlyTarget=Get-Field $early 'target' $null
            Add-TierBox ([byte[]](@([byte]0x65)+$(if ($earlyTarget) { ConvertFrom-Hex $earlyTarget } else { $zero }))) ([byte[]]((ConvertTo-Bytes (Get-Field $early 'manifest' '11'))+
                @([byte](Get-Field $early 'flags' 0),[byte]$early.vouch,[byte](Get-Field $early 'marks' 0))+(Get-WordBytes (Get-Field $early 'gen' 1))))
        }
        Add-TierBox ([byte[]](@([byte]0x70)+$manifest+@([byte](Get-Field $Case 'proposal_flags' $flags)))) ([byte[]]($version+$zero+(Get-WordBytes 16)))
        # level: level, platform, declined, last_id, last_version, last_cycle; $null (given) removes the level record.
        $level=Get-Field $Case 'level' ([pscustomobject]@{})
        if ($null -ne $level) {
            $declinedBytes=New-Object byte[] 32; if (Get-Field $level 'declined' $null) { $declinedBytes=ConvertTo-Bytes $level.declined }
            $lastId=New-Object byte[] 32; if (Get-Field $level 'last_id' $null) { $lastId=ConvertTo-Bytes $level.last_id }
            $lastVersion=[byte[]]@(); foreach ($w in @(Get-Field $level 'last_version' @(0,0,0))) { $lastVersion+=Get-WordBytes ([uint64]$w) }
            Add-TierBox ([byte[]](@([byte]0x6c)+$key)) ([byte[]](@([byte](Get-Field $level 'level' 2),[byte](Get-Field $level 'platform' 4))+$declinedBytes+$lastId+$lastVersion+
                (Get-WordBytes ([uint64](Get-Field $level 'last_cycle' 0)))+@([byte](Get-Field $level 'history' 0))+[Convert]::FromBase64String($grant.name)))
        }
        $globals=@{'ZWFybHk='=1;'YXR0ZXN0ZXJz'=1}
        $set=Get-Field $Case 'globals' $null
        if ($set) { foreach ($p in $set.PSObject.Properties) { $globals[@{early='ZWFybHk=';attesters='YXR0ZXN0ZXJz'}[$p.Name]]=$p.Value } }
        $approved=@($v.approved | Where-Object { $_.key -cne 'Y3ljbGU=' }) + @([pscustomobject]@{key='Y3ljbGU=';value=[pscustomobject]@{type=2;uint=(Get-Field $Case 'cycle' 0)}})
        foreach ($k in $globals.Keys) { $approved+=[pscustomobject]@{key=$k;value=[pscustomobject]@{type=2;uint=$globals[$k]}} }
        $v.approved=$approved
        $v.boxes=$list.ToArray()
        Add-FollowChain $v
        if ($Case.format) { ($v.approved | Where-Object key -ceq 'Zm9ybWF0').value.uint=$Case.format }
        return $v
    }
    # Run a block with the console's error stream captured: the decision prints its skip reasons there.
    function Invoke-Captured([scriptblock]$Block) {
        $writer=New-Object IO.StringWriter; $saved=[Console]::Error
        [Console]::SetError($writer)
        $result=$null; $failure=''
        try { try { $result=& $Block } catch { $failure=$_.Exception.Message } } finally { [Console]::SetError($saved) }
        return @{result=$result;failure=$failure;stderr=$writer.ToString()}
    }
    foreach ($case in $vectors.tiers.cases) { & {
        $programs=$vectors.upgrades.programs
        $vector=New-TierVector $case
        if ($case.balance) { $fixtureBalance=$case.balance }
        foreach ($stalled in $false,$true) {
            $script:unsupported=$stalled; $cfg.mainnet_recovery=$stalled
            $script:fixtureRound=if ($stalled) {5} else {10}
            $run=Invoke-Captured { $g=Get-Decision; if ($g.target) { Test-ReleaseProposal $g '5.1.2' }; $g }
            $g=$run.result
            $flags=Get-Field (Get-Field $case 'release' (Get-Field $case 'early' $null)) 'flags' 0
            switch ($case.expect) {
                'target' { Assert-That (!$run.failure -and $g.target -ceq ('0'*64) -and $g.kind -eq $case.kind -and $g.flags -eq $flags -and $g.level.Substring(0,2) -ceq '02') "Tier case $($case.name) refused: $($run.failure) $($run.stderr)" }
                'closed' { Assert-That (!$run.failure -and !$g.target) "Tier case $($case.name) accepted: $($run.failure)" }
                'error' { Assert-That ($run.failure -ceq (Get-WindowsError $case.message)) "Tier case $($case.name): $($run.failure)" }
                default { throw "Unknown tier case $($case.name)" }
            }
            $message=Get-Field $case 'message' ''
            if ($message -and $case.expect -cne 'error') { Assert-That ($run.stderr.Contains($message)) "Tier case $($case.name): expected '$message', got: $($run.stderr)" }
            if (Get-Field $case 'silent' $false) { Assert-That (!$run.stderr.Contains('Booking skipped')) "Tier case $($case.name): $($run.stderr)" }
        }
    } }
    $script:unsupported=$false; $script:fixtureRound=10; $cfg.mainnet_recovery=$false
    # Both recovery endpoints must agree on the early record and on the level record.
    & {
        $programs=$vectors.upgrades.programs
        $script:unsupported=$true; $cfg.mainnet_recovery=$true; $script:fixtureRound=5
        $vector=New-TierVector ([pscustomobject]@{kind=1;early=[pscustomobject]@{vouch=1}})
        $secondView=New-TierVector ([pscustomobject]@{kind=1;early=[pscustomobject]@{vouch=3}})
        $run=Invoke-Captured { Expect-Failure { Get-Decision } '\AMainnet recovery endpoints disagree on validator authorization at round 10\z' }
        Assert-That (!$run.failure) $run.failure
        $secondView=New-TierVector ([pscustomobject]@{kind=1;early=[pscustomobject]@{vouch=1}})
        $secondView.boxes=@($secondView.boxes | Where-Object { !$_.name.StartsWith('bG') })
        $run=Invoke-Captured { Expect-Failure { Get-Decision } '\AMainnet recovery endpoints disagree on the level record at round 10\z' }
        Assert-That (!$run.failure) $run.failure
    }
    $script:unsupported=$false; $script:fixtureRound=10; $cfg.mainnet_recovery=$false
    "Release tier checks passed: $(@($vectors.tiers.cases | ForEach-Object { $_.name }) -join ', ')"
    'PASS (7.3) B086 Windows "Yes, same as other platforms": a kind 1 permit is accepted on an open early record and refused when the record is blocked'
    # Status lines: booking kind and flags, the automatic level (void when its grants are not the configured ones)
    # and that binary-only releases cannot be verified on Windows.
    & {
        $programs=$vectors.upgrades.programs
        $grant=ConvertTo-Hex ([Convert]::FromBase64String(($vectors.base.boxes | Where-Object role -eq 'grant').name))
        # The grants outlive the gate's floor of 34000 rounds unless a case sets grant_expiry.
        function Get-StatusLines($Case,[string]$Grant) {
            if ($null -eq $Case.PSObject.Properties['grant_expiry']) { $Case | Add-Member -NotePropertyName grant_expiry -NotePropertyValue 100000 }
            $vector=New-TierVector $Case; $cfg.delegation_grants=@($Grant)
            try { return ,@(Format-TierLines (Invoke-Captured { Get-Decision }).result) } finally { $cfg.Remove('delegation_grants') }
        }
        $dot=[char]0xB7; $unverifiable="Binary-only releases: not verifiable here ($BinaryOnlyProblem)"
        foreach ($row in @(
            @(@{kind=1;early=@{vouch=1}},$grant,"Booking     early (1 of 1 vouches) $dot flags none",'Automatic upgrades: no-consensus'),
            @(@{kind=2;release=@{flags=5}},('0'*63+'7'),"Booking     binary-only, acknowledged $dot flags critical,binary-only",'Automatic upgrades: level void: run set-level'),
            @(@{kind=3;release=@{flags=1}},$grant,"Booking     automatic $dot flags critical",'Automatic upgrades: no-consensus'),
            @(@{kind=1;release=@{flags=3};early=@{vouch=1;marks=1}},$grant,"Booking     early, approved by the majority $dot flags critical,consensus",'Automatic upgrades: no-consensus'))) {
            $case=$row[0] | ConvertTo-Json -Depth 4 | ConvertFrom-Json
            $lines=Get-StatusLines $case $row[1]
            Assert-That (($lines -join "`n") -ceq (@($row[2],$row[3],$unverifiable) -join "`n")) "Status lines: $($lines -join ' | ')"
        }
        # The level record and the declined binary are shown without any booking; a node with neither is manual.
        $lines=Get-StatusLines ('{"kind":0,"no_permit":true,"release":{"flags":0},"level":{"level":1,"declined":"33"}}' | ConvertFrom-Json) $grant
        Assert-That (($lines -join "`n") -ceq (@('Automatic upgrades: critical',"Declined binary: $('3'*64)",$unverifiable) -join "`n")) "Status without a booking: $($lines -join ' | ')"
        $lines=Get-StatusLines ('{"kind":0,"no_permit":true,"release":{"flags":0},"level":null}' | ConvertFrom-Json) $grant
        Assert-That (($lines -join "`n") -ceq (@('Automatic upgrades: manual',$unverifiable) -join "`n")) "Status without level or booking: $($lines -join ' | ')"
        # A blocked early booking cannot install, yet it holds the automatic slot until its window ends.
        $vector=New-TierVector ('{"kind":1,"early":{"vouch":1,"marks":1}}' | ConvertFrom-Json); $cfg.delegation_grants=@($grant)
        try { $run=Invoke-Captured { Get-Decision } } finally { $cfg.Remove('delegation_grants') }
        $lines=@(Format-TierLines $run.result)
        Assert-That ($lines.Count -eq 4 -and $lines[2] -cmatch '\AYour early booking cannot install and holds the automatic slot until the window end .* UTC; book the approved release with booking-request or cancel it\z' -and
            $run.stderr.Contains('Booking skipped: the early release is closed (blocked).')) "Held booking status: $($lines -join ' | ') $($run.stderr)"
        # A booking skipped for a stake above its booked share, or whose named grant was revoked, cannot install yet
        # holds the automatic slot all the same (bookAuto: 'manual booking pending'). As tests/gates.sh.
        $held='\AYour {0} booking cannot install and holds the automatic slot until the window end .* UTC; book the approved release with booking-request or cancel it\z'
        $fixtureBalance=200000000
        $vector=New-TierVector ('{"kind":0,"release":{"flags":1},"grant_expiry":100000,"level":{"level":1}}' | ConvertFrom-Json); $cfg.delegation_grants=@($grant)
        try { $run=Invoke-Captured { Get-Decision } } finally { $cfg.Remove('delegation_grants'); $fixtureBalance=500000 }
        $lines=@(Format-TierLines $run.result)
        Assert-That (!$run.result.target -and @($lines -cmatch ($held -f 'normal')).Count -eq 1 -and
            $run.stderr.Contains('Booking skipped: current stake exceeds the authorized share')) "Stake-skipped held status: $($lines -join ' | ') $($run.stderr)"
        $Action='apply'
        try {
            $vector=New-TierVector ('{"kind":2,"release":{"flags":5},"grant_revoked":true,"level":{"level":1}}' | ConvertFrom-Json)
            $lines=@(Format-TierLines (Invoke-Captured { Get-Decision }).result)
        } finally { $Action=$null }
        Assert-That (@($lines -cmatch ($held -f 'binary-only')).Count -eq 1) "Revoked-grant held status: $($lines -join ' | ')"
        # bookAuto's refusals for every release: a level set on another platform (windows-amd64-func is bit 14), and
        # grants that expire within 34000 rounds.
        $arch='amd64'
        try {
            $lines=Get-StatusLines ('{"kind":0,"no_permit":true,"release":{"flags":1},"level":{"level":1,"platform":14}}' | ConvertFrom-Json) $grant
            Assert-That (($lines -join "`n") -ceq (@('Automatic upgrades: critical',$unverifiable) -join "`n")) "Level without refusals: $($lines -join ' | ')"
            $lines=Get-StatusLines ('{"kind":0,"no_permit":true,"release":{"flags":1},"grant_expiry":34009,"level":{"level":1,"platform":5}}' | ConvertFrom-Json) $grant
            Assert-That (($lines -join "`n") -ceq (@('Automatic upgrades: critical',"Automatic upgrades: level set for platform bit 5, not this host's bit 14; run set-level here",
                "Automatic upgrades: refused, the level's grants expire before round 34010; renew them and run set-level",$unverifiable) -join "`n")) "Level refusals: $($lines -join ' | ')"
        } finally { Remove-Variable arch }
        # The poll status records the booking kind and the flags, and that the running build is not binary-only;
        # the telemetry events send none of them.
        . (Join-Path $root 'lib/upgrader-events.ps1')
        $state=Join-Path $tmp 'tier-poll'; $null=[IO.Directory]::CreateDirectory($state)
        $pollTime=1; $pollPhase='authorization'; $pollTarget=''; $pollUpgrades=@(); $journal=$null; $pollBooking='early'; $pollFlags=1
        $null=Write-PollStatus succeeded
        $poll=Read-JsonFile (Join-Path $state 'last-poll.json')
        Assert-That ($poll.booking -ceq 'early' -and $poll.flags -eq 1 -and $poll.running_binary_only -eq $false) "Poll status: $($poll | ConvertTo-Json -Compress)"
        foreach ($name in 'Send-UpgradeEvent','Get-UpdaterEnvironment','Send-DueHeartbeat','Send-UpgradePendingEvents') {
            Assert-That ((Get-Item "function:$name").Definition -cnotmatch 'booking|[Ff]lags|binary|pollBooking') "Telemetry gained a release tier field in $name"
        }
    }
    'PASS Release tier status lines, poll status and unchanged telemetry'
    # Requests the delegate signs (set-level, decline-release, booking-request) use the configured grants, with or
    # without a booking box; a scheduled poll (apply) checks the grants its booking names. As tests/gates.sh.
    & {
        $programs=$vectors.upgrades.programs
        $grant=ConvertTo-Hex ([Convert]::FromBase64String(($vectors.base.boxes | Where-Object role -eq 'grant').name))
        $other='0a'*32
        foreach ($Action in 'set-level','decline-release','booking-request','apply') {
            $cfg.delegation_grants=@($grant)
            $vector=New-TierVector ('{"kind":0,"no_permit":true,"release":{"flags":0},"level":null}' | ConvertFrom-Json)
            $g=(Invoke-Captured { Get-Decision }).result
            if ($Action -eq 'apply') { Assert-That (!$g.enrolled.Count) 'A poll without a booking enrolled' }
            else { Assert-That ($g.enrolled.Count -eq 1 -and ($g.enrolled[0] -split ' ')[2].Substring(0,64) -ceq $grant) "$Action without a booking: $($g.enrolled)" }
            # A booking names the old grant; the profile names a renewed one.
            $cfg.delegation_grants=@($other)
            $vector=New-TierVector ('{"kind":0,"release":{"flags":0},"extra_grant":"0a"}' | ConvertFrom-Json)
            $g=(Invoke-Captured { Get-Decision }).result
            $want=if ($Action -eq 'apply') { $grant } else { $other }
            Assert-That ($g.enrolled.Count -eq 1 -and ($g.enrolled[0] -split ' ')[2].Substring(0,64) -ceq $want) "$Action used $($g.enrolled), not $want"
        }
        $cfg.Remove('delegation_grants')
    }
    'PASS Request grant checks'
    # One rule for the installation and booking-request: an early release needs the GitHub release record, and the
    # pinned signature when local policy marks its repository signed or its entry has a signature.
    & {
        $item=[pscustomobject]@{version='5.1.2';urls=@('https://github.com/GalaxyPay/go-algo-win/releases/download/v5.1.2-stable/node.tar.gz')}
        $c=Get-ReleaseChecks $policy 'windows-amd64-func' $item 1
        Assert-That ($c.github -and !$c.pinned) 'Unsigned FUNC early release'
        $c=Get-ReleaseChecks $policy 'windows-amd64-func' $item 0
        Assert-That (!$c.github -and !$c.pinned) 'Normal FUNC release'
        $item | Add-Member -NotePropertyName signature -NotePropertyValue @{sha256=('3'*64)}
        $c=Get-ReleaseChecks $policy 'windows-amd64-func' $item 1
        Assert-That ($c.github -and $c.pinned -ceq 'Early release') 'Signed FUNC early release'
        # A repository marked signed needs the signature even when the entry leaves it out.
        $signed=$policy | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $signed.repositories.'func-windows' | Add-Member -NotePropertyName signed -NotePropertyValue $true
        $item=[pscustomobject]@{version='5.1.2';urls=@('https://github.com/GalaxyPay/go-algo-win/releases/download/v5.1.2-stable/node.tar.gz')}
        Assert-That ((Get-ReleaseChecks $signed 'windows-amd64-func' $item 1).pinned -ceq 'Early release') 'Signed repository without an entry signature'
        $signed.unsigned_assets=@('node.tar.gz')
        Assert-That (!(Get-ReleaseChecks $signed 'windows-amd64-func' $item 1).pinned) 'Unsigned asset of a signed repository'
    }
    'PASS Release check rule'
    # booking-request: -BinaryOnly refuses up front on Windows, and a normal booking of a binary-only release is
    # refused; -Early refuses an approved, closed or other-manifest release and a gate without early releases.
    & {
        . (Join-Path $root 'lib/delegation.ps1')
        $Action='booking-request'; $terminal=$false; $privileged=$false
        $programs=$vectors.upgrades.programs
        $out=Join-Path $tmp 'request.txn'
        function Invoke-Request($Case,[hashtable]$Options) {
            $vector=New-TierVector ($Case | ConvertTo-Json -Depth 4 | ConvertFrom-Json)
            $g=(Invoke-Captured { Get-Decision }).result
            New-UnsignedBooking $g ('0'*64) ($g.round+100) 0 $out @Options
        }
        $refusal="\A$([regex]::Escape($BinaryOnlyRefusal))\z"
        Expect-Failure { Invoke-Request @{kind=0;release=@{flags=1}} @{BinaryOnly=$true} } $refusal
        Expect-Failure { Invoke-Request @{kind=2;release=@{flags=5}} @{} } $refusal
        Expect-Failure { Invoke-Request @{kind=0;release=@{flags=0}} @{Early=$true} } '\ARelease approved, book it without -Early\z'
        Expect-Failure { Invoke-Request @{kind=1;early=@{vouch=1;marks=1}} @{Early=$true} } '\ARelease not open early\z'
        Expect-Failure { Invoke-Request @{kind=1;early=@{vouch=1}} @{Early=$true;Manifest=('4'*64)} } '\AThe attesters vouched for another manifest\z'
        Expect-Failure { Invoke-Request @{kind=1;early=@{vouch=1}} @{BinaryOnly=$true;Early=$true} } '\AChoose -Early or -BinaryOnly\z'
        Expect-Failure { Invoke-Request @{kind=0;release=@{flags=0}} @{Manifest=('1'*64)} } '\A-Manifest takes the SHA-256 of an early release manifest and needs -Early\z'
        Assert-That (!(Test-Path -LiteralPath $out)) 'A refused request wrote a file'
        # The receipt and the release boxes are read at the decision round before the release verification (its
        # manifest and GitHub fetches); a round that passes during the verification does not refuse the request.
        & {
            function Confirm-BookingRelease { $script:fixtureRound++; 'Verified early release (stub)' }
            function Get-EnrollmentAddress { throw 'context built after the verification' }
            try {
                $run=Invoke-Captured { Invoke-Request @{kind=1;receipt=$true;early=@{vouch=1}} @{Early=$true} }
                Assert-That ($run.failure -ceq 'context built after the verification') "Receipt read after the verification: $($run.failure)"
            } finally { $script:fixtureRound=10 }
        }
        # set-level and decline-release read the receipt and the level record at the decision round before any goal
        # process runs (the addresses Add-RequestContext encodes); a block that passes during those runs does not
        # refuse the request.
        & {
            $arch='amd64'
            $fixtureAlgod=${function:Get-AlgodJson}
            function Get-AlgodJson([string]$Route,[switch]$Optional,[string]$PublicEndpoint) {
                if ($Route -ceq '/v2/transactions/params') { return @{'min-fee'=1000;'genesis-hash'=$cfg.genesis_hash} }
                & $fixtureAlgod @PSBoundParameters
            }
            $cfg.delegation_grants=@(ConvertTo-Hex ([Convert]::FromBase64String(($vectors.base.boxes | Where-Object role -eq 'grant').name)))
            foreach ($Action in 'set-level','decline-release') {
                $vector=New-TierVector ('{"kind":0,"no_permit":true,"receipt":true,"release":{"flags":0},"level":{"level":1}}' | ConvertFrom-Json)
                $g=(Invoke-Captured { Get-Decision }).result
                $script:written=$false
                function Get-EnrollmentAppAddress { 'A'*58 }
                function Get-EnrollmentAddress { $script:fixtureRound++; 'B'*58 }
                function Write-UnsignedGroup { $script:written=$true }
                try {
                    if ($Action -eq 'set-level') { $run=Invoke-Captured { New-UnsignedLevel $g 'all' '' $out } }
                    else { $run=Invoke-Captured { New-UnsignedLevel $g '' ('3'*64) $out } }
                } finally { $script:fixtureRound=10; Remove-Item function:Get-EnrollmentAddress,function:Get-EnrollmentAppAddress,function:Write-UnsignedGroup }
                Assert-That (!$run.failure -and $script:written) "$Action with a round passing during goal runs: $($run.failure)"
            }
            $cfg.Remove('delegation_grants')
        }
        # Requests built from fixtures, with the goal runs stubbed: Write-UnsignedGroup receives the application
        # call's selector, arguments and references. tests/unsigned-booking.sh and tests/tiers.sh check the same
        # requests on a private ledger.
        & {
            $arch='amd64'
            $fixtureAlgod=${function:Get-AlgodJson}
            function Get-AlgodJson([string]$Route,[switch]$Optional,[string]$PublicEndpoint) {
                if ($Route -ceq '/v2/transactions/params') { return @{'min-fee'=1000;'genesis-hash'=$cfg.genesis_hash} }
                & $fixtureAlgod @PSBoundParameters
            }
            function Get-EnrollmentAppAddress { 'A'*58 }
            function Get-EnrollmentAddress { 'B'*58 }
            function Write-UnsignedGroup($Ctx,[string]$Selector,$Values,[uint64]$Deposit,[uint64]$CallFee,[string]$Output,[string]$Work) {
                $script:group=@{selector=$Selector;values=@($Values);refs=@($Ctx.refs)}
            }
            function Confirm-BookingRelease($Gate,[string]$Target,[string]$Manifest,[string]$Proposal,[string]$Work) { $script:vouched=$Manifest }
            $cfg.delegation_grants=@(ConvertTo-Hex ([Convert]::FromBase64String(($vectors.base.boxes | Where-Object role -eq 'grant').name)))
            # setLevel's arguments: validator, node, expected slots, members, grants, level, platform bit, declined.
            # (6) Level 2 (no-consensus) is level byte 02. (7.11) "whenever they want": set-level and decline-release
            # are built while the gate is paused (cycle 1); no client check refuses them.
            foreach ($c in @(@('set-level',0,'no-consensus','02',''),@('set-level',1,'all','03',''),@('decline-release',1,'','01',('3'*64)))) {
                $Action=$c[0]
                $vector=New-TierVector ('{"kind":0,"no_permit":true,"receipt":true,"cycle":'+$c[1]+',"release":{"flags":0},"level":{"level":1}}' | ConvertFrom-Json)
                $g=(Invoke-Captured { Get-Decision }).result
                $script:group=$null
                $run=Invoke-Captured { New-UnsignedLevel $g $c[2] $c[4] $out }
                $v=$script:group.values
                Assert-That (!$run.failure -and $script:group.selector -ceq 'b64:EoTwpA==' -and $v.Count -eq 8 -and $v[5] -ceq (Get-GoalBytes $c[3]) -and
                    $v[6] -ceq (Get-GoalBytes '0e') -and $v[7] -ceq (Get-GoalBytes ('0'*(64-$c[4].Length)+$c[4]))) "$Action $($c[2]) at cycle $($c[1]): $($run.failure) $($v -join ' ')"
            }
            # (7.1) booking-request -Early: mode byte 01 as the last argument, the all-zero approval ID (the gate binds
            # it to the vouched manifest), the early record e||target among the references, and the release verified
            # against the manifest the attesters vouched for.
            $Action='booking-request'
            $vector=New-TierVector ('{"kind":1,"receipt":true,"grant_expiry":100000,"early":{"vouch":1,"target":"'+('ab'*32)+'"}}' | ConvertFrom-Json)
            $g=(Invoke-Captured { Get-Decision }).result
            $script:group=$null; $script:vouched=$null
            # The target is not all zeros here, so a client that sent the target as the approval ID fails.
            $early='ab'*32
            $run=Invoke-Captured { New-UnsignedBooking $g $early ($g.round+100) 0 $out -Early }
            $v=$script:group.values
            Assert-That (!$run.failure -and $script:group.selector -ceq 'b64:AZpNGA==' -and $v.Count -eq 8 -and $v[0] -ceq (Get-GoalBytes $early) -and
                $v[1] -ceq (Get-GoalBytes ('0'*64)) -and $v[7] -ceq (Get-GoalBytes '01') -and $script:vouched -ceq $vectors.tiers.manifest -and
                $script:group.refs -ccontains (Get-GoalBytes ('65'+$early)) -and $script:group.refs -ccontains (Get-GoalBytes ('74'+$early))) "booking-request -Early: $($run.failure) $($v -join ' ') refs $($script:group.refs -join ' ')"
            $cfg.Remove('delegation_grants')
        }
        'PASS booking-request -Early writes mode 01, the zero approval and the early record reference; set-level no-consensus writes level 02; set-level and decline-release are built while the gate is paused'
        # A legacy pinned program has no early releases.
        $programs=Read-JsonFile (Join-Path $PSScriptRoot 'fixtures/v051-programs.json')
        $vector=$vectors.base
        $g=(Invoke-Captured { Get-Decision }).result
        Expect-Failure { New-UnsignedBooking $g ('0'*64) ($g.round+100) 0 $out -Early } '\AThis gate has no early releases\z'
        # The early verification before a calendar slot is spent: manifest entry, newer version, proposal, the
        # GitHub release record (no release channel shortcut) and the pinned signature of a signed entry.
        $arch='amd64'
        $node=Join-Path $tmp 'early-request'; $work=Join-Path $node 'work'
        $cfg=@{app_id=1;state_dir=(Join-Path $node 'state');manifest_mirrors=@('https://fixture.invalid')}
        $earlyRules=Get-SourceRules $policy 'windows-amd64-func' '5.1.2'
        foreach ($dir in (Join-Path $cfg.state_dir 'cache'),(Join-Path $cfg.state_dir 'official-records-v1'),$work) { $null=[IO.Directory]::CreateDirectory($dir) }
        $archiveDigest='2'*64
        $script:downloaded=$false
        function Receive-Artifact { $script:downloaded=$true; throw 'download' }
        function Write-Manifest($Item) {
            $file=Join-Path $node 'manifest.json'
            [IO.File]::WriteAllText($file,(@{schema=1;artifacts=@{'windows-amd64-func'=$Item}} | ConvertTo-Json -Depth 6))
            $digest=Get-Sha $file
            Copy-Item -LiteralPath $file -Destination (Join-Path (Join-Path $cfg.state_dir 'cache') $digest)
            return $digest
        }
        Write-AtomicJson (Join-Path (Join-Path $cfg.state_dir 'official-records-v1') "$($earlyRules.id)-$($earlyRules.tag).json") @{tag_name=$earlyRules.tag;draft=$false;prerelease=$false
            assets=@(@{state='uploaded';browser_download_url=$earlyRules.assets[0];digest="sha256:$archiveDigest"})}
        $gate=@{version='5.1.1'}
        $item=@{version='5.1.2';channel='stable';algod_sha256=('0'*64);sha256=$archiveDigest;urls=$earlyRules.assets}
        $proposal=('{0:x16}{1:x16}{2:x16}' -f 5,1,2)+('0'*64)+('{0:x16}' -f 16384)
        $digest=Write-Manifest $item
        $said=@(Confirm-BookingRelease $gate ('0'*64) $digest $proposal $work)
        Assert-That ($said[-1] -ceq 'Verified early release 5.1.2 for windows-amd64-func') "Early verification: $($said -join ' | ')"
        Expect-Failure { Confirm-BookingRelease $gate ('0'*64) $digest (('{0:x16}{1:x16}{2:x16}' -f 5,1,3)+('0'*64)+('{0:x16}' -f 16384)) $work } '\Arelease proposal mismatch\z'
        $item.urls=@($policy.release_channel+'/stable/node.tar.gz')
        $digest=Write-Manifest $item
        Expect-Failure { Confirm-BookingRelease $gate ('0'*64) $digest $proposal $work } '\AEarly release needs the GitHub release record\z'
        Assert-That (!$script:downloaded) 'An early release used the release channel'
        $item.urls=$earlyRules.assets; $item.signature=@{sha256=('3'*64);urls=$earlyRules.signatures}
        $digest=Write-Manifest $item
        $oldPath=$env:PATH; $env:PATH=''
        try { Expect-Failure { Confirm-BookingRelease $gate ('0'*64) $digest $proposal $work } '\AEarly release needs gpgv and the pinned Algorand keyring \(gpgv is missing; install GnuPG for Windows\)\z' }
        finally { $env:PATH=$oldPath }
    }
    'PASS booking-request -BinaryOnly refuses on Windows; -Early refusals and the GitHub-record verification before a slot is spent'
    # Invoke-Update on a format 2 gate. (7.7) B087 on Windows, "Refuse and wait for the public build": a binary-only
    # release is never verified, downloaded or installed, and the poll status records the booking. The releases
    # command lists this platform's proposals from one round of the local node.
    $setArch=!$env:PROCESSOR_ARCHITECTURE
    if ($setArch) { $env:PROCESSOR_ARCHITECTURE='AMD64' }
    try { & {
        $programs=$vectors.upgrades.programs
        $node=Join-Path $tmp 'tiers-update'
        $profilePath=Join-Path $node 'node.json'
        $binDir=Join-Path $node 'bin'; $stateDir=Join-Path $node 'state'
        $null=[IO.Directory]::CreateDirectory($binDir); $null=[IO.Directory]::CreateDirectory($stateDir)
        $binary=Join-Path $binDir 'algod.exe'
        [IO.File]::WriteAllText($binary,'installed daemon')
        Write-AtomicJson $profilePath @{adapter='func';controller='windows';creator=('A'*58);app_id=1;genesis_hash=('A'*43+'=')
            data_dir=(Join-Path $node 'data');binary_dir=$binDir;state_dir=$stateDir;token_file=(Join-Path (Join-Path $node 'data') 'algod.admin.token')
            manifest_mirrors=@('https://fixture.invalid')}
        . (Join-Path $root 'lib/upgrader-events.ps1')
        foreach ($f in $updaterFunctions) {
            if ($f.Name -ceq 'Invoke-Update') { Set-Item -Path "function:$($f.Name)" -Value $f.Body.GetScriptBlock() }
            else { . ([ScriptBlock]::Create($f.Extent.Text)) }
        }
        function Open-UpdateLock([string]$State) { return [IO.File]::Open((Join-Path $State 'lock'),'OpenOrCreate','ReadWrite','None') }
        function Test-DockerDataDirectory { }
        function Test-Layout { }
        function Get-NodelyTelemetry { 'disabled' }
        function Get-InstallationIdentity { 'fixture' }
        function Get-UpdaterEventsNetwork { '' }
        function Get-VerifiedFile { throw 'download' }
        # The decision is read with the fixture profile first; the updater's own profile names another creator.
        $readDecision=${function:Get-Decision}
        function Get-Decision { $decided }
        $vector=New-TierVector ([pscustomobject]@{kind=2;release=[pscustomobject]@{flags=5}})
        $decided=(Invoke-Captured $readDecision).result
        Assert-That ($decided.target -and ($decided.flags -band 4)) 'Binary-only fixture lost the target'
        $Config=$profilePath; $privileged=$false; $terminal=$false; $All=$false; $Json=$false
        foreach ($Action in 'check','apply') {
            $printed=@(Invoke-Update 2>$null)
            Assert-That ($printed -ccontains $BinaryOnlyRefusal -and $printed -ccontains "Binary-only releases: not verifiable here ($BinaryOnlyProblem)") "Invoke-Update $Action printed: $($printed -join ' | ')"
            Assert-That ([IO.File]::ReadAllText($binary) -ceq 'installed daemon' -and !(Test-Path -LiteralPath (Join-Path $stateDir 'work'))) "Invoke-Update $Action changed the installation"
        }
        $poll=Read-JsonFile (Join-Path $stateDir 'last-poll.json')
        Assert-That ($poll.outcome -ceq 'succeeded' -and $poll.booking -ceq 'binary-only' -and $poll.flags -eq 5 -and $poll.running_binary_only -eq $false) "Poll status: $($poll | ConvertTo-Json -Compress)"
        'PASS (7.7) B087 Windows refuses binary-only releases: no verification, download or install; status and poll status say so'
        # (7.1) The scheduled install of an early booking (kind 1) takes the early release checks: a manifest entry
        # whose only URL is on the release channel is refused before any download, in check and in apply.
        & {
            $vector=New-TierVector ([pscustomobject]@{kind=1;early=[pscustomobject]@{vouch=1}})
            $decided=(Invoke-Captured $readDecision).result
            Assert-That ($decided.target -and $decided.kind -eq 1) 'Early fixture lost the target'
            $earlyManifest=Join-Path $node 'early-manifest.json'
            [IO.File]::WriteAllText($earlyManifest,(@{schema=1;artifacts=@{'windows-amd64-func'=@{version='5.1.2';channel='stable';algod_sha256=$decided.target
                sha256=('2'*64);urls=@($policy.release_channel+'/stable/node.tar.gz')}}} | ConvertTo-Json -Depth 6))
            function Get-VerifiedFile($Cache,[string]$Digest) { if ($Digest -ceq $decided.binding.Substring(64)) { return $earlyManifest }; throw 'download' }
            function Receive-Artifact { throw 'download' }
            foreach ($Action in 'check','apply') {
                Expect-Failure { $null=Invoke-Update 2>$null } '\AEarly release needs the GitHub release record\z'
                Assert-That ([IO.File]::ReadAllText($binary) -ceq 'installed daemon' -and !(Test-Path -LiteralPath (Join-Path $stateDir 'work'))) "Early Invoke-Update $Action changed the installation"
            }
            $poll=Read-JsonFile (Join-Path $stateDir 'last-poll.json')
            Assert-That ($poll.outcome -ceq 'failed' -and $poll.booking -ceq 'early') "Early poll status: $($poll | ConvertTo-Json -Compress)"
        }
        'PASS (7.1) an early booking (kind 1) installs only through the GitHub release record: check and apply refuse a manifest entry with only a release-channel URL'
        # Releases for windows-amd64-func (platform bit 14): approved, approved binary-only, open early with a
        # digest of another platform, blocked, and an older version that only -All lists.
        $vector=New-TierVector ([pscustomobject]@{kind=0;release=[pscustomobject]@{flags=0}})
        $listing=[Collections.Generic.List[object]]::new(); foreach ($b in $vector.boxes) { $listing.Add($b) }
        function Add-ListedBox([string]$Name,[string]$Value) {
            $listing.Add([pscustomobject]@{app=1;layout='tiers';name=[Convert]::ToBase64String((ConvertFrom-Hex $Name));value=[Convert]::ToBase64String((ConvertFrom-Hex $Value))})
        }
        $windows='{0:x16}' -f 16384; $linux='{0:x16}' -f 16
        function Get-Version($A,$B,$C) { '{0:x16}{1:x16}{2:x16}' -f $A,$B,$C }
        $d=@{}; foreach ($n in 1..6) { $d[$n]=([string]$n)*64 }; $m=@{}; foreach ($n in 1..5) { $m[$n]=('a'+[string]$n)*32 }
        Add-ListedBox ('70'+$m[1]+'00') ((Get-Version 5 1 2)+$d[1]+$windows)
        Add-ListedBox ('74'+$d[1]) (('c'*64)+$m[1]+'00'+(Get-Version 5 1 2)+$windows)
        Add-ListedBox ('70'+$m[2]+'05') ((Get-Version 5 1 3)+$d[2]+$windows)
        Add-ListedBox ('74'+$d[2]) (('c'*64)+$m[2]+'05'+(Get-Version 5 1 3)+$windows)
        Add-ListedBox ('70'+$m[3]+'01') ((Get-Version 5 2 0)+$d[3]+$d[4]+$windows+$linux)
        Add-ListedBox ('65'+$d[3]) ($m[3]+'01'+'01'+'00'+('{0:x16}' -f 1))
        Add-ListedBox ('70'+$m[4]+'00') ((Get-Version 5 2 1)+$d[5]+$windows)
        Add-ListedBox ('65'+$d[5]) ($m[4]+'00'+'01'+'01'+('{0:x16}' -f 1))
        Add-ListedBox ('70'+$m[5]+'00') ((Get-Version 5 0 9)+$d[6]+$windows)
        $vector.boxes=$listing.ToArray()
        # The level record: level critical, binary 1 declined.
        $level=$vector.boxes | Where-Object { $_.name.StartsWith('bG') }
        $levelBytes=[Convert]::FromBase64String($level.value); $levelBytes[0]=1; $levelBytes[1]=14; [Array]::Copy((ConvertFrom-Hex $d[1]),0,$levelBytes,2,32); $level.value=[Convert]::ToBase64String($levelBytes)
        $decided=(Invoke-Captured $readDecision).result
        $Action='releases'
        $printed=@(Invoke-Update 2>$null)
        $request="updater.ps1 booking-request '$profilePath'"
        $expected=@("Releases for windows-amd64-func at round 10 (installed 5.1.1)",
            "5.2.1  $($d[5])  flags none  blocked  declined no  automatic no  binary-only verifiable -", '  -',
            "5.2.0  $($d[3])  flags critical  early 1 of 1  declined no  automatic no  binary-only verifiable -",
            "  $request -TargetDigest $($d[3]) -Early -Manifest $($m[3]) -ExpiryRound ROUND -OutputFile FILE",
            "5.1.3  $($d[2])  flags critical,binary-only  approved  declined no  automatic no (your pending booking)  binary-only verifiable no ($BinaryOnlyProblem)", '  -',
            "5.1.2  $($d[1])  flags none  approved  declined yes  automatic no  binary-only verifiable -",
            "  $request -TargetDigest $($d[1]) -ExpiryRound ROUND -OutputFile FILE")
        Assert-That (($printed -join "`n") -ceq ($expected -join "`n")) "releases printed:`n$($printed -join "`n")"
        $All=$true; $Json=$true
        $rows=@((@(Invoke-Update 2>$null) -join "`n") | ConvertFrom-Json | ForEach-Object { $_ })
        Assert-That ($rows.Count -eq 5 -and $rows[-1].version -ceq '5.0.9' -and $rows[-1].state -ceq 'proposed' -and $rows[0].flags -eq 0 -and
            $rows[2].binary_only_verifiable -ceq "no ($BinaryOnlyProblem)" -and $rows[1].manifest -ceq $m[3]) "releases -All -Json: $($rows | ConvertTo-Json -Compress)"
        Assert-That (@($script:requests | Where-Object { $_ -like '*/boxes?*' -and $_ -notlike '*&round=10&*' }).Count -eq 0) 'Box listing without the decision round'
        # The other row states and automatic answers, as tests/gates.sh checks them: a superseded bundle, a binary-only
        # proposal waiting for the majority, the booked approval, an older version and a void level, for a validator
        # without a booking (the level record is read all the same).
        $cfg.delegation_grants=@(ConvertTo-Hex ([Convert]::FromBase64String(($vectors.base.boxes | Where-Object role -eq 'grant').name)))
        $e=@{}; foreach ($n in 1..6) { $e[$n]=('e'+[string]$n)*32 }; $f=@{}; foreach ($n in 1..6) { $f[$n]=('f'+[string]$n)*32 }
        # The grants outlive the gate's floor of 34000 rounds unless a case sets grant_expiry.
        function Get-ReleaseRowsFor([string]$Case) {
            $vector=New-TierVector ($Case | ConvertFrom-Json)
            $listing=[Collections.Generic.List[object]]::new(); foreach ($b in $vector.boxes) { $listing.Add($b) }
            Add-ListedBox ('70'+$f[1]+'00') ((Get-Version 5 3 0)+$e[1]+$windows); Add-ListedBox ('70'+$f[2]+'03') ((Get-Version 5 3 0)+$e[1]+$windows)
            Add-ListedBox ('74'+$e[1]) (('c'*64)+$f[2]+'03'+(Get-Version 5 3 0)+$windows)
            Add-ListedBox ('70'+$f[3]+'05') ((Get-Version 5 4 0)+$e[2]+$windows); Add-ListedBox ('65'+$e[2]) ($f[3]+'05'+'00'+'03'+('{0:x16}' -f 1))
            Add-ListedBox ('70'+$f[4]+'01') ((Get-Version 5 1 3)+$e[3]+$windows); Add-ListedBox ('74'+$e[3]) (('c'*64)+$f[4]+'01'+(Get-Version 5 1 3)+$windows)
            Add-ListedBox ('70'+$f[5]+'01') ((Get-Version 5 1 4)+$e[4]+$windows); Add-ListedBox ('74'+$e[4]) (('c'*64)+$f[5]+'01'+(Get-Version 5 1 4)+$windows)
            # A binary-only bundle of the same version 5.1.4, approved under its own approval.
            Add-ListedBox ('70'+$f[6]+'05') ((Get-Version 5 1 4)+$e[5]+$windows); Add-ListedBox ('74'+$e[5]) (('d'*64)+$f[6]+'05'+(Get-Version 5 1 4)+$windows)
            # The tier vector's own proposal lists the target for Linux only; this one lists the booked approval here.
            Add-ListedBox ('70'+('11'*32)+'01') ((Get-Version 5 1 2)+('0'*64)+$windows)
            # Approved releases of flags 0 (no consensus upgrade) and 2 (a consensus upgrade, not critical), for level 2.
            Add-ListedBox ('70'+('f7'*32)+'00') ((Get-Version 5 6 0)+('e7'*32)+$windows); Add-ListedBox ('74'+('e7'*32)) (('c'*64)+('f7'*32)+'00'+(Get-Version 5 6 0)+$windows)
            Add-ListedBox ('70'+('f8'*32)+'02') ((Get-Version 5 6 1)+('e8'*32)+$windows); Add-ListedBox ('74'+('e8'*32)) (('c'*64)+('f8'*32)+'02'+(Get-Version 5 6 1)+$windows)
            $vector.boxes=$listing.ToArray()
            $decided=(Invoke-Captured $readDecision).result
            return ,@((@(Invoke-Update 2>$null) -join "`n") | ConvertFrom-Json | ForEach-Object { $_ })
        }
        $Action='releases'; $All=$false; $Json=$true
        $rows=Get-ReleaseRowsFor '{"kind":0,"no_permit":true,"release":{"flags":1,"mask":16400},"grant_expiry":100000,"level":{"level":1,"platform":14,"last_id":"22","last_version":[5,1,4]}}'
        function Get-Row([string]$Digest,[int]$Flags) { @($rows | Where-Object { $_.digest -ceq $Digest -and $_.flags -eq $Flags })[0] }
        Assert-That ((Get-Row $e[1] 0).state -ceq 'superseded (approved with flags critical,consensus)' -and (Get-Row $e[1] 0).booking_request -ceq '-' -and (Get-Row $e[1] 3).state -ceq 'approved') "Superseded rows: $($rows | ConvertTo-Json -Compress)"
        Assert-That ((Get-Row $e[2] 5).state -ceq 'proposed (binary-only, waiting for the majority)') "Binary-only proposal row: $((Get-Row $e[2] 5) | ConvertTo-Json -Compress)"
        Assert-That ((Get-Row ('0'*64) 1).automatic -ceq 'booked' -and (Get-Row $e[3] 1).automatic -ceq 'no (older than your last automatic booking)' -and (Get-Row $e[4] 1).automatic -ceq 'yes') "Automatic column: $($rows | ConvertTo-Json -Compress)"
        # bookAuto's other refusals, as tests/gates.sh: the same version again in the same cycle only for a release that
        # is not binary-only, a level set on another platform, and grants that expire within 34000 rounds.
        Assert-That ((Get-Row $e[5] 5).automatic -ceq 'no (same version already booked this cycle)') "Same-version binary-only row: $((Get-Row $e[5] 5) | ConvertTo-Json -Compress)"
        $rows=Get-ReleaseRowsFor '{"kind":0,"no_permit":true,"cycle":2,"release":{"flags":1,"mask":16400},"grant_expiry":100000,"level":{"level":1,"platform":14,"last_id":"22","last_version":[5,1,4]}}'
        Assert-That ((Get-Row $e[5] 5).automatic -ceq 'yes') "Same version in a later cycle: $((Get-Row $e[5] 5) | ConvertTo-Json -Compress)"
        foreach ($history in 0,7) {
            $rows=Get-ReleaseRowsFor ('{"format":3,"kind":0,"no_permit":true,"release":{"flags":1,"mask":16400},"grant_expiry":100000,"level":{"level":1,"platform":14,"last_id":"22","last_version":[5,1,4],"history":'+$history+'}}')
            $expected=if ($history) { 'yes' } else { 'no (same version already booked this cycle)' }
            Assert-That ((Get-Row $e[4] 1).automatic -ceq $expected) "Unexpected same-version transition for history $history"
        }
        $rows=Get-ReleaseRowsFor '{"format":3,"kind":3,"cycle":2,"release":{"flags":1,"mask":16400},"grant_expiry":100000,"level":{"level":1,"platform":14,"last_id":"22","last_version":[5,1,4],"history":4}}'
        Assert-That ((Get-Row $e[1] 3).automatic -ceq 'no (automatic booking pending)' -and
            (Get-Row $e[4] 1).automatic -ceq 'yes') 'Only same-version disclosure can replace an automatic booking after resume'
        # Level 2 (no-consensus): critical releases and every release without a consensus upgrade. Flags 0, 1 and 3
        # are booked automatically; flags 2 is not.
        $rows=Get-ReleaseRowsFor '{"kind":0,"no_permit":true,"release":{"flags":1,"mask":16400},"grant_expiry":100000,"level":{"level":2,"platform":14}}'
        Assert-That ((Get-Row ('e7'*32) 0).automatic -ceq 'yes' -and (Get-Row $e[4] 1).automatic -ceq 'yes' -and (Get-Row ('e8'*32) 2).automatic -ceq 'no' -and
            (Get-Row $e[1] 3).automatic -ceq 'yes') "Level 2 rows: $($rows | ConvertTo-Json -Compress)"
        foreach ($c in @(@('"platform":5,"grant_expiry":100000','no (level set for platform bit 5; run set-level here)'),
            @('"platform":14,"grant_expiry":34009','no (grants expire too soon)'),@('"platform":14,"grant_expiry":34010','yes'))) {
            $parts=$c[0] -split ','
            $rows=Get-ReleaseRowsFor ('{"kind":0,"no_permit":true,"release":{"flags":1,"mask":16400},'+$parts[1]+',"level":{"level":1,'+$parts[0]+'}}')
            Assert-That ((Get-Row $e[4] 1).automatic -ceq $c[1]) "Automatic $($c[0]): $((Get-Row $e[4] 1) | ConvertTo-Json -Compress)"
        }
        # A booking skipped for a stake above its booked share still holds the automatic slot.
        $fixtureBalance=200000000
        try { $rows=Get-ReleaseRowsFor '{"kind":0,"release":{"flags":1,"mask":16400},"grant_expiry":100000,"level":{"level":1,"platform":14}}' } finally { $fixtureBalance=500000 }
        Assert-That ((Get-Row $e[4] 1).automatic -ceq 'no (your pending booking)') "Stake-skipped booking row: $((Get-Row $e[4] 1) | ConvertTo-Json -Compress)"
        $saved=[IO.File]::ReadAllText($profilePath)
        $renewed=Read-JsonFile $profilePath; $renewed | Add-Member -NotePropertyName delegation_grants -NotePropertyValue @('0a'*32)
        Write-AtomicJson $profilePath $renewed
        try { $rows=Get-ReleaseRowsFor '{"kind":0,"no_permit":true,"release":{"flags":1,"mask":16400},"grant_expiry":100000,"level":{"level":1,"platform":14,"last_id":"22","last_version":[5,1,4]}}' }
        finally { [IO.File]::WriteAllText($profilePath,$saved) }
        Assert-That ((Get-Row $e[4] 1).automatic -ceq 'no (level void)') "Void level row: $((Get-Row $e[4] 1) | ConvertTo-Json -Compress)"
        $cfg.Remove('delegation_grants')
    } } finally { if ($setArch) { Remove-Item Env:PROCESSOR_ARCHITECTURE } }
    'PASS releases lists approved, early, blocked and binary-only rows for this platform from one round'
    # Enrollment and revocation accept pinned registries, or an upgraded registry
    # bound to the profile's gate with a known interface number.
    & {
        . (Join-Path $root 'lib/delegation.ps1')
        function Get-Encoded([string]$Name) { [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$Name registry")) }
        $pins=@{'approval-program'=(Get-ProgramDigest (Get-Encoded pinned));'immutable-approval-program'=(Get-ProgramDigest (Get-Encoded immutable))
            'v0.5.0-approval-program'=(Get-ProgramDigest (Get-Encoded v050));'clear-state-program'=(Get-ProgramDigest (Get-Encoded clear))}
        function New-Bound([uint64]$Gate,[uint64]$Format,[string[]]$Drop) {
            $entries=@(@{key='Z2F0ZQ==';value=@{type=2;uint=$Gate}},@{key='Zm9ybWF0';value=@{type=2;uint=$Format}},@{key='ZG9uZQ==';value=@{type=2;uint=0}})
            return ,@($entries | Where-Object { $Drop -cnotcontains $_.key })
        }
        $rows=@(
            @('pinned','clear',@(),2),@('immutable','clear',@(),2),@('v050','clear',@(),1),
            @('v050','other-clear',@(),0),@('pinned','other-clear',@(),0),
            @('upgraded','other-clear',(New-Bound 1 1),2),@('upgraded','clear',(New-Bound 7 1),0),
            @('upgraded','clear',(New-Bound 1 2),0),@('upgraded','clear',(New-Bound 1 1 'Zm9ybWF0'),0),
            @('upgraded','clear',(New-Bound 1 1 'Z2F0ZQ=='),0))
        foreach ($row in $rows) {
            $info=@{id=2;params=@{'approval-program'=(Get-Encoded $row[0]);'clear-state-program'=(Get-Encoded $row[1]);'global-state'=$row[2]}}
            $version=Get-RegistryVersion $info $pins
            Assert-That ($version -eq $row[3]) "Registry $($row[0]) $($row[1]) $(@($row[2]).Count) gave version $version"
        }
        $cfg.app_id=$null
        $info=@{id=2;params=@{'approval-program'=(Get-Encoded upgraded);'clear-state-program'=(Get-Encoded clear);'global-state'=(New-Bound 1 1)}}
        Assert-That ((Get-RegistryVersion $info $pins) -eq 0) 'Accepted an upgraded registry without a profile gate'
        $cfg.app_id=1
    }
    'PASS Delegation registry program checks'
    # Pending decisions reach the poll status and one telemetry event each.
    & {
        . (Join-Path $root 'lib/upgrader-events.ps1')
        $state=Join-Path $tmp 'telemetry-state'; $null=[IO.Directory]::CreateDirectory($state)
        $Action='apply'; $reportBuild=@{tag='fixture';git_hash=('a'*40)}; $pollTime=1; $pollPhase='authorization'; $pollTarget=''; $journal=$null
        function Get-UpdaterEventsNetwork { 'testnet-v1.0' }
        function Get-NodelyTelemetry { 'Nodely enabled (anon)' }
        $events=[Collections.Generic.List[string]]::new()
        $failingKind=''
        function Send-UpgradeEvent([string]$Phase,[string]$Code) {
            if ($Code -ceq $failingKind) { return $false }
            $events.Add("$Phase $Code $reportTarget"); return $true
        }
        $gateHash='1'*64; $registryHash='2'*64; $zeroHash='0'*64
        $rows=@("gate`t$gateHash`t4102444800","renounce`t$zeroHash`t4102444800")
        Send-UpgradePendingEvents $rows; Send-UpgradePendingEvents $rows
        Assert-That ($events.Count -eq 2 -and $events -ccontains "UpgradePending gate $gateHash" -and $events -ccontains "UpgradePending renounce $zeroHash") "Pending upgrade events: $($events -join ' | ')"
        $rows+="registry`t$registryHash`t4102444800"
        # A delivery that fails is not marked, so the next poll sends it again.
        $failingKind='registry'; Send-UpgradePendingEvents $rows; $failingKind=''
        $marked=@((Read-JsonFile (Join-Path $state 'last-reported-upgrades')).reported)
        Assert-That ($events.Count -eq 2 -and $marked -cnotcontains "registry $registryHash 4102444800") "Failed delivery marked: $($marked -join ' | ')"
        Send-UpgradePendingEvents $rows
        Assert-That ($events.Count -eq 3 -and $events[2] -ceq "UpgradePending registry $registryHash") "New decision event: $($events -join ' | ')"
        $Action='check'; Send-UpgradePendingEvents @("gate`t$('3'*64)`t4102444800"); $Action='apply'
        Assert-That ($events.Count -eq 3) 'Check reported a pending upgrade'
        $pollUpgrades=$rows
        $null=Write-PollStatus succeeded
        $poll=Read-JsonFile (Join-Path $state 'last-poll.json')
        $listed=@($poll.pending_upgrades | ForEach-Object { "$($_.kind) $($_.program) $($_.ready)" }) -join "`n"
        Assert-That ($listed -ceq "gate $gateHash 4102444800`nrenounce $zeroHash 4102444800`nregistry $registryHash 4102444800") "Poll status: $listed"
        $pollUpgrades=@()
        $null=Write-PollStatus succeeded
        Assert-That ($null -eq (Read-JsonFile (Join-Path $state 'last-poll.json')).pending_upgrades) 'Poll status kept old upgrades'
    }
    'PASS Pending upgrade reporting checks'
    foreach ($case in $vectors.cases) {
        $vector=@{}
        foreach ($obj in @($vectors.base,$case)) {
            foreach ($prop in $obj.PSObject.Properties) { $vector[$prop.Name]=$prop.Value }
        }
        foreach ($stalled in $false,$true) {
            $script:unsupported=$stalled; $cfg.mainnet_recovery=$stalled
            $script:fixtureRound=if ($stalled) {5} else {10}
            switch ($case.expect) {
                'target' { Assert-That ((Get-Decision).target -ceq ('0'*64)) $case.name }
                'closed' { Assert-That ((Get-Decision).target -ceq '') $case.name }
                'error' { Expect-Failure { Get-Decision } $case.error }
            }
        }
    }
    $script:unsupported=$false; $script:fixtureRound=10; $script:publicCalls=@()
    $vector=$vectors.base
    $cfg.mainnet_recovery=$true
    $tip=Get-Decision
    Assert-That (!$tip.public -and $script:publicCalls.Count -eq 0) 'Healthy node used recovery'
    $script:catchupTime=100; $accountStatus='Offline'
    & {
        foreach ($Action in 'apply','check','scheduler-preflight','enroll','booking-request','set-level','decline-release') {
            Expect-Failure { Get-Decision } 'Authorization requires a synced local node'
        }
        Assert-That ($script:publicCalls.Count -eq 0) 'Authorization contacted a public endpoint'
    }
    $tip=Get-Decision
    Assert-That ($tip.public -and $tip.target -ceq ('0'*64)) 'Recovery failed for a catching-up node with a locally eligible key and offline account'
    foreach ($missing in 'accounts','keys') {
        $vector=$vectors.base | ConvertTo-Json -Depth 15 | ConvertFrom-Json
        if ($missing -eq 'accounts') { $vector.accounts=@{} } else { $vector.keys=@() }
        Assert-That ((Get-Decision).target -ceq '') "Suspended account authorized with missing $missing"
    }
    $vector=$vectors.base
    $firstOffline=$true
    Expect-Failure { Get-Decision } 'first endpoint unavailable'
    $firstOffline=$false; $script:catchupTime=0; $accountStatus='Online'
    $script:fixtureRound=5; $script:unsupported=$true
    $tip=Get-Decision
    Assert-That ($tip.target -ceq ('0'*64) -and $tip.localRound -eq 5 -and $tip.round -eq 10 -and $tip.public) 'Stalled recovery failed'
    foreach ($url in $policy.mainnet_recovery.algod_urls) {
        Assert-That ($script:publicCalls -contains "$url/v2/applications/1" -and ($script:publicCalls -like "$url/v2/accounts/*")) 'Gate read from wrong ledger'
    }
    foreach ($secondFault in 'offline','round','hash','expiry','revoked','future','partial') {
        $errorPattern=switch ($secondFault) {
            'offline' { 'unavailable' }
            'partial' { 'Invalid ledger participation address' }
            { $_ -in 'round','future' } { 'consistent ledger round' }
            default { 'endpoints disagree' }
        }
        Expect-Failure { Get-Decision } $errorPattern
    }
    $secondFault=''
    foreach ($change in 'account','target','binding','registration','cycle') {
        $vector=$vectors.base | ConvertTo-Json -Depth 15 | ConvertFrom-Json
        $a=$vector.keys[0].address
        $b='B'*58
        $otherKey=$vector.keys[0] | ConvertTo-Json | ConvertFrom-Json
        $otherKey.address=$b
        $vector.keys+=@($otherKey)
        $rotated=$vector.keys[0] | ConvertTo-Json -Depth 5 | ConvertFrom-Json
        $rotated.key.'vote-participation-key'=$rotated.key.'selection-participation-key'
        $vector.keys+=@($rotated)
        $secondView=$vector | ConvertTo-Json -Depth 15 | ConvertFrom-Json
        switch ($change) {
            'cycle' { ($secondView.approved | Where-Object key -eq 'Y3ljbGU=').value.uint=2 }
            'registration' { $secondView.registration.'vote-participation-key'=$secondView.registration.'selection-participation-key' }
            'account' {
                $secondView.accounts | Add-Member -NotePropertyName $b -NotePropertyValue $secondView.accounts.$a
                $secondView.accounts.PSObject.Properties.Remove($a)
            }
            'target' { $secondView.boxes=$secondView.faultBoxes.target }
            'binding' { $secondView.boxes=$secondView.faultBoxes.binding }
        }
        $kind=if ($change -in 'registration','account') {'registration'} else {'authorization'}
        if ($change -eq 'cycle') { Expect-Failure { Get-Decision } 'disagree on the governance cycle' }
        else { Expect-Failure { Get-Decision } "disagree on validator $kind" }
    }
    $secondView=$null
    $vector=$vectors.base
    $script:publicGenesis='other'
    Expect-Failure { Get-Decision } 'Unexpected public network'
    $script:publicGenesis='test'; $script:publicRound=3
    Expect-Failure { Get-Decision } 'behind the node'
    $script:publicCalls=@()
    Expect-Failure { Get-SyncedRound } 'Stalled'
    $cfg.mainnet_recovery=$false
    Expect-Failure { Get-Decision } 'Stalled'
    Assert-That ($script:publicCalls.Count -eq 0) 'Public ledger used during health check or with recovery disabled'
    $script:fixtureRound=10; $script:unsupported=$false
    # Exercise journal recovery without a native service or a two-minute wait.
    $Config=$path; $binary=$path; $journal=Join-Path $tmp transaction.json; $work=Join-Path $tmp work
    $null=[IO.Directory]::CreateDirectory($work)
    $tx=@{native=2;config=$sum;target=$sum;old=$sum;version='5.1.1';previous='5.1.1';round=9;phase='starting'}
    Write-AtomicJson $journal $tx
    function Assert-StoppedBinaryDirectory {}
    function Set-NodeService($Action) {}
    $cfg.data_dir=$tmp
    $daemonPidFile=Join-Path $tmp 'algod.pid'
    [IO.File]::WriteAllText($daemonPidFile,"$PID")
    function Test-Layout { Assert-That ([IO.File]::ReadAllText($daemonPidFile) -ceq "$PID") 'Layout checked before the new daemon started' }
    # B117: while the service starts, algod.pid still names the exited daemon and then the node catches up. Both
    # are expected: the wait records no error, because Windows PowerShell's transcript logs every caught one.
    $script:startup=0
    function Start-Sleep($Seconds) {
        $script:startup++
        if ($script:startup -eq 1) { [IO.File]::WriteAllText($daemonPidFile,"$PID"); $script:catchupTime=100 }
        elseif ($script:startup -eq 2) { $script:catchupTime=0 }
        else { $script:fixtureRound++ }
    }
    [IO.File]::WriteAllText($daemonPidFile,'2147483646')
    Assert-That (!(Test-DaemonStarted)) 'An exited daemon counted as started'
    $Error.Clear()
    $message=Resume-Transaction $tx
    Assert-That ($message -like '*advancing ledger*' -and $script:startup -eq 3) 'Startup wait did not recover'
    Assert-That ($Error.Count -eq 0) "The startup wait recorded errors: $($Error[0])"
    [IO.File]::Delete($daemonPidFile)
    Expect-Failure { Resume-Transaction $tx 0 } '^Node health check failed; journal retained\. algod is not running yet$'
    [IO.File]::WriteAllText($daemonPidFile,"$PID")
    'PASS the Windows health wait records no error while the daemon starts and catches up'
    Write-AtomicJson $journal $tx
    $script:fixtureRound=10
    $script:advance=$false
    function Start-Sleep($Seconds) { if ($script:advance) { $script:fixtureRound++ } }
    Expect-Failure { Resume-Transaction $tx 0 } 'last verified fresh round 10.*https://g\.nodely\.io'
    $script:catchupTime=100
    Expect-Failure { Resume-Transaction $tx 0 } 'Stalled or catching up.*https://g\.nodely\.io'
    $script:catchupTime=0; $script:blockAge=300
    Expect-Failure { Resume-Transaction $tx 0 } 'Stale ledger.*https://g\.nodely\.io'
    $script:blockAge=0
    Assert-That ([IO.File]::Exists($journal)) 'Stalled sync cleared the journal'
    $tx.phase='stopping'
    Expect-Failure { Resume-Transaction $tx 0 } '^Node health check failed; journal retained\.[ ]*$'
    $tx.phase='starting'
    $script:advance=$true
    $message=Resume-Transaction $tx
    Assert-That ($message -like '*advancing ledger*' -and ![IO.File]::Exists($journal)) 'Successful sync recovery failed'
    # Retain a verified backup after activation, then restore it through the operator action.
    $state=$tmp; $healthTimeout=10
    $cfg.binary_dir=Join-Path $tmp bin
    $null=[IO.Directory]::CreateDirectory($cfg.binary_dir)
    $binary=Join-Path $cfg.binary_dir 'algod.exe'
    $null=[IO.Directory]::CreateDirectory((Join-Path $work backup))
    $null=[IO.Directory]::CreateDirectory((Join-Path $work files))
    $saved=Join-Path (Join-Path $work backup) 'algod.exe'
    [IO.File]::WriteAllText($binary,'new'); [IO.File]::WriteAllText($saved,'old')
    $tx.old=Get-Sha $saved; $tx.target=Get-Sha $binary; $tx.previous='5.0.5'; $tx.names=@('algod.exe')
    $Config=Join-Path $tmp 'rollback-profile.json'
    Write-AtomicJson $Config @{data_dir=$tmp;delegation_grants=@('old')}
    $tx.config=Get-Sha $Config; $tx.profile_identity=Get-ProfileIdentity $Config
    $gate=@{receipts='authorized booking'}; $tx.booking=Get-BookingDigest $gate
    $tx.backup_hashes=@{'algod.exe'=$tx.old}; $tx.phase='starting'
    function Get-Service($Name) { @{Status='Stopped'} }
    $previousHash=$tx.old
    function Get-NodeBuild {
        $v=if ((Get-Sha $binary) -ceq $previousHash) {'5.0.5'} else {'5.1.1'}
        return @{version=$v;channel='stable'}
    }
    Write-AtomicJson $journal $tx
    $null=Resume-Transaction $tx
    Assert-That ([IO.File]::Exists((Join-Path $state 'previous/installed.json'))) 'Missing retained snapshot'
    Write-AtomicJson $Config @{data_dir=$tmp;delegation_grants=@('renewed')}
    $message=Start-OperatorRollback
    Assert-That ($message -eq 'Previous installation restored' -and (Get-Sha $binary) -ceq $tx.old -and ![IO.File]::Exists($journal)) 'Explicit rollback failed'
    foreach ($poll in 1..2) { Assert-That (Test-DeclinedBooking $state $tx.target (Get-BookingDigest $gate)) 'Restored booking eligible again' }
    $gate.receipts='fresh booking'
    Assert-That (!(Test-DeclinedBooking $state $tx.target (Get-BookingDigest $gate))) 'Fresh booking suppressed'
    if ($Archive) {
        $stage=Join-Path $tmp stage; $null=[IO.Directory]::CreateDirectory($stage)
        Expand-NodeTools $Archive $stage
        Assert-That ((Get-Sha (Join-Path $stage algod.exe)) -ceq 'fcfc845918d303e650d30d978e0ddd24248eba684af1681e53062f7f2d8ee69b') 'Windows 5.1.1 fixture differs'
    }
    # As in Bash: set-level and decline-release take no expiry or window, set-level no target, and only
    # booking-request takes a window. Refused before any profile is read.
    $shell=[Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $usage=& $shell -NoProfile -File (Join-Path $root 'updater.ps1') help
    Assert-That ($LASTEXITCODE -eq 0 -and ($usage -match '-HealthTimeout') -and ($usage -match '-Off')) 'Missing updater help'
    foreach ($case in @(
        @(@('telemetry','x.json','-Off','-PublicName','fixture'),'Use -Off only with telemetry and without -PublicName'),
        @(@('check','x.json','-HealthTimeout','60'),'Use -HealthTimeout with configure'),
        @(@('set-level','x.json','-Level','all','-ExpiryRound','0','-OutputFile','y'),'Use -ExpiryRound and -Window with booking-request'),
        @(@('decline-release','x.json','-TargetDigest','aa','-Window','0','-OutputFile','y'),'Use -ExpiryRound and -Window with booking-request'),
        @(@('set-level','x.json','-Level','all','-TargetDigest','aa','-OutputFile','y'),'Set-level takes only -Level and -OutputFile'),
        @(@('releases','x.json','-Window','3'),'Use -Window with booking-request'))) {
        # Windows PowerShell 5.1 turns the child's first stderr line into a NativeCommandError, which throws under
        # Stop, and wraps a redirected Write-Error at the console width: compare without any whitespace.
        $out=& { $ErrorActionPreference='Continue'; & $shell -NoProfile -File (Join-Path $root 'updater.ps1') @($case[0]) 2>&1 | ForEach-Object { "$_" } }
        $flat=(@($out) -join '') -replace '\s+',''
        $want="Stopped: $($case[1])" -replace '\s+',''
        Assert-That ($flat.Contains($want)) "Arguments $($case[0] -join ' '): $(@($out) -join "`n")"
    }
    'PASS set-level and decline-release refuse -ExpiryRound and -Window, set-level refuses -TargetDigest'
    'PowerShell logic checks passed'
} finally { Remove-Item -Recurse -Force -LiteralPath $tmp }
# The expected native refusal cases set LASTEXITCODE on Windows PowerShell.
exit 0

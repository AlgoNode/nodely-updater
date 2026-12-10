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
    Write-Output 'PASS Windows onboarding choices and telemetry settings'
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
        if ($Route -cmatch '^/v2/applications/([0-9]+)/box\?name=b64:(.+)$') {
            $id=[int]$Matches[1]
            $name=[uri]::UnescapeDataString($Matches[2])
            $boxes=$view.boxes
            if ($PublicEndpoint -eq $policy.mainnet_recovery.algod_urls[1] -and $secondFault -in 'expiry','revoked') { $boxes=$view.faultBoxes.$secondFault }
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
    # The current program is upgradable: it reports interface 1 and is bound to its registry.
    function Add-FollowChain($Vector,$Case) {
        $Vector.approved=Set-StateEntries (Set-StateEntries $Vector.approved $vectors.upgrades.state) $Case.state
        $Vector | Add-Member -Force -NotePropertyName registry -NotePropertyValue (Set-StateEntries (Set-StateEntries @() $vectors.upgrades.registry) $Case.registry)
    }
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
        $secondFault='revoked'
        try { Expect-Failure { Get-Decision } 'disagree on contract enrollment' }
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
    $proposalName=($vectors.base.boxes | Where-Object role -eq 'proposal').name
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
            else { Assert-That (!$read) "Older program read a proposal box ($($case.name))" }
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
            $Action='check'; $Config=$profilePath; $privileged=$false; $terminal=$false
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
        Assert-That ((Get-Decision).program -ceq "$(Get-ProgramDigest $programs.'approval-program') 1 $(Get-ProgramDigest $vectors.upgrades.registry_programs.'approval-program') 1") 'Agreeing recovery endpoints refused'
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
    function Test-Layout {}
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
    'PowerShell logic checks passed'
} finally { Remove-Item -Recurse -Force -LiteralPath $tmp }
# The expected native refusal cases set LASTEXITCODE on Windows PowerShell.
exit 0

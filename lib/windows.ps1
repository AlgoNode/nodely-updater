. (Join-Path $PSScriptRoot 'booking.ps1')
# PowerShell 5.1 / .NET Framework. No external JSON or hashing tools.
function Assert-That($Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Get-Sha([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function ConvertTo-Hex([byte[]]$Bytes) {
    return [BitConverter]::ToString($Bytes).Replace('-','').ToLowerInvariant()
}
function Get-ProgramDigest([string]$Encoded) {
    $hasher = [Security.Cryptography.SHA256]::Create()
    try { return ConvertTo-Hex ($hasher.ComputeHash([Convert]::FromBase64String($Encoded))) }
    finally { $hasher.Dispose() }
}
function Write-AtomicJson($Path, $Value) {
    $temp = "$Path.$([Guid]::NewGuid().ToString('N'))"
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Depth 10 -Compress))
        $f = [IO.File]::Open($temp,'CreateNew','Write','None')
        try { $f.Write($bytes,0,$bytes.Length); $f.Flush($true) } finally { $f.Dispose() }
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temp,$Path,"$temp.bak"); [IO.File]::Delete("$temp.bak") }
        else { [IO.File]::Move($temp,$Path) }
    } finally { [IO.File]::Delete($temp) }
}
function Read-JsonFile($Path) {
    return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path)))
}
function Get-ProfileIdentity($Path) {
    $profile=Read-JsonFile $Path
    $fields=[ordered]@{}
    foreach ($name in ($profile.PSObject.Properties.Name | Sort-Object)) {
        if ($name -cne 'delegation_grants') { $fields[$name]=$profile.$name }
    }
    $json=$fields | ConvertTo-Json -Depth 10 -Compress
    return Get-ProgramDigest ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)))
}
# Directory handles follow the selected FUNC junction to its physical NTFS object.
function Get-DirectoryIdentity([string]$Path) {
    if (!('NodeUpDirectory' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class NodeUpDirectory {
    [StructLayout(LayoutKind.Sequential)]
    private struct Info {
        public uint attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME created, accessed, written;
        public uint volume, sizeHigh, sizeLow, links, indexHigh, indexLow;
    }
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, FileShare share,
        IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError=true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle h, out Info info);
    public static string Identify(string path) {
        using (var h=CreateFileW(path, 0, FileShare.ReadWrite|FileShare.Delete,
                IntPtr.Zero, 3, 0x02000000, IntPtr.Zero)) {
            Info i;
            if (h.IsInvalid || !GetFileInformationByHandle(h,out i))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if ((i.attributes & 16)==0 || (i.indexHigh==0 && i.indexLow==0))
                throw new IOException("Missing physical directory identity");
            return String.Format("{0:x8}:{1:x8}{2:x8}", i.volume, i.indexHigh, i.indexLow);
        }
    }
}
'@
    }
    return [NodeUpDirectory]::Identify($Path)
}
function Get-InstallationIdentity {
    return (Get-DirectoryIdentity $cfg.data_dir)+'/'+(Get-DirectoryIdentity $cfg.binary_dir)
}
function Get-BootIdentity {
    return (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime().Ticks.ToString()
}
function Stop-RebootedSwap($Tx,[string]$Reason) {
    if ((Get-Service -Name 'Algorand Node').Status -eq 'Stopped') { return }
    Assert-That ($Tx.installation -and $Tx.boot -and $Tx.boot -cne (Get-BootIdentity)) $Reason
    Test-Layout
    Assert-That ((Get-Sha $binary) -cin $Tx.target,$Tx.old) 'Unexpected daemon after reboot'
    Test-RollbackFiles $Tx $work
    $process=Get-Process -Id ([int][IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')))
    Set-NodeService stop
    Assert-That ($process.WaitForExit(60000)) 'Previous daemon is still running'
}
# B123: the FUNC app runs `algod.exe -v` about once a minute. A process that cannot be verified or runs from the
# selected directory is re-read by ProcessId and creation time until it exits or the shared bound ends; one that
# outlives the bound meets the same refusals as before. The command line alone never exempts a process.
function Assert-StoppedBinaryDirectory([int]$AllowedPid=0,[int]$TransientMilliseconds=10000) {
    $selected=Get-DirectoryIdentity $cfg.binary_dir
    $deadline=[DateTime]::UtcNow.AddMilliseconds($TransientMilliseconds)
    foreach ($process in Get-CimInstance Win32_Process -Filter "Name='algod.exe'" -ErrorAction Stop) {
        if ($process.ProcessId -eq $AllowedPid) { continue }
        $id=$process.ProcessId; $created=$process.CreationDate
        while ($process -and [DateTime]::UtcNow -lt $deadline -and !($process.ExecutablePath -and
                (Get-DirectoryIdentity ([IO.Path]::GetDirectoryName($process.ExecutablePath))) -cne $selected)) {
            Start-Sleep -Milliseconds 250
            $process=Get-CimInstance Win32_Process -Filter "ProcessId=$id AND Name='algod.exe'" -ErrorAction Stop |
                Where-Object { $_.CreationDate -eq $created }
        }
        if (!$process) { continue }
        Assert-That $process.ExecutablePath 'Cannot verify a running algod process'
        $other=Get-DirectoryIdentity ([IO.Path]::GetDirectoryName($process.ExecutablePath))
        Assert-That ($other -cne $selected) 'Previous daemon is still running in the selected binary directory'
    }
}
function Test-PlanProfile($Tx,$Path) {
    if ($Tx.native -ne 2 -or ($Tx.installation -and $Tx.installation -cne (Get-InstallationIdentity))) { return $false }
    if ($Tx.config -ceq (Get-Sha $Path)) { return $true }
    return ($Tx.profile_identity -and $Tx.profile_identity -ceq (Get-ProfileIdentity $Path))
}
function Get-BookingDigest($Gate) {
    return Get-ProgramDigest ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Gate.receipts)))
}
function Test-DeclinedBooking($StateDir,$Target,$Digest) {
    $path=Join-Path (Join-Path $StateDir declined) $Target
    if (![IO.File]::Exists($path)) { return $false }
    $saved=(Read-JsonFile $path).booking
    if ($saved -ceq 'legacy') { return $true }
    Assert-That ($saved -cmatch '\A[0-9a-f]{64}\z') 'Invalid rollback receipt'
    return $saved -ceq $Digest
}
function Test-PrivateDirectory($Path) {
    $item = Get-Item -LiteralPath $Path
    Assert-That (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'State directory is a reparse point'
    $acl = Get-Acl -LiteralPath $Path
    $sid = [Security.Principal.SecurityIdentifier]
    $trusted = @('S-1-5-18','S-1-5-32-544',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    Assert-That ($acl.GetOwner($sid).Value -in $trusted) 'Untrusted state directory owner'
    foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
        Assert-That ($rule.AccessControlType -ne 'Allow' -or $rule.IdentityReference.Value -in $trusted) 'Restrict state ACL to SYSTEM, Administrators and updater identity'
    }
}
function Test-DownloadUrl([uri]$Uri) {
    Assert-That ($Uri.IsAbsoluteUri -and $Uri.Scheme -eq 'https' -and !$Uri.UserInfo -and !$Uri.Fragment) 'HTTPS artifact URL required'
}
function New-HttpClient([bool]$UseProxy) {
    Add-Type -AssemblyName System.Net.Http
    $handler = New-Object Net.Http.HttpClientHandler
    $handler.AllowAutoRedirect = $false
    $handler.UseProxy = $UseProxy
    return (New-Object Net.Http.HttpClient($handler))
}
function Copy-Bounded($Response, $Output, [long]$Limit, $Cancellation, [int]$IdleSeconds=0) {
    $len = $Response.Content.Headers.ContentLength
    Assert-That ($null -eq $len -or $len -le $Limit) 'Response exceeds size limit'
    $stream = $Response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $readTimer=[Threading.CancellationTokenSource]::CreateLinkedTokenSource($Cancellation.Token)
    try {
        $buffer = New-Object byte[] 65536
        [long]$total = 0
        while ($true) {
            if ($IdleSeconds) { $readTimer.CancelAfter($IdleSeconds*1000) }
            $n=$stream.ReadAsync($buffer,0,$buffer.Length,$readTimer.Token).GetAwaiter().GetResult()
            if ($n -eq 0) { break }
            $total += $n
            Assert-That ($total -le $Limit) 'Transfer exceeds size limit'
            $Output.Write($buffer,0,$n)
        }
        Assert-That ($null -eq $len -or $total -eq $len) 'Truncated response'
    } finally { $stream.Dispose(); $readTimer.Dispose() }
}
function Get-SourceRules($Policy, [string]$Platform, [string]$Version) {
    Assert-That ($Policy.schema -eq 1 -and $Version -cmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') 'Invalid policy or stable version'
    $entry=$Policy.platforms.$Platform
    Assert-That ($entry -is [array] -and $entry.Count -ge 2) 'Platform missing from local release whitelist'
    $repo=$Policy.repositories.($entry[0])
    function Expand-Rule([string]$Template) {
        return $Template.Replace('{version}',$Version).Replace('{repo}',$repo.slug).Replace('{id}',$repo.id)
    }
    $cdn=@(foreach ($url in $Policy.delivery_base) {
        Assert-That ($url -is [string] -and $url.Contains('/{id}/')) 'Delivery URL requires a repository ID path segment'
        $expanded=Expand-Rule $url
        Assert-That ($expanded -cmatch '\Ahttps://[a-zA-Z0-9.-]+/([a-zA-Z0-9_-][a-zA-Z0-9._-]*/)+\z') 'Invalid delivery URL'
        $expanded
    })
    Assert-That ($cdn.Count -gt 0 -and $repo.id -cmatch '\A[1-9][0-9]*\z') 'Invalid local delivery policy'
    $base=Expand-Rule $Policy.asset_base
    $assets=@(foreach ($name in $entry[1..($entry.Count-1)]) { $base+(Expand-Rule $name) })
    return @{channel=$Policy.release_channel; assets=$assets; signatures=@($assets|ForEach-Object {$_+$Policy.signature_suffix})
        api=(Expand-Rule $Policy.release_api); cdn=$cdn; id=$repo.id; tag="v$Version-stable"}
}
function Test-SourceList($Urls,$Allowed,[string]$Channel) {
    Assert-That ($Urls -is [array] -and $Urls.Count -in (1..8)) 'Invalid source URL list'
    foreach ($url in $Urls) {
        Assert-That ($url -is [string]) 'URL is outside the local release whitelist'
        if ([Array]::IndexOf($Allowed,$url) -ge 0) { continue }
        $prefix=$Channel+'/'
        Assert-That ($Channel -and $url.StartsWith($prefix,[StringComparison]::Ordinal)) 'URL is outside the local release whitelist'
        $relative=$url.Substring($prefix.Length)
        $filenames=@($Allowed|ForEach-Object {$_.Split('/')[-1]})
        Assert-That ($relative -cmatch '\A([A-Za-z0-9_-][A-Za-z0-9._-]*/)*[A-Za-z0-9_-][A-Za-z0-9._-]*\z' -and
            $relative.Split('/')[-1] -cin $filenames) 'URL is outside the local release whitelist'
    }
}
function Test-OfficialRecord($Record,$Rules,$Item) {
    Assert-That ([string]::Equals($Record.tag_name,$Rules.tag,[StringComparison]::Ordinal) -and
        $Record.draft -is [bool] -and !$Record.draft -and $Record.prerelease -is [bool] -and !$Record.prerelease) 'Expected a published stable release'
    foreach ($blob in @($Item,$Item.signature)) {
        if ($null -eq $blob) { continue }
        Assert-That ($blob.sha256 -cmatch '\A[0-9a-f]{64}\z') 'Invalid release digest'
        foreach ($url in $blob.urls) {
            $match=@($Record.assets | Where-Object {
                $_.state -ceq 'uploaded' -and [string]::Equals($_.browser_download_url,$url,[StringComparison]::Ordinal) -and
                [string]::Equals($_.digest,('sha256:'+$blob.sha256),[StringComparison]::Ordinal)
            })
            Assert-That ($match.Count -eq 1) 'Hash does not match the official repository release record'
        }
    }
}
function Request-ReleaseRecord($Rules) {
    $cancel=New-Object Threading.CancellationTokenSource(30000)
    $req=New-Object Net.Http.HttpRequestMessage([Net.Http.HttpMethod]::Get,$Rules.api)
    $req.Headers.UserAgent.ParseAdd('Nodely-Updater/1')
    try {
        $res=$downloadClient.SendAsync($req,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$cancel.Token).GetAwaiter().GetResult()
        try {
            Assert-That ([int]$res.StatusCode -notin 403,429) "Official release API access or rate limit (HTTP $([int]$res.StatusCode)); retry later"
            Assert-That ([int]$res.StatusCode -eq 200) "Official release API returned HTTP $([int]$res.StatusCode)"
            $memory=New-Object IO.MemoryStream
            try {
                Copy-Bounded $res $memory 2MB $cancel
                $record=ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($memory.ToArray()))
            } finally { $memory.Dispose() }
        } finally { $res.Dispose() }
    } finally { $req.Dispose(); $cancel.Dispose() }
    return $record
}
# An early release needs the GitHub release record: -GitHubOnly skips the release channel.
function Get-RepositoryBlob($State,$Rules,$Blob,[long]$Limit,[switch]$GitHubOnly) {
    Assert-That ($Blob.sha256 -cmatch '\A[a-f0-9]{64}\z') 'Invalid release digest'
    $repositoryUrls=@()
    foreach ($url in $Blob.urls) {
        if (!$Rules.channel -or !$url.StartsWith($Rules.channel+'/',[StringComparison]::Ordinal)) {
            $repositoryUrls+=$url
            continue
        }
        if ($GitHubOnly) { continue }
        $dir=Join-Path $State 'official-channel-v1'
        $null=[IO.Directory]::CreateDirectory($dir)
        $key=Get-ProgramDigest ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($url)))
        $marker=Join-Path $dir $key
        if ([IO.File]::Exists($marker) -and (Read-JsonFile $marker).sha256 -ceq $Blob.sha256) { return }
        $part=Join-Path $dir ([Guid]::NewGuid().ToString('N')+'.part')
        try {
            Receive-Artifact $url $part $Limit @()
            Assert-That ((Get-Sha $part) -ceq $Blob.sha256) 'Release channel digest differs'
            $cacheDir=Join-Path $State cache
            $null=[IO.Directory]::CreateDirectory($cacheDir)
            Move-Item -LiteralPath $part -Destination (Join-Path $cacheDir $Blob.sha256) -Force
            Write-AtomicJson $marker @{sha256=$Blob.sha256}
            return
        } catch { Write-Warning "Release channel verification failed: $($_.Exception.Message)" }
        finally { [IO.File]::Delete($part) }
    }
    Assert-That ($repositoryUrls.Count -gt 0 -or !$GitHubOnly) 'Early release needs the GitHub release record'
    Assert-That ($repositoryUrls.Count -gt 0) 'Release channel could not verify digest'
    return @{sha256=$Blob.sha256;urls=$repositoryUrls}
}
function Confirm-OfficialRelease($State,$Rules,$Item,[switch]$GitHubOnly) {
    $discover=$null -eq $Item
    if (!$discover) {
        Test-SourceList $Item.urls $Rules.assets $Rules.channel
        if ($null -ne $Item.signature) { Test-SourceList $Item.signature.urls $Rules.signatures $Rules.channel }
        $blobs=@(Get-RepositoryBlob $State $Rules $Item 512MB -GitHubOnly:$GitHubOnly
            if ($null -ne $Item.signature) { Get-RepositoryBlob $State $Rules $Item.signature 1MB -GitHubOnly:$GitHubOnly })
        if (!$blobs.Count) { return }
    }
    $dir=Join-Path $State 'official-records-v1'
    $null=[IO.Directory]::CreateDirectory($dir)
    $file=Join-Path $dir ($Rules.id+'-'+$Rules.tag+'.json')
    $cached=[IO.File]::Exists($file)
    $record=if ($cached) { Read-JsonFile $file } else { Request-ReleaseRecord $Rules }
    if ($discover) {
        Assert-That ($Rules.assets.Count -eq 1) 'Expected one Windows archive in source policy'
        $asset=@($record.assets | Where-Object { $_.browser_download_url -ceq $Rules.assets[0] })
        Assert-That ($asset.Count -eq 1 -and $asset[0].digest -cmatch '^sha256:([a-f0-9]{64})$') 'Missing official Windows archive digest'
        $Item=@{sha256=$Matches[1];urls=$Rules.assets}
    }
    if ($discover) { $blobs=@($Item) }
    foreach ($blob in $blobs) { Test-OfficialRecord $record $Rules $blob }
    if (!$cached) { Write-AtomicJson $file $record }
    if ($discover) { return $Item }
}
function Confirm-InstalledFuncBuild($Build,$Digest,$Platform,$Directory) {
    if ($Build.channel -ceq 'stable') { return }
    Assert-That ($Build.channel -ceq 'dev') 'Unexpected installed FUNC build channel'
    $receipt=Join-Path (Join-Path $state previous) installed.json
    if ([IO.File]::Exists($receipt)) {
        $tx=Read-JsonFile $receipt
        if ($tx.native -eq 2 -and $tx.phase -ceq 'starting' -and $tx.target -ceq $Digest -and
            $tx.version -ceq $Build.version -and $tx.channel -ceq $Build.channel -and (Test-PlanProfile $tx $Config)) { return }
    }
    $rules=Get-SourceRules $policy $Platform $Build.version
    $item=Confirm-OfficialRelease $state $rules
    $archive=Get-VerifiedFile $cache $item.sha256 $item.urls 512MB $rules.cdn
    $null=[IO.Directory]::CreateDirectory($Directory)
    try {
        Expand-NodeTools $archive $Directory -DaemonOnly
        Assert-That ((Get-Sha (Join-Path $Directory 'algod.exe')) -ceq $Digest) 'Installed dev daemon differs from published stable release'
    } finally { Remove-Item -LiteralPath $Directory -Recurse -Force }
}
function Test-AssetRedirect([string]$Location,[string[]]$DeliveryBase) {
    foreach ($base in $DeliveryBase) {
        if ($base -and $base.StartsWith('https://') -and $base.EndsWith('/') -and $Location.StartsWith($base,[StringComparison]::Ordinal) -and
            $Location.Substring($base.Length) -cmatch '\A[A-Za-z0-9-]+\?[^\s#\\]+\z') { return }
    }
    throw 'Redirect outside official release asset storage'
}
function Remove-StaleCache($Cache) {
    $cutoff=[DateTime]::UtcNow.AddDays(-30)
    foreach ($f in Get-ChildItem -LiteralPath $Cache -File -Force) {
        if ($f.Name -cmatch '\A(?:[a-f0-9]{64}(?:\.part)?|[a-f0-9]{32}\.part)\z' -and $f.LastWriteTimeUtc -lt $cutoff) {
            [IO.File]::Delete($f.FullName)
        }
    }
}
function Receive-Artifact($Url,$Part,[long]$Limit,$DeliveryBase) {
    if ($policy.release_channel -and $Url.StartsWith($policy.release_channel+'/',[StringComparison]::Ordinal)) { $DeliveryBase=@() }
    $cancel=New-Object Threading.CancellationTokenSource(3600000)
    try {
        $uri=[uri]$Url
        for ($hop=0; $hop -lt 2; $hop++) {
            Test-DownloadUrl $uri
            $offset=0L
            if ([IO.File]::Exists($Part)) { $offset=(Get-Item -LiteralPath $Part).Length }
            $req=New-Object Net.Http.HttpRequestMessage([Net.Http.HttpMethod]::Get,$uri)
            try {
                if ($offset) { $req.Headers.Range=[Net.Http.Headers.RangeHeaderValue]::new($offset,$null) }
                $res=$downloadClient.SendAsync($req,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$cancel.Token).GetAwaiter().GetResult()
            } finally { $req.Dispose() }
            try {
                if ([int]$res.StatusCode -in 301,302,303,307,308) {
                    Assert-That ($hop -eq 0 -and $res.Headers.Location.IsAbsoluteUri) 'Unexpected redirect'
                    Test-AssetRedirect $res.Headers.Location.OriginalString $DeliveryBase
                    $uri=$res.Headers.Location
                    continue
                }
                $mode='Create'
                if ([int]$res.StatusCode -eq 206) {
                    $range=$res.Content.Headers.ContentRange
                    Assert-That ($offset -gt 0 -and $range.Unit -eq 'bytes' -and $range.From -eq $offset -and $range.Length -le $Limit) 'Unexpected partial response'
                    $mode='Append'
                } else {
                    Assert-That ([int]$res.StatusCode -eq 200) "Artifact HTTP $([int]$res.StatusCode)"
                    $offset=0
                }
                $outFile=[IO.File]::Open($Part,$mode,'Write','None')
                try { Copy-Bounded $res $outFile ($Limit-$offset) $cancel 90; $outFile.Flush($true) } finally { $outFile.Dispose() }
                return
            } finally { $res.Dispose() }
        }
        throw 'Unexpected redirect'
    } finally { $cancel.Dispose() }
}
function Get-VerifiedFile($Cache, [string]$Digest, $Urls, [long]$Limit, [string[]]$DeliveryBase) {
    Assert-That ($Digest -cmatch '\A[0-9a-f]{64}\z') 'Invalid content digest'
    $dest=Join-Path $Cache $Digest
    $part="$dest.part"
    foreach ($path in $dest,$part) {
        if ([IO.File]::Exists($path)) {
            $f=Get-Item -LiteralPath $path -Force
            Assert-That (!($f.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Unexpected cache reparse point'
            if ($f.Length -le $Limit -and (Get-Sha $path) -ceq $Digest) {
                if ($path -eq $part) { [IO.File]::Move($part,$dest) }
                [IO.File]::SetLastWriteTimeUtc($dest,[DateTime]::UtcNow)
                return $dest
            }
            if ($path -eq $dest -or $f.Length -ge $Limit) { [IO.File]::Delete($path) }
        }
    }
    Assert-That (@($Urls).Count -in (1..8)) 'One to eight mirrors required'
    foreach ($url in $Urls) {
        $retryFromZero=[IO.File]::Exists($part)
        do {
            $startLength=0L
            if ($retryFromZero) { $startLength=(Get-Item -LiteralPath $part).Length }
            try {
                Receive-Artifact $url $part $Limit $DeliveryBase
                if ((Get-Sha $part) -cne $Digest) { [IO.File]::Delete($part); throw 'Content digest mismatch' }
                [IO.File]::Move($part,$dest)
                return $dest
            } catch { Write-Warning "Mirror failed: $($_.Exception.Message)" }
            if (!$retryFromZero -or ([IO.File]::Exists($part) -and (Get-Item -LiteralPath $part).Length -gt $startLength)) { break }
            [IO.File]::Delete($part)
            $retryFromZero=$false
        } while ($true)
    }
    throw 'All mirrors failed'
}
# Algod JSON, also when a key cannot become a PowerShell property. Block state deltas carry raw global- and
# local-state keys, such as "" (testnet app 600011887) or keys that differ only in case, and ConvertFrom-Json
# refuses those on Windows PowerShell 5.1 and PowerShell 7. Such a document is parsed again into case-sensitive
# dictionaries (JavaScriptSerializer, the parser behind 5.1's ConvertFrom-Json; -AsHashtable on 7), and every object
# whose keys fit becomes a PSCustomObject again, so callers read the usual shape. Objects with such keys, which no
# caller reads, stay dictionaries.
function ConvertTo-AlgodObject($Value) {
    if ($Value -is [Collections.IDictionary]) {
        $pairs=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
        foreach ($key in $Value.Keys) { $pairs[[string]$key]=ConvertTo-AlgodObject $Value[$key] }
        $object=New-Object PSObject
        try {
            foreach ($pair in $pairs.GetEnumerator()) {
                $object.PSObject.Properties.Add((New-Object Management.Automation.PSNoteProperty($pair.Key,$pair.Value)))
            }
            return $object
        } catch { return ,$pairs }
    }
    if ($Value -is [Collections.IList]) {
        $items=New-Object object[] $Value.Count
        for ($i=0;$i -lt $items.Length;$i++) { $items[$i]=ConvertTo-AlgodObject $Value[$i] }
        return ,$items
    }
    return $Value
}
function ConvertFrom-AlgodJson([string]$Json) {
    try { return (ConvertFrom-Json -InputObject $Json -ErrorAction Stop) } catch { Write-Verbose "Algod JSON has keys PowerShell objects cannot hold: $($_.Exception.Message)" }
    if ($PSVersionTable.PSEdition -eq 'Core') { $tree=ConvertFrom-Json -InputObject $Json -AsHashtable }
    else {
        Add-Type -AssemblyName System.Web.Extensions
        $serializer=New-Object Web.Script.Serialization.JavaScriptSerializer
        $serializer.MaxJsonLength=[int]::MaxValue
        $serializer.RecursionLimit=1024
        $tree=$serializer.DeserializeObject($Json)
    }
    return (ConvertTo-AlgodObject $tree)
}
function Get-AlgodJson([string]$Route, [switch]$Optional, [string]$PublicEndpoint) {
    $base=$script:endpoint; $client=$localClient
    if ($PublicEndpoint) { $base=$PublicEndpoint; $client=$downloadClient }
    $req = New-Object Net.Http.HttpRequestMessage([Net.Http.HttpMethod]::Get,($base+$Route))
    $cancel = New-Object Threading.CancellationTokenSource(12000)
    try {
        if (!$PublicEndpoint) { $req.Headers.Add('X-Algo-API-Token',[IO.File]::ReadAllText($cfg.token_file).Trim()) }
        $res = $client.SendAsync($req,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$cancel.Token).GetAwaiter().GetResult()
        try {
            $memory = New-Object IO.MemoryStream
            try {
                Copy-Bounded $res $memory 8388608 $cancel
                $raw = [Text.Encoding]::UTF8.GetString($memory.ToArray())
                if ($Optional -and [int]$res.StatusCode -eq 404) {
                    $missing=if ($Route.Contains('/box?')) { 'box not found' } else { 'account application info not found' }
                    if ((ConvertFrom-AlgodJson $raw).message -ceq $missing) { return $null }
                }
                $null = $res.EnsureSuccessStatusCode()
                # Preserve an empty or single-element participation JSON array on PS 5.1 as well.
                $wrapped = ConvertFrom-AlgodJson ('{"result":'+$raw+'}')
                if ($Route -eq '/v2/participation' -and $null -eq $wrapped.result) { return ,@() }
                return ,$wrapped.result
            } finally { $memory.Dispose() }
        } finally { $res.Dispose() }
    } finally { $req.Dispose(); $cancel.Dispose() }
}
# The MSYS gpgv that Git for Windows ships (usr\bin, beside msys-2.0.dll) is built without drive letters: it
# refuses every keyring at a Windows path ('invalid key resource URL'). Only a native build such as GnuPG for
# Windows can verify here, so the MSYS one is refused by name.
$MsysGpgvProblem='gpgv.exe is the MSYS build from Git for Windows, which cannot read a keyring at a Windows path; install GnuPG for Windows'
function Get-GpgvPath {
    $verifier=(Get-Command gpgv.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    Assert-That (![IO.File]::Exists((Join-Path ([IO.Path]::GetDirectoryName($verifier)) 'msys-2.0.dll'))) "$MsysGpgvProblem ($verifier)"
    return $verifier
}
# gpgv status lines for a detached signature checked against one keyring only, or $null when gpgv fails.
function Invoke-Gpgv([string]$Keyring,[string]$Signature,[string]$File) {
    $verifier=Get-GpgvPath
    # Windows PowerShell 5.1 surfaces even gpgv's success diagnostics as errors.
    $preference=$ErrorActionPreference
    try {
        $ErrorActionPreference='Continue'
        $status=@(& $verifier --status-fd 1 --keyring $Keyring $Signature $File 2>$null)
        $code=$LASTEXITCODE
    } finally { $ErrorActionPreference=$preference }
    if ($code -ne 0) { return $null }
    return ,$status
}
function Confirm-ArchiveSignature($Item,[string]$Archive,[string]$Cache,$Rules,$Config) {
    if (!$Config.require_signature -and !$Config.release_keyring) { return }
    Assert-That ($Item.signature -and [IO.File]::Exists($Config.release_keyring)) 'Signature and trusted keyring required'
    $sig=Get-VerifiedFile $Cache $Item.signature.sha256 $Item.signature.urls 1MB $Rules.cdn
    $status=Invoke-Gpgv $Config.release_keyring $sig $Archive
    Assert-That ($null -ne $status -and ($status -match '^\[GNUPG:\] VALIDSIG ') -and !($status -match '^\[GNUPG:\] (EXPKEYSIG|EXPSIG|REVKEYSIG|KEYEXPIRED|SIGEXPIRED|BADSIG|ERRSIG) ')) 'Release signature invalid'
}
# Release tiers on Windows. Binary-only releases are never installed here: no Algorand-signed Windows build
# exists, so a Windows node waits for the public build of the same version.
$BinaryOnlyProblem='Windows builds carry no Algorand signature'
$BinaryOnlyRefusal="Binary-only releases: not verifiable here ($BinaryOnlyProblem); waiting for the public build"
# An early release whose manifest entry is signed is verified with gpgv against the Algorand keys pinned in this
# tree (lib/algorand-keys.gpg and the algorand_keys release fingerprints of the local whitelist). No key is ever
# fetched and the profile's keyring is not used.
$PinnedKeyring=Join-Path $PSScriptRoot 'algorand-keys.gpg'
# Refuse before any download when the release cannot be verified here.
# The checks a release needs beyond the whitelist, from the booking kind and local policy, the same rule as
# release_checks in lib/sources.sh: an early release (kind 1) needs the GitHub release record, and the pinned
# Algorand signature when its platform's repository is marked signed (and the asset is not an unsigned one) or
# its entry has a signature. Binary-only releases never reach this point on Windows.
function Get-ReleaseChecks($Policy,[string]$Platform,$Item,[int]$Kind) {
    $early=$Kind -eq 1
    $pinned=''
    if ($early) {
        $entry=@($Policy.platforms.$Platform)
        $signed=$entry.Count -ge 2 -and $Policy.repositories.($entry[0]).signed -eq $true
        if ($signed) {
            $unsigned=@($Policy.unsigned_assets | Where-Object { $_ } | ForEach-Object { $_.Replace('{version}',[string]$Item.version) })
            foreach ($url in @($Item.urls)) { if ($unsigned -ccontains ([string]$url).Split('/')[-1]) { $signed=$false } }
        }
        if ($signed -or $null -ne $Item.signature) { $pinned='Early release' }
    }
    return @{pinned=$pinned;github=$early}
}
function Assert-PinnedReady($Item,[string]$What,[string]$Keyring=$PinnedKeyring) {
    Assert-That ($null -ne $Item.signature) "$What needs an Algorand signature"
    Assert-That ([IO.File]::Exists($Keyring)) "$What needs gpgv and the pinned Algorand keyring (the pinned Algorand keyring is missing)"
    Assert-That ([bool](Get-Command gpgv.exe -CommandType Application -ErrorAction SilentlyContinue)) "$What needs gpgv and the pinned Algorand keyring (gpgv is missing; install GnuPG for Windows)"
    try { $null=Get-GpgvPath } catch { throw "$What needs gpgv and the pinned Algorand keyring ($($_.Exception.Message))" }
}
function Confirm-PinnedSignature($Item,[string]$Archive,[string]$Cache,$Rules,[string]$What,
    [string]$Keyring=$PinnedKeyring,$Keys=$policy.algorand_keys.release) {
    Assert-PinnedReady $Item $What $Keyring
    Assert-That (@($Keys).Count -gt 0) 'Missing pinned Algorand key fingerprints'
    $sig=Get-VerifiedFile $Cache $Item.signature.sha256 $Item.signature.urls 1MB $Rules.cdn
    $status=Invoke-Gpgv $Keyring $sig $Archive
    # VALIDSIG <signing key> <date> <time> <expiry> <version> <reserved> <algorithm> <hash> <class> <primary key>
    $valid=@($status | Where-Object { $_ -cmatch '^\[GNUPG:\] VALIDSIG ' })
    Assert-That ($null -ne $status -and $valid.Count -eq 1 -and @($Keys) -ccontains ($valid[0] -split ' ')[11] -and
        !($status -match '^\[GNUPG:\] (BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|NO_PUBKEY) ')) "${What}: signature not verified by the pinned Algorand keys"
}
function Test-SchedulerTools($Config, [switch]$OfferInstall) {
    Assert-That ([Environment]::Is64BitProcess) 'Use native 64-bit Windows PowerShell for the scheduler'
    $commands=@('Add-Type','Add-Member','Get-Acl','Get-ChildItem','Get-CimInstance','Get-FileHash',
        'Get-Item','Get-NetTCPConnection','Get-Process','Get-Service','Invoke-CimMethod',
        'ConvertFrom-Json','ConvertTo-Json','Get-Content','Join-Path','Move-Item','New-Object',
        'Remove-Item','Select-Object','Sort-Object','Split-Path','Start-Sleep','Start-Transcript',
        'Stop-Transcript','Test-Path','Where-Object','ForEach-Object','Out-Null','Write-Output',
        'Write-Warning','Write-Error')
    foreach ($name in $commands) {
        $null=Get-Command -Name $name -CommandType Cmdlet,Function -ErrorAction Stop
    }
    # The archive reader and HTTP client use .NET directly.
    $null=[IO.Compression.GZipStream]
    $null=[Net.Http.HttpClient]
    if ($Config.require_signature -or $Config.release_keyring) {
        if ($OfferInstall -and !(Get-Command gpgv.exe -CommandType Application -ErrorAction SilentlyContinue)) {
            # Registration deliberately strips the interactive user's PATH before preflight.
            $installer=Get-AppxPackage -Name Microsoft.DesktopAppInstaller |
                Select-Object -First 1
            if ($installer) {
                $winget=Join-Path $installer.InstallLocation 'winget.exe'
                if ([IO.File]::Exists($winget)) {
                    [Console]::Error.Write('Missing gpgv.exe. Run winget install --id GnuPG.GnuPG --exact --source winget --scope machine? [y/N] ')
                    if ([Console]::ReadLine() -match '^(y|yes)$') {
                        & $winget install --id GnuPG.GnuPG --exact --source winget --scope machine | Out-Host
                        Assert-That ($LASTEXITCODE -eq 0) 'GnuPG installation failed'
                        $env:Path=[Environment]::GetEnvironmentVariable('Path','Machine')
                    }
                }
            }
        }
        $null=Get-GpgvPath
        Assert-That ($Config.release_keyring -match '^[A-Za-z]:[\\/]' -and [IO.File]::Exists($Config.release_keyring)) 'Missing trusted release signing keyring at an absolute local path'
    }
}
function Assert-ApiListener([int]$DaemonId,[IPAddress]$Selected,$Listeners) {
    $exact=@(); $wildcard=@()
    foreach ($listener in $Listeners) {
        $ip=[IPAddress]::Parse($listener.LocalAddress)
        if ($ip.IsIPv4MappedToIPv6) { $ip=$ip.MapToIPv4() }
        if ($ip.Equals($Selected)) { $exact+=$listener.OwningProcess }
        elseif ($ip.Equals([IPAddress]::IPv6Any) -or
                ($ip.Equals([IPAddress]::Any) -and $Selected.Equals([IPAddress]::Loopback))) { $wildcard+=$listener.OwningProcess }
    }
    $owners=@($(if ($exact.Count) { $exact } else { $wildcard }) | Select-Object -Unique)
    Assert-That ($owners.Count -eq 1 -and $owners[0] -eq $DaemonId) 'Unexpected API listener'
}
# Whether algod.pid names a live process: during a restart it may be missing or name the exited daemon.
function Test-DaemonStarted {
    $daemonId=0
    $pidFile=Join-Path $cfg.data_dir 'algod.pid'
    if (![IO.File]::Exists($pidFile) -or ![int]::TryParse([IO.File]::ReadAllText($pidFile).Trim(),[ref]$daemonId)) { return $false }
    return [bool](Get-Process -Id $daemonId -ErrorAction Ignore)
}
# The process algod.pid names must run the selected algod.exe.
function Assert-SelectedDaemon($Daemon) {
    if ($Daemon.Path -ne (Join-Path $cfg.binary_dir 'algod.exe')) {
        # FUNC 5.5 starts the daemon through ProgramData even when that root
        # is a directory junction to the configured physical installation.
        $root=Get-Item -LiteralPath (Join-Path $env:ProgramData 'func') -Force -ErrorAction SilentlyContinue
        Assert-That ($root.LinkType -eq 'Junction' -and @($root.Target).Count -eq 1 -and
            $Daemon.Path -eq (Join-Path $root.FullName 'bin\algod.exe') -and
            $cfg.binary_dir -eq (Join-Path $root.Target[0] 'bin')) 'Unexpected daemon executable'
    }
}
# The daemon's API endpoint: the port in algod.net, on the profile's loopback address, whose listener it alone owns.
function Get-DaemonEndpoint([int]$DaemonId) {
    $listen = [IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.net')).Trim()
    Assert-That ($listen -match ':([0-9]{1,5})$') 'Invalid algod.net'
    $port = [int]$Matches[1]
    $uri = [uri]$cfg.algod_url
    Assert-That ($cfg.algod_url -match '^http://(127\.0\.0\.1|\[::1\]):[0-9]+/?$' -and ($port -eq $uri.Port -or $cfg.follow_algod_port -eq $true)) 'Unexpected API address'
    Assert-ApiListener $DaemonId $uri.DnsSafeHost (Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction Stop)
    return 'http://'+$uri.Host+':'+$port
}
# The running daemon's version for telemetry events, read like event_algod_version in lib/telemetry.sh: algod.pid
# names the selected algod.exe, which owns the API listener. The rest of Test-Layout guards upgrades, not a version
# label; any refusal there, such as FUNC.exe's short-lived "algod -v" (B123), would leave events without algod_version.
function Get-RunningAlgodVersion {
    if (!(Test-DaemonStarted)) { return '' }
    $daemonId = [int]([IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')).Trim())
    Assert-SelectedDaemon (Get-Process -Id $daemonId)
    $script:endpoint = Get-DaemonEndpoint $daemonId
    return (Get-NodeBuild).version
}
function Test-Layout {
    $daemonId = [int]([IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')).Trim())
    Assert-SelectedDaemon (Get-Process -Id $daemonId)
    $svc = Get-CimInstance Win32_Service -Filter "Name='Algorand Node'"
    $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$daemonId"
    Assert-That ($svc.ProcessId -gt 0 -and $svc.ProcessId -eq $proc.ParentProcessId) 'Unexpected FUNC service wrapper'
    $daemonEndpoint = Get-DaemonEndpoint $daemonId
    Assert-StoppedBinaryDirectory $daemonId
    $script:endpoint = $daemonEndpoint
    $rootDir = Split-Path $cfg.binary_dir
    foreach ($file in 'algorand.json','voi','voi.data') {
        Assert-That (!(Test-Path -LiteralPath (Join-Path $rootDir $file))) 'Adopted or shared FUNC installation'
    }
    Assert-That (!(Get-Service -Name 'Voi Node' -ErrorAction SilentlyContinue)) 'Voi shares the FUNC installation'
    $settings = Join-Path $rootDir 'node-update.json'
    if (Test-Path -LiteralPath $settings) { Assert-That ((Read-JsonFile $settings).mode -cin 'notify','manual') 'Disable FUNC automatic updates' }
}
function Get-UInt($Value) {
    Assert-That ($null -ne $Value -and ($Value -is [int] -or $Value -is [long] -or $Value -is [uint64]) -and $Value -ge 0) 'Invalid ledger integer'
    return [uint64]$Value
}
function Get-NodeBuild {
    $ver = Get-AlgodJson '/versions'
    Assert-That ($ver.genesis_hash_b64 -ceq $cfg.genesis_hash) 'Unexpected genesis hash'
    return @{version=('{0}.{1}.{2}' -f (Get-UInt $ver.build.major),(Get-UInt $ver.build.minor),(Get-UInt $ver.build.build_number)); channel=$ver.build.channel}
}
function Get-RoundStatus([string]$PublicEndpoint) {
    $status=Get-AlgodJson '/v2/status' -PublicEndpoint $PublicEndpoint
    $r=Get-UInt $status.'last-round'
    $catchup=Get-UInt $status.'catchup-time'
    $elapsed=Get-UInt $status.'time-since-last-round'
    Assert-That (($null -eq $status.catchpoint -or $status.catchpoint -is [string]) -and
        ($null -eq $status.'stopped-at-unsupported-round' -or $status.'stopped-at-unsupported-round' -is [bool])) 'Invalid algod status'
    if ($r -eq 0 -or $status.catchpoint -or $catchup -gt 0 -or $elapsed -ge 120000000000 -or $status.'stopped-at-unsupported-round') {
        return @{round=$r;problem='Stalled or catching up'}
    }
    $block=(Get-AlgodJson "/v2/blocks/${r}?format=json&header-only=true" -PublicEndpoint $PublicEndpoint).block
    Assert-That ((Get-UInt $block.rnd) -eq $r) 'Invalid block header'
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long](Get-UInt $block.ts)
    Assert-That ($age -ge -30) 'Block timestamp is in the future'
    $problem=if ($age -gt 120) { 'Stale ledger' }
    return @{round=$r;problem=$problem;time=(Get-UInt $block.ts)}
}
function Get-SyncedRound {
    $probe=Get-RoundStatus
    Assert-That (!$probe.problem) $probe.problem
    return $probe.round
}
function Get-StateMap($Entries) {
    # Base64 is case-sensitive. PowerShell's default hashtable is case-insensitive.
    $map = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach ($e in $Entries) {
        Assert-That ($e.value.type -in 1,2 -and !$map.ContainsKey($e.key)) 'Invalid or duplicate app state'
        $map.Add($e.key,$e.value)
    }
    return ,$map
}
function Get-InRangeParticipation($keys,[uint64]$Round) {
    $accounts = @{}
    Assert-That ($keys -is [Array]) 'Invalid participation list'
    foreach ($k in $keys) {
        $addr = $k.address
        Assert-That ($addr -cmatch '^[A-Z2-7]{58}$') 'Invalid participation address'
        $eligible = (Get-UInt $k.key.'vote-first-valid') -le $Round -and (Get-UInt $k.key.'vote-last-valid') -ge $Round
        if ($null -ne $k.'effective-first-valid') { $eligible = $eligible -and (Get-UInt $k.'effective-first-valid') -le $Round }
        if ($null -ne $k.'effective-last-valid') { $eligible = $eligible -and (Get-UInt $k.'effective-last-valid') -ge $Round }
        if ($eligible) { $accounts[$addr] += @($k.key) }
    }
    return $accounts
}
# Interface numbers of the upgradable gate and registry that this client knows how to read.
$KnownGateFormats=@(2,3,4,5)
$KnownRegistryFormats=@(1)
# One unsigned integer global of a raw global-state list, or $null when it is missing, repeated or of another type.
function Get-GlobalUInt($Entries,[string]$Key) {
    $found=@($Entries | Where-Object { $null -ne $_ -and $_.key -ceq $Key })
    if ($found.Count -ne 1 -or $found[0].value.type -ne 2) { return $null }
    $u=$found[0].value.uint
    if (!($u -is [int] -or $u -is [long] -or $u -is [uint64]) -or $u -lt 0) { return $null }
    return [uint64]$u
}
# Number of set bits in a vouch byte.
function Get-PopCount([int]$Value) { $n=0; while ($Value) { $n+=$Value -band 1; $Value=$Value -shr 1 }; return $n }
# An early record (manifest 32 | flags | vouch | marks | generation 8) is open: no marks, the gate's current
# attester generation and at least its early threshold of vouches, with the threshold above 0.
function Test-EarlyOpen($Tip,[string]$Record) {
    Assert-That ($null -ne $Tip.earlyThreshold -and $null -ne $Tip.attesters) 'Invalid early release state'
    return $Record.Length -eq 86 -and $Record.Substring(68,2) -ceq '00' -and [Convert]::ToUInt64($Record.Substring(70,16),16) -eq $Tip.attesters -and
        $Tip.earlyThreshold -gt 0 -and (Get-PopCount ([Convert]::ToByte($Record.Substring(66,2),16))) -ge $Tip.earlyThreshold
}
# Classify the gate's programs. A legacy pinned approval program keeps its fixed
# behaviour and its pinned clear program. Every other program, the current pin
# included, can be replaced through the gate's own upgrade process, so it is
# followed by the interface number it reports in "format" and its clear program
# is not compared. The trust anchor for such a gate is the application ID and
# creator in the node's profile, which the caller checks first, not the program
# bytes. An unknown or missing format stops the run before any other gate state
# is parsed. Version 3 has the small-validator calendar.
function Get-GateProgram($Params,$Pins) {
    Assert-That ($Params.'approval-program' -is [string] -and $Params.'clear-state-program' -is [string]) 'Unrecognized application code'
    $digest=Get-ProgramDigest $Params.'approval-program'
    $legacy=0
    if ($digest -ceq $Pins.'v0.5.2-approval-program' -or $digest -ceq $Pins.'fixed-reserve-calendar-approval-program') { $legacy=3 }
    elseif ($digest -ceq $Pins.'v0.5.1-approval-program') { $legacy=2 }
    elseif ($digest -ceq $Pins.'v0.5.0-approval-program') { $legacy=1 }
    if ($legacy) {
        Assert-That ((Get-ProgramDigest $Params.'clear-state-program') -ceq $Pins.'clear-state-program') 'Unrecognized application code'
        return @{digest=$digest;version=$legacy;format=$null;proposals=$false;identity="$digest legacy"}
    }
    $format=Get-GlobalUInt $Params.'global-state' 'Zm9ybWF0'
    Assert-That ($null -ne $format -and $KnownGateFormats -contains $format) 'Unrecognized application code'
    # Only the followed program lists approvable binaries in proposal boxes; older pins have none.
    return @{digest=$digest;version=3;format=$format;proposals=$true;identity="$digest $format"}
}
# Pending upgrade decisions as "kind<TAB>approval hash<TAB>ready" rows (ready is 'never'
# when its top byte is set). A decision is pending while upgrades are not given up, it was
# approved in the current epoch (keys and upgrade wait) and its 30-day execution window has not lapsed.
# The registry decision ends when the registry records its ready time as done.
function Get-PendingUpgrades($Entries,[uint64]$Done,[uint64]$Time) {
    $renounced=Get-GlobalUInt $Entries 'cmVub3VuY2Vk'
    $epoch=Get-GlobalUInt $Entries 'ZXBvY2g='
    Assert-That ($null -ne $renounced -and $null -ne $epoch) 'Invalid upgrade state'
    $rows=@()
    if ($renounced -ne 0) { return ,$rows }
    foreach ($slot in @(@('gate','dXBnMA=='),@('registry','dXBnMQ=='),@('renounce','dXBnMg=='))) {
        $found=@($Entries | Where-Object { $null -ne $_ -and $_.key -ceq $slot[1] })
        if (!$found.Count) { continue }
        Assert-That ($found.Count -eq 1 -and $found[0].value.type -eq 1 -and $found[0].value.bytes -is [string]) 'Invalid pending upgrade'
        $value=''
        try { $value=ConvertTo-Hex ([Convert]::FromBase64String($found[0].value.bytes)) } catch { }
        Assert-That ($value.Length -eq 232) 'Invalid pending upgrade'
        if ([Convert]::ToUInt64($value.Substring(216,16),16) -ne $epoch) { continue }
        $ready='never'
        if ($value.Substring(200,2) -ceq '00') {
            $at=[Convert]::ToUInt64($value.Substring(200,16),16)
            if ($Time -gt $at+2592000) { continue }
            if ($slot[0] -ceq 'registry' -and $at -eq $Done) { continue }
            $ready=$at.ToString([Globalization.CultureInfo]::InvariantCulture)
        }
        $rows+="$($slot[0])`t$($value.Substring(0,64))`t$ready"
    }
    return ,$rows
}
# One line per pending decision for check, status and preview output.
function Format-UpgradeLines($Rows) {
    foreach ($row in $Rows) {
        if (!$row) { continue }
        $kind,$program,$ready=$row -split "`t"
        $when='never'
        if ($ready -cne 'never') {
            # A time after year 9999 cannot be shown as a date; both clients print it as a number.
            if ([uint64]$ready -le 253402300799) {
                $when=[DateTimeOffset]::FromUnixTimeSeconds([long]$ready).UtcDateTime.ToString('yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)+' UTC'
            } else { $when="unix time $ready" }
        }
        switch ($kind) {
            'gate' { "gate upgrade pending: program $program ready $when" }
            'registry' { "registry upgrade pending: program $program ready $when" }
            'renounce' { "upgrades will be given up at $when" }
        }
    }
}
# Why an early record does not open the early path for a booking of this manifest, or nothing when it does.
function Get-EarlyClosedReason($Tip,[string]$Record,[string]$Manifest) {
    if ($Record.Length -ne 86) { return 'no early record' }
    if ($Record.Substring(0,64) -cne $Manifest) { return 'the attesters vouched for another manifest' }
    if ([Convert]::ToByte($Record.Substring(68,2),16)) { return 'blocked' }
    if ([Convert]::ToUInt64($Record.Substring(70,16),16) -ne $Tip.attesters) { return 'new attester set' }
    if (!$Tip.earlyThreshold) { return 'the early path is off' }
    if ((Get-PopCount ([Convert]::ToByte($Record.Substring(66,2),16))) -lt $Tip.earlyThreshold) { return 'too few vouches' }
    return ''
}
function Get-GateSnapshot($tip, $pins, $keys, [string]$PublicEndpoint) {
    $app = Get-AlgodJson "/v2/applications/$($cfg.app_id)" -PublicEndpoint $PublicEndpoint
    Assert-That ($app.id -eq $cfg.app_id -and $app.params.creator -ceq $cfg.creator) 'Unexpected application'
    $program=Get-GateProgram $app.params $pins
    $tip.gateFormat=$program.version
    $tip.proposals=$program.proposals
    $tip.program=$program.identity
    $proposals=$program.proposals
    $tip.accountMarkers=$program.format -ge 3
    # Format 4 receipts also hold the payer and the box rent it paid (56 bytes, 16 before).
    $tip.receiptBytes=if ($program.format -ge 4) { 56 } else { 16 }
    # A followed gate (formats 2 to 4) has release tiers: booking kinds, release flags, early and level records.
    $tip.tiers=$null -ne $program.format
    $tip.earlyThreshold=Get-GlobalUInt $app.params.'global-state' 'ZWFybHk='
    $tip.attesters=Get-GlobalUInt $app.params.'global-state' 'YXR0ZXN0ZXJz'
    $approved = Get-StateMap $app.params.'global-state'
    $generation = $approved['Y3ljbGU=']
    Assert-That ($generation.type -eq 2) 'Invalid governance cycle'
    $cycle = Get-UInt $generation.uint
    Assert-That ($cycle -le 9007199254740991) 'Invalid governance cycle'
    $tip.cycle=$cycle
    $tip.upgrades=@()
    if ($null -ne $program.format) {
        # A followed gate is bound to its registry. Refuse a registry that names another gate.
        $bound=$approved['ZGVsZWdhdGlvbg==']
        Assert-That ($bound.type -eq 2 -and (Get-UInt $bound.uint) -gt 0) 'Invalid delegation registry'
        $registryApp=Get-AlgodJson "/v2/applications/$($bound.uint)" -PublicEndpoint $PublicEndpoint
        Assert-That ($registryApp.id -eq $bound.uint) 'Unexpected delegation registry'
        $registryGate=Get-GlobalUInt $registryApp.params.'global-state' 'Z2F0ZQ=='
        Assert-That ($null -ne $registryGate -and $registryGate -eq $cfg.app_id) 'Delegation registry is bound to another gate'
        # A registry with an unknown interface number is not read with the known grant layout.
        $registryFormat=Get-GlobalUInt $registryApp.params.'global-state' 'Zm9ybWF0'
        Assert-That ($null -ne $registryFormat -and $KnownRegistryFormats -contains $registryFormat) 'Unrecognized delegation registry program'
        $done=Get-GlobalUInt $registryApp.params.'global-state' 'ZG9uZQ=='
        Assert-That ($null -ne $done) 'Invalid delegation registry'
        Assert-That ($registryApp.params.'approval-program' -is [string]) 'Unrecognized delegation registry program'
        # The registry's program and format join the gate's, so a registry upgrade also ends a pass.
        $tip.program="$($program.identity) $(Get-ProgramDigest $registryApp.params.'approval-program') $registryFormat"
        $tip.upgrades=Get-PendingUpgrades $app.params.'global-state' $done $tip.time
    }
    $accounts=Get-InRangeParticipation $keys $tip.round
    $tip.target=''; $tip.binding=''; $tip.proposal='-'; $tip.kind=0; $tip.flags=0; $tip.early='-'; $tip.level=''; $tip.levelUntil=$null; $tip.held=$null; $tip.retry=$false; $tip.windows=@(); $tip.receipts=''; $members=@(); [decimal]$balance=0
    $tip.keyCount=$keys.Count
    $tip.matchingAccounts=@()
    $tip.matchingRegistrations=@{}
    $tip.enrolled=@()
    $registrations = [Collections.Generic.List[string]]::new()
    foreach ($addr in ($accounts.Keys | Sort-Object)) {
        $route="/v2/accounts/${addr}?exclude=all"
        $info=Get-AlgodJson $route -PublicEndpoint $PublicEndpoint
        Assert-That ($info.address -ceq $addr) 'Invalid ledger participation address'
        if ((Get-UInt $info.round) -ne $tip.round) { return }
        $registered=$info.participation; $amount=$info.amount; $status=$info.status
        if ($null -eq $registered) {
            $registrations.Add("$addr none")
            continue
        }
        $vote=$registered.'vote-participation-key'
        $selection=$registered.'selection-participation-key'
        foreach ($key in $vote,$selection) {
            Assert-That ($key -is [string] -and $key -cmatch '\A[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=\z' -and $key -cne ('A'*43+'=')) 'Invalid ledger participation key'
        }
        $first=Get-UInt $registered.'vote-first-valid'
        $lastVote=Get-UInt $registered.'vote-last-valid'
        $registrations.Add("$addr $vote $selection $first $lastVote")
        $matching=@($accounts[$addr] | Where-Object {
            $_.'vote-participation-key' -is [string] -and $_.'selection-participation-key' -is [string] -and
            $_.'vote-participation-key' -ceq $vote -and $_.'selection-participation-key' -ceq $selection
        })
        if (!$matching.Count -or $first -gt $tip.round -or $lastVote -lt $tip.round) { continue }
        $tip.matchingAccounts+=$addr
        $tip.matchingRegistrations[$addr]=$registered
        $members+=Get-AddressHex $addr
        Assert-That ($status -cin 'Online','Offline') 'Invalid participating balance'
        if ($status -ceq 'Online') { $balance+=Get-UInt $amount }
    }
    $delegation=$approved['ZGVsZWdhdGlvbg==']
    Assert-That ($delegation.type -eq 2 -and (Get-UInt $delegation.uint) -gt 0) 'Invalid delegation registry'
    $pending=@()
    if ($members.Count) { $pending=@(Get-DelegatedConsent $tip $approved $cycle $members $delegation.uint $PublicEndpoint) }
    $gates=@()
    if ($pending.Count -and $members.Count) {
        $ledger=Get-AlgodJson '/v2/ledger/supply' -PublicEndpoint $PublicEndpoint
        if ((Get-UInt $ledger.current_round) -ne $tip.round) { return }
        [decimal]$supply=Get-UInt $ledger.'online-stake'
        Assert-That ($supply -gt 0) 'Invalid online stake'
        $scope=Get-ScopeHash $members
        foreach ($g in $pending) {
            Assert-That ($g.target.Length -eq 64 -and $g.binding.Length -eq 128 -and $g.permit.Length -eq 112) 'Invalid gate sizes'
            $start=[Convert]::ToUInt64($g.permit.Substring(64,16),16)
            $end=[Convert]::ToUInt64($g.permit.Substring(80,16),16)
            $weight=[Convert]::ToUInt64($g.permit.Substring(96,16),16)
            $small=$tip.gateFormat -ge 3 -and $weight -gt 1000000 -and $weight -le 1100000
            $immediate=$tip.accountMarkers -and $weight -eq 1000000
            if ($immediate) {
                Assert-That ($start -gt 0 -and $end -eq $start+300) 'Invalid immediate booking window'
                $limit=0
            } elseif ($small) {
                Assert-That ($start -gt 0 -and $end -gt $start -and $end -le $start+300 -and
                    $end -le $start-($start%3600)+3600) 'Invalid small booking window'
                $limit=$weight-1000000
            } elseif ($tip.gateFormat -ge 3) {
                Assert-That ($weight -gt 0 -and $weight -le 100000 -and $start -gt 0 -and $start%300 -eq 0 -and $end -eq $start+300) 'Invalid booking window'
                $limit=$weight
            } else {
                Assert-That ($start -gt 0 -and (($weight -le 10000 -and !$end) -or ($weight -gt 10000 -and $weight -le 100000 -and $start%300 -eq 0 -and $end -eq $start+300))) 'Invalid booking window'
                $limit=[Math]::Max([long]10000,[long]$weight)
            }
            # An ended window is dropped before anything else is read or said about it, as in Bash.
            if ($end -and $end -le $tip.time) { continue }
            if ($scope -cne $g.permit.Substring(0,64)) { continue }
            $allowed=$supply*[decimal]$limit
            if ($immediate) {
                if ($balance -ge 30000000000) {
                    [Console]::Error.WriteLine('Booking skipped: immediate upgrades require less than 30,000 online ALGO.')
                    continue
                }
            } elseif ($balance*1000000 -gt $allowed -or ($small -and $balance*1000000 -eq $allowed)) {
                if ($small) {
                    [Console]::Error.WriteLine("Booking skipped: current stake reaches or exceeds the small-validator threshold of $limit millionths of online stake.")
                    continue
                }
                [Console]::Error.WriteLine("Booking skipped: current stake exceeds the authorized share of $limit millionths of online stake.")
                continue
            }
            # The binding is the first 64 bytes; a format gate's release record also holds flags, version and platform mask (97 bytes).
            $release=Get-BookingBox $cfg.app_id ('74'+$g.target) $tip $PublicEndpoint
            $flags=0; $early='-'
            if ($g.kind -eq 1) {
                # Early (binding zero32||manifest): after a majority approval only that approval of the same manifest
                # without bit2 counts; before it the early record must be open for the same manifest.
                if ($g.binding.Substring(0,64) -cne ('0'*64)) { continue }
                if ($release) {
                    if ($release.Length -ne 194 -or $release.Substring(64,64) -cne $g.binding.Substring(64)) {
                        [Console]::Error.WriteLine('Booking skipped: the majority approved another manifest of this early release.'); continue
                    }
                    $flags=[Convert]::ToByte($release.Substring(128,2),16)
                } else {
                    $early=Get-BookingBox $cfg.app_id ('65'+$g.target) $tip $PublicEndpoint
                    if ($early.Length -ne 86 -or $early.Substring(0,64) -cne $g.binding.Substring(64) -or !(Test-EarlyOpen $tip $early)) {
                        [Console]::Error.WriteLine("Booking skipped: the early release is closed ($(Get-EarlyClosedReason $tip $early $g.binding.Substring(64))).")
                        continue
                    }
                    $flags=[Convert]::ToByte($early.Substring(64,2),16)
                }
                if ($flags -band 4) { continue }
                $proposalKey='70'+$g.binding.Substring(64)+('{0:x2}' -f $flags)
            } else {
                $size=128; $named=64
                if ($tip.tiers) { $size=194; $named=66 }
                if ($release.Length -ne $size -or $release.Substring(0,128) -cne $g.binding) { continue }
                if ($tip.tiers) { $flags=[Convert]::ToByte($release.Substring(128,2),16) }
                if ($g.kind -eq 0 -and ($flags -band 4)) { [Console]::Error.WriteLine('Booking skipped: binary-only release booked without acknowledgement.'); continue }
                if ($g.kind -eq 2 -and !($flags -band 4)) { continue }
                $proposalKey='70'+$release.Substring(64,$named)
            }
            if ($tip.target -and ($tip.target -cne $g.target -or $tip.binding -cne $g.binding)) { throw 'Conflicting validator gates' }
            $proposal='-'
            if ($proposals) { $proposal=Get-BookingBox $cfg.app_id $proposalKey $tip $PublicEndpoint }
            $tip.target=$g.target; $tip.binding=$g.binding; $tip.proposal=$proposal; $tip.windows+=@{start=$start;end=$end}
            $tip.kind=$g.kind; $tip.flags=$flags; $tip.early=$early
            $tip.receipts+="$($g.owner) $($g.target) $($g.binding) $($g.expiry) $($g.permit)`n"
            $gates+="$($g.owner) $($g.target) $($g.binding) $($g.expiry) $($g.permit) $balance/$supply $proposal $($g.kind) $flags $early"
        }
    }
    if ($tip.retry) { return }
    $last=Get-AlgodJson '/v2/status' -PublicEndpoint $PublicEndpoint
    if ((Get-UInt $last.'last-round') -ne $tip.round) { return }
    return @{enrolled=($tip.enrolled -join " "); members=($tip.matchingAccounts -join " "); cycle=$cycle; gates=($gates -join "`n"); registrations=($registrations -join "`n"); program=$tip.program; upgrades=($tip.upgrades -join "`n"); level=$tip.level}
}
# Release flag names: bit0 critical, bit1 consensus upgrade, bit2 binary-only.
function Format-ReleaseFlags([int]$Flags) {
    $names=@()
    if ($Flags -band 1) { $names+='critical' }
    if ($Flags -band 2) { $names+='consensus' }
    if ($Flags -band 4) { $names+='binary-only' }
    if (!$names.Count) { return 'none' }
    return $names -join ','
}
$AutomaticLevels=@('manual','critical','no-consensus','all')
# Whether an automatic level takes a release of these flags: 1 critical, 2 critical or no consensus upgrade, 3 all.
function Test-LevelCovers([int]$Level,[int]$Flags) {
    switch ($Level) { 1 { return [bool]($Flags -band 1) } 2 { return ($Flags -band 1) -or !($Flags -band 2) } 3 { return $true } }
    return $false
}
# What makes bookAuto refuse every release for this level, whatever the release: a level set on a node of another
# platform, and grants that expire within the gate's floor of 34000 rounds. As report_level_refusals in preview.sh.
function Get-LevelRefusals($Gate) {
    $levelBit=[Convert]::ToByte($Gate.level.Substring(2,2),16)
    $bit=$policy.platform_index."windows-$arch-func"
    if (($bit -is [int] -or $bit -is [long]) -and $levelBit -ne $bit) {
        "Automatic upgrades: level set for platform bit $levelBit, not this host's bit $bit; run set-level here"
    }
    if ($null -ne $Gate.levelUntil -and $Gate.levelUntil -lt $Gate.round+34000) {
        "Automatic upgrades: refused, the level's grants expire before round $($Gate.round+34000); renew them and run set-level"
    }
}
# Status lines: the booking's kind and flags, the automatic level (void when its grants are not the configured
# ones) and the declined binary, shown with or without a booking, a booking that holds the automatic slot, and
# that binary-only releases cannot be verified on Windows.
function Format-TierLines($Gate) {
    if ($Gate.target) {
        $label=@('normal','early','binary-only','automatic')[$Gate.kind]
        if ($Gate.kind -eq 1) {
            if ($Gate.early -ceq '-') { $label+=', approved by the majority' }
            else {
                $threshold='?'; if ($null -ne $Gate.earlyThreshold) { $threshold=$Gate.earlyThreshold }
                $label+=" ($(Get-PopCount ([Convert]::ToByte($Gate.early.Substring(66,2),16))) of $threshold vouches)"
            }
        }
        if ($Gate.kind -eq 2) { $label+=', acknowledged' }
        "Booking     $label $([char]0xB7) flags $(Format-ReleaseFlags $Gate.flags)"
    }
    if (!$Gate.tiers) { return }
    if ($Gate.level) {
        $configured=@($cfg.delegation_grants) -join ''
        if ($configured -and $Gate.level.Substring(198) -cne $configured) { 'Automatic upgrades: level void: run set-level' }
        else {
            "Automatic upgrades: $($AutomaticLevels[[Convert]::ToByte($Gate.level.Substring(0,2),16)])"
            if ([Convert]::ToByte($Gate.level.Substring(0,2),16)) { Get-LevelRefusals $Gate }
        }
        if ($Gate.level.Substring(4,64) -cne ('0'*64)) { "Declined binary: $($Gate.level.Substring(4,64))" }
    } elseif ($Gate.matchingAccounts.Count) { 'Automatic upgrades: manual' }
    if (!$Gate.target -and $Gate.held) {
        $kind=@('normal','early','binary-only','automatic')[$Gate.held.kind]
        if ($Gate.held.end) { $until="the window end $([DateTimeOffset]::FromUnixTimeSeconds([long]$Gate.held.end).UtcDateTime.ToString('yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)) UTC" }
        else { $until="expiry round $($Gate.held.expiry)" }
        "Your $kind booking cannot install and holds the automatic slot until $until; book the approved release with booking-request or cancel it"
    }
    "Binary-only releases: not verifiable here ($BinaryOnlyProblem)"
}
# Every box of the gate whose name starts with a prefix, at the decision round: name to value, in hex.
function Get-GateBoxes($Gate,[string]$Prefix) {
    $boxes=@{}; $next=''
    do {
        $route="/v2/applications/$($cfg.app_id)/boxes?include=values&limit=1000&round=$($Gate.round)&prefix=b64:$([uri]::EscapeDataString([Convert]::ToBase64String((ConvertFrom-Hex $Prefix))))"
        if ($next) { $route+="&next=$([uri]::EscapeDataString($next))" }
        $page=Get-AlgodJson $route
        Assert-That ((Get-UInt $page.round) -eq $Gate.round -and $null -ne $page.boxes) 'Invalid box listing'
        foreach ($box in @($page.boxes)) { $boxes[(ConvertTo-Hex ([Convert]::FromBase64String($box.name)))]=ConvertTo-Hex ([Convert]::FromBase64String($box.value)) }
        $next=[string]$page.'next-token'
    } while ($next)
    return $boxes
}
# The releases command: an informational list of the gate's release proposals for this platform, newest
# first, read at the decision round. It decides nothing.
function Get-ReleaseRows($Gate,[string]$Platform,[string]$ProfilePath,[switch]$All) {
    Assert-That $Gate.tiers 'This gate has no release proposals'
    $bit=$policy.platform_index.$Platform
    Assert-That (($bit -is [int] -or $bit -is [long]) -and $bit -ge 0 -and $bit -lt 64) 'This platform has no index in the local whitelist'
    Assert-That ($null -ne $Gate.earlyThreshold -and $null -ne $Gate.attesters) 'Invalid early release state'
    # The level record is keyed by the members: it is read with or without a booking.
    $level=[string]$Gate.level; $void=$false; $lastId=''; $lastVersion=''; $lastCycle=$null; $levelBit=0; $until=[uint64]0
    if ($level) {
        $configured=@($cfg.delegation_grants) -join ''
        $void=$configured -and $level.Substring(198) -cne $configured
        $lastId=$level.Substring(68,64); $lastVersion=$level.Substring(132,48); $lastCycle=[Convert]::ToUInt64($level.Substring(180,16),16)
        $levelBit=[Convert]::ToByte($level.Substring(2,2),16)
        if ($null -ne $Gate.levelUntil) { $until=[uint64]$Gate.levelUntil }
    }
    $autoPending=$Gate.held -and $Gate.held.kind -eq 3
    $pending=($Gate.held -and !$autoPending) -or ($Gate.target -and $Gate.kind -ne 3)
    $installed=@($Gate.version.Split('.') | ForEach-Object { [uint64]$_ })
    $proposals=Get-GateBoxes $Gate '70'; $releases=Get-GateBoxes $Gate '74'; $records=Get-GateBoxes $Gate '65'
    $base="updater.ps1 booking-request '$ProfilePath'"
    $rows=@(foreach ($name in $proposals.Keys) {
        $value=$proposals[$name]
        $manifest=$name.Substring(2,64); $flags=[Convert]::ToByte($name.Substring(66,2),16); $count=($value.Length-48)/80
        $words=@(foreach ($i in 0,16,32) { [Convert]::ToUInt64($value.Substring($i,16),16) })
        $newer=$false
        for ($i=0;$i -lt 3;$i++) { if ($words[$i] -ne $installed[$i]) { $newer=$words[$i] -gt $installed[$i]; break } }
        if (!$All -and !$newer) { continue }
        for ($i=0;$i -lt $count;$i++) {
            $digest=$value.Substring(48+64*$i,64)
            $mask=[Convert]::ToUInt64($value.Substring(48+64*$count+16*$i,16),16)
            if (!(($mask -shr $bit) -band 1)) { continue }
            $t=[string]$releases['74'+$digest]; $e=[string]$records['65'+$digest]
            $named=$manifest+('{0:x2}' -f $flags)
            $vouches=0; if ($e.Length -eq 86) { $vouches=Get-PopCount ([Convert]::ToByte($e.Substring(66,2),16)) }
            if ($t.Length -eq 194 -and $t.Substring(64,66) -ceq $named) { $state='approved' }
            # The majority approved another bundle of this binary (another manifest or other flags).
            elseif ($t.Length -eq 194) { $state="superseded (approved with flags $(Format-ReleaseFlags ([Convert]::ToByte($t.Substring(128,2),16))))" }
            # A binary-only proposal closes its early record with the binary-only mark until the majority votes.
            elseif ($e.Length -eq 86 -and ([Convert]::ToByte($e.Substring(68,2),16) -band 3) -eq 3) { $state='proposed (binary-only, waiting for the majority)' }
            elseif ($e.Length -eq 86 -and ([Convert]::ToByte($e.Substring(68,2),16) -band 1)) { $state='blocked' }
            elseif ($e.Length -eq 86 -and $e.Substring(0,66) -ceq $named -and [Convert]::ToUInt64($e.Substring(70,16),16) -eq $Gate.attesters -and $Gate.earlyThreshold -gt 0) {
                $state="early $vouches of $($Gate.earlyThreshold)"
            } else { $state='proposed' }
            $declined='-'; $automatic='-'
            if ($level) {
                $declined='no'; if ($level.Substring(4,64) -ceq $digest -and $digest -cne ('0'*64)) { $declined='yes' }
                $automatic='no'
                if ($void) { $automatic='no (level void)' }
                elseif ($state -ceq 'approved' -and $declined -ceq 'no' -and (Test-LevelCovers ([Convert]::ToByte($level.Substring(0,2),16)) $flags)) {
                    # What bookAuto refuses as well, in its order: a release not built for the level's platform, the
                    # same approval already booked this cycle, a version below the last automatic booking (or the same
                    # version without an allowed build transition), any booking of yours that has not ended,
                    # and grants that expire within 34000 rounds. As in Bash.
                    $order=[string]::CompareOrdinal($value.Substring(0,48),$lastVersion)
                    if (!(([Convert]::ToUInt64($t.Substring(178,16),16) -shr $levelBit) -band 1)) { $automatic="no (level set for platform bit $levelBit; run set-level here)" }
                    elseif ($t.Substring(0,64) -ceq $lastId -and $lastCycle -eq $Gate.cycle) { $automatic='booked' }
                    elseif ($order -lt 0) { $automatic='no (older than your last automatic booking)' }
                    elseif ($order -eq 0 -and $lastCycle -eq $Gate.cycle -and
                        (($flags -band 4) -or ($Gate.accountMarkers -and !([Convert]::ToByte($level.Substring(196,2),16) -band 4)))) { $automatic='no (same version already booked this cycle)' }
                    elseif ($autoPending -and ($order -ne 0 -or ($flags -band 4) -or !([Convert]::ToByte($level.Substring(196,2),16) -band 4))) { $automatic='no (automatic booking pending)' }
                    elseif ($pending) { $automatic='no (your pending booking)' }
                    elseif ($until -lt $Gate.round+34000) { $automatic='no (grants expire too soon)' }
                    else { $automatic='yes' }
                }
            }
            $verifiable='-'; if ($flags -band 4) { $verifiable="no ($BinaryOnlyProblem)" }
            $request='-'
            if ($state -ceq 'approved' -and !($flags -band 4)) { $request="$base -TargetDigest $digest -ExpiryRound ROUND -OutputFile FILE" }
            elseif ($state -clike 'early *' -and $vouches -ge $Gate.earlyThreshold) {
                $request="$base -TargetDigest $digest -Early -Manifest $manifest -ExpiryRound ROUND -OutputFile FILE"
            }
            [pscustomobject][ordered]@{sort=('{0:d20}{1:d20}{2:d20} {3}' -f $words[0],$words[1],$words[2],$digest);version=($words -join '.');digest=$digest;manifest=$manifest
                flags=[int]$flags;state=$state;declined=$declined;automatic=$automatic;binary_only_verifiable=$verifiable;booking_request=$request}
        }
    })
    return ,@($rows | Sort-Object -Property sort -Descending -CaseSensitive | Select-Object -Property * -ExcludeProperty sort)
}
# The proposal box p||manifest||flags holds itob(major) itob(minor) itob(patch), 1 to 8 algod digests and
# one 8-byte platform mask per digest. '-' marks an older pinned program without proposals. Without a
# version only the list is checked.
function Test-ReleaseProposal($Gate,[string]$Version) {
    $value=[string]$Gate.proposal
    if ($value -ceq '-') { return }
    $ok=$value -cmatch '\A[0-9a-f]+\z' -and $value.Length -ge 128 -and $value.Length -le 688 -and ($value.Length-48)%80 -eq 0
    if ($ok) {
        $listed=$false
        for ($i=48; $i -lt 48+($value.Length-48)/80*64; $i+=64) { if ($value.Substring($i,64) -ceq $Gate.target) { $listed=$true } }
        $words=foreach ($i in 0,16,32) { [Convert]::ToUInt64($value.Substring($i,16),16).ToString([Globalization.CultureInfo]::InvariantCulture) }
        $ok=$listed -and (!$Version -or $Version -ceq ($words -join '.'))
    }
    Assert-That $ok 'release proposal mismatch'
}
function Get-Decision {
    $pins=Read-JsonFile (Join-Path $PSScriptRoot 'contract-pins.json')
    :attempts for ($attempt=0; $attempt -lt 4; $attempt++) {
        $tip=Get-NodeBuild
        $probe=Get-RoundStatus
        $tip.time=$probe.time
        $tip.localRound=$probe.round
        $tip.round=$probe.round
        $tip.public=[bool]$probe.problem
        if ($tip.public) {
            Assert-That ($cfg.mainnet_recovery -eq $true) $probe.problem
            # Matching RPC responses do not prove the contents of application boxes.
            Assert-That ($Action -in 'preview','configure') "$($probe.problem). Authorization requires a synced local node"
        }
        $keys=Get-AlgodJson '/v2/participation'
        if (!$tip.public) {
            if (Get-GateSnapshot $tip $pins $keys) { return $tip }
            continue
        }
        [Console]::Error.WriteLine("Local round $($tip.localRound): $($probe.problem); consulting both mainnet recovery endpoints for diagnostics only")
        $primary=$null
        foreach ($url in $policy.mainnet_recovery.algod_urls) {
            $remote=Get-AlgodJson '/versions' -PublicEndpoint $url
            Assert-That ($remote.genesis_hash_b64 -ceq $cfg.genesis_hash) 'Unexpected public network'
            $probe=Get-RoundStatus -PublicEndpoint $url
            Assert-That (!$probe.problem -and $probe.round -ge $tip.localRound) 'Public recovery ledger is stale or behind the node'
            if ($primary -and $probe.round -ne $tip.round) { continue attempts }
            $tip.time=$probe.time
            $tip.round=$probe.round
            $snapshot=Get-GateSnapshot $tip $pins $keys $url
            if (!$snapshot) { continue attempts }
            $hash=(Get-AlgodJson "/v2/blocks/$($tip.round)/hash" -PublicEndpoint $url).blockHash
            Assert-That ($hash -is [string] -and $hash -cmatch '\A[A-Z2-7]{52}\z') 'Invalid public block hash'
            if ($primary) {
                Assert-That ($hash -ceq $primary.hash -and $tip.time -eq $primary.time) "Mainnet recovery endpoints disagree on the block hash at round $($tip.round)"
                Assert-That ($snapshot.program -ceq $primary.program) "Mainnet recovery endpoints disagree on the gate program at round $($tip.round)"
                Assert-That ($snapshot.upgrades -ceq $primary.upgrades) "Mainnet recovery endpoints disagree on pending upgrades at round $($tip.round)"
                Assert-That ($snapshot.registrations -ceq $primary.registrations) "Mainnet recovery endpoints disagree on validator registration at round $($tip.round)"
                Assert-That ($snapshot.cycle -eq $primary.cycle) "Mainnet recovery endpoints disagree on the governance cycle at round $($tip.round)"
                Assert-That ($snapshot.gates -ceq $primary.gates) "Mainnet recovery endpoints disagree on validator authorization at round $($tip.round)"
                Assert-That ($snapshot.level -ceq $primary.level) "Mainnet recovery endpoints disagree on the level record at round $($tip.round)"
            } else {
                $primary=$snapshot
                $primary.hash=$hash; $primary.time=$tip.time
            }
        }
        return $tip
    }
    throw 'Could not read a consistent ledger round'
}
function Read-Fully($Stream, [byte[]]$Buffer, [int]$Count) {
    $pos=0
    while ($pos -lt $Count) {
        $n=$Stream.Read($Buffer,$pos,$Count-$pos)
        Assert-That ($n -gt 0) 'Truncated archive'
        $pos += $n
    }
}
# Parse headers directly to validate type, length, names and duplicates before writing allowlisted files.
# This also covers FUNC hosts running Windows PowerShell 5.1 without tar.exe.
function Expand-NodeTools($Archive,$Directory,[switch]$DaemonOnly) {
    # Only emit fixed local filenames. Never extract paths or links supplied by a tar.
    $allow = @('algod','goal','algoh','algotmpl','kmd','algokey','algocfg','diagcfg','carpenter','catchpointdump','netgoal','catchupsrv','msgpacktool','node_exporter','tealcut','tealdbg')
    $stream=[IO.File]::OpenRead($Archive)
    try {
        $gzip=New-Object IO.Compression.GZipStream($stream,[IO.Compression.CompressionMode]::Decompress)
        try {
            $header=New-Object byte[] 512
            $buffer=New-Object byte[] 65536
            [long]$expanded=0
            for ($count=0; $count -lt 4096; $count++) {
                Read-Fully $gzip $header 512
                if ($header[0] -eq 0) {
                    Assert-That (([BitConverter]::ToString($header) -replace '[-0]','') -eq '') 'Invalid end of tar'
                    break
                }
                $stored=[Convert]::ToInt32([Text.Encoding]::ASCII.GetString($header,148,8).Trim([char]0,' '),8)
                $checksum=0
                for ($i=0;$i -lt 512;$i++) { if ($i -ge 148 -and $i -lt 156) { $checksum+=32 } else { $checksum+=$header[$i] } }
                Assert-That ($stored -eq $checksum) 'Invalid tar header checksum'
                $name=[Text.Encoding]::ASCII.GetString($header,0,100).TrimEnd([char]0)
                $prefix=[Text.Encoding]::ASCII.GetString($header,345,155).TrimEnd([char]0)
                if ($prefix) { $name="$prefix/$name" }
                if ($name.StartsWith('./')) { $name=$name.Substring(2) }
                [long]$size=[Convert]::ToInt64([Text.Encoding]::ASCII.GetString($header,124,12).Trim([char]0,' '),8)
                $expanded += $size
                Assert-That ($size -ge 0 -and $expanded -le 1536MB) 'Archive expansion limit'
                $dest=$null
                try {
                    if ($name -cmatch '^bin/([a-z0-9_]+)\.exe$' -and $Matches[1] -cin $allow -and (!$DaemonOnly -or $Matches[1] -ceq 'algod')) {
                        Assert-That ($header[156] -in 0,48 -and $size -gt 0 -and $size -le 384MB) 'Invalid executable member'
                        $dest=[IO.File]::Open((Join-Path $Directory ($Matches[1]+'.exe')),'CreateNew','Write','None')
                    }
                    $remaining=$size
                    while ($remaining -gt 0) {
                        $n=[int][Math]::Min([long]$buffer.Length,$remaining)
                        Read-Fully $gzip $buffer $n
                        if ($dest) { $dest.Write($buffer,0,$n) }
                        $remaining -= $n
                    }
                    if ($dest) { $dest.Flush($true) }
                } finally { if ($dest) { $dest.Dispose() } }
                Read-Fully $gzip $buffer ([int]((512-($size%512))%512))
            }
            Assert-That ($count -lt 4096 -and [IO.File]::Exists((Join-Path $Directory 'algod.exe')) -and ($DaemonOnly -or [IO.File]::Exists((Join-Path $Directory 'goal.exe')))) 'Missing binaries or archive limit exceeded'
        } finally { $gzip.Dispose() }
    } finally { $stream.Dispose() }
}
function Set-NodeService($Action) {
    $svc=Get-Service -Name 'Algorand Node'
    if ($Action -eq 'stop') {
        if ($svc.Status -ne 'Stopped') { $svc.Stop(); $svc.WaitForStatus('Stopped',[timespan]::FromSeconds(60)) }
    } elseif ($svc.Status -ne 'Running') { $svc.Start(); $svc.WaitForStatus('Running',[timespan]::FromSeconds(60)) }
}
function Copy-Durable($From,$To) {
    $src=[IO.File]::OpenRead($From)
    try {
        $dst=[IO.File]::Open($To,'CreateNew','Write','None')
        try { $src.CopyTo($dst); $dst.Flush($true) } finally { $dst.Dispose() }
    } finally { $src.Dispose() }
}
function Install-FileSet($Source,$Names) {
    foreach ($n in $Names) {
        Assert-That ($n -cmatch '^[a-z][a-z0-9_]*\.exe$') 'Invalid journal member'
        $dest=Join-Path $cfg.binary_dir $n
        $src=Join-Path $Source $n
        if ((Get-Sha $src) -ceq (Get-Sha $dest)) { continue }
        $tmpFile=Join-Path $cfg.binary_dir ('nodely-'+[Guid]::NewGuid().ToString('N')+'.part')
        try {
            Copy-Durable $src $tmpFile
            # ReplaceFile preserves the destination DACL and operates on the same volume.
            [IO.File]::Replace($tmpFile,$dest,"$tmpFile.bak")
            [IO.File]::Delete("$tmpFile.bak")
        } finally { [IO.File]::Delete($tmpFile) }
    }
}
function Test-RollbackFiles($Tx,$Dir) {
    Assert-That ($Tx.names -contains 'algod.exe' -and $Tx.backup_hashes) 'Missing verified rollback set'
    foreach ($n in $Tx.names) {
        Assert-That ($n -cmatch '\A[a-z][a-z0-9_]*\.exe\z') 'Invalid backup member'
        Assert-That ((Get-Sha (Join-Path (Join-Path $Dir backup) $n)) -ceq $Tx.backup_hashes.$n) "Backup digest mismatch for $n"
    }
    Assert-That ($Tx.backup_hashes.'algod.exe' -ceq $Tx.old) 'Backup daemon differs'
}
function Start-OperatorRollback {
    $source='previous'
    if ([IO.File]::Exists($journal)) {
        $tx=Read-JsonFile $journal
        if ($tx.phase -like 'rollback-*') { Resume-Transaction $tx $healthTimeout; return }
        Assert-That ($tx.phase -ceq 'starting') 'Apply must first recover the interrupted transaction'
        $source='work'
    } else { $tx=Read-JsonFile (Join-Path (Join-Path $state $source) 'installed.json') }
    Assert-That ((Test-PlanProfile $tx $Config) -and $tx.target -ceq (Get-Sha $binary)) 'Rollback config or installed daemon differs'
    Test-RollbackFiles $tx (Join-Path $state $source)
    $tx | Add-Member -NotePropertyName rollback_source -NotePropertyValue $source -Force
    if ($tx.installation) { $tx | Add-Member -NotePropertyName boot -NotePropertyValue (Get-BootIdentity) -Force }
    $tx.phase='rollback-stopping'
    Write-AtomicJson $journal $tx
    Resume-Transaction $tx $healthTimeout
}
function Resume-Transaction($Tx, [int]$HealthTimeoutSeconds=600) {
    Assert-That (Test-PlanProfile $Tx $Config) 'Pre-whitelist transaction or configuration changed; inspect journal'
    $rollingBack=$Tx.phase -like 'rollback-*'
    if ($rollingBack) {
        Assert-That ($Tx.rollback_source -cin 'work','previous') 'Invalid rollback source'
        $work=Join-Path $state $Tx.rollback_source
        Test-RollbackFiles $Tx $work
        if ($Tx.phase -ceq 'rollback-stopping') {
            Assert-That ((Get-Sha $binary) -ceq $Tx.target) 'Installed daemon differs from rollback plan'
            if ((Get-Service -Name 'Algorand Node').Status -ne 'Stopped') {
                Test-Layout
                if ($terminal) { Show-Layout; Write-Step 0x23F9 'Stopping the selected FUNC service' }
                $oldProcess=Get-Process -Id ([int][IO.File]::ReadAllText((Join-Path $cfg.data_dir 'algod.pid')))
                Set-NodeService stop
                Assert-That ($oldProcess.WaitForExit(60000)) 'Previous daemon is still running'
            }
            $Tx.phase='rollback-swapping'; Write-AtomicJson $journal $Tx
        }
        if ($Tx.phase -ceq 'rollback-swapping') {
            Stop-RebootedSwap $Tx 'Service restarted during rollback'
            if ($terminal) { Write-Step 0x23EA 'Restoring the verified backup' }
            Assert-StoppedBinaryDirectory
            Install-FileSet (Join-Path $work backup) $Tx.names
            $Tx.phase='rollback-starting'; Write-AtomicJson $journal $Tx
        }
    }
    if ($Tx.phase -eq 'swapping') {
        Stop-RebootedSwap $Tx 'Service restarted during file swap; inspect journal'
        Assert-StoppedBinaryDirectory
        Install-FileSet (Join-Path $work backup) $Tx.names
        $Tx.phase='stopping'; Write-AtomicJson $journal $Tx
    }
    if ($Tx.phase -in 'stopping','rollback-starting') { $expected=$Tx.old; $version=$Tx.previous; $channel=$Tx.previous_channel }
    elseif ($Tx.phase -eq 'starting') { $expected=$Tx.target; $version=$Tx.version; $channel=$Tx.channel }
    else { throw 'Unknown transaction phase' }
    # Journals from earlier versions only authorized stable-channel binaries.
    if ($null -eq $channel) { $channel='stable' }
    Assert-That ($channel -cin 'stable','dev') 'Invalid journal build channel'
    Assert-That ((Get-Sha $binary) -ceq $expected) 'Unexpected installed daemon; inspect journal'
    Set-NodeService start
    $first=$null
    $observed='unavailable'
    $end=[DateTime]::UtcNow.AddSeconds($HealthTimeoutSeconds)
    do {
        $checkingSync=$false
        $reason=''
        # Expected states while the service starts (no new daemon yet, catching up) are not errors: Windows
        # PowerShell's transcript records every caught error, so they never throw here.
        try {
            if (!(Test-DaemonStarted)) { $reason='algod is not running yet' }
            else {
                Test-Layout
                $build=Get-NodeBuild
                Assert-That ($build.channel -ceq $channel -and $build.version -ceq $version) "Unexpected running build $($build.version) ($($build.channel))"
                $checkingSync=$true
                $probe=Get-RoundStatus
                if ($probe.problem) { $reason=$probe.problem }
                else {
                    $observed=$probe.round
                    if ($observed -gt $Tx.round) {
                        if ($null -ne $first -and $observed -gt $first) { break }
                        $first=$observed
                    }
                }
            }
        } catch { $reason=$_.Exception.Message }
        Start-Sleep -Seconds 2
        if ([DateTime]::UtcNow -ge $end) {
            if ($Tx.phase -eq 'starting' -and $checkingSync) {
                throw "Could not confirm post-upgrade sync for algod $version in $HealthTimeoutSeconds seconds (pre-upgrade round $($Tx.round), last verified fresh round $observed). $reason Journal retained. Open https://g.nodely.io for interactive diagnostics with the NoA agent."
            }
            throw "Node health check failed; journal retained. $reason"
        }
    } while ($true)
    Assert-That ((Get-Sha $binary) -ceq $expected) 'Installed daemon changed'
    if ($Tx.phase -ceq 'starting' -and $Tx.backup_hashes -and [IO.Directory]::Exists($work)) {
        Write-AtomicJson (Join-Path $work 'installed.json') $Tx
        $previous=Join-Path $state previous
        if ([IO.Directory]::Exists($previous)) { Remove-Item -Recurse -Force -LiteralPath $previous }
        [IO.Directory]::Move($work,$previous)
        Remove-Item -Recurse -Force -LiteralPath (Join-Path $previous files)
    }
    if ($Tx.phase -ceq 'rollback-starting') {
        Assert-That ($Tx.target -cmatch '\A[0-9a-f]{64}\z') 'Invalid rollback target'
        $booking=if ($Tx.booking) { $Tx.booking } else { 'legacy' }
        Assert-That ($booking -ceq 'legacy' -or $booking -cmatch '\A[0-9a-f]{64}\z') 'Invalid rollback booking'
        $dir=Join-Path $state declined
        $null=[IO.Directory]::CreateDirectory($dir)
        Write-AtomicJson (Join-Path $dir $Tx.target) @{booking=$booking}
    }
    [IO.File]::Delete($journal)
    if ([IO.Directory]::Exists($work)) { Remove-Item -Recurse -Force -LiteralPath $work }
    if ($Tx.phase -in 'stopping','rollback-starting') { 'Previous installation restored'; return }
    Write-Output "Verified the installed daemon and advancing ledger ($version)"
}

function Test-TelemetryGuid($Value) {
    return ($Value -is [string] -and $Value -cmatch '\A[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z' -and
        $Value -cne '00000000-0000-0000-0000-000000000000')
}
# -Settings receives the settings algod runs with, normalized, when Nodely telemetry is on (see Update-NodelyTelemetry).
function Get-NodelyTelemetry([string]$Directory, [ref]$NodeGuid, [ref]$Settings) {
    $file=Join-Path $Directory 'logging.config'
    $scope='instance'
    if (![IO.File]::Exists($file)) {
        try {
            $pidValue=[int][IO.File]::ReadAllText((Join-Path $Directory 'algod.pid'))
            $proc=Get-CimInstance Win32_Process -Filter "ProcessId=$pidValue"
            $owner=Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            Assert-That ($owner.ReturnValue -eq 0) 'Unknown daemon account'
            $profile=Get-CimInstance Win32_UserProfile -Filter "SID='$($owner.Sid)'"
            $file=Join-Path $profile.LocalPath '.algorand\logging.config'
            $scope='account'
            if (!(Test-Path -LiteralPath $file -ErrorAction Stop)) { return 'unconfigured' }
        } catch { return 'unknown (daemon account configuration inaccessible)' }
    }
    try {
        $entry=Get-Item -LiteralPath $file -Force -ErrorAction Stop
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { return 'unknown (linked configuration)' }
        $v=Read-JsonFile $file
        if ($v.Enable -isnot [bool]) { return 'unknown (invalid configuration)' }
        if ($NodeGuid -and (Test-TelemetryGuid $v.GUID)) { $NodeGuid.Value=$v.GUID }
        if (!$v.Enable) { return "disabled ($scope configuration)" }
        if (([string]$v.URI).TrimEnd('/') -cne 'https://tel.4160.nodely.io') { return "enabled with another provider ($scope configuration)" }
        if (!(Test-TelemetryGuid $v.GUID)) { return "Nodely configured with invalid GUID (enable telemetry to repair, $scope configuration)" }
        $name=if ($v.Name -ceq 'anon') { 'anonymous name' } elseif ($v.Name -like '@*') { 'public name' } else { 'custom or default name' }
        if ($Settings) { $Settings.Value=([ordered]@{Enable=$v.Enable;URI=([string]$v.URI).TrimEnd('/');Name=$v.Name;GUID=$v.GUID} | ConvertTo-Json -Compress) }
        return "Nodely enabled ($name, $scope configuration)"
    } catch { return 'unknown (unreadable configuration)' }
}
function Show-OnboardingMenu([string]$Status, [int]$Focus, [bool]$Checked, [string]$Directory) {
    $pointer=@(' ',' ',' ',' ')
    $pointer[$Focus]='>'
    $mark=if ($Checked) { 'x' } else { ' ' }
    [Console]::Clear()
    [Console]::Error.WriteLine(@"
NodeUp onboarding
Node: $Directory
Upgrade authorization
$($pointer[0]) $([char]0x25cf) Verified delegation for this node
    Lost B's keys? Use revoke-delegation with owner A and the saved grant
    request, then rerun setup to authorize a new B.

Algod telemetry
$($pointer[1]) [$mark] Nodely telemetry (anonymous when newly enabled)
    Remote upgrade monitoring requires Nodely telemetry.
    Current: $Status

$($pointer[2]) [ Apply choices ]    $($pointer[3]) [ Cancel ]
Arrows/Tab: move  Space: select  Enter: confirm  q: cancel
"@)
}

function Read-OnboardingKey { return [Console]::ReadKey($true).Key }
function Read-OnboardingMenu([string]$Status, [string]$Directory) {
    $initial=$Status -like 'Nodely enabled (*'
    $checked=$initial
    $focus=0
    while ($true) {
        Show-OnboardingMenu $Status $focus $checked $Directory
        switch (Read-OnboardingKey) {
            { $_ -in 'UpArrow','LeftArrow' } { $focus=($focus+3)%4 }
            { $_ -in 'DownArrow','RightArrow','Tab' } { $focus=($focus+1)%4 }
            'Spacebar' { if ($focus -eq 1) { $checked=!$checked } }
            'Enter' {
                if ($focus -eq 3) { throw 'Onboarding cancelled' }
                if ($focus -eq 2) {
                    if ($checked -eq $initial) { return 'keep' }
                    if ($checked) { return 'anon' }
                    return 'off'
                }
            }
            { $_ -in 'Q','Escape' } { throw 'Onboarding cancelled' }
        }
    }
}
# Turn Nodely telemetry on with a name, or off, and return the line to report. When the node already ran Nodely
# telemetry with the same settings it says so and needs no restart; otherwise algod uses them from its next restart.
function Update-NodelyTelemetry([string]$Directory,[string]$Name) {
    $before=''; $null=Get-NodelyTelemetry $Directory -Settings ([ref]$before)
    Set-NodelyTelemetry $Directory $Name
    if ($Name -ceq 'off') { return 'Telemetry disabled for the selected node. Effective on its next restart.' }
    $after=''; $status=Get-NodelyTelemetry $Directory -Settings ([ref]$after)
    if ($before -and $before -ceq $after) { return "Telemetry   $status. Nodely telemetry is already on: no restart needed." }
    return "Telemetry   $status. Effective at the selected node's next restart."
}
function Set-NodelyTelemetry([string]$Directory,[string]$Name) {
    $file=Join-Path $Directory 'logging.config'
    $v=[PSCustomObject]@{}
    if (Test-Path -LiteralPath $file) {
        $entry=Get-Item -LiteralPath $file -Force
        Assert-That (!$entry.PSIsContainer -and !($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Unexpected telemetry file type'
        $v=Read-JsonFile $file
        Assert-That ($v -is [PSCustomObject]) 'Invalid telemetry configuration'
    } elseif ($Name -cne 'off') {
        $inherited=$null
        $null=Get-NodelyTelemetry $Directory ([ref]$inherited)
        if ($inherited) { Add-Member -InputObject $v -NotePropertyName GUID -NotePropertyValue $inherited }
    }
    if ($Name -ceq 'off') {
        Add-Member -InputObject $v -NotePropertyName Enable -NotePropertyValue $false -Force
        Write-AtomicJson $file $v
        return
    }
    if (([string]$v.URI).TrimEnd('/') -cne 'https://tel.4160.nodely.io') {
        $v.PSObject.Properties.Remove('UserName'); $v.PSObject.Properties.Remove('Password')
    }
    if (!(Test-TelemetryGuid $v.GUID)) { Add-Member -InputObject $v -NotePropertyName GUID -NotePropertyValue ([guid]::NewGuid().ToString()) -Force }
    foreach ($pair in @{Enable=$true;URI='https://tel.4160.nodely.io';Name=$Name}.GetEnumerator()) {
        Add-Member -InputObject $v -NotePropertyName $pair.Key -NotePropertyValue $pair.Value -Force
    }
    Write-AtomicJson $file $v
}

function Test-DockerDataDirectory([string]$Directory,
    [string]$Docker=(Join-Path $env:ProgramFiles 'Docker\Docker\resources\bin\docker.exe'),
    [string]$Endpoint='npipe:////./pipe/docker_engine') {
    if (!(Test-Path -LiteralPath $docker -PathType Leaf)) { return }
    # Query only the local Docker Desktop engine, irrespective of the selected
    # context. Only inspect mount metadata for the supported algod data mounts.
    # Windows PowerShell 5.1 turns native stderr into a terminating error
    # under Stop even with 2>$null. Limit that behavior change to this probe.
    $previousPreference=$ErrorActionPreference
    try {
        $ErrorActionPreference='Continue'
        $ids=@(& $docker --host $endpoint ps -aq 2>$null)
        $probeExit=$LASTEXITCODE
    } finally { $ErrorActionPreference=$previousPreference }
    if ($probeExit -ne 0 -or !$ids.Count) { return }
    $lines=@(& $docker --host $endpoint inspect --format '{{json .Mounts}}' @ids)
    Assert-That ($LASTEXITCODE -eq 0) 'Cannot inspect Docker Desktop mounts'
    $selected=[IO.Path]::GetFullPath($Directory).TrimEnd('\')
    foreach ($line in $lines) {
        foreach ($mount in (ConvertFrom-Json -InputObject $line)) {
            if ($mount.Destination -notin '/algod','/algod/data','/var/lib/algorand') { continue }
            $source=[string]$mount.Source
            if ($source -match '^/(?:run/desktop/mnt/host|host_mnt)/([a-z])/(.*)$') { $source=$Matches[1]+':\'+$Matches[2] }
            if ($source -notmatch '^[a-z]:[/\\]') { continue }
            $hostPath=[IO.Path]::GetFullPath($source).TrimEnd('\')
            if ($selected -eq $hostPath -or $selected.StartsWith($hostPath+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'unsupported install method: Docker/container' }
        }
    }
}

# Algod JSON with keys that PowerShell objects cannot hold (B120). Testnet app 600011887 writes the global-state key
# "" every few rounds; its block 70165450 carries that delta beside a funding-shaped payment (trimmed fixture: the
# delta transaction and the payment). Windows PowerShell 5.1 and PowerShell 7 both refuse such a document in
# ConvertFrom-Json. The enrollment and revocation scan (Wait-Enrollment) reads it through the production
# Get-AlgodJson and HTTP client, served here by a fixture handler.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows.ps1')
. (Join-Path $root 'lib/delegation.ps1')
"algod-json: PowerShell $($PSVersionTable.PSVersion) $($PSVersionTable.PSEdition)"
Add-Type -ReferencedAssemblies @(if ($PSVersionTable.PSEdition -eq 'Core') {
    (Get-ChildItem (Join-Path $PSHOME 'ref') -Filter '*.dll').FullName
} else { 'System.Net.Http.dll' }) -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;
public class AlgodJsonFixture : HttpMessageHandler {
    public static Dictionary<string, string> Bodies = new Dictionary<string, string>(StringComparer.Ordinal);
    public static List<string> Reads = new List<string>();
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage req, CancellationToken token) {
        var route = req.RequestUri.PathAndQuery;
        Reads.Add(route);
        var res = new HttpResponseMessage();
        if (req.RequestUri.Host != "algod.invalid" || !req.Headers.Contains("X-Algo-API-Token")) { throw new Exception("Unexpected algod destination"); }
        if (route.Contains("/box?")) {
            res.StatusCode = HttpStatusCode.NotFound;
            res.Content = new StringContent("{\"message\":\"box not found\"}");
        } else if (Bodies.ContainsKey(route)) {
            res.Content = new StringContent(Bodies[route]);
        } else { throw new Exception("Unexpected algod read " + route); }
        return Task.FromResult(res);
    }
}
'@
$fixtures=Join-Path $PSScriptRoot 'fixtures'
function Get-Fixture([string]$Name) { return [IO.File]::ReadAllText((Join-Path $fixtures $Name)) }
$owner='JVPLQT25FJV5FLVQUJBILIGSTZLSK7VPK6BG64ME4ZP6HBOD7AQKAQRYRY'
$escrow='RD7Z6TKOXCI73B7P7ON2ZQFMZXVR3LGOMBNNWBUZ6YRDMJCR5FVTYRC74A'
$bodies=[AlgodJsonFixture]::Bodies
$bodies['/v2/status']='{"last-round":70165451}'
$bodies["/v2/accounts/${escrow}?exclude=all"]="{""address"":""$escrow"",""amount"":3281300,""round"":70165451}"
$bodies['/v2/blocks/70165449?format=json']=Get-Fixture 'testnet-block-70165449.json'
$bodies['/v2/blocks/70165450?format=json']=Get-Fixture 'testnet-block-70165450.json'
$bodies['/v2/blocks/70165450/txids']=Get-Fixture 'testnet-block-70165450-txids.json'
# Synthetic: a single transaction whose delta keys differ only in case, beside an empty key; empty and
# one-element participation lists.
$bodies['/v2/blocks/1?format=json']='{"block":{"rnd":1,"txns":[{"dt":{"gd":{"k":{"at":2,"ui":1},"K":{"at":2,"ui":2},"":{"at":1,"bs":"x"}}},"txn":{"type":"pay","snd":"A","rcv":"B","amt":5,"fee":1000,"fv":1,"lv":2}}]}}'
$bodies['/v2/participation']='[]'

$work=Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($work)
$endpoint='http://algod.invalid'
$localClient=[Net.Http.HttpClient]::new([AlgodJsonFixture]::new())
try {
    $cfg=@{token_file=(Join-Path $work 'algod.token')}
    [IO.File]::WriteAllText($cfg.token_file,'fixture')

    # The block without the empty key and the one with it, read directly.
    $plain=(Get-AlgodJson '/v2/blocks/70165449?format=json').block
    Assert-That ((Get-UInt $plain.rnd) -eq 70165449 -and $plain.gen -ceq 'testnet-v1.0' -and $plain.txns.Count -eq 0) 'Block 70165449 misread'
    $block=(Get-AlgodJson '/v2/blocks/70165450?format=json').block
    Assert-That ((Get-UInt $block.rnd) -eq 70165450 -and $block.gen -ceq 'testnet-v1.0') 'Block 70165450 header misread'
    Assert-That ($block.txns.Count -eq 2 -and $block.txns[0].txn.apid -eq 600011887 -and $block.txns[1].hgi -eq $true) 'Block 70165450 transactions misread'
    $delta=$block.txns[0].dt.gd
    Assert-That ($delta.ContainsKey('') -and $delta[''].at -eq 1) 'Empty global-state key lost'
    $pay=$block.txns[1].txn
    Assert-That ($pay -is [Management.Automation.PSCustomObject] -and $pay.amt -eq 3281300 -and $pay.snd -ceq $owner -and $pay.rcv -ceq $escrow) 'Payment misread'

    $one=(Get-AlgodJson '/v2/blocks/1?format=json').block
    Assert-That ($one.txns.Count -eq 1 -and $one.txns[0].txn.amt -eq 5 -and @($one.txns[0].txn.PSObject.Properties.Name).Count -eq 7) 'Single transaction misread'
    $cased=$one.txns[0].dt.gd
    Assert-That ($cased.Count -eq 3 -and $cased['k'].ui -eq 1 -and $cased['K'].ui -eq 2 -and $cased[''].bs -ceq 'x') 'Case-distinct delta keys lost'
    $keys=Get-AlgodJson '/v2/participation'
    Assert-That ($keys -is [array] -and $keys.Count -eq 0) 'Empty participation list misread'
    $bodies['/v2/participation']='[{"id":"x"}]'
    $keys=Get-AlgodJson '/v2/participation'
    Assert-That ($keys -is [array] -and $keys.Count -eq 1 -and $keys[0].id -ceq 'x') 'Single participation key misread'

    # The enrollment scan from the first payment round finds the funding payment in 70165450 and settles it.
    $request=@{owner=$owner;escrow=$escrow;start=70165449;expiry=70166000;registry=5;kind=0;amount=3281300}
    $script:settled=$null
    function Submit-Enrollment($Request,[string]$Work,$Block,[int]$Index,[string]$Txid,[uint64]$Tip,[string]$AppAddress) {
        $script:settled=@{round=(Get-UInt $Block.rnd);index=$Index;txid=$Txid;tip=$Tip;tx=$Block.txns[$Index].txn;hgi=$Block.txns[$Index].hgi;gen=$Block.gen}
        throw 'settled'
    }
    [AlgodJsonFixture]::Reads.Clear()
    try { Wait-Enrollment $request $work 'APP'; throw 'Scan ended without settling' }
    catch { if ($_.Exception.Message -cne 'settled') { throw } }
    $s=$script:settled
    Assert-That ($s.round -eq 70165450 -and $s.index -eq 1 -and $s.tip -eq 70165451) 'Scan settled the wrong payment'
    Assert-That ($s.txid -ceq 'G4RERLDHKRPHKQQ5MSWTMOFDKD2HMHAEBQG7PY326UUKZFRLZQIA') 'Scan took the wrong TXID'
    Assert-That ((Test-FundingPayment $s.tx $request) -and $s.hgi -eq $true -and $s.gen -ceq 'testnet-v1.0') 'Settlement inputs misread'
    Assert-That (@([AlgodJsonFixture]::Reads | Where-Object { $_ -like '/v2/blocks/*' }) -join ' ' -ceq
        '/v2/blocks/70165449?format=json /v2/blocks/70165450?format=json /v2/blocks/70165450/txids') 'Scan read unexpected blocks'
} finally { $localClient.Dispose(); [IO.Directory]::Delete($work,$true) }
'PASS algod JSON with an empty or case-distinct key reaches the enrollment scan'

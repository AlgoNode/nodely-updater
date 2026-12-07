# A private per-installation token opts the selected node into best-effort reporting.
function Send-UpgradeEvent([string]$Phase, [string]$Code) {
    try {
        $path=Join-Path $state 'updater-events.token'
        $file=Get-Item -LiteralPath $path -ErrorAction Stop
        if ($file.Length -gt 66 -or $file.PSIsContainer) { return $false }
        Test-PrivateDirectory $path
        if ((Get-NodelyTelemetry $cfg.data_dir) -notlike 'Nodely enabled (*') { return $false }
        $token=[IO.File]::ReadAllText($path).TrimEnd([char[]]"`r`n")
        if ($token -cnotmatch '\A[a-f0-9]{64}\z' -or $reportTarget -cnotmatch '\A[a-f0-9]{64}\z') { return $false }
        $payload=@{phase=$Phase;target=$reportTarget}
        if ($Code) { $payload.code=$Code }
        $request=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Post,'https://tel.4160.nodely.io/v1/mainnet-v1.0/upgrader')
        try {
            $request.Headers.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$token)
            $request.Content=[Net.Http.StringContent]::new(($payload | ConvertTo-Json -Compress),[Text.Encoding]::UTF8,'application/json')
            $timeout=[Threading.CancellationTokenSource]::new(2000)
            try {
                # The local client has proxies and redirects disabled. The auth header belongs only to this request.
                $reply=$localClient.SendAsync($request,[Net.Http.HttpCompletionOption]::ResponseHeadersRead,$timeout.Token).GetAwaiter().GetResult()
                try { return [int]$reply.StatusCode -eq 202 } finally { $reply.Dispose() }
            } finally { $timeout.Dispose() }
        } finally { $request.Dispose() }
    } catch { return $false }
}

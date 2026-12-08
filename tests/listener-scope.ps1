$ErrorActionPreference='Stop'
. (Join-Path (Split-Path $PSScriptRoot) 'lib/windows.ps1')
function Listener($Address,$Owner) { @{LocalAddress=$Address;OwningProcess=$Owner} }
$exact=Listener '127.0.0.1' 42
$other=Listener '::1' 17
Assert-ApiListener 42 '127.0.0.1' @($exact,$other,(Listener '127.0.0.2' 17))
Assert-ApiListener 17 '::1' @($exact,$other)
Assert-ApiListener 42 '127.0.0.1' @((Listener '0.0.0.0' 42),$other)
Assert-ApiListener 42 '::1' @((Listener '::' 42),$exact)
Assert-ApiListener 42 '127.0.0.1' @((Listener '::ffff:127.0.0.1' 42),$other)
foreach ($sockets in @(@($exact,(Listener '127.0.0.1' 17)),@($other),@((Listener '0.0.0.0' 17)))) {
    try { Assert-ApiListener 42 '127.0.0.1' $sockets } catch { if ($_.Exception.Message -eq 'Unexpected API listener') { continue }; throw }
    throw 'Unexpected listener accepted'
}
if ($env:OS -eq 'Windows_NT') {
    $v4=[Net.Sockets.TcpListener]::new([IPAddress]::Loopback,0)
    $v4.Start()
    try {
        $port=$v4.LocalEndpoint.Port
        $v6=[Net.Sockets.TcpListener]::new([IPAddress]::IPv6Loopback,$port); $v6.Start()
        try {
            $sockets=Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction Stop
            Assert-ApiListener $PID '127.0.0.1' $sockets
            Assert-ApiListener $PID '::1' $sockets
        } finally { $v6.Stop() }
    } finally { $v4.Stop() }
}
'PASS Windows listener address, family, wildcard and ambiguous-owner checks'

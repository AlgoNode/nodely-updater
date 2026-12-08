# Native ACL checks in a fresh directory owned by the elevated test identity.
param([Parameter(Mandatory)][string]$Directory)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. (Join-Path $root 'lib/windows-trust.ps1')
Assert-TrustedUpdater (Join-Path $root 'updater.ps1')
$dir=Join-Path $Directory 'acl test'
$null=[IO.Directory]::CreateDirectory($dir)
$file=Join-Path $dir 'node.json'
[IO.File]::WriteAllText($file,'{}')
Assert-TrustedPath $file
$sid=New-Object Security.Principal.SecurityIdentifier('S-1-5-32-545')
foreach ($path in $file,$dir) {
    $old=Get-Acl -LiteralPath $path
    $acl=Get-Acl -LiteralPath $path
    $rule=New-Object Security.AccessControl.FileSystemAccessRule($sid,'Modify','Allow')
    $acl.AddAccessRule($rule); Set-Acl -LiteralPath $path -AclObject $acl
    try {
        try { Assert-TrustedPath $file; throw 'Unsafe profile accepted' }
        catch { if ($_.Exception.Message -notlike 'Untrusted write access to privileged path:*') { throw } }
        if ($path -eq $file) {
            try { & "$root/examples/windows/register.ps1" -Updater "$root/updater.ps1" -Config $file; throw 'Unsafe registration accepted' }
            catch { if ($_.Exception.Message -notlike 'Untrusted write access to privileged path:*') { throw } }
        }
    } finally { Set-Acl -LiteralPath $path -AclObject $old }
}
Assert-TrustedPath $file
'PASS administrator-owned profile and untrusted explicit profile or ancestor refused'

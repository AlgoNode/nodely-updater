# The entry points verify this bootstrap before loading any other local code.
function Assert-TrustedPath([string]$Path) {
    if ($Path -notmatch '^[A-Za-z]:[\\/]' -or $Path.Contains('"')) { throw "Expected an absolute local path: $Path" }
    $leaf=[IO.Path]::GetFullPath($Path)
    if ($leaf.TrimEnd('\') -ne $Path.Replace('/','\').TrimEnd('\')) { throw "Expected a normalized path: $Path" }
    $trusted=@('S-1-5-18','S-1-5-32-544','S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $sid=[Security.Principal.SecurityIdentifier]
    $current=$leaf
    do {
        $item=Get-Item -LiteralPath $current -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point in privileged path: $current" }
        $acl=Get-Acl -LiteralPath $current -ErrorAction Stop
        if ($acl.GetOwner($sid).Value -notin $trusted) { throw "Untrusted privileged path owner: $current" }
        $descriptor=New-Object Security.AccessControl.RawSecurityDescriptor ($acl.GetSecurityDescriptorBinaryForm(),0)
        if ($null -eq $descriptor.DiscretionaryAcl) { throw "Missing privileged path DACL: $current" }
        # A parent may allow creation of siblings (C:\ and ProgramData). Deny
        # replacement of this entry or its descendants along the selected path.
        $unsafe=[int][Security.AccessControl.FileSystemRights]'Delete,DeleteSubdirectoriesAndFiles,ChangePermissions,TakeOwnership'
        if ($current -eq $leaf) { $unsafe=$unsafe -bor [int][Security.AccessControl.FileSystemRights]'Write' }
        foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
            if ($rule.AccessControlType -ne 'Allow' -or ($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly)) { continue }
            # Generic WRITE / ALL may be present in manually constructed ACLs.
            if ($rule.IdentityReference.Value -notin $trusted -and (([int]$rule.FileSystemRights -band $unsafe) -or
                ([int]$rule.FileSystemRights -band 0x50000000))) {
                throw "Untrusted write access to privileged path: $current"
            }
        }
        $current=[IO.Path]::GetDirectoryName($current)
    } while ($current)
}

function Assert-TrustedUpdater([string]$Script) {
    Assert-TrustedPath $Script
    $dir=[IO.Path]::GetDirectoryName($Script)
    $lib=Join-Path $dir lib
    Assert-TrustedPath $lib
    foreach ($name in 'windows.ps1','booking.ps1','delegation.ps1','discovery.ps1','upgrader-events.ps1','windows-trust.ps1','contract-pins.json','delegation-pins.json','payment-qr.ps1','BUILD','VERSION') {
        Assert-TrustedPath (Join-Path $lib $name)
    }
    Assert-TrustedPath (Join-Path $dir 'release-sources.json')
    $keyring=Join-Path $lib 'algorand-keys.gpg'
    if ([IO.File]::Exists($keyring)) { Assert-TrustedPath $keyring }
    $escrow=Join-Path $dir 'contract/delegation/escrow.teal'
    if ([IO.File]::Exists($escrow)) { Assert-TrustedPath $escrow }
}

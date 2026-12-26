function Test-DcAdminOnlyPath {
<#
.SYNOPSIS
    Test whether only administrators can change a file and the folder it is in.

.DESCRIPTION
    Reads the owner and the allow entries of the file and of its folder.
    Returns $true when each account that can write, delete or change the
    permissions is one that Get-DcAdministratorSid returns. Otherwise writes
    one warning per account and returns $false. Deny entries are not taken
    into account. Folders further up are not read. Throws when an access list
    cannot be read.

.PARAMETER Path
    Absolute path of the file.
#>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    $sidType = [System.Security.Principal.SecurityIdentifier]
    $administrators = @(Get-DcAdministratorSid)
    $inheritOnly = [int][System.Security.AccessControl.PropagationFlags]::InheritOnly

    $changeRights = [int][System.Security.AccessControl.FileSystemRights](
        'WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership')
    # An entry can also hold the generic rights GENERIC_ALL and GENERIC_WRITE.
    $changeRights = $changeRights -bor 0x10000000 -bor 0x40000000

    $adminOnly = $true
    foreach ($item in $Path, [System.IO.Path]::GetDirectoryName($Path)) {
        $acl = Get-Acl -LiteralPath $item -ErrorAction Stop

        # The owner can always change the permissions.
        $sids = @($acl.GetOwner($sidType))
        foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
            if ($rule.AccessControlType -ne 'Allow') { continue }
            # An inherit-only entry applies to new items in the folder, not to the folder.
            if (([int]$rule.PropagationFlags -band $inheritOnly) -ne 0) { continue }
            if (([int]$rule.FileSystemRights -band $changeRights) -ne 0) { $sids += $rule.IdentityReference }
        }

        foreach ($sid in ($sids | Sort-Object -Property Value -Unique)) {
            if ($administrators -contains $sid.Value) { continue }
            $adminOnly = $false
            $account = $sid.Value
            try { $account = $sid.Translate([System.Security.Principal.NTAccount]).Value } catch {
                Write-Debug "No account name for $($sid.Value): $($_.Exception.Message)"
            }
            Write-Warning "$account can change '$item'."
        }
    }
    $adminOnly
}

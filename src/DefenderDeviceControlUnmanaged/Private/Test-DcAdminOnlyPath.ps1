function Test-DcAdminOnlyPath {
<#
.SYNOPSIS
    Check policy ownership and write grants without computing effective access.

.DESCRIPTION
    Reads the owner and the allow entries of the file and of its folder.
    Returns $true when the owner and each account granted write, delete or
    permission control appear in Get-DcAdministratorSid. Otherwise writes
    one warning per account and returns $false. Deny entries are not taken
    into account. Higher folders are checked for rights to remove or replace
    a directory on the path. A reparse point anywhere on the path returns
    $false because this check covers direct paths only. Throws when a path
    component or its access list cannot be read.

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

    # Creating a sibling alone does not change an existing policy directory.
    $ancestorRights = [int][System.Security.AccessControl.FileSystemRights](
        'Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership') -bor 0x10000000
    $adminOnly = $true
    $file = [System.IO.Path]::GetFullPath($Path)
    $folder = [System.IO.Path]::GetDirectoryName($file)
    for ($item = $file; $item; $item = [System.IO.Path]::GetDirectoryName($item)) {
        $rights = if ($item -eq $file -or $item -eq $folder) { $changeRights } else { $ancestorRights }
        $entry = Get-Item -LiteralPath $item -Force -ErrorAction Stop
        if (([int]$entry.Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            Write-Warning "Cannot verify permissions through a reparse point at '$item'. Use a direct policy path."
            return $false
        }
        $acl = Get-Acl -LiteralPath $item -ErrorAction Stop

        $owner = $acl.GetOwner($sidType)
        $sids = @($owner)
        foreach ($rule in $acl.GetAccessRules($true, $true, $sidType)) {
            if ($rule.AccessControlType -ne 'Allow') { continue }
            # An inherit-only entry applies to new items in the folder, not to the folder.
            if (([int]$rule.PropagationFlags -band $inheritOnly) -ne 0) { continue }
            if (([int]$rule.FileSystemRights -band $rights) -ne 0) { $sids += $rule.IdentityReference }
        }

        foreach ($sid in ($sids | Sort-Object -Property Value -Unique)) {
            if ($administrators -contains $sid.Value) { continue }
            $adminOnly = $false
            $account = $sid.Value
            try { $account = $sid.Translate([System.Security.Principal.NTAccount]).Value } catch {
                Write-Debug "No account name for $($sid.Value): $($_.Exception.Message)"
            }
            if ($sid.Value -eq $owner.Value) {
                Write-Warning "$account owns '$item'."
            } else {
                Write-Warning "$account has a write or control grant on '$item'. Effective access can be limited by deny entries."
            }
        }
    }
    $adminOnly
}

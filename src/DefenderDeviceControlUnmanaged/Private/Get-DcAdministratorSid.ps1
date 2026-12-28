function Get-DcAdministratorSid {
<#
.SYNOPSIS
    Return the SIDs that count as an administrator on this machine.

.DESCRIPTION
    The Administrators group, SYSTEM and the Windows Modules Installer, which
    has full control of C:\Program Files. The current user is added when the
    account is a member of Administrators, also when the session is not
    elevated. Uses well-known SIDs, because group names are localized.
#>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    'S-1-5-32-544'
    'S-1-5-18'
    # NT SERVICE\TrustedInstaller
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'

    # Claims also lists the groups that a session without elevation has for deny
    # entries only, so an administrator is recognised there too.
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $claimValues = @($identity.Claims | ForEach-Object { $_.Value })
    if ($claimValues -contains 'S-1-5-32-544') { $identity.User.Value }
}

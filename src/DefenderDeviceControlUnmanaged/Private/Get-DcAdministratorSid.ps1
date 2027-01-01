function Get-DcAdministratorSid {
<#
.SYNOPSIS
    Return the SIDs that may own or change a policy file.

.DESCRIPTION
    The Administrators group, SYSTEM and the Windows Modules Installer, which
    has full control of C:\Program Files. The list has no individual
    accounts, so the result does not depend on who runs the command. Uses
    well-known SIDs, because group names are localized.
#>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    'S-1-5-32-544'
    'S-1-5-18'
    # NT SERVICE\TrustedInstaller
    'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
}

function New-DcProtectedDirectory {
<#
.SYNOPSIS
    Create a new, randomly named directory that only Administrators and
    SYSTEM can read or write.

.DESCRIPTION
    Creates the directory under the machine-wide application data folder
    (normally C:\ProgramData). The access list is part of the create call, so
    the directory never exists with inherited permissions. Uses well-known
    SIDs, because group names are localized. Files created inside inherit the
    access list. Needs an elevated session. Returns the full path.
#>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Private helper: the calling cmdlet does not call it under -WhatIf.')]
    [CmdletBinding()]
    [OutputType([string])]
    param()

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Ask Windows for the folder, so that the path does not depend on environment variables.
    $parent = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
    if (-not $parent) { throw 'New-DcProtectedDirectory: no machine-wide application data folder found.' }
    $path = Join-Path $parent "DefenderDcOnboarding-$([guid]::NewGuid().ToString('N'))"
    if (Test-Path -LiteralPath $path) { throw "New-DcProtectedDirectory: $path already exists." }

    $administrators = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $system         = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')

    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true, $false)
    $security.SetOwner($administrators)
    foreach ($sid in $administrators, $system) {
        $security.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                $sid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }

    if ($PSVersionTable.PSEdition -eq 'Core') {
        [System.IO.FileSystemAclExtensions]::Create([System.IO.DirectoryInfo]::new($path), $security)
    } else {
        [System.IO.Directory]::CreateDirectory($path, $security) | Out-Null
    }

    return $path
}

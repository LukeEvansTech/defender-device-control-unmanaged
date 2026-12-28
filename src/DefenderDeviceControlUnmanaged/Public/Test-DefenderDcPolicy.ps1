function Test-DefenderDcPolicy {
<#
.SYNOPSIS
    Verify the Defender Device Control policy state on this machine.

.DESCRIPTION
    Reads registry + Defender engine state, prints PASS/FAIL per check,
    returns boolean (true if all checks passed). Prints a dynamic-test
    recipe the operator can drive with a real USB stick.

    For Audit and Enforce, each registered XML path has the same permissions
    check that Set-DefenderDcPolicy makes before it applies a policy. The
    check trusts only Administrators, SYSTEM and the Windows Modules
    Installer. A warning about ownership or write, delete or control rights
    granted to other accounts identifies the account and path. An account
    with access under its own name is reported even if it belongs to
    Administrators, so a module folder in a user profile makes the check
    fail. The check ignores deny entries, so review effective permissions
    separately.

    The check also examines parent directories up to the root. Use direct
    paths for the policy files. A reparse point anywhere on a registered
    path, including a junction or symbolic link, makes the check fail.

    In Audit and Enforce, a Fixed volume on a USB disk prompts an
    informational note when storage information is available. It does
    not affect the check result.

.PARAMETER ExpectMode
    Audit, Enforce, or Off. The state we expect to find. Default Audit.

.EXAMPLE
    Test-DefenderDcPolicy -ExpectMode Audit

    Verify policy is in Audit mode and the engine has consumed it.

.EXAMPLE
    Test-DefenderDcPolicy -ExpectMode Off

    Verify the policy has been fully removed.

.LINK
    https://lukeevanstech.github.io/defender-device-control-unmanaged/
#>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
        Justification = 'Interactive check: prints a coloured report for the operator and returns only the boolean.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Alias('Mode')]
        [ValidateSet('Audit','Enforce','Off')]
        [string] $ExpectMode = 'Audit'
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    $failures = 0
    $failureRef = [ref]$failures

    Write-Host "Defender Device Control verification (ExpectMode=$ExpectMode)" -ForegroundColor Yellow

    $status = Get-DcComputerStatus
    Write-DcCheckResult 'Defender AM service enabled' { $status.AMServiceEnabled } 'AMServiceEnabled must be True' $failureRef
    Write-DcCheckResult 'Defender antivirus enabled'  { $status.AntivirusEnabled } 'AntivirusEnabled must be True' $failureRef

    if ($ExpectMode -eq 'Off') {
        Write-DcCheckResult 'Device Control root key absent' {
            -not (Test-Path -LiteralPath $script:DcRoot)
        } "$script:DcRoot should not exist" $failureRef

        $featVal = Get-DcRegistryValue -Path $script:DcFeatures -Name DeviceControlEnabled
        Write-DcCheckResult 'Features\DeviceControlEnabled absent or 0' {
            $null -eq $featVal -or $featVal -eq 0
        } 'Features\DeviceControlEnabled must be 0 or absent' $failureRef

        Write-DcCheckResult 'Engine reports DeviceControlState=Disabled' {
            $prop = $status.PSObject.Properties['DeviceControlState']
            $null -eq $prop -or $prop.Value -eq 'Disabled' -or $prop.Value -eq 0
        } 'engine view should reflect that DC is disabled' $failureRef

    } else {

        $featVal     = Get-DcRegistryValue -Path $script:DcFeatures -Name DeviceControlEnabled
        $defEnf      = Get-DcRegistryValue -Path $script:DcRoot     -Name DefaultEnforcement
        $secured     = Get-DcRegistryValue -Path $script:DcRoot     -Name SecuredDevicesConfiguration
        $groupsXml   = Get-DcRegistryValue -Path $script:DcGroupsKey -Name PolicyGroups
        $rulesXml    = Get-DcRegistryValue -Path $script:DcRulesKey  -Name PolicyRules

        Write-DcCheckResult 'Features\DeviceControlEnabled = 1' {
            $featVal -eq 1
        } 'must be 1' $failureRef

        Write-DcCheckResult 'Device Control\DefaultEnforcement = 1 (Allow)' {
            $defEnf -eq 1
        } 'must be 1' $failureRef

        Write-DcCheckResult 'SecuredDevicesConfiguration matches the registered Policy Groups XML' {
            if ([string]::IsNullOrEmpty($groupsXml) -or [string]::IsNullOrEmpty($rulesXml)) { return $false }
            $manifest = Get-DcRegistryManifest -GroupsXmlPath $groupsXml -RulesXmlPath $rulesXml -ErrorAction Stop
            $expected = ($manifest | Where-Object Name -EQ 'SecuredDevicesConfiguration').Value
            $secured -eq $expected
        } "must be '$script:DcSecuredClasses', then any other class that a group names as PrimaryId" $failureRef

        Write-DcCheckResult 'Policy Groups\PolicyGroups REG_SZ exists' {
            -not [string]::IsNullOrEmpty($groupsXml)
        } 'must be a non-empty string' $failureRef

        Write-DcCheckResult 'Policy Groups XML file exists at registered path' {
            -not [string]::IsNullOrEmpty($groupsXml) -and (Test-Path -LiteralPath $groupsXml -PathType Leaf)
        } 'file at the registered path must exist' $failureRef

        # Share the parsed records across the check scriptblocks.
        $policy = @{ Groups = @(); Rules = @() }
        Write-DcCheckResult 'Policy Groups XML parses with at least one Group' {
            if ([string]::IsNullOrEmpty($groupsXml) -or -not (Test-Path -LiteralPath $groupsXml -PathType Leaf)) { return $false }
            $policy.Groups = @(Read-DcPolicyXml -Path $groupsXml)
            $policy.Groups.Count -ge 1 -and $policy.Groups[0].Kind -eq 'Group'
        } 'must contain at least one <Group> element' $failureRef

        Write-DcCheckResult 'Policy Rules\PolicyRules REG_SZ exists' {
            -not [string]::IsNullOrEmpty($rulesXml)
        } 'must be a non-empty string' $failureRef

        Write-DcCheckResult 'Policy Rules XML file exists at registered path' {
            -not [string]::IsNullOrEmpty($rulesXml) -and (Test-Path -LiteralPath $rulesXml -PathType Leaf)
        } 'file at the registered path must exist' $failureRef

        Write-DcCheckResult 'Policy Rules XML parses with at least one PolicyRule' {
            if ([string]::IsNullOrEmpty($rulesXml) -or -not (Test-Path -LiteralPath $rulesXml -PathType Leaf)) { return $false }
            $policy.Rules = @(Read-DcPolicyXml -Path $rulesXml)
            $policy.Rules.Count -ge 1 -and $policy.Rules[0].Kind -eq 'Rule'
        } 'must contain at least one <PolicyRule> element' $failureRef

        Write-DcCheckResult 'Policy rules reference registered groups' {
            if (-not $policy.Groups.Count -or -not $policy.Rules.Count) { return $false }
            $ids = @($policy.Groups | ForEach-Object { $_.Id.Trim() })
            foreach ($rule in $policy.Rules) {
                $node = ([xml]$rule.RawXml).DocumentElement
                if ($null -eq $node.SelectSingleNode('IncludedIdList/GroupId')) { return $false }
                foreach ($ref in $node.SelectNodes('IncludedIdList/GroupId | ExcludedIdList/GroupId')) {
                    if ($ref.InnerText.Trim() -notin $ids) { return $false }
                }
            }
            $true
        } 'each rule must include a group and all GroupId values must exist in the Groups XML' $failureRef

        $expectedType = if ($ExpectMode -eq 'Audit') { 'AuditAllowed' } else { 'Deny' }
        Write-DcCheckResult "Rules XML uses Entry Type=$expectedType (matches ExpectMode)" {
            if (-not $policy.Rules.Count) { return $false }
            foreach ($r in $policy.Rules) {
                if ($r.EntryTypes -notcontains $expectedType) { return $false }
            }
            $true
        } "Mode $ExpectMode requires at least one $expectedType entry per rule" $failureRef

        Write-DcCheckResult 'Policy Groups XML ownership and grants pass the administrator check' {
            if ([string]::IsNullOrEmpty($groupsXml) -or -not (Test-Path -LiteralPath $groupsXml -PathType Leaf)) { return $false }
            Test-DcAdminOnlyPath -Path $groupsXml
        } 'review the owner and write or control grants on the registered path' $failureRef

        Write-DcCheckResult 'Policy Rules XML ownership and grants pass the administrator check' {
            if ([string]::IsNullOrEmpty($rulesXml) -or -not (Test-Path -LiteralPath $rulesXml -PathType Leaf)) { return $false }
            Test-DcAdminOnlyPath -Path $rulesXml
        } 'review the owner and write or control grants on the registered path' $failureRef

        Write-DcCheckResult 'Engine reports DeviceControlState != Disabled' {
            $prop = $status.PSObject.Properties['DeviceControlState']
            $null -ne $prop -and $prop.Value -ne 'Disabled' -and $prop.Value -ne 0
        } 'Get-MpComputerStatus.DeviceControlState must reflect engine consumed policy' $failureRef

        Write-DcCheckResult 'Engine reports DeviceControlPoliciesLastUpdated is recent (not 1601 sentinel)' {
            $prop = $status.PSObject.Properties['DeviceControlPoliciesLastUpdated']
            if ($null -eq $prop) { return $false }
            $v = $prop.Value
            if ($null -eq $v) { return $false }
            try { $dt = [datetime]$v } catch { return $false }
            $dt.Year -ge 2000
        } '1601-01-01 sentinel means engine never read the policy' $failureRef

        # Follow the disk's own partitions. A Fixed volume on another bus
        # says nothing about the attached USB media.
        try {
            $usbDisks = Get-Disk -ErrorAction Stop | Where-Object { $_.BusType -eq 'USB' }
            :disks foreach ($disk in $usbDisks) {
                try {
                    $partitions = Get-Partition -DiskNumber $disk.Number -ErrorAction Stop
                } catch {
                    continue
                }
                foreach ($partition in $partitions) {
                    try {
                        $volume = Get-Volume -Partition $partition -ErrorAction Stop
                        if ($null -ne $volume -and $volume.DriveType -eq 'Fixed') {
                            Write-Host '  Note: A USB disk has a Fixed volume. The starter policy may not cover it. Check this device separately.' -ForegroundColor Yellow
                            break disks
                        }
                    } catch {
                        # Some partitions have no readable volume.
                        continue
                    }
                }
            }
        } catch {
            Write-Verbose 'USB disk information is unavailable.'
        }
    }

    Write-Host ""
    if ($failureRef.Value -eq 0) {
        Write-Host "Static checks: ALL PASSED" -ForegroundColor Green
    } else {
        Write-Host "Static checks: $($failureRef.Value) FAILED" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "Dynamic verification (operator drives, USB stick required):" -ForegroundColor Yellow
    Write-Host "  1. Plug in a USB stick. It should mount and get a drive letter."
    Write-Host "  2. Open a file from the stick (Read should always work)."
    Write-Host "  3. Try to copy a file TO the stick."
    Write-Host "       Audit mode:   succeeds, Defender XDR Advanced Hunting records the event."
    Write-Host "       Enforce mode: fails with 'The media is write protected', toast shows."

    return ($failureRef.Value -eq 0)
}

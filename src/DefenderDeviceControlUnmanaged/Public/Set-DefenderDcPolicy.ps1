function Set-DefenderDcPolicy {
<#
.SYNOPSIS
    Apply or remove the Defender Device Control read-only USB policy on an
    unmanaged Windows 11 device, using the canonical Local GPO registry
    surface (file-path REG_SZ + XML, per WindowsDefender.admx).

.DESCRIPTION
    Writes 5 registry values under HKLM\SOFTWARE\Policies\Microsoft\Windows
    Defender\... that point Defender at policy XMLs describing the device
    groups and per-class deny rules. By default, ships starter XMLs covering
    removable storage, WPD/MTP, and optical drives. Supply -GroupsXmlPath
    and -RulesXmlPath to deploy your own.

    For Audit and Enforce, both XML paths, shipped or custom, must pass the
    administrator check before anything is changed. The check covers the
    owner and the write, delete and control grants of each file and its
    folder, the folders further up to the root, and links anywhere on the
    path. Only Administrators, SYSTEM and the Windows Modules Installer are
    accepted. If a path does not pass, the cmdlet stops with an error that
    names it, and the registry stays as it was. -WhatIf makes the same check.

    The registry points at the files where they are, so an administrator can
    edit them in place later. Install the module with -Scope AllUsers to use
    the shipped files: a module folder in a user profile does not pass.

    Requires administrator elevation. Requires MDE attach for the engine to
    consume policy (registry writes succeed on any box; engine activation
    requires Microsoft Defender for Endpoint).

.PARAMETER Mode
    Audit (log without block), Enforce (block + log), or Off (remove policy).

.PARAMETER GroupsXmlPath
    Optional absolute path to a PolicyGroups.xml. Defaults to the shipped
    starter XML. The file must be one that only administrators can change.

.PARAMETER RulesXmlPath
    Optional absolute path to a PolicyRules.<Mode>.xml. Defaults to the
    shipped starter XML matching the selected -Mode. The file must be
    one that only administrators can change.

.PARAMETER AuditRulesXmlPath
    Pipeline-bound (by property name) audit rules path from
    New-DefenderDcPolicy. Supply its matching -GroupsXmlPath. Used when -Mode Audit and no explicit -RulesXmlPath.

.PARAMETER EnforceRulesXmlPath
    Pipeline-bound (by property name) enforce rules path from
    New-DefenderDcPolicy. Supply its matching -GroupsXmlPath. Used when -Mode Enforce and no explicit -RulesXmlPath.

.PARAMETER SkipMpCmdRunValidation
    Skip the engine-side XML preflight via MpCmdRun.exe -DeviceControl
    -TestPolicyXml. Off by default - validation recommended.

.PARAMETER SkipGpUpdate
    Skip the trailing gpupdate /force. gpupdate is the canonical trigger
    that makes Defender consume the policy. Skipping leaves the registry
    written but the engine may not pick up the policy until the next
    OS-driven refresh.

.EXAMPLE
    Set-DefenderDcPolicy -Mode Audit -WhatIf

    Preview the planned registry writes without applying.

.EXAMPLE
    Set-DefenderDcPolicy -Mode Enforce

    Apply policy in Enforce mode.

.EXAMPLE
    Set-DefenderDcPolicy -Mode Enforce -GroupsXmlPath 'C:\Program Files\MyPolicy\Groups.xml' -RulesXmlPath 'C:\Program Files\MyPolicy\Rules.xml'

    Deploy a custom policy XML pair. Keep the files in a folder that only
    administrators can change, such as a folder under C:\Program Files.

.EXAMPLE
    Set-DefenderDcPolicy -Mode Off

    Remove the policy entirely.

.EXAMPLE
    New-DefenderDcPolicy -Usb ReadOnly -OutputPath "$env:ProgramFiles\DeviceControl\Revision1" | Set-DefenderDcPolicy -Mode Audit

    Craft and apply a custom policy in one pipeline. Pipe exactly one policy at a time.

.INPUTS
    PSCustomObject. An object with GroupsXmlPath and the rules path for -Mode
    (AuditRulesXmlPath or EnforceRulesXmlPath), as emitted by New-DefenderDcPolicy.

.LINK
    https://lukeevanstech.github.io/defender-device-control-unmanaged/
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Audit','Enforce','Off')]
        [string] $Mode,

        [Parameter(ValueFromPipelineByPropertyName)]
        [string] $GroupsXmlPath,

        [string] $RulesXmlPath,

        [Parameter(ValueFromPipelineByPropertyName)]
        [string] $AuditRulesXmlPath,

        [Parameter(ValueFromPipelineByPropertyName)]
        [string] $EnforceRulesXmlPath,

        [switch] $SkipMpCmdRunValidation,

        [switch] $SkipGpUpdate,

        # A preview or declined write must never apply an older file at the same path.
        [Parameter(DontShow = $true, ValueFromPipelineByPropertyName)]
        [bool] $PolicyFilesWritten = $true,

        # The USB test needs to distinguish validation errors from partial writes.
        [Parameter(DontShow = $true)]
        [ref] $ApplyStarted
    )

    begin {
        $ErrorActionPreference = 'Stop'
        $policyCount = 0
    }

    process {
        # Never apply the first policy before checking the rest of the pipeline.
        $policyCount++
        if ($policyCount -gt 1) {
            throw 'Set-DefenderDcPolicy: pipe exactly one policy at a time.'
        }
    }

    end {
        if ($policyCount -ne 1) {
            throw 'Set-DefenderDcPolicy: expected a policy in piped input.'
        }

        if (-not $PolicyFilesWritten) {
            throw 'Set-DefenderDcPolicy: policy files were not written. Generate them before applying.'
        }
        if (-not $MyInvocation.ExpectingInput -and -not $RulesXmlPath -and
            (($Mode -eq 'Audit' -and $EnforceRulesXmlPath -and -not $AuditRulesXmlPath) -or
             ($Mode -eq 'Enforce' -and $AuditRulesXmlPath -and -not $EnforceRulesXmlPath))) {
            throw "Set-DefenderDcPolicy: no rule file was supplied for $Mode mode."
        }

        if (-not $MyInvocation.ExpectingInput -and $Mode -ne 'Off' -and
            -not $RulesXmlPath -and ($AuditRulesXmlPath -or $EnforceRulesXmlPath) -and
            -not $GroupsXmlPath) {
            throw 'Set-DefenderDcPolicy: supply the matching GroupsXmlPath with generated rules.'
        }

        Set-StrictMode -Version Latest

        if (-not (Test-DcIsElevated)) { throw "Set-DefenderDcPolicy: must be run elevated." }

        $transcript = Start-DcTranscript -CmdletName 'Set-DefenderDcPolicy'
        try {
            try { $defender = Get-DcComputerStatus } catch {
                # Wrap the original ErrorRecord so the caller still has the typed exception + stack trace.
                throw [System.Management.Automation.ErrorRecord]::new(
                    [System.InvalidOperationException]::new(
                        "Set-DefenderDcPolicy: Get-MpComputerStatus failed: $($_.Exception.Message)",
                        $_.Exception),
                    'DefenderDeviceControlUnmanaged.DefenderQueryFailed',
                    [System.Management.Automation.ErrorCategory]::ResourceUnavailable,
                    $null)
            }
            if (-not $defender.AMServiceEnabled) { throw "Set-DefenderDcPolicy: Defender service not enabled." }
            Write-Verbose "Defender AM engine $($defender.AMEngineVersion), TamperProtection=$($defender.IsTamperProtected)"

            if ($Mode -eq 'Off') {
                Write-Verbose "Removing Device Control policy."
                if ($PSCmdlet.ShouldProcess('Device Control policy registry', 'Remove policy state')) {
                    Remove-DcPolicy
                    if (-not $SkipGpUpdate -and $PSCmdlet.ShouldProcess('Group Policy', 'gpupdate /force')) {
                        & gpupdate.exe /force 2>&1 | ForEach-Object { Write-Verbose "  $_" }
                    }
                    if ($PSCmdlet.ShouldProcess('Defender engine', 'Update-MpSignature')) {
                        Update-MpSignature -UpdateSource MMPC -ErrorAction SilentlyContinue
                    }
                }
                return
            }

            # Pipeline support: New-DefenderDcPolicy emits one PolicyFiles object
            # with both rules paths; -Mode picks the right one. Explicit
            # -RulesXmlPath always wins.
            if (-not $RulesXmlPath) {
                if ($Mode -eq 'Audit' -and $AuditRulesXmlPath)     { $RulesXmlPath = $AuditRulesXmlPath }
                if ($Mode -eq 'Enforce' -and $EnforceRulesXmlPath) { $RulesXmlPath = $EnforceRulesXmlPath }
            }
            # Piped input that did not bind must never fall back to the starter policy.
            if ($MyInvocation.ExpectingInput -and -not ($GroupsXmlPath -and $RulesXmlPath)) {
                throw "Set-DefenderDcPolicy: piped input must supply GroupsXmlPath and the rules path for -Mode $Mode."
            }

            $defaultPolicyDir = Join-Path $PSScriptRoot '..\policy'
            if (-not $GroupsXmlPath) { $GroupsXmlPath = Join-Path $defaultPolicyDir 'PolicyGroups.xml' }
            if (-not $RulesXmlPath)  { $RulesXmlPath  = Join-Path $defaultPolicyDir "PolicyRules.$Mode.xml" }
            $GroupsXmlPath = [System.IO.Path]::GetFullPath($GroupsXmlPath)
            $RulesXmlPath  = [System.IO.Path]::GetFullPath($RulesXmlPath)

            foreach ($p in $GroupsXmlPath, $RulesXmlPath) {
                if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
                    throw "Set-DefenderDcPolicy: required policy file not found: $p"
                }
            }

            # The registry will point at these files in place. Check both paths before
            # the files are validated and before the first change.
            $rejectedPaths = @()
            foreach ($p in $GroupsXmlPath, $RulesXmlPath) {
                try {
                    $adminOnly = Test-DcAdminOnlyPath -Path $p
                } catch {
                    throw "Set-DefenderDcPolicy: could not check who can change the policy file '$p'. Nothing was changed. $($_.Exception.Message)"
                }
                if (-not $adminOnly) { $rejectedPaths += "'$p'" }
            }
            if ($rejectedPaths.Count -gt 0) {
                throw ("Set-DefenderDcPolicy: the administrator check did not pass for $($rejectedPaths -join ' and '). Nothing was changed. " +
                    "The warnings name the account or link on the path. For the files shipped with the module, install the module " +
                    "with -Scope AllUsers. For custom files, copy them to a folder that only administrators can change, such as a " +
                    "folder under C:\Program Files, and pass the new paths, or correct the owner and permissions.")
            }

            Write-Verbose "Groups: $GroupsXmlPath"
            Write-Verbose "Rules:  $RulesXmlPath"

            # Use the public Test-DefenderDcPolicyXml validator (which layers BOM /
            # xml-declaration / PolicyRule.Name-as-child / Options-bitmask checks on
            # top of Read-DcPolicyXml + MpCmdRun) so a caller-supplied XML faces the
            # same contract whether they ran Test-DefenderDcPolicyXml first or not.
            if (-not (Test-DefenderDcPolicyXml -Path $GroupsXmlPath -Kind Groups -SkipEngineValidation:$SkipMpCmdRunValidation)) {
                throw "Set-DefenderDcPolicy: GroupsXmlPath failed validation: $GroupsXmlPath"
            }
            if (-not (Test-DefenderDcPolicyXml -Path $RulesXmlPath -Kind Rules -SkipEngineValidation:$SkipMpCmdRunValidation)) {
                throw "Set-DefenderDcPolicy: RulesXmlPath failed validation: $RulesXmlPath"
            }

            $manifest = Get-DcRegistryManifest -GroupsXmlPath $GroupsXmlPath -RulesXmlPath $RulesXmlPath

            if ($PSCmdlet.ShouldProcess('Device Control policy registry', "Apply $Mode policy state")) {
                Write-Verbose "Removing any prior Device Control policy state before re-applying."
                if ($null -ne $ApplyStarted) { $ApplyStarted.Value = $true }
                Remove-DcPolicy

                Invoke-DcRegistryWrites -Manifest $manifest

                if (-not $SkipGpUpdate -and $PSCmdlet.ShouldProcess('Group Policy', 'gpupdate /force')) {
                    & gpupdate.exe /force 2>&1 | ForEach-Object { Write-Verbose "  $_" }
                }

                if ($PSCmdlet.ShouldProcess('Defender engine', 'Update-MpSignature')) {
                    Update-MpSignature -UpdateSource MMPC -ErrorAction SilentlyContinue
                }
            }
        }
        finally {
            # Stop-Transcript throws "host is not currently transcribing" under -WhatIf
            # (Start-Transcript honors $WhatIfPreference and becomes a no-op). The
            # finally block must clean up regardless; swallow the benign case.
            try { Stop-Transcript | Out-Null } catch { Write-Debug "Stop-Transcript skipped: $($_.Exception.Message)" }
            Write-Verbose "Set-DefenderDcPolicy transcript: $transcript"
        }
    }
}

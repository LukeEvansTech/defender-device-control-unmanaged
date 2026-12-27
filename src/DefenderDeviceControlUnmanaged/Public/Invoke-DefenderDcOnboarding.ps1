function Invoke-DefenderDcOnboarding {
<#
.SYNOPSIS
    Onboard this Windows host to Microsoft Defender for Endpoint using the
    per-tenant local-script deployment method.

.DESCRIPTION
    Wraps Microsoft's per-tenant onboarding .cmd with pre-flight checks,
    auto-detection of the onboarding ZIP in $env:USERPROFILE\Downloads\,
    extraction, elevated execution, and post-flight verification.

    The package is copied into a new working directory that only
    Administrators and SYSTEM can write. That copy is hashed, extracted and
    run, and the directory is removed at the end. Before anything runs, the
    cmdlet shows the full path and the SHA-256 of the package and asks for
    confirmation. Pass -Confirm:$false for an unattended run.

    Pre-flight: Defender AM service enabled, Sense service present, not
    already onboarded.
    Post-flight: Sense Running + Automatic, OnboardingState=1, OrgId
    populated and, with -ExpectedOrgId, equal to the expected value.

    Requires administrator elevation. Captures a transcript under
    $env:LOCALAPPDATA\DefenderDeviceControlUnmanaged\.

.PARAMETER OnboardingScript
    Optional path to either the per-tenant ZIP (e.g.
    WindowsDefenderATPOnboardingPackage.zip) or the extracted
    WindowsDefenderATP*OnboardingScript.cmd. If not supplied, searches
    $env:USERPROFILE\Downloads\ for files matching
    '*WindowsDefenderATPOnboarding*.zip'. Stops when more than one file
    matches; pass the path in that case.

.PARAMETER PostFlightWaitSeconds
    Seconds to wait between the onboarding script exit and the post-flight
    checks. Defender service start and registry markers are async. Default 30.

.PARAMETER ExpectedSha256
    Optional SHA-256 (64 hexadecimal characters) of the file that is passed
    or found: the .zip or the .cmd. The cmdlet stops before anything runs
    when the package has another hash.

.PARAMETER ExpectedOrgId
    Optional OrgId that the device must report after onboarding. Another
    value is reported as a failed post-flight check. This check runs after
    the onboarding script, so use -ExpectedSha256 as well.

.EXAMPLE
    Invoke-DefenderDcOnboarding

    Auto-detect the onboarding ZIP in Downloads and run it after confirmation.

.EXAMPLE
    Invoke-DefenderDcOnboarding -OnboardingScript 'C:\Program Files\MdeOnboarding\WindowsDefenderATPOnboardingPackage.zip'

    Explicitly pass the ZIP path. Keep the package in a folder that only
    administrators can write, such as a folder under C:\Program Files, so
    that the file stays the one you put there.

.EXAMPLE
    Invoke-DefenderDcOnboarding -OnboardingScript $zip -ExpectedSha256 $sha256 -ExpectedOrgId $orgId -Confirm:$false

    Unattended run: no confirmation, but the package must have the expected
    SHA-256 and the device must report the expected OrgId.

.OUTPUTS
    PSCustomObject with properties:
      SenseStatus     - 'Running' / 'Stopped' / etc. from Get-Service -Name Sense, or $null
      SenseStartType  - 'Automatic' / 'Manual' / etc., or $null
      OnboardingState - 1 when onboarded, 0/null otherwise (HKLM WATP Status)
      OrgId           - tenant OrgId GUID string, or $null
      Failures        - [int] count of failed pre-flight and post-flight checks
      TranscriptPath  - absolute path to the per-invocation transcript log

.LINK
    https://lukeevanstech.github.io/defender-device-control-unmanaged/howto/onboard-to-mde/
#>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '',
        Justification = 'Interactive cmdlet: prints a coloured report for the operator and returns a result object.')]
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType('DefenderDeviceControlUnmanaged.OnboardingResult')]
    param(
        [string] $OnboardingScript,

        [Alias('SkipPostFlightWait')]
        [int]    $PostFlightWaitSeconds = 30,

        [ValidatePattern('^[0-9A-Fa-f]{64}$')]
        [string] $ExpectedSha256,

        [ValidateNotNullOrEmpty()]
        [string] $ExpectedOrgId
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Continue'

    if (-not (Test-DcIsElevated)) {
        throw "Invoke-DefenderDcOnboarding: must be run from an elevated PowerShell."
    }

    $transcript = Start-DcTranscript -CmdletName 'Invoke-DefenderDcOnboarding'

    $failures = 0
    $failureRef = [ref]$failures

    $senseAfter = $null
    $obsAfter = $null
    $orgId = $null
    $workDir = $null

    try {
        Write-Host ""
        Write-Host "================================================================" -ForegroundColor Cyan
        Write-Host " Invoke-DefenderDcOnboarding -- $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor Cyan
        Write-Host " Transcript: $transcript" -ForegroundColor Cyan
        Write-Host "================================================================" -ForegroundColor Cyan

        Write-Host ""
        Write-Host "[1/4] Pre-flight checks" -ForegroundColor Cyan
        Write-Host "----------------------------------------------------------------" -ForegroundColor DarkGray

        $defender = Get-DcComputerStatus
        Write-Host "  Defender AM engine: $($defender.AMEngineVersion)" -ForegroundColor DarkGray
        Write-Host "  Defender AM product: $($defender.AMProductVersion)" -ForegroundColor DarkGray
        Write-Host "  Tamper Protection: $($defender.IsTamperProtected)" -ForegroundColor DarkGray

        Write-DcCheckResult 'Defender AM service enabled' { $defender.AMServiceEnabled } 'AMServiceEnabled must be True' $failureRef

        $sense = Get-Service -Name Sense -ErrorAction SilentlyContinue
        Write-DcCheckResult 'Sense service is installed' { $null -ne $sense } 'Sense service must exist on the box' $failureRef

        $watpStatus = 'HKLM:\SOFTWARE\Microsoft\Windows Advanced Threat Protection\Status'
        $currentOnboardingState = $null
        if (Test-Path -LiteralPath $watpStatus) {
            $obs = (Get-ItemProperty -LiteralPath $watpStatus -Name OnboardingState -ErrorAction SilentlyContinue).OnboardingState
            if ($null -ne $obs) { $currentOnboardingState = [int]$obs }
        }
        Write-Host "  Current OnboardingState: $currentOnboardingState" -ForegroundColor DarkGray

        $alreadyOnboarded = ($sense -and $sense.Status -eq 'Running' -and $currentOnboardingState -eq 1)
        if ($alreadyOnboarded) {
            throw "Box is already onboarded (Sense=Running, OnboardingState=1). Do not re-run onboarding; if you need to re-onboard, offboard first."
        }

        Write-Host ""
        Write-Host "[2/4] Locate onboarding script" -ForegroundColor Cyan
        Write-Host "----------------------------------------------------------------" -ForegroundColor DarkGray

        # From here until the script starts, every error must end the run.
        $ErrorActionPreference = 'Stop'

        if ($OnboardingScript) {
            if (-not (Test-Path -LiteralPath $OnboardingScript -PathType Leaf)) {
                throw "OnboardingScript path does not exist or is not a file: $OnboardingScript"
            }
            $packagePath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($OnboardingScript)
        } else {
            $downloads = Join-Path $env:USERPROFILE 'Downloads'
            $zips = @(Get-ChildItem -LiteralPath $downloads -Filter '*WindowsDefenderATPOnboarding*.zip' -File -Force -ErrorAction Stop)
            if ($zips.Count -eq 0) {
                throw "No onboarding ZIP found in $downloads matching *WindowsDefenderATPOnboarding*.zip. Download from security.microsoft.com (Settings -> Endpoints -> Onboarding -> Local Script) or pass -OnboardingScript explicitly."
            }
            if ($zips.Count -gt 1) {
                throw "Found $($zips.Count) onboarding ZIPs in ${downloads}: $($zips.FullName -join '; '). Pass the one to use with -OnboardingScript."
            }
            $packagePath = $zips[0].FullName
        }

        $extension = [System.IO.Path]::GetExtension($packagePath).ToLowerInvariant()
        if ($extension -notin '.zip', '.cmd') {
            throw "OnboardingScript must be a .zip or a .cmd file: $packagePath"
        }

        if ($WhatIfPreference) {
            # A preview copies nothing, so it shows the hash of the source file.
            $package = $packagePath
        } else {
            # Hash, extract and run only this copy, never the source file.
            $workDir = New-DcProtectedDirectory
            $package = Join-Path $workDir "package$extension"
            Copy-Item -LiteralPath $packagePath -Destination $package -Confirm:$false -ErrorAction Stop
        }
        $sha256 = (Get-FileHash -LiteralPath $package -Algorithm SHA256 -ErrorAction Stop).Hash
        Write-Host "  Package: $packagePath" -ForegroundColor DarkGray
        Write-Host "  SHA-256: $sha256" -ForegroundColor DarkGray

        if ($ExpectedSha256 -and $sha256 -ne $ExpectedSha256) {
            throw "SHA-256 of $packagePath is $sha256, expected $ExpectedSha256. Nothing was run."
        }

        $shouldRunOnboarding = $PSCmdlet.ShouldProcess(
            "$packagePath (SHA-256 $sha256)",
            'Run MDE onboarding script (cmd.exe)')

        if ($shouldRunOnboarding) {
            $cmdPath = $package
            if ($extension -eq '.zip') {
                $extractDir = Join-Path $workDir 'extracted'
                Expand-Archive -LiteralPath $package -DestinationPath $extractDir -Confirm:$false -ErrorAction Stop
                $scripts = @(Get-ChildItem -LiteralPath $extractDir -Filter 'WindowsDefenderATP*OnboardingScript.cmd' -File -Force -Recurse -ErrorAction Stop)
                if ($scripts.Count -ne 1) {
                    throw "Expected exactly one WindowsDefenderATP*OnboardingScript.cmd in $packagePath, found $($scripts.Count). Nothing was run."
                }
                $cmdPath = $scripts[0].FullName
            }
            $ErrorActionPreference = 'Continue'
            Write-Host "  Using script: $cmdPath" -ForegroundColor DarkGray

            Write-Host ""
            Write-Host "[3/4] Run onboarding script (elevated)" -ForegroundColor Cyan
            Write-Host "----------------------------------------------------------------" -ForegroundColor DarkGray
            $scriptExit = 0
            & cmd.exe /c "`"$cmdPath`""
            $scriptExit = $LASTEXITCODE
            Write-Host "  Onboarding script exit code: $scriptExit" -ForegroundColor DarkGray
            if ($scriptExit -ne 0) {
                Write-Host "  Onboarding script returned non-zero. Proceeding to post-flight to capture actual state." -ForegroundColor Yellow
            }

            Write-Host "  Settling $PostFlightWaitSeconds seconds before post-flight checks..." -ForegroundColor DarkGray
            Start-Sleep -Seconds $PostFlightWaitSeconds

            Write-Host ""
            Write-Host "[4/4] Post-flight verification" -ForegroundColor Cyan
            Write-Host "----------------------------------------------------------------" -ForegroundColor DarkGray
            $senseAfter = Get-Service -Name Sense -ErrorAction SilentlyContinue
            Write-DcCheckResult 'Sense.Status = Running' { $senseAfter -and $senseAfter.Status -eq 'Running' } 'Sense service did not reach Running state' $failureRef
            Write-DcCheckResult 'Sense.StartType = Automatic' { $senseAfter -and $senseAfter.StartType -eq 'Automatic' } 'Sense start type should be Automatic post-onboarding' $failureRef

            if (Test-Path -LiteralPath $watpStatus) {
                $obs = (Get-ItemProperty -LiteralPath $watpStatus -Name OnboardingState -ErrorAction SilentlyContinue).OnboardingState
                if ($null -ne $obs) { $obsAfter = [int]$obs }
            }
            Write-DcCheckResult 'OnboardingState = 1' { $obsAfter -eq 1 } "expected 1, got '$obsAfter'" $failureRef

            if (Test-Path -LiteralPath $watpStatus) {
                $orgId = (Get-ItemProperty -LiteralPath $watpStatus -Name OrgId -ErrorAction SilentlyContinue).OrgId
            }
            Write-DcCheckResult 'OrgId is populated' { -not [string]::IsNullOrEmpty($orgId) } 'OrgId must be a non-empty string' $failureRef
            if ($ExpectedOrgId) {
                Write-DcCheckResult 'OrgId is the expected one' { $orgId -eq $ExpectedOrgId } "expected '$ExpectedOrgId', got '$orgId'" $failureRef
            }

            Write-Host ""
            Write-Host "Final state:" -ForegroundColor Yellow
            Write-Host "  Sense.Status     : $(if ($senseAfter) { $senseAfter.Status } else { '(missing)' })" -ForegroundColor DarkGray
            Write-Host "  Sense.StartType  : $(if ($senseAfter) { $senseAfter.StartType } else { '(missing)' })" -ForegroundColor DarkGray
            Write-Host "  OnboardingState  : $obsAfter" -ForegroundColor DarkGray
            Write-Host "  OrgId            : $orgId" -ForegroundColor DarkGray

            Write-Host ""
            Write-Host "================================================================" -ForegroundColor Cyan
            if ($failureRef.Value -eq 0) {
                Write-Host " Invoke-DefenderDcOnboarding: ALL CHECKS PASSED" -ForegroundColor Green
            } else {
                Write-Host " Invoke-DefenderDcOnboarding: $($failureRef.Value) CHECKS FAILED" -ForegroundColor Red
            }
            Write-Host " Transcript: $transcript" -ForegroundColor Cyan
            Write-Host "================================================================" -ForegroundColor Cyan
        } else {
            Write-Host "  Preview or declined; skipping ZIP extraction, script execution, wait, and post-flight checks." -ForegroundColor Yellow
        }
    }
    finally {
        if ($workDir -and (Test-Path -LiteralPath $workDir)) {
            Remove-Item -LiteralPath $workDir -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
        }
        # Stop-Transcript throws "host is not currently transcribing" under -WhatIf
        # (Start-Transcript honors $WhatIfPreference and becomes a no-op). The
        # finally block must clean up regardless; swallow the benign case.
        try { Stop-Transcript | Out-Null } catch { Write-Debug "Stop-Transcript skipped: $($_.Exception.Message)" }
    }

    [pscustomobject]@{
        PSTypeName       = 'DefenderDeviceControlUnmanaged.OnboardingResult'
        SenseStatus      = if ($senseAfter) { $senseAfter.Status }    else { $null }
        SenseStartType   = if ($senseAfter) { $senseAfter.StartType } else { $null }
        OnboardingState  = $obsAfter
        OrgId            = $orgId
        Failures         = $failureRef.Value
        TranscriptPath   = $transcript
    }
}

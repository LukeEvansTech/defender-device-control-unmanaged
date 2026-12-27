# Invoke-DefenderDcOnboarding

## SYNOPSIS

Onboard this Windows host to Microsoft Defender for Endpoint using the
per-tenant local-script deployment method.

**Version requirement** — These examples require the onboarding features
introduced after the v1.0.1 release. After importing the module, run
`Get-Command Invoke-DefenderDcOnboarding -Syntax` in the same session.
Continue only if the output includes both `-ExpectedSha256` and `-ExpectedOrgId`.

## SYNTAX

```text
Invoke-DefenderDcOnboarding [[-OnboardingScript] <String>] [[-PostFlightWaitSeconds] <Int32>]
 [[-ExpectedSha256] <String>] [[-ExpectedOrgId] <String>] [-ProgressAction <ActionPreference>]
 [-WhatIf] [-Confirm] [<CommonParameters>]
```

## DESCRIPTION

Wraps Microsoft's per-tenant onboarding .cmd with pre-flight checks,
auto-detection of the onboarding ZIP in `$env:USERPROFILE\Downloads\`,
extraction, elevated execution, and post-flight verification.

The package is copied into a new working directory that only
Administrators and SYSTEM can write. That copy is hashed, extracted and
run, and the directory is removed at the end. Before anything runs, the
cmdlet shows the full path and the SHA-256 of the package and asks for
confirmation. Pass `-Confirm:$false` for an unattended run.

Pre-flight: Defender AM service enabled, Sense service present, not
already onboarded.
Post-flight: Sense Running + Automatic, OnboardingState=1, OrgId
populated and, with `-ExpectedOrgId`, equal to the expected value.

Requires administrator elevation.
Captures a transcript under
`$env:LOCALAPPDATA\DefenderDeviceControlUnmanaged\`.

## EXAMPLES

### EXAMPLE 1

```powershell
Invoke-DefenderDcOnboarding -Confirm
```

Auto-detect the onboarding ZIP in Downloads and run it after confirmation.

### EXAMPLE 2

```powershell
Invoke-DefenderDcOnboarding -OnboardingScript 'C:\Program Files\MdeOnboarding\WindowsDefenderATPOnboardingPackage.zip' -Confirm
```

Explicitly pass the ZIP path. Keep the package in a folder that only
administrators can write, such as a folder under `C:\Program Files`, so
that the file stays the one you put there.

### EXAMPLE 3

```powershell
Invoke-DefenderDcOnboarding -OnboardingScript $zip -ExpectedSha256 $sha256 -ExpectedOrgId $orgId -Confirm:$false
```

Unattended run: no confirmation, but the package must have the expected
SHA-256 and the device must report the expected OrgId.

## PARAMETERS

### -OnboardingScript

Optional path to either the per-tenant ZIP (e.g.
WindowsDefenderATPOnboardingPackage.zip) or the extracted
`WindowsDefenderATP*OnboardingScript.cmd`.
If not supplied, searches
`$env:USERPROFILE\Downloads\` for files matching
`*WindowsDefenderATPOnboarding*.zip`.
Stops when more than one file matches; pass the path in that case.

```yaml
Type: String
Parameter Sets: (All)
Aliases:

Required: False
Position: 1
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -PostFlightWaitSeconds

Seconds to wait between the onboarding script exit and the post-flight
checks.
Defender service start and registry markers are async.
Default 30.

```yaml
Type: Int32
Parameter Sets: (All)
Aliases: SkipPostFlightWait

Required: False
Position: 2
Default value: 30
Accept pipeline input: False
Accept wildcard characters: False
```

### -ExpectedSha256

Optional SHA-256 (64 hexadecimal characters) of the file that is passed
or found: the .zip or the .cmd.
The cmdlet stops before anything runs when the package has another hash.

```yaml
Type: String
Parameter Sets: (All)
Aliases:

Required: False
Position: 3
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -ExpectedOrgId

Optional OrgId that the device must report after onboarding.
Another value is reported as a failed post-flight check.
This check runs after the onboarding script, so use `-ExpectedSha256` as
well.

```yaml
Type: String
Parameter Sets: (All)
Aliases:

Required: False
Position: 4
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -WhatIf

Shows what would happen if the cmdlet runs.
Nothing is copied or run.

```yaml
Type: SwitchParameter
Parameter Sets: (All)
Aliases: wi

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -Confirm

Prompts you for confirmation before running the onboarding script.
The default confirmation settings prompt before execution. Use `-Confirm:$false` to skip the prompt.

```yaml
Type: SwitchParameter
Parameter Sets: (All)
Aliases: cf

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -ProgressAction

{{ Fill ProgressAction Description }}

```yaml
Type: ActionPreference
Parameter Sets: (All)
Aliases: proga

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### CommonParameters

This cmdlet supports the common parameters: -Debug, -ErrorAction, -ErrorVariable, -InformationAction, -InformationVariable, -OutVariable, -OutBuffer, -PipelineVariable, -Verbose, -WarningAction, and -WarningVariable. For more information, see [about_CommonParameters](http://go.microsoft.com/fwlink/?LinkID=113216).

## INPUTS

## OUTPUTS

### System.Management.Automation.PSObject

## NOTES

## RELATED LINKS

[https://lukeevanstech.github.io/defender-device-control-unmanaged/howto/onboard-to-mde/](https://lukeevanstech.github.io/defender-device-control-unmanaged/howto/onboard-to-mde/)

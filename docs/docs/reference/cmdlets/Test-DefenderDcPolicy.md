# Test-DefenderDcPolicy

## SYNOPSIS

Verify the Defender Device Control policy state on this machine.

## SYNTAX

```text
Test-DefenderDcPolicy [[-ExpectMode] <String>] [-ProgressAction <ActionPreference>] [<CommonParameters>]
```

## DESCRIPTION

Reads registry + Defender engine state, prints PASS/FAIL per check,
returns boolean (true if all checks passed).
Prints a dynamic-test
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

## EXAMPLES

### EXAMPLE 1

```powershell
Test-DefenderDcPolicy -ExpectMode Audit
```

Verify policy is in Audit mode and the engine has consumed it.

### EXAMPLE 2

```powershell
Test-DefenderDcPolicy -ExpectMode Off
```

Verify the policy has been fully removed.

## PARAMETERS

### -ExpectMode

Audit, Enforce, or Off.
The state we expect to find.
Default Audit.

```yaml
Type: String
Parameter Sets: (All)
Aliases:

Required: False
Position: 1
Default value: Audit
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

### System.Boolean

## NOTES

## RELATED LINKS

[https://lukeevanstech.github.io/defender-device-control-unmanaged/](https://lukeevanstech.github.io/defender-device-control-unmanaged/)

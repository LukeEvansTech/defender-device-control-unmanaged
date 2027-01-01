# Install

Get the module onto the target machine using whichever path matches your
environment.

## Prerequisites

Before installing, confirm all four conditions on the target machine from
an elevated PowerShell window:

- **Windows 11 or Windows 10 Enterprise** (build 22621 or later for
  Windows 11). The Defender Device Control engine is only available on
  Enterprise editions.
- **PowerShell 5.1 or later.** PowerShell 5.1 ships with every supported
  Windows 11 build. PowerShell 7.x also works.
- **MDE attach.** The machine must be onboarded to Microsoft Defender for
  Endpoint (Plan 1, Plan 2, or Defender for Business). If it is not yet
  onboarded, see [Onboard to MDE](../howto/onboard-to-mde.md) and come
  back here when `Get-Service Sense` reports `Running`.
- **Local administrator.** Registry writes under `HKLM:\` require an
  elevated session. Right-click PowerShell and choose "Run as
  administrator" before proceeding.

## Option A: Install from the PowerShell Gallery (preferred)

This path requires outbound HTTPS to `powershellgallery.com`. Run it in an
elevated session.

```powershell
Install-Module -Name DefenderDeviceControlUnmanaged -Scope AllUsers
Import-Module DefenderDeviceControlUnmanaged
```

`-Scope AllUsers` puts the module, with the starter policy files, under
`C:\Program Files`. See
[Where the policy files must be](#where-the-policy-files-must-be).

To pin a specific version:

```powershell
Install-Module -Name DefenderDeviceControlUnmanaged -RequiredVersion 1.0.0 -Scope AllUsers
```

## Option B: Clone the repository and import locally (no Gallery egress)

Use this path on air-gapped or Gallery-blocked machines. Run it in an
elevated session, in a folder that only administrators can change.

```powershell
cd $env:ProgramFiles
git clone https://github.com/LukeEvansTech/defender-device-control-unmanaged.git
cd defender-device-control-unmanaged
Import-Module .\src\DefenderDeviceControlUnmanaged\DefenderDeviceControlUnmanaged.psd1
```

The module loads from the `src\` tree directly. All 8 cmdlets are
available immediately; no build step is required for local use.

## Where the policy files must be

From the first version after 1.0.1, `Set-DefenderDcPolicy` checks both policy
files, shipped or custom, before it applies Audit or Enforce. Only
Administrators, SYSTEM and the Windows Modules Installer may own or change the
files and the folders they are in, and no part of the path may be a link. If
the check does not pass, the cmdlet stops with an error that names the file,
and the registry stays as it was. `-Mode Off` makes no such check.

A module installed with `-Scope CurrentUser` is in the user's profile, so its
starter files do not pass. A policy that was applied from there stays
registered after the update, `Test-DefenderDcPolicy` reports FAIL for the two
path checks, and the next `Set-DefenderDcPolicy` in Audit or Enforce mode
stops. To move to a machine-wide installation, run in an elevated session:

```powershell
Uninstall-Module -Name DefenderDeviceControlUnmanaged -AllVersions
Install-Module -Name DefenderDeviceControlUnmanaged -Scope AllUsers
```

Then open a new elevated session and apply the policy again in the mode you
use, so that the registry points at the new files. Do this straight away,
because the registered files are gone after the first command:

```powershell
Set-DefenderDcPolicy -Mode Enforce
Test-DefenderDcPolicy -ExpectMode Enforce
```

If you use custom files, pass `-GroupsXmlPath` and `-RulesXmlPath` as before.

## Smoke test

After either installation path, verify the module surface:

```powershell
Get-Command -Module DefenderDeviceControlUnmanaged
```

Expected output from version 1.1.0 on -- exactly 8 cmdlets:

```text
CommandType  Name                          Version  Source
-----------  ----                          -------  ------
Function     Get-DefenderDcDevice          1.1.0    DefenderDeviceControlUnmanaged
Function     Get-DefenderDcPolicy          1.1.0    DefenderDeviceControlUnmanaged
Function     Invoke-DefenderDcOnboarding   1.1.0    DefenderDeviceControlUnmanaged
Function     Invoke-DefenderDcUsbTest      1.1.0    DefenderDeviceControlUnmanaged
Function     New-DefenderDcPolicy          1.1.0    DefenderDeviceControlUnmanaged
Function     Set-DefenderDcPolicy          1.1.0    DefenderDeviceControlUnmanaged
Function     Test-DefenderDcPolicy         1.1.0    DefenderDeviceControlUnmanaged
Function     Test-DefenderDcPolicyXml      1.1.0    DefenderDeviceControlUnmanaged
```

If fewer than 8 cmdlets appear, the module did not load correctly. Re-run
`Import-Module` with the `-Verbose` flag to see which file failed to load.

## Next steps

Proceed to [Audit mode](audit-mode.md) to stage the policy safely before
you enforce it.

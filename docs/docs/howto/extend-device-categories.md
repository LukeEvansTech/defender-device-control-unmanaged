# Extend device categories

The starter policy XMLs cover three device classes: removable storage (USB sticks and
other disks that report as Removable), WPD/MTP devices (phones and cameras), and optical
drives. USB disks that report as Fixed are not covered -- see
[Disks that report as Fixed](#disks-that-report-as-fixed). You may need
to target a different device class, apply a different access mask, or carve out a
specific device by hardware ID. This page shows the full workflow for extending the
shipped XML pair with a new group and rule.

```mermaid
sequenceDiagram
    participant User
    participant Cmdlet as Set-DefenderDcPolicy
    participant Validator as MpCmdRun.exe
    participant Registry as HKLM Registry
    participant Engine as Defender Engine

    User->>Cmdlet: Set-DefenderDcPolicy -Mode Audit
    Cmdlet->>Validator: TestPolicyXml Groups + Rules
    Validator-->>Cmdlet: exit 0 (OK)
    Cmdlet->>Registry: Write 5 values<br/>(DeviceControlEnabled LAST)
    Note over Registry: Auto-rollback on any mid-write failure
    Cmdlet->>Engine: gpupdate /force
    Engine->>Registry: re-read policy
    Engine-->>User: DeviceControlState = Audit
```

---

## Step 1: Copy the starter XML to a working location

The shipped XMLs live inside the module. Copy them to a folder that only administrators can
change, such as a new folder under `C:\Program Files`. Run the commands in an elevated session,
and open the editor in Steps 2 and 3 as administrator too.

```powershell
$src = (Get-Module DefenderDeviceControlUnmanaged -ListAvailable | Select-Object -First 1).ModuleBase
New-Item -ItemType Directory -Path 'C:\Program Files\MyPolicy' -Force
Copy-Item "$src\policy\PolicyGroups.xml"        'C:\Program Files\MyPolicy\Groups.xml'
Copy-Item "$src\policy\PolicyRules.Enforce.xml" 'C:\Program Files\MyPolicy\Rules.xml'
```

If you want an Audit rule set as the base, copy `PolicyRules.Audit.xml` instead.

---

## Step 2: Add a new `<Group>` to Groups.xml

Open `C:\Program Files\MyPolicy\Groups.xml` in an editor. The existing groups use
`MatchType=MatchAny` and a single `<PrimaryId>` child. Add a second group below the three
existing ones.

The recognised `PrimaryId` values are:

| Value                   | Device class                                                    |
| ----------------------- | --------------------------------------------------------------- |
| `RemovableMediaDevices` | Disks that report as Removable (USB sticks, some external HDDs) |
| `WpdDevices`            | MTP/PTP devices (phones, cameras)                               |
| `CdRomDevices`          | Optical drives                                                  |
| `PrinterDevices`        | Printers (USB and network-attached)                             |

Example -- add a printer group:

```xml
<Group Id="{a1b2c3d4-0000-0000-0000-000000000001}" Type="Device">
  <Name>Printers</Name>
  <MatchType>MatchAny</MatchType>
  <DescriptorIdList>
    <PrimaryId>PrinterDevices</PrimaryId>
  </DescriptorIdList>
</Group>
```

Choose a new GUID for `Id`. You can generate one with `[System.Guid]::NewGuid()` in
PowerShell. The GUID must be wrapped in curly braces and must not clash with any
existing group GUID.

The printer example needs a module version later than 1.0.1. From that version on,
`Set-DefenderDcPolicy` adds `PrinterDevices` to the `SecuredDevicesConfiguration` registry
value when a group names it, and `Test-DefenderDcPolicy` expects it there. To see the
installed version:

```powershell
(Get-Module DefenderDeviceControlUnmanaged -ListAvailable | Select-Object -First 1).Version
```

To match multiple descriptors in one group -- for example a vendor-specific device ID
alongside a PrimaryId -- add additional child elements inside `<DescriptorIdList>`.
Each child is evaluated as an OR when `MatchType=MatchAny`.

---

## Step 3: Add a matching `<PolicyRule>` to Rules.xml

Open `C:\Program Files\MyPolicy\Rules.xml`. Add a rule that references the new group GUID via
`<IncludedIdList>`. Use the same GUID you assigned in Step 2.

```xml
<PolicyRule Id="{a1b2c3d4-0000-0000-0000-000000000002}">
  <Name>Deny write on printers</Name>
  <IncludedIdList>
    <GroupId>{a1b2c3d4-0000-0000-0000-000000000001}</GroupId>
  </IncludedIdList>
  <ExcludedIdList></ExcludedIdList>
  <Entry Id="{a1b2c3d4-0000-0000-0000-000000000003}">
    <Type>Deny</Type>
    <Options>0</Options>
    <AccessMask>64</AccessMask>
  </Entry>
  <Entry Id="{a1b2c3d4-0000-0000-0000-000000000004}">
    <Type>AuditDenied</Type>
    <Options>3</Options>
    <AccessMask>64</AccessMask>
  </Entry>
</PolicyRule>
```

Common `AccessMask` values:

| Decimal | Meaning                               |
| ------- | ------------------------------------- |
| 1       | Read                                  |
| 2       | Write                                 |
| 4       | Execute                               |
| 6       | Write + Execute (2+4)                 |
| 48      | MTP Send/Receive + File Execute (WPD) |
| 64      | Print                                 |

The Deny entry blocks the access. The paired `AuditDenied` entry (Options=3) emits the
blocked-event telemetry. Omitting `AuditDenied` means the deny still happens but no
event appears in Defender XDR Advanced Hunting.

---

## Step 4: Validate both files

Validate before writing anything to the registry. See
[Validate custom XML](validate-custom-xml.md) for full detail on what each layer checks.

```powershell
Test-DefenderDcPolicyXml -Path 'C:\Program Files\MyPolicy\Groups.xml' -Kind Groups
Test-DefenderDcPolicyXml -Path 'C:\Program Files\MyPolicy\Rules.xml'  -Kind Rules
```

Both must return `True`. If either returns `False`, the `Write-Error` output tells you
exactly which constraint failed.

---

## Step 5: Deploy

```powershell
Set-DefenderDcPolicy -Mode Enforce `
    -GroupsXmlPath 'C:\Program Files\MyPolicy\Groups.xml' `
    -RulesXmlPath  'C:\Program Files\MyPolicy\Rules.xml'
```

From the first version after 1.0.1, the cmdlet first checks that only administrators can
change both files and the folders they are in. If not, it stops with an error that names the
file, and the policy in place stays as it was.

The cmdlet re-validates, removes any prior policy state, writes the 5 registry values,
runs `gpupdate /force`, and nudges the engine with `Update-MpSignature`. See
[Set-DefenderDcPolicy](../reference/cmdlets/Set-DefenderDcPolicy.md) for all parameters.

---

## Step 6: Verify

```powershell
Test-DefenderDcPolicy -ExpectMode Enforce
```

All static checks should report PASS. The engine's `DeviceControlState` must not be
`Disabled` and `DeviceControlPoliciesLastUpdated` must be a date after the epoch sentinel.

The registry points at your files where they are. To change the policy later, edit them there
as administrator, validate them as in Step 4 and repeat Step 5.

From the first version after 1.0.1, the two XML path checks flag owners
and write, delete or control grants outside the trusted accounts.
For each flagged account, a warning identifies the account and path.
Review effective permissions separately because the checks ignore deny
entries. If needed, copy the files to a folder as in Step 1, check their
content and repeat Step 5 with the new paths.

---

## Disks that report as Fixed

Some USB disks, for example some external HDDs, report to Windows as Fixed and not as
Removable. The starter policy does not cover them, and this module has no ready-made rule
for them today. To see how an attached disk reports, look at the `DriveType` column of
`Get-Volume`.

The steps on this page do not close that gap. Microsoft's
[device control policies reference](https://learn.microsoft.com/en-us/defender-endpoint/device-control-policies)
lists the descriptors a group can use:

- `PrimaryId` has only the four values in the table in Step 2. None of them stands for
  Fixed disks.
- `BusId` names the bus, with `USB` and `SCSI` as the examples. The reference does not say
  whether it matches a disk that reports as Fixed. Internal disks and some USB disks can
  both appear under `SCSI`, so that value can match an internal disk.
- `InstancePathId`, `DeviceId`, `HardwareId`, `FriendlyNameId`, `SerialNumberId`, `VID`,
  `PID` and `VID_PID` identify a device, a model or a vendor, not a media type.

The reference also says that when device types are configured, device control ignores
requests to other device families. This module always configures `RemovableMediaDevices`,
`CdRomDevices` and `WpdDevices`, and adds `PrinterDevices` when a group names it. A group
built on another descriptor may therefore have no effect on a disk outside those families.

No such group has been tested with this module. If you try one, use a test machine and
start from the Audit rule set, and check that it matches no internal disk.

---

## Related

- [Validate custom XML](validate-custom-xml.md)
- [policy-xml-format concept](../concepts/policy-xml-format.md)
- [Set-DefenderDcPolicy reference](../reference/cmdlets/Set-DefenderDcPolicy.md)

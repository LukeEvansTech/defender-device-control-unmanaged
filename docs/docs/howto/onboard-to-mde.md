# Onboard to Microsoft Defender for Endpoint

The Defender Device Control engine only activates when the host is onboarded to
Microsoft Defender for Endpoint (MDE). Registry writes succeed on any Windows 11 box,
but the engine ignores the policy until the Sense service is running and the
`OnboardingState` marker is set.

`Invoke-DefenderDcOnboarding` wraps the per-tenant onboarding script with pre-flight
checks, automatic ZIP detection, extraction, elevated execution, and post-flight
verification in a single command.

---

**Version requirement** — These examples require the onboarding features
introduced after the v1.0.1 release. After importing the module, run
`Get-Command Invoke-DefenderDcOnboarding -Syntax` in the same session.
Continue only if the output includes both `-ExpectedSha256` and `-ExpectedOrgId`.

## Prerequisites

- An MDE tenant with an active license: Defender for Business, Plan 1, or Plan 2.
- A Windows 11 device that is **not** yet onboarded (Sense service present but not
  running, or absent).
- Administrator elevation on the target device.

---

## Step 1: Download the onboarding package

1. Open [security.microsoft.com](https://security.microsoft.com) and sign in with a
   Global Administrator or Security Administrator account.
2. Go to **Settings** > **Endpoints** > **Device management** > **Onboarding**.
3. Select **Windows 10 and 11** as the operating system.
4. Select **Local Script** as the deployment method.
5. Click **Download onboarding package**.

The downloaded file is a ZIP whose name includes your tenant ID and the string
`WindowsDefenderATPOnboarding`. The exact name varies by tenant -- for example:

```text
WindowsDefenderATPOnboardingPackage.zip
```

Save it to your `Downloads` folder. The cmdlet searches `$env:USERPROFILE\Downloads\`
for a file matching `*WindowsDefenderATPOnboarding*.zip`. If more than one file matches,
it stops and asks for `-OnboardingScript`.

Note the SHA-256 of the ZIP right after the download. You can compare it with what the
cmdlet shows, or pass it as `-ExpectedSha256`:

```powershell
Get-FileHash "$env:USERPROFILE\Downloads\WindowsDefenderATPOnboardingPackage.zip" -Algorithm SHA256
```

---

## Step 2: Open an elevated PowerShell

Right-click **Windows Terminal** (or **PowerShell**) and choose **Run as
administrator**. Import the module if you have not already done so:

```powershell
Import-Module DefenderDeviceControlUnmanaged
```

---

## Step 3: Run the cmdlet

To review the ZIP found in Downloads, request confirmation explicitly.

```powershell
Invoke-DefenderDcOnboarding -Confirm
```

The cmdlet shows the full path and the SHA-256 of the package and asks for confirmation
before it runs anything.

Or pass the path explicitly if you saved the ZIP to another location:

```powershell
Invoke-DefenderDcOnboarding -OnboardingScript 'C:\Program Files\MdeOnboarding\WindowsDefenderATPOnboardingPackage.zip' -Confirm
```

You can also pass the extracted `.cmd` file directly:

```powershell
Invoke-DefenderDcOnboarding -OnboardingScript 'C:\Program Files\MdeOnboarding\WindowsDefenderATPLocalOnboardingScript.cmd' -Confirm
```

Keep the package in a folder that only administrators can write, such as a new folder
under `C:\Program Files`, so that the file stays the one you put there.

### Unattended run

Without a person at the prompt, pass `-Confirm:$false`. Pass the values you expect as well:

```powershell
$onboarding = @{
    OnboardingScript = 'C:\Program Files\MdeOnboarding\WindowsDefenderATPOnboardingPackage.zip'
    ExpectedSha256   = '<SHA-256 of the ZIP>'
    ExpectedOrgId    = '<OrgId of your tenant>'
    Confirm          = $false
}
Invoke-DefenderDcOnboarding @onboarding
```

- `-ExpectedSha256` is the hash of the file you pass, the `.zip` or the `.cmd`. With
  another hash, the cmdlet stops before anything runs.
- `-ExpectedOrgId` is compared after the onboarding script has run. Another value is
  reported as a failed check. You can read the value on a device that is already onboarded
  to the same tenant:

```powershell
(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Advanced Threat Protection\Status').OrgId
```

---

## What the cmdlet does

The cmdlet runs four numbered phases and prints a real-time status banner.

**\[1/4\] Pre-flight**
Verifies that the Defender AM service is enabled, the Sense service is installed on the
box, and the device is not already onboarded. If the box is already onboarded
(Sense=Running and OnboardingState=1), the cmdlet throws and exits -- do not re-onboard
without offboarding first.

**\[2/4\] Locate onboarding script**
If `-OnboardingScript` is not supplied, the cmdlet scans `Downloads` for a ZIP matching
`*WindowsDefenderATPOnboarding*.zip` and stops when it finds none or more than one. It
copies the package into a new, randomly named working directory that only administrators
can write, and calculates the SHA-256 of that copy. After your confirmation it extracts
the copy there. The ZIP must contain exactly one
`WindowsDefenderATP*OnboardingScript.cmd`. The working directory is removed in the
`finally` block regardless of outcome.

**\[3/4\] Run onboarding script**
Calls `cmd.exe /c "<path-to-.cmd>"` on that copy under the current elevated session. Waits for exit.
A non-zero exit code is logged as a warning rather than a hard stop; post-flight checks
capture the actual resulting state.

After the script exits, the cmdlet waits `PostFlightWaitSeconds` seconds (default 30)
before reading service and registry state. The Sense service start and the OnboardingState
registry marker are asynchronous -- the default wait is intentionally conservative.

**\[4/4\] Post-flight verification**
Checks and reports:

- `Sense.Status = Running`
- `Sense.StartType = Automatic`
- `OnboardingState = 1` (in
  `HKLM:\SOFTWARE\Microsoft\Windows Advanced Threat Protection\Status`)
- `OrgId` is a non-empty string (the tenant GUID)
- `OrgId` equals `-ExpectedOrgId`, when you pass it

A transcript is saved to `$env:LOCALAPPDATA\DefenderDeviceControlUnmanaged\` for
review if any check fails.

---

## Expected post-flight output

```text
  PASS  Defender AM service enabled
  PASS  Sense service is installed
  PASS  Sense.Status = Running
  PASS  Sense.StartType = Automatic
  PASS  OnboardingState = 1
  PASS  OrgId is populated

 Invoke-DefenderDcOnboarding: ALL POST-FLIGHT CHECKS PASSED
```

The cmdlet returns a `pscustomobject` with `SenseStatus`, `SenseStartType`,
`OnboardingState`, `OrgId`, `Failures`, and `TranscriptPath` for scripted inspection.

---

## Related

- [mde-attach-gate concept](../concepts/mde-attach-gate.md)
- [Invoke-DefenderDcOnboarding reference](../reference/cmdlets/Invoke-DefenderDcOnboarding.md)

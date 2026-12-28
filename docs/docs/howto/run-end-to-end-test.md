# Run end-to-end USB test

`Invoke-DefenderDcUsbTest` applies the starter policy, pauses for a manual USB
write test and checks the local event log.

**Version requirement** — Restoring saved registry values and custom XML
paths requires a release later than 1.0.1. Check the loaded module with
`(Get-Module DefenderDeviceControlUnmanaged).Version` after importing it.

---

## Run the test

Plug in a USB stick first so the drive letter is known, then run:

```powershell
Invoke-DefenderDcUsbTest -Drive E: -StartMode Audit
```

To test block behaviour:

```powershell
Invoke-DefenderDcUsbTest -Drive E: -StartMode Enforce
```

The `-Drive` parameter accepts `E` or `E:` -- the trailing colon is stripped
automatically.

---

## What the cmdlet does (seven phases)

**\[1/7\] Pre-flight**
Checks that the Defender AM service is enabled and the Sense service is Running. A
non-running Sense service means MDE is not attached and the engine will not act on the
policy.

**\[2/7\] Capture pre-state**
Reads the current mode and saves the Device Control registry values, including
custom XML paths. The test stops before applying a policy if Device Control is
enabled but the mode reads as `Off`, or if the policy tree contains keys or
values that the test cannot restore.

**\[3/7\] Apply DC at StartMode**
Applies the shipped starter XML files. The test stops here, with no change to the
policy, if `Set-DefenderDcPolicy` does not accept the location of these files. See
[Where the policy files must be](../quickstart/install.md#where-the-policy-files-must-be).
To test custom XML, use
`Test-DefenderDcPolicy` and its manual checks with your custom policy in place.

**\[4/7\] Verify static state**
Calls `Test-DefenderDcPolicy -ExpectMode <StartMode>` and records the result. A FAIL
here means the registry is not in the expected state and the manual test result would
be unreliable.

**\[5/7\] Operator interactive test**
The script pauses and prints instructions:

```text
  Action required:
    1. Unplug the USB stick from E: (if currently mounted).
    2. Plug it back in. Wait for the drive letter to appear.
    3. Open a file from E: (read should always work).
    4. Try to copy a file TO E:.
         Audit:   succeeds, telemetry recorded in Defender XDR.
         Enforce: fails with 'The media is write protected'.
```

Press **Enter** when you are done with the manual test.

**\[6/7\] Event-log lookup**
After you press Enter, the cmdlet reads the last 100 events from the
`Microsoft-Windows-Windows Defender/Operational` log and filters for IDs
1109, 1110, and 1111 created in the two minutes before you pressed Enter. It prints the
count and timestamps. A count of zero is informational, not a failure.

**\[7/7\] Restore**
By default, cleanup restores the saved registry values, including custom XML
paths, even when the starting mode matches `-StartMode`. Cleanup also runs if
verification or the manual test stops with an error. After restoring the
values, the cmdlet requests a Group Policy refresh and a Defender signature
update. Check `Failures` for refresh errors.

---

## Reading the event-log results

Events 1109, 1110, and 1111 appear in the `Microsoft-Windows-Windows Defender/Operational`
log on older MDE builds. On modern MDE builds, Device Control events route exclusively
to Defender XDR Advanced Hunting and do not appear locally. A local count of zero is
therefore normal and expected.

To find the evidence in Defender XDR, go to
[security.microsoft.com](https://security.microsoft.com) > **Hunting** >
**Advanced Hunting** and run:

```kql
DeviceEvents
| where ActionType == 'RemovableStoragePolicyTriggered'
```

Filter by `DeviceName` and the time window of your test.

---

## Leaving the test mode in place

Use `-KeepDcApplied` to keep the starter policy once the setter completes,
even if verification later stops. If the setter stops partway through a
change, cleanup attempts to restore the saved values with either setting.

```powershell
Invoke-DefenderDcUsbTest -Drive E: -StartMode Enforce -KeepDcApplied
```

---

## Return object

The cmdlet returns a `pscustomobject` with:

| Property         | Description                                   |
| ---------------- | --------------------------------------------- |
| `Failures`       | Failed checks, including refresh errors       |
| `TranscriptPath` | Path to the full session transcript           |
| `StartMode`      | The mode applied during the test              |
| `EventsCaptured` | Number of 1109/1110/1111 events found locally |
| `PreTestMode`    | The DC mode before the test started           |

---

## Related

- [mde-attach-gate concept](../concepts/mde-attach-gate.md)
- [Invoke-DefenderDcUsbTest reference](../reference/cmdlets/Invoke-DefenderDcUsbTest.md)

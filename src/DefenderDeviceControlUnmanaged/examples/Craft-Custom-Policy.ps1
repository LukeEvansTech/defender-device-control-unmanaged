#Requires -RunAsAdministrator
Import-Module (Join-Path $PSScriptRoot '..\DefenderDeviceControlUnmanaged.psd1') -Force
# USB read-only + no execute, WPD read-only, optical blocked; devices captured
# by Capture-Approved-Devices.ps1 are exempt. Applied in Audit mode first.
# Only administrators and SYSTEM should be able to change live policy files.
# Review the approved list before applying. Use a new folder for each revision.
$approved = Join-Path $PSScriptRoot 'approved.json'
$splat = @{ Usb = 'ReadOnly','DenyExecute'; Wpd = 'ReadOnly'; Optical = 'Block'; OutputPath = Join-Path $env:ProgramFiles 'DeviceControl\Audit' }
if (Test-Path $approved) { $splat.AllowDeviceFile = $approved }
New-DefenderDcPolicy @splat | Set-DefenderDcPolicy -Mode Audit
Test-DefenderDcPolicy -ExpectMode Audit

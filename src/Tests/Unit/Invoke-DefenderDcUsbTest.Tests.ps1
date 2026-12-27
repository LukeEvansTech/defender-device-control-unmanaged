BeforeAll {
    $script:ModuleManifest = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\DefenderDeviceControlUnmanaged.psd1'
    Import-Module $ModuleManifest -Force

    InModuleScope DefenderDeviceControlUnmanaged {
        if (-not (Get-Command Get-Service -ErrorAction SilentlyContinue)) {
            function global:Get-Service {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
                    Justification = 'Signature-only stub; parameters exist so the module call binds.')]
                param($Name, [switch]$ErrorAction)
            }
        }
        if (-not (Get-Command Get-WinEvent -ErrorAction SilentlyContinue)) {
            function global:Get-WinEvent {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
                    Justification = 'Signature-only stub; parameters exist so the module call binds.')]
                param($LogName, $MaxEvents, [switch]$ErrorAction)
            }
        }
        if (-not (Get-Command Update-MpSignature -ErrorAction SilentlyContinue)) {
            function global:Update-MpSignature {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'UpdateSource',
                    Justification = 'Signature-only stub; parameter exists so the module call binds.')]
                param($UpdateSource)
            }
        }
        if (-not (Get-Command gpupdate.exe -ErrorAction SilentlyContinue)) {
            function global:gpupdate.exe { }
        }
    }
}

AfterAll {
    Remove-Module DefenderDeviceControlUnmanaged -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-DefenderDcUsbTest signature' {
    It 'has -Drive parameter (mandatory)' {
        $cmd = Get-Command Invoke-DefenderDcUsbTest
        $param = $cmd.Parameters['Drive']
        $param | Should -Not -BeNullOrEmpty
        $isMandatory = $param.ParameterSets.Values.IsMandatory -contains $true
        $isMandatory | Should -BeTrue
    }

    It 'has -StartMode parameter with ValidateSet Audit, Enforce' {
        $cmd = Get-Command Invoke-DefenderDcUsbTest
        $param = $cmd.Parameters['StartMode']
        $param | Should -Not -BeNullOrEmpty
        $vs = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
        $vs.ValidValues | Sort-Object | Should -Be @('Audit','Enforce')
    }

    It 'has -KeepDcApplied switch' {
        $cmd = Get-Command Invoke-DefenderDcUsbTest
        $cmd.Parameters.ContainsKey('KeepDcApplied') | Should -BeTrue
        $cmd.Parameters['KeepDcApplied'].SwitchParameter | Should -BeTrue
    }

    It 'has populated comment-based help (SYNOPSIS, DESCRIPTION, >=1 EXAMPLE)' {
        $help = Get-Help Invoke-DefenderDcUsbTest -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty
        $help.Description | Should -Not -BeNullOrEmpty
        $help.examples.example.Count | Should -BeGreaterThan 0
    }

    It 'throws when invoked non-elevated' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Test-DcIsElevated { $false }
            { Invoke-DefenderDcUsbTest -Drive E } | Should -Throw -ExpectedMessage '*elevated*'
        }
    }

    Describe 'Invoke-DefenderDcUsbTest execution' {
        It 'skips policy apply, manual interaction, and rollback under -WhatIf' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true } }
                Mock Get-Service { [pscustomobject]@{ Name = 'Sense'; Status = 'Running' } } -ParameterFilter { $Name -eq 'Sense' }
                Mock Get-DefenderDcPolicy { [pscustomobject]@{ Mode = 'Off'; FeaturesDeviceControlEnabled = $null } }
                Mock Set-DefenderDcPolicy { }
                Mock Test-DefenderDcPolicy { $true }
                Mock Read-Host { }
                Mock Get-WinEvent { @() }

                $result = Invoke-DefenderDcUsbTest -Drive E -WhatIf

                $result.PreTestMode | Should -Be 'Off'
                Should -Invoke Set-DefenderDcPolicy  -Times 0 -Exactly
                Should -Invoke Test-DefenderDcPolicy -Times 0 -Exactly
                Should -Invoke Read-Host             -Times 0 -Exactly
                Should -Invoke Get-WinEvent          -Times 0 -Exactly
            }
        }

        Context 'Restore of the saved registry values (under elevation, mocked)' {
            BeforeEach {
                InModuleScope DefenderDeviceControlUnmanaged {
                    # Key path -> value name -> kind and data. A key that is not listed is absent.
                    $script:FakeRegistry = @{}
                    $script:FakePolicy   = [pscustomobject]@{ Mode = 'Off'; FeaturesDeviceControlEnabled = $null }
                    $script:Calls        = New-Object System.Collections.Generic.List[string]
                    $script:Restored     = @()

                    Mock Test-DcIsElevated { $true }
                    Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                    Mock Stop-Transcript { }
                    Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true } }
                    Mock Get-Service { [pscustomobject]@{ Name = 'Sense'; Status = 'Running' } } -ParameterFilter { $Name -eq 'Sense' }
                    Mock Get-DefenderDcPolicy { $script:FakePolicy }
                    Mock Test-DefenderDcPolicy { $true }
                    Mock Read-Host { }
                    Mock Get-WinEvent { @() }
                    Mock gpupdate.exe { Set-Variable -Name LASTEXITCODE -Value 0 -Scope Global }
                    Mock Update-MpSignature { }

                    Mock Test-Path { $script:FakeRegistry.ContainsKey("$LiteralPath") }
                    Mock Get-Item {
                        $key = [pscustomobject]@{ Data = $script:FakeRegistry["$LiteralPath"] }
                        $key | Add-Member -MemberType ScriptMethod -Name GetValueNames -Value { @($this.Data.Keys) }
                        $key | Add-Member -MemberType ScriptMethod -Name GetValueKind -Value { $this.Data[$args[0]].Kind }
                        $key | Add-Member -MemberType ScriptMethod -Name GetValue -Value { $this.Data[$args[0]].Data }
                        $key | Add-Member -MemberType ScriptMethod -Name Close -Value { }
                        $key
                    }
                    Mock Remove-Item { $script:FakeRegistry.Remove("$LiteralPath") }

                    Mock Set-DefenderDcPolicy {
                        $ApplyStarted.Value = $true
                        $script:Calls.Add("set $Mode")
                    }
                    Mock Remove-DcPolicy { $script:Calls.Add('remove') }
                    Mock Invoke-DcRegistryWrites {
                        $script:Calls.Add('write')
                        $script:Restored = @($Manifest)
                        # The real helper creates every policy key that is missing.
                        foreach ($path in $script:DcRoot, $script:DcGroupsKey, $script:DcRulesKey, $script:DcFeatures) {
                            if (-not $script:FakeRegistry.ContainsKey($path)) { $script:FakeRegistry[$path] = @{} }
                        }
                    }
                }
            }

            It 'restores after verification throws and propagates the error' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    $script:FakeRegistry[$script:DcRulesKey] = @{ PolicyRules = @{ Kind = 'String'; Data = 'original.xml' } }
                    Mock Test-DefenderDcPolicy { throw 'verification failed' }
                    { Invoke-DefenderDcUsbTest -Drive E -Confirm:$false } | Should -Throw -ExpectedMessage '*verification failed*'
                    $script:Calls -join ', ' | Should -Be 'set Audit, remove, write'
                    $script:Restored[0].Value | Should -Be 'original.xml'
                    Should -Invoke gpupdate.exe -Times 1 -Exactly
                    Should -Invoke Update-MpSignature -Times 1 -Exactly
                    Should -Invoke Stop-Transcript -Times 1 -Exactly
                }
            }

            It 'restores after a partial apply with KeepDcApplied set to <Keep>' -ForEach @(
                @{ Keep = $false }
                @{ Keep = $true }
            ) {
                InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Keep = $Keep } {
                    param($Keep)
                    $script:FakeRegistry[$script:DcRoot] = @{ DefaultEnforcement = @{ Kind = 'DWord'; Data = 2 } }
                    Mock Set-DefenderDcPolicy {
                        $ApplyStarted.Value = $true
                        $script:FakeRegistry.Clear()
                        throw 'apply failed'
                    }
                    { Invoke-DefenderDcUsbTest -Drive E -KeepDcApplied:$Keep -Confirm:$false } |
                        Should -Throw -ExpectedMessage '*apply failed*'
                    $script:Restored[0].Value | Should -Be 2
                    Should -Invoke gpupdate.exe -Times 1 -Exactly
                }
            }

            It 'counts a failed signature refresh after restoring the policy' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    Mock Update-MpSignature { throw 'refresh failed' }
                    $result = Invoke-DefenderDcUsbTest -Drive E -Confirm:$false
                    $result.Failures | Should -Be 1
                    Should -Invoke Remove-DcPolicy -Times 1 -Exactly
                    Should -Invoke Stop-Transcript -Times 1 -Exactly
                }
            }

            It 'does not roll back a validation error before the first change' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    Mock Set-DefenderDcPolicy { throw 'validation failed' }
                    { Invoke-DefenderDcUsbTest -Drive E -Confirm:$false } | Should -Throw -ExpectedMessage '*validation failed*'
                    Should -Invoke Remove-DcPolicy -Times 0 -Exactly
                    Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
                }
            }

            It 'reports a restore error and still closes the transcript' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    Mock Read-Host { throw 'prompt interrupted' }
                    Mock Remove-DcPolicy { throw 'restore failed' }
                    { Invoke-DefenderDcUsbTest -Drive E -Confirm:$false } | Should -Throw -ExpectedMessage '*cleanup failed*restore failed*'
                    Should -Invoke Stop-Transcript -Times 1 -Exactly
                }
            }

            It 'stops before any change when Device Control is enabled but the mode reads as Off' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    $script:FakePolicy = [pscustomobject]@{ Mode = 'Off'; FeaturesDeviceControlEnabled = 1 }

                    { Invoke-DefenderDcUsbTest -Drive E -Confirm:$false } | Should -Throw -ExpectedMessage '*cannot tell the current mode*'

                    $script:Calls.Count | Should -Be 0
                    Should -Invoke Read-Host       -Times 0 -Exactly
                    Should -Invoke Stop-Transcript -Times 1 -Exactly
                }
            }

            It 'puts back the saved values, also when the pre-test mode equals -StartMode' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    $script:FakePolicy = [pscustomobject]@{ Mode = 'Audit'; FeaturesDeviceControlEnabled = 1 }
                    $script:FakeRegistry[$script:DcRoot] = @{
                        DefaultEnforcement          = @{ Kind = 'DWord';  Data = 2 }
                        SecuredDevicesConfiguration = @{ Kind = 'String'; Data = 'RemovableMediaDevices' }
                    }
                    $script:FakeRegistry[$script:DcGroupsKey] = @{ PolicyGroups = @{ Kind = 'ExpandString'; Data = '%ProgramFiles%\MyPolicy\Groups.xml' } }
                    $script:FakeRegistry[$script:DcRulesKey]  = @{ PolicyRules  = @{ Kind = 'String'; Data = 'C:\Program Files\MyPolicy\Rules.xml' } }
                    $script:FakeRegistry[$script:DcFeatures]  = @{
                        DeviceControlEnabled = @{ Kind = 'DWord'; Data = 1 }
                        OtherFeature         = @{ Kind = 'DWord'; Data = 7 }
                    }

                    $result = Invoke-DefenderDcUsbTest -Drive E -StartMode Audit -Confirm:$false

                    $result.PreTestMode | Should -Be 'Audit'
                    $script:Calls -join ', ' | Should -Be 'set Audit, remove, write'

                    $lines = $script:Restored | ForEach-Object { "$($_.Path)|$($_.Name)|$($_.Type)|$($_.Value)" }
                    $lines | Sort-Object | Should -Be (@(
                        "$script:DcRoot|DefaultEnforcement|DWord|2"
                        "$script:DcRoot|SecuredDevicesConfiguration|String|RemovableMediaDevices"
                        "$script:DcGroupsKey|PolicyGroups|ExpandString|%ProgramFiles%\MyPolicy\Groups.xml"
                        "$script:DcRulesKey|PolicyRules|String|C:\Program Files\MyPolicy\Rules.xml"
                        "$script:DcFeatures|DeviceControlEnabled|DWord|1"
                    ) | Sort-Object)
                    $script:Restored[-1].Name | Should -Be 'DeviceControlEnabled'
                    Should -Invoke Update-MpSignature -Times 1 -Exactly
                }
            }

            It 'leaves a value and a key absent when they were absent before the test' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    $script:FakePolicy = [pscustomobject]@{ Mode = 'Off'; FeaturesDeviceControlEnabled = 0 }
                    $script:FakeRegistry[$script:DcRoot]     = @{ DefaultEnforcement   = @{ Kind = 'DWord'; Data = 1 } }
                    $script:FakeRegistry[$script:DcFeatures] = @{ DeviceControlEnabled = @{ Kind = 'DWord'; Data = 0 } }

                    $null = Invoke-DefenderDcUsbTest -Drive E -Confirm:$false

                    $script:Calls -join ', ' | Should -Be 'set Audit, remove, write'
                    $script:Restored.Name | Should -Be @('DefaultEnforcement', 'DeviceControlEnabled')
                    $script:FakeRegistry.Keys | Sort-Object | Should -Be (@($script:DcRoot, $script:DcFeatures) | Sort-Object)
                }
            }

            It 'only removes the test policy when there was no policy before' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    $null = Invoke-DefenderDcUsbTest -Drive E -Confirm:$false

                    $script:Calls -join ', ' | Should -Be 'set Audit, remove'
                }
            }

            It 'does not restore with -KeepDcApplied' {
                InModuleScope DefenderDeviceControlUnmanaged {
                    $null = Invoke-DefenderDcUsbTest -Drive E -StartMode Enforce -KeepDcApplied -Confirm:$false

                    $script:Calls -join ', ' | Should -Be 'set Enforce'
                }
            }
        }

        Context 'Regression: -WhatIf with unmocked Start/Stop-Transcript (Windows-only)' {
            # See Set-DefenderDcPolicy.Tests.ps1 for the full rationale. The
            # Start-Transcript / Stop-Transcript pair under -WhatIf raised
            # "host is not currently transcribing" from the finally block.
            It '-WhatIf completes without throwing when transcript helpers are not mocked' -Skip:($env:OS -ne 'Windows_NT') {
                InModuleScope DefenderDeviceControlUnmanaged {
                    Mock Test-DcIsElevated { $true }
                    Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true } }
                    Mock Get-Service { [pscustomobject]@{ Name = 'Sense'; Status = 'Running' } } -ParameterFilter { $Name -eq 'Sense' }
                    Mock Get-DefenderDcPolicy { [pscustomobject]@{ Mode = 'Off'; FeaturesDeviceControlEnabled = $null } }
                    Mock Set-DefenderDcPolicy { }
                    Mock Test-DefenderDcPolicy { $true }
                    Mock Read-Host { }
                    Mock Get-WinEvent { @() }
                    # Deliberately NOT mocking Start-DcTranscript / Stop-Transcript.

                    { Invoke-DefenderDcUsbTest -Drive E -WhatIf } | Should -Not -Throw
                }
            }
        }
    }
}

BeforeAll {
    $script:ModuleManifest = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\DefenderDeviceControlUnmanaged.psd1'
    Import-Module $ModuleManifest -Force

    # Update-MpSignature ships with ConfigDefender on Windows; stub it inside the
    # module session-state so InModuleScope tests on macOS/Linux CI have something to mock.
    InModuleScope DefenderDeviceControlUnmanaged {
        if (-not (Get-Command Update-MpSignature -ErrorAction SilentlyContinue)) {
            # PSScriptAnalyzer: ignore[PSReviewUnusedParameter] - signature-only stub.
            # Set-DefenderDcPolicy calls `Update-MpSignature -UpdateSource MMPC`, so the
            # parameter must exist for that call to bind; the body is intentionally empty.
            function global:Update-MpSignature {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'UpdateSource',
                    Justification = 'Signature-only stub; parameter exists so the module call binds.')]
                param($UpdateSource)
            }
        }
    }
}

AfterAll {
    Remove-Module DefenderDeviceControlUnmanaged -Force -ErrorAction SilentlyContinue
}

Describe 'Set-DefenderDcPolicy' {
    It 'has -Mode parameter with ValidateSet Audit, Enforce, Off' {
        $cmd = Get-Command Set-DefenderDcPolicy
        $modeParam = $cmd.Parameters['Mode']
        $modeParam | Should -Not -BeNullOrEmpty
        $validateSet = $modeParam.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
        $validateSet.ValidValues | Sort-Object | Should -Be @('Audit','Enforce','Off')
    }

    It 'has -WhatIf support' {
        $cmd = Get-Command Set-DefenderDcPolicy
        $cmd.CmdletBinding | Should -BeTrue
        $cmd.Parameters.ContainsKey('WhatIf') | Should -BeTrue
    }

    It 'accepts -GroupsXmlPath and -RulesXmlPath parameters' {
        $cmd = Get-Command Set-DefenderDcPolicy
        $cmd.Parameters.ContainsKey('GroupsXmlPath') | Should -BeTrue
        $cmd.Parameters.ContainsKey('RulesXmlPath') | Should -BeTrue
    }

    It 'accepts SkipMpCmdRunValidation + SkipGpUpdate switches' {
        $cmd = Get-Command Set-DefenderDcPolicy
        $cmd.Parameters.ContainsKey('SkipMpCmdRunValidation') | Should -BeTrue
        $cmd.Parameters.ContainsKey('SkipGpUpdate') | Should -BeTrue
    }

    It 'throws when invoked non-elevated (mocked Test-DcIsElevated returns false)' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Test-DcIsElevated { $false }
            { Set-DefenderDcPolicy -Mode Audit -WhatIf } | Should -Throw -ExpectedMessage '*elevated*'
        }
    }

    It 'has populated comment-based help (SYNOPSIS, DESCRIPTION, >=1 EXAMPLE)' {
        $help = Get-Help Set-DefenderDcPolicy -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty
        $help.Description | Should -Not -BeNullOrEmpty
        $help.examples.example.Count | Should -BeGreaterThan 0
    }

    Context 'Mode=Off branch (under elevation, mocked)' {
        It 'calls Remove-DcPolicy and skips XML/manifest pipeline' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Remove-DcPolicy { }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Get-DcRegistryManifest { }
                Mock Invoke-DcRegistryWrites { }
                Mock Read-DcPolicyXml { }
                Mock Test-DcXmlWithMpCmdRun { }
                Mock Update-MpSignature { }

                Set-DefenderDcPolicy -Mode Off -SkipGpUpdate -Confirm:$false

                Should -Invoke Remove-DcPolicy        -Times 1 -Exactly
                Should -Invoke Get-DcRegistryManifest -Times 0 -Exactly
                Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
                Should -Invoke Test-DcXmlWithMpCmdRun -Times 0 -Exactly
            }
        }
    }

    Context 'Apply branch with custom XML paths (under elevation, mocked)' {
        It 'validates + writes the manifest in order' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*.xml' }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Read-DcPolicyXml { @() }
                Mock Get-DcRegistryManifest {
                    @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 })
                }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Update-MpSignature { }

                $started = $false
                Set-DefenderDcPolicy -Mode Audit -GroupsXmlPath '/tmp/g.xml' -RulesXmlPath '/tmp/r.xml' -SkipGpUpdate -Confirm:$false -ApplyStarted ([ref]$started)
                $started | Should -BeTrue

                # Pre-apply cleanup, then manifest write
                Should -Invoke Remove-DcPolicy            -Times 1 -Exactly
                Should -Invoke Test-DefenderDcPolicyXml   -Times 2 -Exactly
                Should -Invoke Get-DcRegistryManifest     -Times 1 -Exactly
                Should -Invoke Invoke-DcRegistryWrites    -Times 1 -Exactly
            }
        }

        It '-SkipMpCmdRunValidation keeps the public validator but skips the engine-side layer' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*.xml' }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Read-DcPolicyXml { @() }
                Mock Get-DcRegistryManifest { @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 }) }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Update-MpSignature { }

                Set-DefenderDcPolicy -Mode Enforce -GroupsXmlPath '/tmp/g.xml' -RulesXmlPath '/tmp/r.xml' -SkipMpCmdRunValidation -SkipGpUpdate -Confirm:$false

                Should -Invoke Test-DefenderDcPolicyXml   -Times 2 -Exactly
                Should -Invoke Test-DefenderDcPolicyXml   -Times 2 -Exactly -ParameterFilter { $SkipEngineValidation }
                Should -Invoke Read-DcPolicyXml           -Times 0 -Exactly
                Should -Invoke Invoke-DcRegistryWrites    -Times 1 -Exactly
            }
        }

        It 'does not remove or write policy state under -WhatIf' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*.xml' }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Get-DcRegistryManifest {
                    @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 })
                }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Update-MpSignature { }

                Set-DefenderDcPolicy -Mode Audit -GroupsXmlPath '/tmp/g.xml' -RulesXmlPath '/tmp/r.xml' -SkipGpUpdate -WhatIf

                Should -Invoke Remove-DcPolicy         -Times 0 -Exactly
                Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
                Should -Invoke Update-MpSignature      -Times 0 -Exactly
            }
        }

        It 'leaves the old policy intact if the Groups read fails after validation' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { 'test.log' }
                Mock Stop-Transcript { }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Read-DcPolicyXml { throw 'read failed' } -ParameterFilter { $AsDocument -and $Path -like '*PolicyGroups.xml' }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Update-MpSignature { }

                { Set-DefenderDcPolicy -Mode Audit -SkipGpUpdate -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*could not read device classes*read failed*'
                Should -Invoke Test-DefenderDcPolicyXml -Times 2 -Exactly
                Should -Invoke Remove-DcPolicy -Times 0 -Exactly
                Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
            }
        }

        It 'leaves the registry unchanged if the Groups file disappears after validation' {
            $tempGroups = Join-Path $TestDrive 'Groups.xml'
            [System.IO.File]::WriteAllText($tempGroups, '<Groups><Group Id="group"><DescriptorIdList><PrimaryId>PrinterDevices</PrimaryId></DescriptorIdList></Group></Groups>')
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ TempGroups = $tempGroups } {
                param($TempGroups)
                $groupsPath = $TempGroups
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Test-DcXmlWithMpCmdRun {
                    if ($Kind -eq 'Groups') { [System.IO.File]::Delete($groupsPath) }
                }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Update-MpSignature { }

                { Set-DefenderDcPolicy -Mode Audit -GroupsXmlPath $groupsPath -SkipGpUpdate -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*file not found*'

                Should -Invoke Test-DcXmlWithMpCmdRun -Times 2 -Exactly
                Should -Invoke Remove-DcPolicy -Times 0 -Exactly
                Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
            }
        }

        It 'throws when Test-DefenderDcPolicyXml returns false' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*.xml' }
                Mock Test-DefenderDcPolicyXml { $false }
                Mock Read-DcPolicyXml { @() }
                Mock Get-DcRegistryManifest { @() }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Update-MpSignature { }

                { Set-DefenderDcPolicy -Mode Audit -GroupsXmlPath '/tmp/g.xml' -RulesXmlPath '/tmp/r.xml' -SkipGpUpdate -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*failed validation*'

                Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
            }
        }

        It 'throws when Defender AM service is not enabled' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $false } }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }

                { Set-DefenderDcPolicy -Mode Audit -SkipGpUpdate -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*Defender service not enabled*'
            }
        }
    }

    Context 'Regression: -WhatIf with unmocked Start/Stop-Transcript (Windows-only)' {
        # Every existing -WhatIf test mocks Start-DcTranscript AND Stop-Transcript,
        # which hides the real bug: Start-Transcript honors $WhatIfPreference and
        # becomes a no-op, but the finally block unconditionally calls
        # Stop-Transcript - which then throws "host is not currently transcribing"
        # and surfaces as exit code 1. This test exercises that path without
        # mocking the transcript helpers, so the finally-block guard is required
        # for the cmdlet to return cleanly.
        It '-WhatIf completes without throwing when transcript helpers are not mocked' -Skip:($env:OS -ne 'Windows_NT') {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                # Because the transcript helpers stay unmocked, the real Start-DcTranscript
                # runs and probes its log directory with Test-Path -LiteralPath. That call
                # can never match the '*.xml' filter below, so a default mock is required:
                # Pester 5 quietly fell through to the real Test-Path, but Pester 6 throws
                # "No mock ... matched the call" when no filter matches and no default exists.
                Mock Test-Path { $true }
                Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*.xml' }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Get-DcRegistryManifest { @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 }) }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Update-MpSignature { }
                # Deliberately NOT mocking Start-DcTranscript / Stop-Transcript.

                { Set-DefenderDcPolicy -Mode Audit -GroupsXmlPath 'C:\nope\g.xml' -RulesXmlPath 'C:\nope\r.xml' -SkipGpUpdate -WhatIf } |
                    Should -Not -Throw
            }
        }
    }

    Context 'pipeline input from New-DefenderDcPolicy' {
        It 'GroupsXmlPath / AuditRulesXmlPath / EnforceRulesXmlPath accept pipeline-by-property-name' {
            $cmd = Get-Command Set-DefenderDcPolicy
            foreach ($name in 'GroupsXmlPath','AuditRulesXmlPath','EnforceRulesXmlPath') {
                $attr = $cmd.Parameters[$name].Attributes |
                    Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] }
                $attr.ValueFromPipelineByPropertyName | Should -BeTrue -Because $name
            }
        }

        It 'rejects multiple policies before any registry change with <Preference>' -ForEach @(
            @{ Preference = 'Continue' }
            @{ Preference = 'SilentlyContinue' }
            @{ Preference = 'Ignore' }
        ) {
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ TestRoot = $TestDrive; Action = $Preference } {
                param($TestRoot, $Action)
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { Join-Path $TestRoot 'fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Remove-DcPolicy { }
                Mock Get-DcRegistryManifest { @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 }) }
                Mock Invoke-DcRegistryWrites { }
                Mock Update-MpSignature { }

                $files = foreach ($name in 'first', 'second') {
                    $groups = Join-Path $TestRoot "$name-groups.xml"
                    $rules = Join-Path $TestRoot "$name-rules.xml"
                    '<Groups></Groups>' | Set-Content -LiteralPath $groups
                    '<PolicyRules></PolicyRules>' | Set-Content -LiteralPath $rules
                    [pscustomobject]@{ GroupsXmlPath = $groups; AuditRulesXmlPath = $rules }
                }
                $options = @{ ErrorAction = $Action }
                { $files | Set-DefenderDcPolicy -Mode Audit -SkipGpUpdate -Confirm:$false @options } |
                    Should -Throw '*exactly one policy*'
                Should -Invoke Start-DcTranscript -Times 0 -Exactly
                Should -Invoke Remove-DcPolicy -Times 0 -Exactly
                Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
            }
        }

        It 'does not apply existing files after a preview' {
            Mock Test-DcIsElevated { $false } -ModuleName DefenderDeviceControlUnmanaged
            $out = Join-Path $TestDrive 'preview'
            $written = New-DefenderDcPolicy -Usb ReadOnly -OutputPath $out -Confirm:$false
            $written.PolicyFilesWritten | Should -BeTrue
            $preview = New-DefenderDcPolicy -Usb Block -OutputPath $out -WhatIf
            $preview.PolicyFilesWritten | Should -BeFalse
            { $preview | Set-DefenderDcPolicy -Mode Audit -Confirm:$false } |
                Should -Throw '*policy files were not written*'
        }

        It 'never defaults to starter rules for a mismatched mode' {
            Mock Test-DcIsElevated { $false } -ModuleName DefenderDeviceControlUnmanaged
            { Set-DefenderDcPolicy -Mode Enforce -AuditRulesXmlPath 'audit.xml' -Confirm:$false } |
                Should -Throw '*no rule file was supplied*'
        }

        It 'does not pair generated rules with starter groups' {
            Mock Test-DcIsElevated { $false } -ModuleName DefenderDeviceControlUnmanaged
            { Set-DefenderDcPolicy -Mode Audit -AuditRulesXmlPath 'audit.xml' -Confirm:$false } |
                Should -Throw '*matching GroupsXmlPath*'
            { Set-DefenderDcPolicy -Mode Enforce -EnforceRulesXmlPath 'enforce.xml' -Confirm:$false } |
                Should -Throw '*matching GroupsXmlPath*'
        }

        It 'Mode Audit consumes the piped AuditRulesXmlPath' {
            # $TestDrive does not flow into InModuleScope; pass it explicitly.
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ TestRoot = $TestDrive } {
                param($TestRoot)
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { Join-Path $TestRoot 'fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Remove-DcPolicy { }
                Mock Get-DcRegistryManifest { @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 }) }
                Mock Invoke-DcRegistryWrites { }
                Mock Update-MpSignature { }

                $groups  = Join-Path $TestRoot 'PolicyGroups.xml'
                $audit   = Join-Path $TestRoot 'PolicyRules.Audit.xml'
                $enforce = Join-Path $TestRoot 'PolicyRules.Enforce.xml'
                '<Groups></Groups>' | Set-Content -LiteralPath $groups
                '<PolicyRules></PolicyRules>' | Set-Content -LiteralPath $audit
                '<PolicyRules></PolicyRules>' | Set-Content -LiteralPath $enforce

                $files = [pscustomobject]@{
                    GroupsXmlPath       = $groups
                    AuditRulesXmlPath   = $audit
                    EnforceRulesXmlPath = $enforce
                }
                $files | Set-DefenderDcPolicy -Mode Audit -SkipGpUpdate -Confirm:$false

                Should -Invoke Get-DcRegistryManifest -Times 1 -Exactly -ParameterFilter {
                    $RulesXmlPath -like '*PolicyRules.Audit.xml' -and $GroupsXmlPath -like '*PolicyGroups.xml'
                }
            }
        }

        It 'Mode Enforce consumes the piped EnforceRulesXmlPath' {
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ TestRoot = $TestDrive } {
                param($TestRoot)
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { Join-Path $TestRoot 'fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Test-DefenderDcPolicyXml { $true }
                Mock Remove-DcPolicy { }
                Mock Get-DcRegistryManifest { @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 }) }
                Mock Invoke-DcRegistryWrites { }
                Mock Update-MpSignature { }

                $groups  = Join-Path $TestRoot 'g.xml'
                $audit   = Join-Path $TestRoot 'a.xml'
                $enforce = Join-Path $TestRoot 'e.xml'
                '<Groups></Groups>' | Set-Content -LiteralPath $groups
                '<PolicyRules></PolicyRules>' | Set-Content -LiteralPath $audit
                '<PolicyRules></PolicyRules>' | Set-Content -LiteralPath $enforce

                [pscustomobject]@{
                    GroupsXmlPath       = $groups
                    AuditRulesXmlPath   = $audit
                    EnforceRulesXmlPath = $enforce
                } | Set-DefenderDcPolicy -Mode Enforce -SkipGpUpdate -Confirm:$false

                Should -Invoke Get-DcRegistryManifest -Times 1 -Exactly -ParameterFilter {
                    $RulesXmlPath -like '*e.xml'
                }
            }
        }

        It 'writes all five registry values for a crafted policy' {
            $files = New-DefenderDcPolicy -Usb Block -OutputPath (Join-Path $TestDrive 'apply')
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Files = $files } {
                param($Files)
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { 'fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Remove-DcPolicy { }
                Mock Update-MpSignature { }
                Mock New-Item { }
                Mock New-ItemProperty { }

                $Files | Set-DefenderDcPolicy -Mode Enforce -SkipMpCmdRunValidation -SkipGpUpdate -Confirm:$false

                Should -Invoke New-ItemProperty -Times 5 -Exactly
                Should -Invoke Remove-DcPolicy  -Times 1 -Exactly
            }
        }

        It 'refuses piped input that lacks the paths, and leaves the policy alone' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { 'fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Remove-DcPolicy { }
                Mock Update-MpSignature { }
                Mock Invoke-DcRegistryWrites { }

                { @() | Set-DefenderDcPolicy -Mode Enforce -SkipGpUpdate -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*piped input*'
                { [pscustomobject]@{ GroupsXmlPath = 'g.xml'; AuditRulesXmlPath = 'a.xml' } |
                        Set-DefenderDcPolicy -Mode Enforce -SkipGpUpdate -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*piped input*'

                Should -Invoke Remove-DcPolicy -Times 0 -Exactly
            }
        }
    }
}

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
                Mock Test-DcAdminOnlyPath { $true }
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
                Mock Test-DcAdminOnlyPath { $true }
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
                Mock Test-DcAdminOnlyPath { $true }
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
                Mock Test-DcAdminOnlyPath { $true }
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
                Mock Test-DcAdminOnlyPath { $true }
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
                Mock Test-DcAdminOnlyPath { $true }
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

    Context 'Administrator check of the policy file paths (under elevation, mocked)' {
        BeforeAll {
            $script:PolicyDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\policy'))
            $script:ShippedGroups = Join-Path $PolicyDir 'PolicyGroups.xml'
            $script:ShippedRules = Join-Path $PolicyDir 'PolicyRules.Audit.xml'

            # Runs the cmdlet in Audit mode and returns the error text, if any. Only
            # the path check and the state changes are of interest, so the steps in
            # between are mocked. -PathCheck gives the result per path: 'rejected' or
            # 'unreadable'. Any other path passes.
            function Invoke-PolicySet {
                param([hashtable] $PathCheck = @{}, [hashtable] $SetArguments = @{})
                InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ PathCheck = $PathCheck; SetArguments = $SetArguments } {
                    param($PathCheck, $SetArguments)
                    $script:TestPathCheck = $PathCheck
                    $script:TestCheckedPaths = @()
                    $script:TestRegisteredPaths = @()
                    Mock Test-DcIsElevated { $true }
                    Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                    Mock Start-DcTranscript { 'test.log' }
                    Mock Stop-Transcript { }
                    Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*.xml' }
                    Mock Test-DcAdminOnlyPath {
                        $script:TestCheckedPaths += $Path
                        if ($script:TestPathCheck[$Path] -eq 'unreadable') { throw 'access list not readable' }
                        $script:TestPathCheck[$Path] -ne 'rejected'
                    }
                    Mock Test-DefenderDcPolicyXml { $true }
                    Mock Get-DcRegistryManifest {
                        $script:TestRegisteredPaths = @($GroupsXmlPath, $RulesXmlPath)
                        @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 })
                    }
                    Mock Remove-DcPolicy { }
                    Mock Invoke-DcRegistryWrites { }
                    Mock Update-MpSignature { }

                    $started = $false
                    $message = $null
                    try {
                        Set-DefenderDcPolicy -Mode Audit @SetArguments -SkipGpUpdate -Confirm:$false -ApplyStarted ([ref]$started)
                    } catch {
                        $message = $_.Exception.Message
                    }
                    [pscustomobject]@{
                        Message    = $message
                        Started    = $started
                        Checked    = $script:TestCheckedPaths
                        Registered = $script:TestRegisteredPaths
                    }
                }
            }

            function Assert-NothingChanged {
                param([object] $Run)
                $Run.Started | Should -BeFalse
                foreach ($command in 'Test-DefenderDcPolicyXml', 'Remove-DcPolicy', 'Invoke-DcRegistryWrites', 'Update-MpSignature') {
                    Should -Invoke $command -ModuleName DefenderDeviceControlUnmanaged -Times 0 -Exactly
                }
            }
        }

        It 'checks both shipped files, then applies the policy with their paths' {
            $run = Invoke-PolicySet
            $run.Message | Should -BeNullOrEmpty
            $run.Started | Should -BeTrue
            $run.Checked | Should -Be @($ShippedGroups, $ShippedRules)
            $run.Registered | Should -Be @($ShippedGroups, $ShippedRules)
            Should -Invoke Remove-DcPolicy -ModuleName DefenderDeviceControlUnmanaged -Times 1 -Exactly
            Should -Invoke Invoke-DcRegistryWrites -ModuleName DefenderDeviceControlUnmanaged -Times 1 -Exactly
        }

        It 'stops before any change when the shipped <file> file is <state>' -ForEach @(
            @{ File = 'Groups'; State = 'rejected' }
            @{ File = 'Rules'; State = 'rejected' }
            @{ File = 'Groups'; State = 'unreadable' }
            @{ File = 'Rules'; State = 'unreadable' }
        ) {
            $target = if ($File -eq 'Groups') { $ShippedGroups } else { $ShippedRules }
            $run = Invoke-PolicySet -PathCheck @{ $target = $State }
            $run.Message.Contains("'$target'") | Should -BeTrue
            $run.Message | Should -BeLike '*Nothing was changed.*'
            Assert-NothingChanged -Run $run
        }

        It 'stops before any change when only the custom <file> path is rejected' -ForEach @(
            @{ File = 'Groups' }
            @{ File = 'Rules' }
        ) {
            $custom = [System.IO.Path]::GetFullPath((Join-Path $TestDrive "$File.xml"))
            $run = Invoke-PolicySet -PathCheck @{ $custom = 'rejected' } -SetArguments @{ "${File}XmlPath" = $custom }
            $run.Message.Contains("'$custom'") | Should -BeTrue
            $run.Message.Contains($PolicyDir) | Should -BeFalse
            $run.Message | Should -BeLike '*copy them to a folder that only administrators can change*'
            Assert-NothingChanged -Run $run
        }

        It 'names both files in one error' {
            $run = Invoke-PolicySet -PathCheck @{ $ShippedGroups = 'rejected'; $ShippedRules = 'rejected' }
            $run.Message.Contains("'$ShippedGroups' and '$ShippedRules'") | Should -BeTrue
            $run.Message | Should -BeLike '*-Scope AllUsers*'
            Assert-NothingChanged -Run $run
        }

        It 'makes the same check under -WhatIf' {
            $run = Invoke-PolicySet -PathCheck @{ $ShippedRules = 'rejected' } -SetArguments @{ WhatIf = $true }
            $run.Message.Contains("'$ShippedRules'") | Should -BeTrue
            Assert-NothingChanged -Run $run
        }

        It 'removes the policy in mode Off without a path check' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { 'test.log' }
                Mock Stop-Transcript { }
                Mock Test-DcAdminOnlyPath { $false }
                Mock Remove-DcPolicy { }
                Mock Update-MpSignature { }

                Set-DefenderDcPolicy -Mode Off -SkipGpUpdate -Confirm:$false

                Should -Invoke Test-DcAdminOnlyPath -Times 0 -Exactly
                Should -Invoke Remove-DcPolicy -Times 1 -Exactly
            }
        }
    }

    Context 'Policy file paths with given access lists (Windows-only)' -Skip:($env:OS -ne 'Windows_NT') {
        BeforeAll {
            $script:PolicyDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\policy'))
            $script:CurrentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $script:Person = 'S-1-5-21-1000-2000-3000-1001'

            # Runs the cmdlet with the real path check. Each item on the paths of the
            # shipped files has the access list of a machine-wide installation, except
            # -Target, which gets -Owner, one more -Grant (SDDL) or a link attribute.
            # No access list is read from or written to the disk.
            function Invoke-PolicySetForAcl {
                param([string] $Target, [string] $Owner = 'BA', [string] $Grant, [switch] $Link)
                $rules = '(A;;FA;;;BA)(A;;FA;;;SY)(A;;0x1200a9;;;S-1-5-32-545)'
                InModuleScope DefenderDeviceControlUnmanaged -Parameters @{
                    Target = $Target
                    MachineSddl = "O:BAD:$rules"
                    TargetSddl = "O:${Owner}D:$rules$Grant"
                    Link = [bool]$Link
                } {
                    param($Target, $MachineSddl, $TargetSddl, $Link)
                    $script:TestTarget = $Target
                    $script:TestMachineSddl = $MachineSddl
                    $script:TestTargetSddl = $TargetSddl
                    $script:TestLink = $Link
                    Mock Test-DcIsElevated { $true }
                    Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                    Mock Start-DcTranscript { 'test.log' }
                    Mock Stop-Transcript { }
                    Mock Get-Item {
                        $attributes = if ($script:TestLink -and "$LiteralPath" -eq $script:TestTarget) {
                            [System.IO.FileAttributes]::ReparsePoint
                        } else {
                            [System.IO.FileAttributes]::Normal
                        }
                        [pscustomobject]@{ Attributes = $attributes }
                    }
                    Mock Get-Acl {
                        $sddl = if ("$LiteralPath" -eq $script:TestTarget) { $script:TestTargetSddl } else { $script:TestMachineSddl }
                        $acl = [System.Security.AccessControl.FileSecurity]::new()
                        $acl.SetSecurityDescriptorSddlForm($sddl, 'Owner, Access')
                        $acl
                    }
                    Mock Test-DefenderDcPolicyXml { $true }
                    Mock Get-DcRegistryManifest { @([pscustomobject]@{ Path='x'; Name='n'; Type='DWord'; Value=1 }) }
                    Mock Remove-DcPolicy { }
                    Mock Invoke-DcRegistryWrites { }
                    Mock Update-MpSignature { }

                    try {
                        Set-DefenderDcPolicy -Mode Enforce -SkipGpUpdate -Confirm:$false -WarningAction SilentlyContinue
                    } catch {
                        $_.Exception.Message
                    }
                }
            }
        }

        It 'applies the shipped files of a machine-wide installation' {
            $message = Invoke-PolicySetForAcl
            $message | Should -BeNullOrEmpty
            Should -Invoke Get-Acl -ModuleName DefenderDeviceControlUnmanaged
            Should -Invoke Remove-DcPolicy -ModuleName DefenderDeviceControlUnmanaged -Times 1 -Exactly
            Should -Invoke Invoke-DcRegistryWrites -ModuleName DefenderDeviceControlUnmanaged -Times 1 -Exactly
        }

        It 'stops before any change for <case>' -ForEach @(
            @{ Case = 'a file with a grant to Users'; Item = 'PolicyRules.Enforce.xml'; Change = 'grant' }
            @{ Case = 'a folder with a grant to Users'; Item = '.'; Change = 'grant' }
            @{ Case = 'a parent folder with a grant to Users'; Item = '..\..'; Change = 'grant' }
            @{ Case = 'a file with another owner'; Item = 'PolicyGroups.xml'; Change = 'owner' }
            @{ Case = 'a parent folder with another owner'; Item = '..'; Change = 'owner' }
            @{ Case = 'a file with a grant to the current user'; Item = 'PolicyGroups.xml'; Change = 'user' }
            @{ Case = 'a link as a file'; Item = 'PolicyRules.Enforce.xml'; Change = 'link' }
            @{ Case = 'a link as a parent folder'; Item = '..\..'; Change = 'link' }
        ) {
            $target = [System.IO.Path]::GetFullPath((Join-Path $PolicyDir $Item)).TrimEnd('\')
            $changes = @{
                grant = @{ Grant = '(A;;0x1301bf;;;S-1-5-32-545)' }
                owner = @{ Owner = $Person }
                user  = @{ Grant = "(A;;FA;;;$CurrentUser)" }
                link  = @{ Link = $true }
            }
            $accessArguments = $changes[$Change]
            $message = Invoke-PolicySetForAcl -Target $target @accessArguments
            $message | Should -BeLike '*administrator check did not pass*Nothing was changed.*'
            foreach ($command in 'Test-DefenderDcPolicyXml', 'Remove-DcPolicy', 'Invoke-DcRegistryWrites', 'Update-MpSignature') {
                Should -Invoke $command -ModuleName DefenderDeviceControlUnmanaged -Times 0 -Exactly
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
                Mock Test-DcAdminOnlyPath { $true }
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
        BeforeEach {
            # These tests write their files to $TestDrive, which is in a user profile.
            Mock Test-DcAdminOnlyPath { $true } -ModuleName DefenderDeviceControlUnmanaged
        }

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

        It 'checks the piped files and leaves the policy alone when they do not pass' {
            $files = New-DefenderDcPolicy -Usb Block -OutputPath (Join-Path $TestDrive 'rejected')
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Files = $files } {
                param($Files)
                $groupsFile = $Files.GroupsXmlPath
                $rulesFile = $Files.EnforceRulesXmlPath
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus { [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; IsTamperProtected = $false } }
                Mock Start-DcTranscript { 'fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Test-DcAdminOnlyPath { $false }
                Mock Remove-DcPolicy { }
                Mock Invoke-DcRegistryWrites { }
                Mock Update-MpSignature { }

                { $Files | Set-DefenderDcPolicy -Mode Enforce -SkipMpCmdRunValidation -SkipGpUpdate -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*administrator check did not pass*Nothing was changed.*'

                Should -Invoke Test-DcAdminOnlyPath -Times 1 -Exactly -ParameterFilter { $Path -eq $groupsFile }
                Should -Invoke Test-DcAdminOnlyPath -Times 1 -Exactly -ParameterFilter { $Path -eq $rulesFile }
                Should -Invoke Remove-DcPolicy -Times 0 -Exactly
                Should -Invoke Invoke-DcRegistryWrites -Times 0 -Exactly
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

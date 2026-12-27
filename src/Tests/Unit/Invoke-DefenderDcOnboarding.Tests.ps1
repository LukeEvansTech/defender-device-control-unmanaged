BeforeAll {
    $script:ModuleManifest = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\DefenderDeviceControlUnmanaged.psd1'
    Import-Module $ModuleManifest -Force

    # Get-Service / cmd.exe ship with Windows but not with macOS;
    # stub them so InModuleScope tests can Mock them on cross-platform CI.
    InModuleScope DefenderDeviceControlUnmanaged {
        if (-not (Get-Command Get-Service -ErrorAction SilentlyContinue)) {
            function global:Get-Service {
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
                    Justification = 'Signature-only stub; parameters exist so the module call binds.')]
                param($Name, [switch]$ErrorAction)
            }
        }
        if (-not (Get-Command cmd.exe -ErrorAction SilentlyContinue)) {
            function global:cmd.exe { }
        }
    }
}

AfterAll {
    Remove-Module DefenderDeviceControlUnmanaged -Force -ErrorAction SilentlyContinue
}

Describe 'Invoke-DefenderDcOnboarding signature' {
    It 'has -OnboardingScript optional string parameter' {
        $cmd = Get-Command Invoke-DefenderDcOnboarding
        $param = $cmd.Parameters['OnboardingScript']
        $param | Should -Not -BeNullOrEmpty
        $param.ParameterType | Should -Be ([string])
        $isMandatory = $param.ParameterSets.Values.IsMandatory -contains $true
        $isMandatory | Should -BeFalse
    }

    It 'has -PostFlightWaitSeconds int parameter (with -SkipPostFlightWait alias)' {
        $cmd = Get-Command Invoke-DefenderDcOnboarding
        $param = $cmd.Parameters['PostFlightWaitSeconds']
        $param | Should -Not -BeNullOrEmpty
        $param.ParameterType | Should -Be ([int])
        $param.Aliases | Should -Contain 'SkipPostFlightWait'
    }

    It 'has populated comment-based help (SYNOPSIS, DESCRIPTION, >=1 EXAMPLE)' {
        $help = Get-Help Invoke-DefenderDcOnboarding -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty
        $help.Description | Should -Not -BeNullOrEmpty
        $help.examples.example.Count | Should -BeGreaterThan 0
    }

    It 'throws when invoked non-elevated' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Test-DcIsElevated { $false }
            { Invoke-DefenderDcOnboarding } | Should -Throw -ExpectedMessage '*elevated*'
        }
    }

    It 'declares SupportsShouldProcess so -WhatIf is supported' {
        $cmd = Get-Command Invoke-DefenderDcOnboarding
        $cmd.Parameters.ContainsKey('WhatIf') | Should -BeTrue
    }

    It 'declares ConfirmImpact High so that it asks before it runs the package' {
        $cmd = Get-Command Invoke-DefenderDcOnboarding
        $binding = $cmd.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }
        $binding.ConfirmImpact | Should -Be 'High'
    }

    It 'has optional -ExpectedSha256 and -ExpectedOrgId string parameters' {
        $cmd = Get-Command Invoke-DefenderDcOnboarding
        foreach ($name in 'ExpectedSha256', 'ExpectedOrgId') {
            $param = $cmd.Parameters[$name]
            $param | Should -Not -BeNullOrEmpty -Because $name
            $param.ParameterType | Should -Be ([string])
            $param.ParameterSets.Values.IsMandatory -contains $true | Should -BeFalse -Because $name
        }
    }

    It 'rejects an -ExpectedSha256 that is not a SHA-256' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Test-DcIsElevated { $false }
            { Invoke-DefenderDcOnboarding -ExpectedSha256 'abc' } | Should -Throw -ExpectedMessage '*ExpectedSha256*'
        }
    }
}

Describe 'Invoke-DefenderDcOnboarding pre-flight' {
    Context 'when the box is already onboarded (Sense Running + OnboardingState 1)' {
        It 'throws before invoking the onboarding script' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Get-DcComputerStatus {
                    [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; AMProductVersion = '0.0'; IsTamperProtected = $false }
                }
                Mock Get-Service {
                    [pscustomobject]@{ Name = 'Sense'; Status = 'Running' }
                } -ParameterFilter { $Name -eq 'Sense' }
                Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*Windows Advanced Threat Protection\Status' }
                Mock Get-ItemProperty {
                    [pscustomobject]@{ OnboardingState = 1 }
                } -ParameterFilter { $Name -eq 'OnboardingState' }

                { Invoke-DefenderDcOnboarding } | Should -Throw -ExpectedMessage '*already onboarded*'
            }
        }
    }

    Context 'when invoked with -WhatIf' {
        It 'skips the copy, ZIP extraction, execution, and post-flight work' {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
                Mock Stop-Transcript { }
                Mock Get-DcComputerStatus {
                    [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; AMProductVersion = '0.0'; IsTamperProtected = $false }
                }
                Mock Get-Service {
                    [pscustomobject]@{ Name = 'Sense'; Status = 'Stopped' }
                } -ParameterFilter { $Name -eq 'Sense' }
                Mock Test-Path { $true }
                Mock Get-ItemProperty {
                    [pscustomobject]@{ OnboardingState = 0 }
                } -ParameterFilter { $Name -eq 'OnboardingState' }
                Mock Get-FileHash { [pscustomobject]@{ Hash = 'A1' * 32 } }
                Mock New-DcProtectedDirectory { '/tmp/onboarding-work' }
                Mock Copy-Item { }
                Mock Expand-Archive { }
                Mock cmd.exe { }
                Mock Start-Sleep { }

                $result = Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -WhatIf

                $result.Failures | Should -Be 0
                Should -Invoke New-DcProtectedDirectory -Times 0 -Exactly
                Should -Invoke Copy-Item      -Times 0 -Exactly
                Should -Invoke Expand-Archive -Times 0 -Exactly
                Should -Invoke cmd.exe        -Times 0 -Exactly
                Should -Invoke Start-Sleep    -Times 0 -Exactly
            }
        }
    }

    Context 'Regression: -WhatIf with unmocked Start/Stop-Transcript (Windows-only)' {
        # See Set-DefenderDcPolicy.Tests.ps1 for the full rationale. The
        # Start-Transcript / Stop-Transcript pair under -WhatIf raised
        # "host is not currently transcribing" from the finally block. This
        # test exercises the path without mocking the transcript helpers so
        # the guard is structurally required.
        It '-WhatIf completes without throwing when transcript helpers are not mocked' -Skip:($env:OS -ne 'Windows_NT') {
            InModuleScope DefenderDeviceControlUnmanaged {
                Mock Test-DcIsElevated { $true }
                Mock Get-DcComputerStatus {
                    [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; AMProductVersion = '0.0'; IsTamperProtected = $false }
                }
                Mock Get-Service {
                    [pscustomobject]@{ Name = 'Sense'; Status = 'Stopped' }
                } -ParameterFilter { $Name -eq 'Sense' }
                Mock Test-Path { $true }
                Mock Get-ItemProperty {
                    [pscustomobject]@{ OnboardingState = 0 }
                } -ParameterFilter { $Name -eq 'OnboardingState' }
                Mock Get-FileHash { [pscustomobject]@{ Hash = 'A1' * 32 } }
                Mock Expand-Archive { }
                Mock Start-Sleep { }
                # Deliberately NOT mocking Start-DcTranscript / Stop-Transcript.

                { Invoke-DefenderDcOnboarding -OnboardingScript 'C:\nope\onboarding.zip' -WhatIf } |
                    Should -Not -Throw
            }
        }
    }
}

Describe 'Onboarding package enumeration' -Skip:($env:OS -ne 'Windows_NT') {
    BeforeEach {
        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Root = $TestDrive } {
            param($Root)
            $script:PackageRoot = $Root
            Mock Test-DcIsElevated { $true }
            Mock Start-DcTranscript { 'test.log' }
            Mock Stop-Transcript { }
            Mock Get-DcComputerStatus {
                [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0'; AMProductVersion = '0'; IsTamperProtected = $false }
            }
            Mock Get-Service { [pscustomobject]@{ Status = 'Stopped' } }
            Mock Test-Path { $true }
            Mock Get-ItemProperty { [pscustomobject]@{ OnboardingState = 0 } }
            Mock New-DcProtectedDirectory { $script:PackageRoot }
            Mock Copy-Item { }
            Mock Get-FileHash { [pscustomobject]@{ Hash = 'A1' * 32 } }
            Mock Expand-Archive { }
            Mock cmd.exe { throw 'unexpected execution' }
            Mock Remove-Item { }
        }
    }

    It 'counts a hidden second ZIP in Downloads' {
        $downloads = [IO.Directory]::CreateDirectory((Join-Path $TestDrive 'Downloads')).FullName
        $first = Join-Path $downloads 'WindowsDefenderATPOnboardingPackage.zip'
        $second = Join-Path $downloads 'WindowsDefenderATPOnboardingCopy.zip'
        [IO.File]::WriteAllText($first, '')
        [IO.File]::WriteAllText($second, '')
        [IO.File]::SetAttributes($second, 'Hidden')
        $profilePath = $env:USERPROFILE
        try {
            $env:USERPROFILE = $TestDrive
            { Invoke-DefenderDcOnboarding -Confirm:$false } | Should -Throw -ExpectedMessage '*Found 2 onboarding ZIPs*'
            Should -Invoke New-DcProtectedDirectory -ModuleName DefenderDeviceControlUnmanaged -Times 0 -Exactly
        } finally {
            $env:USERPROFILE = $profilePath
        }
    }

    It 'ignores a directory with a script name' {
        $folder = Join-Path $TestDrive 'extracted\WindowsDefenderATPLocalOnboardingScript.cmd'
        $null = [IO.Directory]::CreateDirectory($folder)
        $zip = Join-Path $TestDrive 'test.zip'
        { Invoke-DefenderDcOnboarding -OnboardingScript $zip -Confirm:$false } | Should -Throw -ExpectedMessage '*found 0*'
        Should -Invoke cmd.exe -ModuleName DefenderDeviceControlUnmanaged -Times 0 -Exactly
    }
}

Describe 'Invoke-DefenderDcOnboarding package handling' {
    BeforeEach {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Test-DcIsElevated { $true }
            Mock Start-DcTranscript { '/tmp/fake.transcript.txt' }
            Mock Stop-Transcript { }
            Mock Get-DcComputerStatus {
                [pscustomobject]@{ AMServiceEnabled = $true; AMEngineVersion = '0.0'; AMProductVersion = '0.0'; IsTamperProtected = $false }
            }
            Mock Get-Service {
                [pscustomobject]@{ Name = 'Sense'; Status = 'Stopped'; StartType = 'Manual' }
            } -ParameterFilter { $Name -eq 'Sense' }
            Mock Test-Path { $true }
            Mock Get-ItemProperty { [pscustomobject]@{ OnboardingState = 0 } } -ParameterFilter { $Name -eq 'OnboardingState' }
            Mock Get-ItemProperty { [pscustomobject]@{ OrgId = 'org-one' } } -ParameterFilter { $Name -eq 'OrgId' }
            Mock New-DcProtectedDirectory { '/tmp/onboarding-work' }
            Mock Copy-Item { }
            Mock Get-FileHash { [pscustomobject]@{ Hash = 'A1' * 32 } }
            Mock Expand-Archive { }
            Mock Get-ChildItem {
                [pscustomobject]@{ FullName = '/tmp/onboarding-work/extracted/WindowsDefenderATPLocalOnboardingScript.cmd' }
            } -ParameterFilter { $Filter -like '*.cmd' }
            Mock cmd.exe { Set-Variable -Name LASTEXITCODE -Value 0 -Scope Global }
            Mock Start-Sleep { }
            Mock Remove-Item { }
        }
    }

    It 'hashes, extracts and runs the copy of the ZIP, then removes the working directory' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -ExpectedSha256 ('a1' * 32) -Confirm:$false

            Should -Invoke Copy-Item      -Times 1 -Exactly -ParameterFilter { $Destination -like '*onboarding-work*package.zip' }
            Should -Invoke Get-FileHash   -Times 1 -Exactly
            Should -Invoke Get-FileHash   -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work*package.zip' }
            Should -Invoke Expand-Archive -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work*package.zip' }
            Should -Invoke cmd.exe        -Times 1 -Exactly
            Should -Invoke cmd.exe        -Times 1 -Exactly -ParameterFilter { "$args" -like '*onboarding-work*extracted*OnboardingScript.cmd*' }
            Should -Invoke Remove-Item    -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work' }
        }
    }

    It 'hashes and runs the copy of a .cmd file' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.cmd' -Confirm:$false

            Should -Invoke Get-FileHash   -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work*package.cmd' }
            Should -Invoke Expand-Archive -Times 0 -Exactly
            Should -Invoke cmd.exe        -Times 1 -Exactly
            Should -Invoke cmd.exe        -Times 1 -Exactly -ParameterFilter { "$args" -like '*onboarding-work*package.cmd*' }
            Should -Invoke Remove-Item    -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work' }
        }
    }

    It 'runs nothing when the SHA-256 of the <Extension> file does not match' -TestCases @(
        @{ Extension = 'zip' }
        @{ Extension = 'cmd' }
    ) {
        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Extension = $Extension } {
            param($Extension)
            $source = "/tmp/onboarding.$Extension"
            { Invoke-DefenderDcOnboarding -OnboardingScript $source -ExpectedSha256 ('B2' * 32) -Confirm:$false } |
                Should -Throw -ExpectedMessage '*Nothing was run*'

            Should -Invoke Expand-Archive -Times 0 -Exactly
            Should -Invoke cmd.exe        -Times 0 -Exactly
            Should -Invoke Remove-Item    -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work' }
        }
    }

    It 'stops when the package cannot be copied' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Copy-Item { throw 'copy failed' }

            { Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -Confirm:$false } |
                Should -Throw -ExpectedMessage '*copy failed*'

            Should -Invoke cmd.exe     -Times 0 -Exactly
            Should -Invoke Remove-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work' }
        }
    }

    It 'stops on a Downloads enumeration error' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Get-ChildItem {
                Write-Error 'listing failed'
            } -ParameterFilter { $Filter -like '*.zip' }

            { Invoke-DefenderDcOnboarding -Confirm:$false } | Should -Throw -ExpectedMessage '*listing failed*'
            Should -Invoke New-DcProtectedDirectory -Times 0 -Exactly
            Should -Invoke cmd.exe -Times 0 -Exactly
        }
    }

    It 'stops when more than one ZIP in Downloads matches' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Get-ChildItem {
                [pscustomobject]@{ FullName = '/tmp/Downloads/WindowsDefenderATPOnboardingPackage.zip' }
                [pscustomobject]@{ FullName = '/tmp/Downloads/GatewayWindowsDefenderATPOnboardingPackage.zip' }
            } -ParameterFilter { $Filter -like '*.zip' }

            { Invoke-DefenderDcOnboarding -Confirm:$false } | Should -Throw -ExpectedMessage '*-OnboardingScript*'

            Should -Invoke New-DcProtectedDirectory -Times 0 -Exactly
            Should -Invoke cmd.exe                  -Times 0 -Exactly
        }
    }

    It 'stops when the ZIP does not hold exactly one onboarding script (<Count>)' -TestCases @(
        @{ Count = 0 }
        @{ Count = 2 }
    ) {
        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Count = $Count } {
            param($Count)
            if ($Count -eq 0) {
                Mock Get-ChildItem { } -ParameterFilter { $Filter -like '*.cmd' }
            } else {
                Mock Get-ChildItem {
                    [pscustomobject]@{ FullName = '/tmp/onboarding-work/extracted/WindowsDefenderATPLocalOnboardingScript.cmd' }
                    [pscustomobject]@{ FullName = '/tmp/onboarding-work/extracted/other/WindowsDefenderATPOnboardingScript.cmd' }
                } -ParameterFilter { $Filter -like '*.cmd' }
            }

            { Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -Confirm:$false } |
                Should -Throw -ExpectedMessage '*exactly one*'

            Should -Invoke cmd.exe     -Times 0 -Exactly
            Should -Invoke Remove-Item -Times 1 -Exactly -ParameterFilter { $LiteralPath -like '*onboarding-work' }
        }
    }

    It 'keeps organization values out of the diagnostics for <expected>' -ForEach @(
        @{ Expected = 'org-one' }
        @{ Expected = 'org-two' }
    ) {
        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Expected = $Expected } {
            param($Expected)
            $output = @(Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -ExpectedOrgId $Expected -Confirm:$false 6>&1)
            $records = @($output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] })
            $check = $records | Where-Object { $_.Tags -contains 'DcCheck' -and $_.MessageData.Name -eq 'OrgId is the expected one' }
            $check.MessageData.ExpectedMsg | Should -Not -BeNullOrEmpty
            $check.MessageData.ExpectedMsg | Should -Not -Match 'org-one|org-two'
            ($records | ForEach-Object { $_.MessageData.ToString() }) -join ' ' | Should -Not -Match 'org-one|org-two'
            $output[-1].OrgId | Should -Be 'org-one'
        }
    }

    It 'reports an OrgId that is not the expected one as one more failed check' {
        InModuleScope DefenderDeviceControlUnmanaged {
            $match = Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -ExpectedOrgId 'org-one' -Confirm:$false
            $other = Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -ExpectedOrgId 'org-two' -Confirm:$false

            $match.OrgId    | Should -Be 'org-one'
            $other.Failures | Should -Be ($match.Failures + 1)
        }
    }

    It 'copies and runs nothing under -WhatIf, and still compares the SHA-256' {
        InModuleScope DefenderDeviceControlUnmanaged {
            { Invoke-DefenderDcOnboarding -OnboardingScript '/tmp/onboarding.zip' -ExpectedSha256 ('B2' * 32) -WhatIf } |
                Should -Throw -ExpectedMessage '*Nothing was run*'

            Should -Invoke New-DcProtectedDirectory -Times 0 -Exactly
            Should -Invoke Copy-Item                -Times 0 -Exactly
            Should -Invoke cmd.exe                  -Times 0 -Exactly
        }
    }
}

Describe 'Onboard-Then-Apply example' {
    BeforeAll {
        # The module is already loaded. Run only the body with mocked cmdlets.
        $path = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\examples\Onboard-Then-Apply.ps1'
        $body = Get-Content -LiteralPath $path | Select-Object -Skip 2
        $script:ExampleBody = [scriptblock]::Create($body -join [Environment]::NewLine)
    }

    BeforeEach {
        Mock Set-DefenderDcPolicy { }
        Mock Test-DefenderDcPolicy { }
        Mock Invoke-DefenderDcOnboarding {
            'Package output'
            [pscustomobject]@{
                PSTypeName = 'DefenderDeviceControlUnmanaged.OnboardingResult'
                OnboardingState = $script:State
                Failures = $script:FailureCount
            }
        }
    }

    It 'stops after <reason>' -ForEach @(
        @{ Reason = 'a decline'; State = $null; Failures = 0 }
        @{ Reason = 'a failed organization check'; State = 1; Failures = 1 }
    ) {
        $script:State = $State
        $script:FailureCount = $Failures
        { & $script:ExampleBody } | Should -Throw -ExpectedMessage '*Policy was not applied*'
        Should -Invoke Set-DefenderDcPolicy -Exactly -Times 0
        Should -Invoke Test-DefenderDcPolicy -Exactly -Times 0
    }

    It 'applies Audit after successful checks even with package output' {
        $script:State = 1
        $script:FailureCount = 0
        & $script:ExampleBody
        Should -Invoke Set-DefenderDcPolicy -Exactly -Times 1 -ParameterFilter { $Mode -eq 'Audit' }
        Should -Invoke Test-DefenderDcPolicy -Exactly -Times 1
    }
}

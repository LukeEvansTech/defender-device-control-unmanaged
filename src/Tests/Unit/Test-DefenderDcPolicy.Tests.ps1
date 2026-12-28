BeforeAll {
    $script:ModuleManifest = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\DefenderDeviceControlUnmanaged.psd1'
    Import-Module $ModuleManifest -Force

    # Keep storage calls local to this test module, including on Windows
    # where the real cmdlets expect CIM objects and enumerate the host.
    InModuleScope DefenderDeviceControlUnmanaged {
        $script:StorageCase = 'none'
        function script:Get-Disk {
            [CmdletBinding()]
            param()
            if ($script:StorageCase -eq 'missing') { throw [System.Management.Automation.CommandNotFoundException]::new() }
            if ($script:StorageCase -eq 'none') { return }
            [pscustomobject]@{ Number = 0; BusType = 'SATA' }
            if ($script:StorageCase -ne 'internal') {
                [pscustomobject]@{ Number = 1; BusType = 'USB' }
            }
        }
        function script:Get-Partition {
            [CmdletBinding()]
            param($DiskNumber)
            [pscustomobject]@{ Disk = $DiskNumber; Index = 1 }
            [pscustomobject]@{ Disk = $DiskNumber; Index = 2 }
        }
        function script:Get-Volume {
            [CmdletBinding()]
            param($Partition)
            if ($Partition.Disk -eq 0) { return [pscustomobject]@{ DriveType = 'Fixed' } }
            if ($script:StorageCase -eq 'unreadable' -or $Partition.Index -eq 1) { throw 'No volume' }
            [pscustomobject]@{ DriveType = $script:StorageCase }
        }
    }
}

AfterAll {
    Remove-Module DefenderDeviceControlUnmanaged -Force -ErrorAction SilentlyContinue
}

Describe 'Test-DefenderDcPolicy compares with the registered policy' {
    BeforeAll {
        $script:DefaultClasses = 'RemovableMediaDevices|CdRomDevices|WpdDevices'
        $script:PolicyDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged\policy'))
        $script:ShippedGroups = Join-Path $PolicyDir 'PolicyGroups.xml'
        $script:ShippedRules = Join-Path $PolicyDir 'PolicyRules.Enforce.xml'

        $script:PrinterGroup = '<Group Id="{a1b2c3d4-0000-0000-0000-000000000001}" Type="Device"><MatchType>MatchAny</MatchType><DescriptorIdList><PrimaryId>PrinterDevices</PrimaryId></DescriptorIdList></Group>'
        $script:PrinterRule = '<PolicyRule Id="{a1b2c3d4-0000-0000-0000-000000000002}"><IncludedIdList><GroupId>{a1b2c3d4-0000-0000-0000-000000000001}</GroupId></IncludedIdList><Entry Id="{a1b2c3d4-0000-0000-0000-000000000003}"><Type>Deny</Type><Options>0</Options><AccessMask>64</AccessMask></Entry></PolicyRule>'

        function Save-PolicyXml {
            param([string] $Name, [string] $Text)
            $path = Join-Path $TestDrive $Name
            [System.IO.File]::WriteAllText($path, $Text)
            $path
        }

        # Runs the cmdlet with a healthy engine and the given policy in the registry,
        # so that only the policy decides the result.
        function Get-PolicyTestResult {
            param(
                [string] $GroupsXmlPath,
                [string] $RulesXmlPath,
                [string] $SecuredClasses,
                [string] $ExpectMode = 'Enforce',
                # File path -> 'open' or 'unreadable'. Any other file is admin-only.
                [hashtable] $FileAccess = @{}
            )
            $values = @{
                DeviceControlEnabled        = 1
                DefaultEnforcement          = 1
                SecuredDevicesConfiguration = $SecuredClasses
                PolicyGroups                = $GroupsXmlPath
                PolicyRules                 = $RulesXmlPath
            }
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Values = $values; Mode = $ExpectMode; FileAccess = $FileAccess } {
                param($Values, $Mode, $FileAccess)
                $script:TestRegistryValues = $Values
                $script:TestFileAccess = $FileAccess
                Mock Get-DcComputerStatus {
                    [pscustomobject]@{
                        AMServiceEnabled                 = $true
                        AntivirusEnabled                 = $true
                        DeviceControlState               = 'Enabled'
                        DeviceControlPoliciesLastUpdated = [datetime]'2026-01-01'
                    }
                }
                Mock Get-DcRegistryValue { $script:TestRegistryValues[$Name] }
                Mock Test-DcAdminOnlyPath {
                    if ($script:TestFileAccess[$Path] -eq 'unreadable') { throw 'access list not readable' }
                    $script:TestFileAccess[$Path] -ne 'open'
                }

                Test-DefenderDcPolicy -ExpectMode $Mode
            }
        }
    }

    It 'reports <Notes> USB storage notes for <Storage> without changing the result' -ForEach @(
        @{ Storage = 'Fixed';      Notes = 1 }
        @{ Storage = 'Removable';  Notes = 0 }
        @{ Storage = 'internal';   Notes = 0 }
        @{ Storage = 'missing';    Notes = 0 }
        @{ Storage = 'unreadable'; Notes = 0 }
    ) {
        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Case = $Storage } {
            param($Case)
            $script:StorageCase = $Case
        }
        try {
            $report = @(Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $ShippedRules -SecuredClasses $DefaultClasses 6>&1)
            @($report | Where-Object { "$_" -like '*USB disk has a Fixed volume*' }).Count | Should -Be $Notes
            $results = @($report | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] })
            $results.Count | Should -Be 1
            $results[0] | Should -BeTrue

            Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $ShippedRules -SecuredClasses 'CdRomDevices' |
                Should -BeFalse
        } finally {
            InModuleScope DefenderDeviceControlUnmanaged { $script:StorageCase = 'none' }
        }
    }

    It 'passes a custom policy with one class and an approved device' {
        $files = [pscustomobject]@{ InstancePathId = 'USBSTOR\DISK\SERA&0' } |
            New-DefenderDcPolicy -Usb ReadOnly -OutputPath (Join-Path $TestDrive 'custom')
        Get-PolicyTestResult -GroupsXmlPath $files.GroupsXmlPath -RulesXmlPath $files.EnforceRulesXmlPath -SecuredClasses $DefaultClasses |
            Should -BeTrue
    }

    It 'passes the shipped policy with the three default classes in <mode> mode' -ForEach @(
        @{ Mode = 'Audit' }
        @{ Mode = 'Enforce' }
    ) {
        $rules = Join-Path $PolicyDir "PolicyRules.$Mode.xml"
        Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $rules -SecuredClasses $DefaultClasses -ExpectMode $Mode |
            Should -BeTrue
    }

    It 'fails the shipped policy when the registered classes are <secured>' -ForEach @(
        @{ Secured = 'RemovableMediaDevices|CdRomDevices' }
        @{ Secured = 'RemovableMediaDevices|CdRomDevices|WpdDevices|PrinterDevices' }
    ) {
        Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $ShippedRules -SecuredClasses $Secured |
            Should -BeFalse
    }

    It 'gives <expected> for the shipped policy plus a printer group and rule when the registered classes are <secured>' -ForEach @(
        @{ Secured = 'RemovableMediaDevices|CdRomDevices|WpdDevices|PrinterDevices'; Expected = $true }
        @{ Secured = 'RemovableMediaDevices|CdRomDevices|WpdDevices'; Expected = $false }
    ) {
        $groupsText = [System.IO.File]::ReadAllText($ShippedGroups).Replace('</Groups>', "$PrinterGroup</Groups>")
        $rulesText = [System.IO.File]::ReadAllText($ShippedRules).Replace('</PolicyRules>', "$PrinterRule</PolicyRules>")
        $groups = Save-PolicyXml -Name 'Groups.xml' -Text $groupsText
        $rules = Save-PolicyXml -Name 'Rules.xml' -Text $rulesText
        Get-PolicyTestResult -GroupsXmlPath $groups -RulesXmlPath $rules -SecuredClasses $Secured |
            Should -Be $Expected
    }

    It 'passes a policy with one rule and one group that has no PrimaryId' {
        $group = '<Group Id="{a1b2c3d4-0000-0000-0000-000000000001}"><DescriptorIdList><VID_PID>1234_5678</VID_PID></DescriptorIdList></Group>'
        $groups = Save-PolicyXml -Name 'Groups.xml' -Text "<Groups>$group</Groups>"
        $rules = Save-PolicyXml -Name 'Rules.xml' -Text "<PolicyRules>$PrinterRule</PolicyRules>"
        Get-PolicyTestResult -GroupsXmlPath $groups -RulesXmlPath $rules -SecuredClasses $DefaultClasses |
            Should -BeTrue
    }

    It 'fails when the shipped rules reference a missing group' {
        [xml]$doc = [System.IO.File]::ReadAllText($ShippedGroups)
        $null = $doc.Groups.RemoveChild($doc.Groups.Group[1])
        $groups = Save-PolicyXml -Name 'Groups.xml' -Text $doc.OuterXml
        Get-PolicyTestResult -GroupsXmlPath $groups -RulesXmlPath $ShippedRules -SecuredClasses $DefaultClasses |
            Should -BeFalse
    }

    It 'fails when the rules document is also used for the groups' {
        Get-PolicyTestResult -GroupsXmlPath $ShippedRules -RulesXmlPath $ShippedRules -SecuredClasses $DefaultClasses |
            Should -BeFalse
    }

    It 'fails when an excluded group is missing' {
        $text = [System.IO.File]::ReadAllText($ShippedRules).Replace('<ExcludedIdList></ExcludedIdList>',
            '<ExcludedIdList><GroupId>missing</GroupId></ExcludedIdList>')
        $rules = Save-PolicyXml -Name 'Rules.xml' -Text $text
        Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $rules -SecuredClasses $DefaultClasses |
            Should -BeFalse
    }

    It 'fails a rule with no included group' {
        [xml]$doc = [System.IO.File]::ReadAllText($ShippedRules)
        $doc.PolicyRules.PolicyRule[0].IncludedIdList.RemoveAll()
        $rules = Save-PolicyXml -Name 'Rules.xml' -Text $doc.OuterXml
        Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $rules -SecuredClasses $DefaultClasses |
            Should -BeFalse
    }

    It 'fails a policy without a group' {
        $groups = Save-PolicyXml -Name 'Groups.xml' -Text '<Groups></Groups>'
        Get-PolicyTestResult -GroupsXmlPath $groups -RulesXmlPath $ShippedRules -SecuredClasses $DefaultClasses |
            Should -BeFalse
    }

    It 'fails a policy without a rule' {
        $rules = Save-PolicyXml -Name 'Rules.xml' -Text '<PolicyRules></PolicyRules>'
        Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $rules -SecuredClasses $DefaultClasses |
            Should -BeFalse
    }

    It 'returns false and does not throw when the access list of the <file> file is <access>' -ForEach @(
        @{ File = 'Groups'; Access = 'open' }
        @{ File = 'Groups'; Access = 'unreadable' }
        @{ File = 'Rules'; Access = 'open' }
        @{ File = 'Rules'; Access = 'unreadable' }
    ) {
        $path = if ($File -eq 'Groups') { $ShippedGroups } else { $ShippedRules }
        Get-PolicyTestResult -GroupsXmlPath $ShippedGroups -RulesXmlPath $ShippedRules -SecuredClasses $DefaultClasses -FileAccess @{ $path = $Access } |
            Should -BeFalse
    }

    It 'returns false and does not throw for a group with an unknown PrimaryId' {
        $groups = Save-PolicyXml -Name 'Groups.xml' -Text "<Groups>$($PrinterGroup.Replace('PrinterDevices', 'OtherDevices'))</Groups>"
        Get-PolicyTestResult -GroupsXmlPath $groups -RulesXmlPath $ShippedRules -SecuredClasses $DefaultClasses |
            Should -BeFalse
    }
}

Describe 'Test-DefenderDcPolicy' {
    It 'has -ExpectMode parameter with ValidateSet Audit, Enforce, Off' {
        $cmd = Get-Command Test-DefenderDcPolicy
        $param = $cmd.Parameters['ExpectMode']
        $param | Should -Not -BeNullOrEmpty
        $validateSet = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
        $validateSet.ValidValues | Sort-Object | Should -Be @('Audit','Enforce','Off')
    }

    It 'has -ExpectMode defaulting to Audit' {
        $cmd = Get-Command Test-DefenderDcPolicy
        $cmd.Parameters['ExpectMode'].ParameterSets.Values.IsMandatory | Should -Not -Contain $true
    }

    It 'returns a boolean' {
        $cmd = Get-Command Test-DefenderDcPolicy
        $cmd.OutputType.Type | Should -Contain ([bool])
    }

    It 'has populated comment-based help (SYNOPSIS, DESCRIPTION, >=1 EXAMPLE)' {
        $help = Get-Help Test-DefenderDcPolicy -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty
        $help.Description | Should -Not -BeNullOrEmpty
        $help.examples.example.Count | Should -BeGreaterThan 0
    }

    It 'returns true when all checks pass under ExpectMode Off (no policy installed)' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Get-DcComputerStatus {
                [pscustomobject]@{
                    AMServiceEnabled = $true
                    AntivirusEnabled = $true
                    DeviceControlState = 'Disabled'
                }
            }
            Mock Test-Path { return $false } -ParameterFilter { $LiteralPath -like '*Device Control*' }
            Mock Get-ItemProperty { return $null }

            Test-DefenderDcPolicy -ExpectMode Off | Should -BeTrue
        }
    }

    It 'returns false when ExpectMode Audit but engine state is Disabled' {
        InModuleScope DefenderDeviceControlUnmanaged {
            Mock Get-DcComputerStatus {
                [pscustomobject]@{
                    AMServiceEnabled = $true
                    AntivirusEnabled = $true
                    DeviceControlState = 'Disabled'
                    DeviceControlPoliciesLastUpdated = [datetime]'1601-01-01'
                }
            }
            # Pretend the registry surface is missing -- multiple checks should fail.
            Mock Get-ItemProperty { return $null }
            Mock Test-Path { return $false }

            Test-DefenderDcPolicy -ExpectMode Audit | Should -BeFalse
        }
    }
}

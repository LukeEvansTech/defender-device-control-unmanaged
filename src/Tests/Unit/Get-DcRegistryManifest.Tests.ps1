BeforeAll {
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged'
    $script:GroupsFile = [System.IO.Path]::GetFullPath((Join-Path $ModuleRoot 'policy\PolicyGroups.xml'))
    # Constants live in Imports.ps1, dot-source that first
    . (Join-Path $ModuleRoot 'Imports.ps1')
    . (Join-Path $ModuleRoot 'Private\ConvertFrom-DcPolicyXml.ps1')
    . (Join-Path $ModuleRoot 'Private\Read-DcPolicyXml.ps1')
    . (Join-Path $ModuleRoot 'Private\Get-DcRegistryManifest.ps1')
}

Describe 'Get-DcRegistryManifest (GPO file-path schema)' {
    It 'rejects relative paths for GroupsXmlPath' {
        { Get-DcRegistryManifest -GroupsXmlPath 'relative.xml' -RulesXmlPath 'C:\abs.xml' } |
            Should -Throw -ExpectedMessage '*absolute path*'
    }

    It 'rejects relative paths for RulesXmlPath' {
        { Get-DcRegistryManifest -GroupsXmlPath 'C:\abs.xml' -RulesXmlPath 'relative.xml' } |
            Should -Throw -ExpectedMessage '*absolute path*'
    }

    It 'produces exactly 5 writes' {
        $m = Get-DcRegistryManifest -GroupsXmlPath $GroupsFile -RulesXmlPath 'C:\tmp\r.xml'
        @($m).Count | Should -Be 5
    }

    It 'writes Features\DeviceControlEnabled (DWORD=1) as the LAST write' {
        $m = Get-DcRegistryManifest -GroupsXmlPath $GroupsFile -RulesXmlPath 'C:\tmp\r.xml'
        $m[-1].Path  | Should -BeLike '*\Features'
        $m[-1].Name  | Should -Be 'DeviceControlEnabled'
        $m[-1].Type  | Should -Be 'DWord'
        $m[-1].Value | Should -Be 1
    }

    It 'writes the groups XML path as REG_SZ named PolicyGroups under "Policy Groups" sub-key' {
        $m = Get-DcRegistryManifest -GroupsXmlPath $GroupsFile -RulesXmlPath 'C:\tmp\r.xml'
        $gw = $m | Where-Object Name -EQ 'PolicyGroups'
        $gw.Path  | Should -Be 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Device Control\Policy Groups'
        $gw.Type  | Should -Be 'String'
        $gw.Value | Should -Be $GroupsFile
    }

    It 'writes the rules XML path as REG_SZ named PolicyRules under "Policy Rules" sub-key' {
        $m = Get-DcRegistryManifest -GroupsXmlPath $GroupsFile -RulesXmlPath 'C:\tmp\r.xml'
        $rw = $m | Where-Object Name -EQ 'PolicyRules'
        $rw.Path  | Should -Be 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Device Control\Policy Rules'
        $rw.Type  | Should -Be 'String'
        $rw.Value | Should -Be 'C:\tmp\r.xml'
    }

    It 'sets DefaultEnforcement to 1 (Allow) so non-rule devices stay usable' {
        $m = Get-DcRegistryManifest -GroupsXmlPath $GroupsFile -RulesXmlPath 'C:\tmp\r.xml'
        $df = $m | Where-Object Name -EQ 'DefaultEnforcement'
        $df.Path  | Should -Be 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Device Control'
        $df.Type  | Should -Be 'DWord'
        $df.Value | Should -Be 1
    }

    It 'sets SecuredDevicesConfiguration to the three secured classes (no PrinterDevices)' {
        $m = Get-DcRegistryManifest -GroupsXmlPath $GroupsFile -RulesXmlPath 'C:\tmp\r.xml'
        $s = $m | Where-Object Name -EQ 'SecuredDevicesConfiguration'
        $s.Path  | Should -Be 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Device Control'
        $s.Type  | Should -Be 'String'
        $s.Value | Should -Be 'RemovableMediaDevices|CdRomDevices|WpdDevices'
    }
}

Describe 'Get-DcRegistryManifest SecuredDevicesConfiguration follows the Groups XML' {
    BeforeAll {
        $script:DefaultClasses = 'RemovableMediaDevices|CdRomDevices|WpdDevices'

        # Wraps the descriptors in one <Group> each and returns the path of the file.
        function Save-GroupsXml {
            param([string[]] $Descriptor, [string] $Prolog = '')
            $groups = foreach ($d in $Descriptor) {
                '<Group Id="{0}" Type="Device"><MatchType>MatchAny</MatchType><DescriptorIdList>{1}</DescriptorIdList></Group>' -f [guid]::NewGuid().ToString('B'), $d
            }
            $path = Join-Path $TestDrive 'Groups.xml'
            [System.IO.File]::WriteAllText($path, "$Prolog<Groups>$($groups -join '')</Groups>")
            $path
        }

        function Get-SecuredClassValue {
            param([string] $Path)
            $m = Get-DcRegistryManifest -GroupsXmlPath $Path -RulesXmlPath 'C:\tmp\r.xml'
            ($m | Where-Object Name -EQ 'SecuredDevicesConfiguration').Value
        }
    }

    It 'gives exactly the three default classes for the shipped PolicyGroups.xml' {
        $path = [System.IO.Path]::GetFullPath((Join-Path $ModuleRoot 'policy\PolicyGroups.xml'))
        Test-Path -LiteralPath $path | Should -BeTrue
        Get-SecuredClassValue -Path $path | Should -BeExactly $DefaultClasses
    }

    It 'adds PrinterDevices after the three default classes for a printer group' {
        $path = Save-GroupsXml -Descriptor '<PrimaryId>PrinterDevices</PrimaryId>', '<PrimaryId>WpdDevices</PrimaryId>'
        Get-SecuredClassValue -Path $path | Should -BeExactly "$DefaultClasses|PrinterDevices"
    }

    It 'still produces exactly 5 writes when a class is added' {
        $path = Save-GroupsXml -Descriptor '<PrimaryId>PrinterDevices</PrimaryId>'
        $m = Get-DcRegistryManifest -GroupsXmlPath $path -RulesXmlPath 'C:\tmp\r.xml'
        @($m).Count | Should -Be 5
    }

    It 'adds a class only once when several groups use it' {
        $path = Save-GroupsXml -Descriptor '<PrimaryId>PrinterDevices</PrimaryId>', '<PrimaryId>PrinterDevices</PrimaryId>'
        Get-SecuredClassValue -Path $path | Should -BeExactly "$DefaultClasses|PrinterDevices"
    }

    It 'finds a class next to another descriptor in the same group' {
        $path = Save-GroupsXml -Descriptor '<VID_PID>1234_5678</VID_PID><PrimaryId>PrinterDevices</PrimaryId>'
        Get-SecuredClassValue -Path $path | Should -BeExactly "$DefaultClasses|PrinterDevices"
    }

    It 'writes the listed spelling of a class, not the text of the file' {
        $path = Save-GroupsXml -Descriptor '<PrimaryId> printerdevices </PrimaryId>'
        Get-SecuredClassValue -Path $path | Should -BeExactly "$DefaultClasses|PrinterDevices"
    }

    It 'reads a Groups file that has a single-byte accented letter in a name' {
        $path = Join-Path $TestDrive 'latin1.xml'
        $xml = "<Groups><Group Id=`"group`"><Name>Printer $([char]0xE9)</Name><DescriptorIdList><PrimaryId>PrinterDevices</PrimaryId></DescriptorIdList></Group></Groups>"
        [System.IO.File]::WriteAllText($path, $xml, [System.Text.Encoding]::GetEncoding(28591))
        Get-SecuredClassValue -Path $path | Should -BeExactly "$DefaultClasses|PrinterDevices"
    }

    It 'keeps the three default classes for a group without a class name: <descriptor>' -ForEach @(
        @{ Descriptor = '<VID_PID>1234_5678</VID_PID>' }
        @{ Descriptor = '<PrimaryId></PrimaryId>' }
    ) {
        $path = Save-GroupsXml -Descriptor $Descriptor
        Get-SecuredClassValue -Path $path | Should -BeExactly $DefaultClasses
    }

    It 'throws for a PrimaryId that is not a known class: <value>' -ForEach @(
        @{ Value = 'OtherDevices' }
        @{ Value = 'PrinterDevices|OtherDevices' }
        @{ Value = 'WpdDevices|PrinterDevices' }
        @{ Value = 'Printer Devices' }
    ) {
        $path = Save-GroupsXml -Descriptor "<PrimaryId>$Value</PrimaryId>"
        { Get-DcRegistryManifest -GroupsXmlPath $path -RulesXmlPath 'C:\tmp\r.xml' } |
            Should -Throw -ExpectedMessage '*unknown PrimaryId*'
    }

    It 'stops when the Groups file is missing' {
        { Get-SecuredClassValue -Path (Join-Path $TestDrive 'missing.xml') } |
            Should -Throw -ExpectedMessage '*could not read device classes*'
    }

    It 'requires a Groups file without a UTF-8 BOM when selecting classes' {
        $path = Join-Path $PSScriptRoot 'fixtures\bad-bom-Groups.xml'
        { Get-SecuredClassValue -Path $path } | Should -Throw -ExpectedMessage '*without a BOM*'
    }

    It 'stops when the Groups file cannot provide any groups' -ForEach @(
        @{ Text = '<Groups><Group>' }
        @{ Text = '<PolicyRules/>' }
        @{ Text = '<Groups/>' }
        @{ Text = '<PolicyRules><PolicyRule Id="rule"><Entry/></PolicyRule></PolicyRules>' }
        @{ Text = '<!DOCTYPE Groups><Groups><Group Id="group"/></Groups>' }
    ) {
        $path = Join-Path $TestDrive 'broken.xml'
        [System.IO.File]::WriteAllText($path, $Text)
        { Get-SecuredClassValue -Path $path } | Should -Throw -ExpectedMessage '*could not read device classes*'
    }

    It 'does not process a document type definition in the Groups file' {
        $path = Save-GroupsXml -Prolog '<!DOCTYPE Groups [<!ENTITY c "PrinterDevices">]>' -Descriptor '<PrimaryId>&c;</PrimaryId>'
        { Get-SecuredClassValue -Path $path } | Should -Throw -ExpectedMessage '*could not read device classes*'
    }
}

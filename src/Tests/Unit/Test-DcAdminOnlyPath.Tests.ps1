BeforeDiscovery {
    # The access list classes work only on Windows. The test with real files
    # also needs an elevated session, as New-DcProtectedDirectory does.
    $script:OnWindows = $env:OS -eq 'Windows_NT'
    $script:Elevated = $false
    if ($script:OnWindows) {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
        $script:Elevated = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }
}

BeforeAll {
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged'
    Import-Module (Join-Path $ModuleRoot 'DefenderDeviceControlUnmanaged.psd1') -Force

    $script:Administrators = 'S-1-5-32-544'
    $script:System = 'S-1-5-18'
    $script:TrustedInstaller = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
    $script:Users = 'S-1-5-32-545'
    $script:AuthenticatedUsers = 'S-1-5-11'
    $script:CreatorOwner = 'S-1-3-0'
    $script:Person = 'S-1-5-21-1000-2000-3000-1001'
}

AfterAll {
    Remove-Module DefenderDeviceControlUnmanaged -Force -ErrorAction SilentlyContinue
}

Describe 'Test-DcAdminOnlyPath with given access lists (Windows-only)' -Skip:(-not $OnWindows) {
    BeforeAll {
        # Builds an access list in memory. Each rule is: SID, rights and, for an
        # entry that only new items inherit, 'InheritOnly'.
        function Get-TestAcl {
            param([switch] $Folder, [string] $Owner, [object[]] $Rules)
            $acl = if ($Folder) {
                [System.Security.AccessControl.DirectorySecurity]::new()
            } else {
                [System.Security.AccessControl.FileSecurity]::new()
            }
            $acl.SetOwner([System.Security.Principal.SecurityIdentifier]::new($Owner))
            foreach ($rule in $Rules) {
                $inheritance = if ($Folder) { 'ContainerInherit, ObjectInherit' } else { 'None' }
                $propagation = if ($rule.Count -gt 2) { $rule[2] } else { 'None' }
                $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                        [System.Security.Principal.SecurityIdentifier]::new($rule[0]), $rule[1], $inheritance, $propagation, 'Allow'))
            }
            $acl
        }

        # Returns the result and the warnings for a file and folder with the given lists.
        function Get-PathTestResult {
            param(
                [object] $FileAcl, [object] $FolderAcl, [string[]] $AdministratorSid,
                [object] $RootAcl = $AdminFolder, [string] $ReparsePath
            )
            $path = 'C:\Policies\Rules.xml'
            $acls = @{ $path = $FileAcl; 'C:\Policies' = $FolderAcl; 'C:\' = $RootAcl }
            InModuleScope DefenderDeviceControlUnmanaged -Parameters @{
                Path = $path
                Acls = $acls
                Sids = $AdministratorSid
                ReparsePath = $ReparsePath
            } {
                param($Path, $Acls, $Sids, $ReparsePath)
                $script:ReparsePath = $ReparsePath
                $script:TestAcls = $Acls
                $script:TestSids = $Sids
                Mock Get-DcAdministratorSid { $script:TestSids }
                Mock Get-Item {
                    $attributes = if ("$LiteralPath" -eq $script:ReparsePath) {
                        [System.IO.FileAttributes]::ReparsePoint
                    } else {
                        [System.IO.FileAttributes]::Normal
                    }
                    [pscustomobject]@{ Attributes = $attributes }
                }
                Mock Get-Acl { $script:TestAcls["$LiteralPath"] }

                $result = Test-DcAdminOnlyPath -Path $Path -WarningVariable warnings -WarningAction SilentlyContinue
                [pscustomobject]@{ Result = $result; Warnings = @($warnings | ForEach-Object { "$_" }) }
            }
        }

        $script:DefaultSids = @($Administrators, $System, $TrustedInstaller)
        $script:AdminRules = @(
            , @($Administrators, 'FullControl')
            , @($System, 'FullControl')
            , @($Users, 'ReadAndExecute')
        )
        $script:AdminFile = Get-TestAcl -Owner $Administrators -Rules $AdminRules
        $script:AdminFolder = Get-TestAcl -Folder -Owner $Administrators -Rules $AdminRules
    }

    It 'reports a reparse point on the policy <Target>' -ForEach @(
        @{ Target = 'file'; Reparse = 'C:\Policies\Rules.xml' }
        @{ Target = 'folder'; Reparse = 'C:\Policies' }
    ) {
        $test = Get-PathTestResult -FileAcl $AdminFile -FolderAcl $AdminFolder -AdministratorSid $DefaultSids -ReparsePath $Reparse
        $test.Result | Should -BeFalse
        $test.Warnings[0] | Should -BeLike '*reparse point*'
    }

    It 'checks the parent of a protected folder for <right>' -ForEach @(
        @{ Right = 'DeleteSubdirectoriesAndFiles, CreateDirectories'; Expected = $false }
        @{ Right = 'ChangePermissions'; Expected = $false }
        @{ Right = 'CreateDirectories'; Expected = $true }
    ) {
        $root = Get-TestAcl -Folder -Owner $Administrators -Rules ($AdminRules + @(, @($Users, $Right)))
        $test = Get-PathTestResult -FileAcl $AdminFile -FolderAcl $AdminFolder -AdministratorSid $DefaultSids -RootAcl $root
        $test.Result | Should -Be $Expected
        if (-not $Expected) { $test.Warnings[0] | Should -BeLike "*'C:\'*" }
    }

    It 'passes the default permissions of a folder under Program Files' {
        $folder = Get-TestAcl -Folder -Owner $Administrators -Rules ($AdminRules + @(
                , @($TrustedInstaller, 'FullControl')
                , @($CreatorOwner, 'FullControl', 'InheritOnly')
            ))
        $test = Get-PathTestResult -FileAcl $AdminFile -FolderAcl $folder -AdministratorSid $DefaultSids
        $test.Result | Should -BeTrue
        $test.Warnings.Count | Should -Be 0
    }

    It 'fails for a module folder in a user profile' {
        $rules = @(
            , @($Administrators, 'FullControl')
            , @($System, 'FullControl')
            , @($Person, 'FullControl')
        )
        $file = Get-TestAcl -Owner $Person -Rules $rules
        $folder = Get-TestAcl -Folder -Owner $Person -Rules $rules
        (Get-PathTestResult -FileAcl $file -FolderAcl $folder -AdministratorSid $DefaultSids).Result | Should -BeFalse
    }

    It 'fails when another account has <right> on the <target>' -ForEach @(
        @{ Target = 'file'; Right = 'Modify' }
        @{ Target = 'file'; Right = 'WriteData' }
        @{ Target = 'file'; Right = 'ChangePermissions' }
        @{ Target = 'folder'; Right = 'Modify' }
        @{ Target = 'folder'; Right = 'CreateFiles' }
        @{ Target = 'folder'; Right = 'DeleteSubdirectoriesAndFiles' }
    ) {
        $rules = $AdminRules + @(, @($AuthenticatedUsers, $Right))
        $file = $AdminFile
        $folder = $AdminFolder
        if ($Target -eq 'file') {
            $file = Get-TestAcl -Owner $Administrators -Rules $rules
        } else {
            $folder = Get-TestAcl -Folder -Owner $Administrators -Rules $rules
        }
        $test = Get-PathTestResult -FileAcl $file -FolderAcl $folder -AdministratorSid $DefaultSids
        $test.Result | Should -BeFalse
        $test.Warnings.Count | Should -Be 1
        $expectedPath = if ($Target -eq 'file') { 'C:\Policies\Rules.xml' } else { 'C:\Policies' }
        $test.Warnings[0] | Should -BeLike "*write or control grant on '$expectedPath'.*"
    }

    It 'reports a grant with an explicit deny without claiming effective access' {
        $file = Get-TestAcl -Owner $Administrators -Rules $AdminRules
        $file.SetSecurityDescriptorSddlForm("D:(D;;FW;;;$AuthenticatedUsers)(A;ID;FW;;;$AuthenticatedUsers)", 'Access')
        $test = Get-PathTestResult -FileAcl $file -FolderAcl $AdminFolder -AdministratorSid $DefaultSids
        $test.Result | Should -BeFalse
        $test.Warnings.Count | Should -Be 1
        $test.Warnings[0] | Should -BeLike '*write or control grant*limited by deny entries*'
    }

    It 'fails when another account has a generic write right' {
        $file = Get-TestAcl -Owner $Administrators -Rules $AdminRules
        $file.SetSecurityDescriptorSddlForm("D:(A;;GW;;;$AuthenticatedUsers)", 'Access')
        (Get-PathTestResult -FileAcl $file -FolderAcl $AdminFolder -AdministratorSid $DefaultSids).Result |
            Should -BeFalse
    }

    It 'fails when another account is the owner, and names the SID when it has no account name' {
        $file = Get-TestAcl -Owner $Person -Rules $AdminRules
        $test = Get-PathTestResult -FileAcl $file -FolderAcl $AdminFolder -AdministratorSid $DefaultSids
        $test.Result | Should -BeFalse
        $test.Warnings | Should -Be "$Person owns 'C:\Policies\Rules.xml'."
    }
}

Describe 'Test-DcAdminOnlyPath with real files (Windows-only, elevated)' -Skip:(-not $Elevated) {
    BeforeEach {
        $script:Folder = InModuleScope DefenderDeviceControlUnmanaged { New-DcProtectedDirectory }
        $script:File = Join-Path $Folder 'Rules.xml'
        Set-Content -LiteralPath $File -Value 'x'
    }

    AfterEach {
        Remove-Item -LiteralPath $Folder -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'passes a file in a protected folder, and fails after Users get write access to the <target>' -ForEach @(
        @{ Target = 'file' }
        @{ Target = 'folder' }
    ) {
        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Path = $File } {
            param($Path)
            Test-DcAdminOnlyPath -Path $Path
        } | Should -BeTrue

        $changed = if ($Target -eq 'file') { $File } else { $Folder }
        $acl = Get-Acl -LiteralPath $changed
        $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                [System.Security.Principal.SecurityIdentifier]::new($Users), 'Modify', 'Allow'))
        Set-Acl -LiteralPath $changed -AclObject $acl

        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Path = $File } {
            param($Path)
            Test-DcAdminOnlyPath -Path $Path -WarningAction SilentlyContinue
        } | Should -BeFalse
    }

    It 'passes the files that New-DefenderDcPolicy writes to a new folder under Program Files' {
        $output = Join-Path $env:ProgramFiles "DcPolicyTest-$([guid]::NewGuid())"
        try {
            $files = New-DefenderDcPolicy -Usb ReadOnly -OutputPath $output -Confirm:$false
            foreach ($policyFile in $files.GroupsXmlPath, $files.AuditRulesXmlPath, $files.EnforceRulesXmlPath) {
                InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Path = $policyFile } {
                    param($Path)
                    Test-DcAdminOnlyPath -Path $Path
                } | Should -BeTrue -Because $policyFile
            }
        } finally {
            Remove-Item -LiteralPath $output -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'throws when the access list cannot be read' {
        InModuleScope DefenderDeviceControlUnmanaged -Parameters @{ Path = (Join-Path $Folder 'missing.xml') } {
            param($Path)
            $missing = $Path
            { Test-DcAdminOnlyPath -Path $missing } | Should -Throw
        }
    }
}

Describe 'Get-DcAdministratorSid (Windows-only)' -Skip:(-not $OnWindows) {
    It 'returns Administrators, SYSTEM and the Windows Modules Installer' {
        $sids = InModuleScope DefenderDeviceControlUnmanaged { Get-DcAdministratorSid }
        foreach ($sid in $Administrators, $System, $TrustedInstaller) { $sids | Should -Contain $sid }
    }

    It 'does not add the current user, also in an elevated session' {
        $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        InModuleScope DefenderDeviceControlUnmanaged { Get-DcAdministratorSid } | Should -Not -Contain $user
    }
}

BeforeDiscovery {
    # The helper sets a Windows access list with Administrators as the owner,
    # so the test needs Windows and an elevated session.
    $script:CanRun = $false
    if ($env:OS -eq 'Windows_NT') {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
        $script:CanRun = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }
}

BeforeAll {
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\..\DefenderDeviceControlUnmanaged'
    Import-Module (Join-Path $ModuleRoot 'DefenderDeviceControlUnmanaged.psd1') -Force
}

AfterAll {
    Remove-Module DefenderDeviceControlUnmanaged -Force -ErrorAction SilentlyContinue
}

Describe 'New-DcProtectedDirectory (Windows-only, elevated)' {
    BeforeEach {
        $script:Created = @()
    }

    AfterEach {
        foreach ($path in $script:Created) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'creates a new directory with another name on each call' -Skip:(-not $script:CanRun) {
        $script:Created += InModuleScope DefenderDeviceControlUnmanaged { New-DcProtectedDirectory }
        $script:Created += InModuleScope DefenderDeviceControlUnmanaged { New-DcProtectedDirectory }

        $script:Created.Count | Should -Be 2
        $script:Created[0] | Should -Not -Be $script:Created[1]
        foreach ($path in $script:Created) {
            Test-Path -LiteralPath $path -PathType Container | Should -BeTrue
        }
    }

    It 'gives access to Administrators and SYSTEM only, for the directory and for a file in it' -Skip:(-not $script:CanRun) {
        $directory = InModuleScope DefenderDeviceControlUnmanaged { New-DcProtectedDirectory }
        $script:Created += $directory
        $file = Join-Path $directory 'file.txt'
        Set-Content -LiteralPath $file -Value 'x'

        $sidType = [System.Security.Principal.SecurityIdentifier]
        $directoryAcl = Get-Acl -LiteralPath $directory
        $directoryAcl.AreAccessRulesProtected | Should -BeTrue
        $directoryAcl.GetOwner($sidType).Value | Should -Be 'S-1-5-32-544'
        foreach ($acl in $directoryAcl, (Get-Acl -LiteralPath $file)) {
            $rules = $acl.GetAccessRules($true, $true, $sidType)
            $rules.IdentityReference.Value | Sort-Object | Should -Be @('S-1-5-18', 'S-1-5-32-544')
            $rules.FileSystemRights | Sort-Object -Unique | Should -Be 'FullControl'
        }
    }
}

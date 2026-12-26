#Requires -RunAsAdministrator
Import-Module (Join-Path $PSScriptRoot '..\DefenderDeviceControlUnmanaged.psd1') -Force

# Interactive: finds the one onboarding ZIP in Downloads, shows its path and
# SHA-256, and asks before it runs the package.
Invoke-DefenderDcOnboarding

# Unattended: use this call instead. Keep the ZIP in a folder that only
# administrators can write, and fill in the values you expect.
# $onboarding = @{
#     OnboardingScript = 'C:\Program Files\MdeOnboarding\WindowsDefenderATPOnboardingPackage.zip'
#     ExpectedSha256   = '<SHA-256 of the ZIP>'
#     ExpectedOrgId    = '<OrgId of your tenant>'
#     Confirm          = $false
# }
# Invoke-DefenderDcOnboarding @onboarding

Set-DefenderDcPolicy -Mode Audit
Test-DefenderDcPolicy -ExpectMode Audit

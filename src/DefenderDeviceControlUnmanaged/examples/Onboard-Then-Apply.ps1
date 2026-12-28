#Requires -RunAsAdministrator
Import-Module (Join-Path $PSScriptRoot '..\DefenderDeviceControlUnmanaged.psd1') -Force

# Interactive by default. For an unattended run, uncomment the entries and
# fill in the expected values. Keep the ZIP in an administrator-only folder.
$onboarding = @{
    # OnboardingScript = 'C:\Program Files\MdeOnboarding\WindowsDefenderATPOnboardingPackage.zip'
    # ExpectedSha256   = '<SHA-256 of the ZIP>'
    # ExpectedOrgId    = '<OrgId of your tenant>'
    # Confirm          = $false
}

$result = Invoke-DefenderDcOnboarding @onboarding | ForEach-Object {
    if ($_.PSObject.TypeNames -contains 'DefenderDeviceControlUnmanaged.OnboardingResult') {
        $_
    } else {
        $_ | Out-Host
    }
}
if ($null -eq $result -or $result.OnboardingState -ne 1 -or $result.Failures -ne 0) {
    throw 'Onboarding was not completed successfully. Policy was not applied.'
}

Set-DefenderDcPolicy -Mode Audit
Test-DefenderDcPolicy -ExpectMode Audit

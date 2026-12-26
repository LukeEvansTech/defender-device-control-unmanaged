function Get-DcRegistryManifest {
    [CmdletBinding()]
    [OutputType([pscustomobject[]], [System.Array])]
    param(
        [Parameter(Mandatory)]
        [string] $GroupsXmlPath,

        [Parameter(Mandatory)]
        [string] $RulesXmlPath
    )

    # IsPathRooted is platform-aware: on non-Windows it does not recognize Windows
    # drive-letter paths like 'C:\foo'. The regex keeps validation correct when the
    # Pester suite runs on macOS/Linux CI against Windows-style fixture paths.
    $absolutePattern = '^([A-Za-z]:\\|/)'
    if (-not ([System.IO.Path]::IsPathRooted($GroupsXmlPath) -or $GroupsXmlPath -match $absolutePattern)) {
        throw "Get-DcRegistryManifest: GroupsXmlPath must be an absolute path; got '$GroupsXmlPath'."
    }
    if (-not ([System.IO.Path]::IsPathRooted($RulesXmlPath) -or $RulesXmlPath -match $absolutePattern)) {
        throw "Get-DcRegistryManifest: RulesXmlPath must be an absolute path; got '$RulesXmlPath'."
    }

    # The class names a <PrimaryId> may have, as listed in
    # docs/docs/howto/extend-device-categories.md (Step 2).
    $knownClasses = @('RemovableMediaDevices', 'CdRomDevices', 'WpdDevices', 'PrinterDevices')

    # Collect the classes the groups use. A file that is missing or cannot be
    # parsed adds no class; Set-DefenderDcPolicy validates the file beforehand.
    $groupClasses = @()
    if ([System.IO.File]::Exists($GroupsXmlPath)) {
        $settings = New-Object System.Xml.XmlReaderSettings
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
        $settings.XmlResolver = $null
        try {
            # Get-Content decodes the file the same way as Test-DefenderDcPolicyXml.
            $text = Get-Content -LiteralPath $GroupsXmlPath -Raw -ErrorAction Stop
            $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($text), $settings)
            $doc = New-Object System.Xml.XmlDocument
            $doc.XmlResolver = $null
            $doc.Load($reader)
            $groupClasses = @(
                $doc.SelectNodes("//*[local-name()='PrimaryId']") |
                    ForEach-Object { $_.InnerText.Trim() } |
                    Where-Object { $_ -ne '' }
            )
        } catch {
            Write-Warning "Get-DcRegistryManifest: could not read the device classes from '$GroupsXmlPath'; only the default classes are secured. $($_.Exception.Message)"
        }
    }

    $unknownClasses = @($groupClasses | Where-Object { $_ -notin $knownClasses })
    if ($unknownClasses.Count -gt 0) {
        throw "Get-DcRegistryManifest: $GroupsXmlPath has an unknown PrimaryId '$($unknownClasses[0])'. Valid values: $($knownClasses -join ', ')."
    }

    # The defaults always stay, in their fixed order. Added names are taken from
    # $knownClasses, not from the file, because the value is '|'-separated.
    $securedClasses = @($script:DcSecuredClasses.Split('|'))
    $securedClasses += @($knownClasses | Where-Object { $_ -in $groupClasses -and $_ -notin $securedClasses })

    $writes = New-Object System.Collections.Generic.List[object]
    $writes.Add([pscustomobject]@{ Path = $script:DcRoot;      Name = 'DefaultEnforcement';          Type = 'DWord';  Value = 1 })
    $writes.Add([pscustomobject]@{ Path = $script:DcRoot;      Name = 'SecuredDevicesConfiguration'; Type = 'String'; Value = ($securedClasses -join '|') })
    $writes.Add([pscustomobject]@{ Path = $script:DcGroupsKey; Name = 'PolicyGroups';                Type = 'String'; Value = $GroupsXmlPath })
    $writes.Add([pscustomobject]@{ Path = $script:DcRulesKey;  Name = 'PolicyRules';                 Type = 'String'; Value = $RulesXmlPath })
    $writes.Add([pscustomobject]@{ Path = $script:DcFeatures;  Name = 'DeviceControlEnabled';        Type = 'DWord';  Value = 1 })
    ,$writes.ToArray()
}

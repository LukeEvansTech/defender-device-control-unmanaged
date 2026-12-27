function ConvertFrom-DcPolicyXml {
    [CmdletBinding()]
    [OutputType([System.Xml.XmlDocument], [System.Object[]])]
    param(
        [Parameter(Mandatory)]
        [string] $Text
    )

    $ErrorActionPreference = 'Stop'
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.CloseInput = $true
    $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($Text), $settings)
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.Load($reader)
        return ,$doc
    } finally {
        $reader.Dispose()
    }
}

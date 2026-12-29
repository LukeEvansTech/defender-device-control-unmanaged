function Read-DcPolicyXml {
    [CmdletBinding()]
    [OutputType([pscustomobject[]], [System.Xml.XmlDocument], [System.Object[]])]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [switch] $AsDocument
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Read-DcPolicyXml: file not found: $Path"
    }

    # Check the prefix and decode from one open file. Encoding.Default follows
    # the system code page on Windows PowerShell and UTF-8 on PowerShell 7.
    $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $stream = [System.IO.File]::OpenRead($file.FullName)
    try {
        if ($AsDocument -and $stream.ReadByte() -eq 0xEF -and $stream.ReadByte() -eq 0xBB -and $stream.ReadByte() -eq 0xBF) {
            throw "Read-DcPolicyXml: save the file as UTF-8 without a BOM."
        }
        $stream.Position = 0
        $textReader = [System.IO.StreamReader]::new($stream, [System.Text.Encoding]::Default, $true)
        try {
            $text = $textReader.ReadToEnd()
        } finally {
            $textReader.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
    if ([string]::IsNullOrWhiteSpace($text)) {
        throw "Read-DcPolicyXml: empty document: $Path"
    }
    if ($AsDocument -and $text.TrimStart() -match '^<\?xml') {
        throw "Read-DcPolicyXml: remove the xml declaration and start with the root element."
    }

    try {
        $doc = ConvertFrom-DcPolicyXml -Text $text -ErrorAction Stop
    } catch {
        throw "Read-DcPolicyXml: XML failed to parse: $Path. $($_.Exception.Message)"
    }

    $rootName = $doc.DocumentElement.LocalName

    if ($rootName -eq 'Groups') {
        $kind = 'Group'
        $nodes = @($doc.DocumentElement.SelectNodes('Group'))
    } elseif ($rootName -eq 'PolicyRules') {
        $kind = 'Rule'
        $nodes = @($doc.DocumentElement.SelectNodes('PolicyRule'))
    } else {
        throw "Read-DcPolicyXml: $Path does not contain <Groups> or <PolicyRules> as the document element."
    }

    if ($AsDocument -and $nodes.Count -eq 0) {
        if ($kind -eq 'Rule') { throw "Read-DcPolicyXml: zero PolicyRule records in $Path." }
        throw "Read-DcPolicyXml: no $kind records in $Path."
    }

    foreach ($n in $nodes) {
        $idAttr = $n.Attributes['Id']
        if ($null -eq $idAttr -or [string]::IsNullOrWhiteSpace($idAttr.Value)) {
            throw "Read-DcPolicyXml: $Path contains a <$($n.LocalName)> element with no Id attribute."
        }
        $entryTypes = @()
        if ($kind -eq 'Rule') {
            $entries = @($n.SelectNodes('Entry'))
            if ($entries.Count -lt 1) {
                throw "Read-DcPolicyXml: $Path PolicyRule $($idAttr.Value) has no <Entry> elements."
            }
            # WindowsDefender.admx Rules schema: <Type> is a child element of <Entry>,
            # not an attribute. SelectSingleNode keeps this strict-mode safe when the
            # element is absent (older/hand-edited XMLs).
            $entryTypes = @(
                foreach ($e in $entries) {
                    $typeNode = $e.SelectSingleNode('Type')
                    if ($null -ne $typeNode) { $typeNode.InnerText }
                }
            )
        }
        if ($AsDocument) { continue }
        [pscustomobject]@{
            Kind       = $kind
            Id         = $idAttr.Value
            EntryTypes = $entryTypes
            RawXml     = $n.OuterXml
        }
    }
    if ($AsDocument) { return ,$doc }
}

param([switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$hostName = 'com.keestone.browser'
$manifestPath = Join-Path $PSScriptRoot "$hostName.json"
$hostPath = Join-Path $PSScriptRoot 'keestone-browser-host.exe'
$keys = @('Google\Chrome', 'Chromium')
$registry = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', 'Registry32')
try {
    if (-not $Uninstall) {
        if (-not (Test-Path -LiteralPath $hostPath -PathType Leaf)) {
            throw "Native host executable is missing: $hostPath"
        }
        $extensionId = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'extension-id.txt') -Raw).Trim()
        if ($extensionId -cnotmatch '^[a-p]{32}$') {
            throw 'Invalid KeeStone extension ID.'
        }
        $manifest = [ordered]@{
            name = $hostName
            description = 'KeeStone desktop browser connection'
            path = $hostPath
            type = 'stdio'
            allowed_origins = @("chrome-extension://$extensionId/")
        }
        [System.IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json))
    }
    foreach ($browser in $keys) {
        $keyName = "Software\$browser\NativeMessagingHosts\$hostName"
        if ($Uninstall) {
            $key = $registry.OpenSubKey($keyName, $true)
            if ($null -ne $key) {
                try {
                    if ($key.GetValue('') -eq $manifestPath) {
                        $key.DeleteValue('', $false)
                    }
                } finally {
                    $key.Dispose()
                }
            }
        } else {
            $key = $registry.CreateSubKey($keyName)
            try {
                $key.SetValue('', $manifestPath, [Microsoft.Win32.RegistryValueKind]::String)
            } finally {
                $key.Dispose()
            }
        }
    }
    if ($Uninstall -and (Test-Path -LiteralPath $manifestPath)) {
        Remove-Item -LiteralPath $manifestPath
    }
} finally {
    $registry.Dispose()
}

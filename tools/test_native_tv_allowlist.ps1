# No browser/window is created: exercise the compiled helper's URI predicate through reflection.
$ErrorActionPreference = 'Stop'
$tvWorkspace = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$tvFolder = Join-Path $tvWorkspace 'desktop_app/native-tv'
[void][Reflection.Assembly]::LoadFrom((Join-Path $tvFolder 'Microsoft.Web.WebView2.Core.dll'))
$tvAssembly = [Reflection.Assembly]::LoadFrom((Join-Path $tvFolder 'CineVaultTvHost.exe'))
$tvType = $tvAssembly.GetType('CineVaultTvHost', $true)
$tvSubject = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($tvType)
$tvFlags = [Reflection.BindingFlags]'Instance,NonPublic'
$tvAllowed = $tvType.GetMethod('Allowed', $tvFlags)
$tvManifest = Get-Content -LiteralPath (Join-Path $tvFolder 'channels.json') -Raw | ConvertFrom-Json

function Set-TvHosts($tvChannel) {
    $tvHosts = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $tvExact = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($tvHostName in $tvChannel.hosts) { [void]$tvHosts.Add($tvHostName) }
    foreach ($tvHostName in $tvChannel.exactHosts) { [void]$tvExact.Add($tvHostName) }
    $tvType.GetField('navigationHosts', $tvFlags).SetValue($tvSubject, $tvHosts)
    $tvType.GetField('navigationExactHosts', $tvFlags).SetValue($tvSubject, $tvExact)
}
$tvCases = @(
    @('noovo', 'https://www.crave.ca/fr/noovo', $true),
    @('noovo', 'https://CRAVE.CA/fr/noovo', $true),
    @('noovo', 'https://account.bellmedia.ca/', $true),
    @('noovo', 'https://account.bond.entpay.bellmedia.ca/sso', $true),
    @('noovo', 'https://evil.account.bellmedia.ca/', $false),
    @('noovo', 'https://account.bellmedia.ca.evil.invalid/', $false),
    @('noovo', 'https://evilcrave.ca/', $false),
    @('noovo', 'https://crave.ca.evil.invalid/', $false),
    @('noovo', 'https://person@crave.ca/', $false),
    @('noovo', 'http://crave.ca/', $false),
    @('noovo', 'javascript:alert(1)', $false),
    @('noovo', 'file:///C:/Windows/win.ini', $false),
    @('noovo', 'about:blank', $true),
    @('noovo', 'about:blank#unapproved', $false),
    @('cbc-montreal', 'https://login.cbc.radio-canada.ca/', $true),
    @('cbc-montreal', 'https://rcmnb2cprod.b2clogin.com/', $true),
    @('cbc-montreal', 'https://rcmnb2caq.b2clogin.com/', $false),
    @('cbc-montreal', 'https://evil.rcmnb2cprod.b2clogin.com/', $false),
    @('cbc-montreal', 'https://account.bellmedia.ca/', $false)
)
$tvResults = @()
foreach ($tvCase in $tvCases) {
    Set-TvHosts $tvManifest.($tvCase[0])
    $tvActual = [bool]$tvAllowed.Invoke($tvSubject, @([string]$tvCase[1]))
    if ($tvActual -ne [bool]$tvCase[2]) { throw ('Unexpected URI decision: ' + $tvCase[1]) }
    $tvResults += @{ channel = $tvCase[0]; uri = $tvCase[1]; allowed = $tvActual }
}
$tvReport = @{ ok = $true; checkedAt = [DateTime]::UtcNow.ToString('o'); cases = $tvResults; windowCreated = $false }
$tvReport | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $tvWorkspace 'logs/native_tv_allowlist_20261015.json') -Encoding UTF8
Write-Output ('Compiled URI predicate: ' + $tvCases.Count + ' cases passed, no GUI.')

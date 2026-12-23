param([switch]$SkipBuild, [switch]$Stage)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$appRoot = Join-Path $projectRoot 'server_console'
$versionLine = Select-String -LiteralPath (Join-Path $appRoot 'pubspec.yaml') -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)'
if (-not $versionLine) { throw 'Version de la console introuvable.' }
$version = $versionLine.Matches[0].Groups[1].Value
if (-not $SkipBuild) {
    Push-Location -LiteralPath $appRoot
    try {
        & flutter build windows --release
        if ($LASTEXITCODE -ne 0) { throw 'La compilation Flutter a échoué.' }
    } finally { Pop-Location }
}
$release = Join-Path $appRoot 'build\windows\x64\runner\Release'
$bundleName = if ($Stage) { "CineVault-Serveur-$version" } else { 'CineVault-Serveur' }
$destination = Join-Path $projectRoot ('dist\serveur\' + $bundleName)
New-Item -ItemType Directory -Path $destination -Force | Out-Null
Copy-Item -Path (Join-Path $release '*') -Destination $destination -Recurse -Force
$workspacePython = Join-Path $projectRoot '.venv\Scripts\python.exe'
$pythonCommand = if (Test-Path -LiteralPath $workspacePython -PathType Leaf) { $workspacePython } else { (Get-Command python -ErrorAction Stop).Source }
$configuration = @{ root = $projectRoot; python = $pythonCommand; port = 5174; autoStart = $true; closeToTray = $true } | ConvertTo-Json
[IO.File]::WriteAllText((Join-Path $destination 'server-config.json'), $configuration, [Text.UTF8Encoding]::new($false))
Copy-Item -LiteralPath (Join-Path $appRoot 'LIRE-MOI.md') -Destination $destination -Force
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'server_process_control.py') -Destination $destination -Force
$zip = Join-Path $projectRoot "dist\serveur\CineVault-Serveur-$version.zip"
Compress-Archive -Path (Join-Path $destination '*') -DestinationPath $zip -CompressionLevel Optimal -Force
$executable = Join-Path $destination 'CineVault-Serveur.exe'
Get-FileHash -LiteralPath $executable,$zip -Algorithm SHA256 | ForEach-Object {
    "$($_.Hash)  $([IO.Path]::GetFileName($_.Path))"
} | Set-Content -LiteralPath (Join-Path $projectRoot 'dist\serveur\SHA256.txt') -Encoding utf8
Write-Output $executable
Write-Output $zip

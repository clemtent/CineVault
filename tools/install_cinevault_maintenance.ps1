[CmdletBinding()]
param([switch]$Apply, [ValidateSet('InteractiveToken', 'S4U')][string]$LogonType = 'InteractiveToken', [switch]$OnlyCache)
$ErrorActionPreference = 'Stop'
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$runner = Join-Path $PSScriptRoot 'cinevault_maintenance.py'
$python = (Get-Command python -ErrorAction Stop).Source
$principalSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$created = [DateTime]::Now.ToString('s')
$xmlEscape = { param($value) [Security.SecurityElement]::Escape([string]$value) }
if ($Apply -and -not $OnlyCache) {
    # Q is a local fixed drive on this server. S4U cannot access mapped network drives.
    $backupDrive = [IO.DriveInfo]::new('Q:\')
    if (-not $backupDrive.IsReady -or $backupDrive.DriveType -ne [IO.DriveType]::Fixed) {
        throw 'Q: doit etre le lecteur local disponible valide pour cette installation.'
    }
    foreach ($privatePath in @('D:\CineVault\Sauvegardes', 'D:\CineVault\Archives projet')) {
        if (-not (Test-Path -LiteralPath $privatePath)) {
            New-Item -ItemType Directory -Path $privatePath | Out-Null
            & icacls.exe $privatePath '/inheritance:r' '/grant:r' "*${principalSid}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "Protection du dossier impossible : $privatePath" }
        }
        $privateEntry = Get-Item -LiteralPath $privatePath -Force
        if (-not $privateEntry.PSIsContainer -or ($privateEntry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Dossier d'archives invalide : $privatePath"
        }
    }
}
$definitions = @(
    @{ Name='CineVault - Sauvegarde hebdomadaire'; Mode='weekly'; Time='03:00:00'; Schedule='<ScheduleByWeek><DaysOfWeek><Sunday /></DaysOfWeek><WeeksInterval>1</WeeksInterval></ScheduleByWeek>' },
    @{ Name='CineVault - Tri mensuel'; Mode='monthly'; Time='04:00:00'; Schedule='<ScheduleByMonth><DaysOfMonth><Day>1</Day></DaysOfMonth><Months><January /><February /><March /><April /><May /><June /><July /><August /><September /><October /><November /><December /></Months></ScheduleByMonth>' },
    @{ Name='CineVault - Cache vidéo temporaire'; Mode='hls'; Time='Toutes les 2 h'; Schedule=$null }
)
if ($OnlyCache) { $definitions = @($definitions | Where-Object { $_.Mode -eq 'hls' }) }
foreach ($definition in $definitions) {
    $arguments = '-X utf8 "' + $runner + '" ' + $definition.Mode + ' --apply'
    $start = [DateTime]::Today.AddDays(1).ToString('yyyy-MM-dd') + 'T' + $definition.Time
    $triggerXml = '<CalendarTrigger><StartBoundary>' + $start + '</StartBoundary><Enabled>true</Enabled>' + $definition.Schedule + '</CalendarTrigger>'
    $executionLimit = 'PT8H'
    $description = 'Sauvegarde SQLite verifiee et maintenance prudente du projet. Aucun redemarrage du serveur.'
    if ($definition.Mode -eq 'hls') {
        $start = [DateTime]::Now.AddMinutes(15).ToString('s')
        $triggerXml = '<TimeTrigger><Repetition><Interval>PT2H</Interval><StopAtDurationEnd>false</StopAtDurationEnd></Repetition><StartBoundary>' + $start + '</StartBoundary><Enabled>true</Enabled></TimeTrigger>'
        $executionLimit = 'PT30M'
        $description = 'Retire uniquement les segments video recreables non relus depuis six heures. Fichiers recents, ouverts, bases et medias conserves. Aucun redemarrage du serveur.'
    }
    $taskXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
 <RegistrationInfo><Date>$created</Date><Author>CineVault</Author><Description>$description</Description></RegistrationInfo>
 <Triggers>$triggerXml</Triggers>
 <Principals><Principal id="Owner"><UserId>$principalSid</UserId><LogonType>$LogonType</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
 <Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><AllowHardTerminate>false</AllowHardTerminate><StartWhenAvailable>true</StartWhenAvailable><RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable><IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings><AllowStartOnDemand>true</AllowStartOnDemand><Enabled>true</Enabled><Hidden>true</Hidden><RunOnlyIfIdle>false</RunOnlyIfIdle><WakeToRun>false</WakeToRun><ExecutionTimeLimit>$executionLimit</ExecutionTimeLimit><Priority>7</Priority><RestartOnFailure><Interval>PT30M</Interval><Count>2</Count></RestartOnFailure></Settings>
 <Actions Context="Owner"><Exec><Command>$(& $xmlEscape $python)</Command><Arguments>$(& $xmlEscape $arguments)</Arguments><WorkingDirectory>$(& $xmlEscape $projectRoot)</WorkingDirectory></Exec></Actions>
</Task>
"@
    # Validate XML even in simulation, without creating a task or a remote file.
    $parsed = [xml]$taskXml
    if (-not $Apply) {
        [PSCustomObject]@{Task=$definition.Name; Mode=$definition.Mode; Time=$definition.Time; Account=$principalSid; Applied=$false}
        continue
    }
    $requiredTools = @($runner, (Join-Path $PSScriptRoot 'cinevault_hls_cleanup.py'),
        (Join-Path $PSScriptRoot 'cinevault_migrate_video_cache.py'), (Join-Path $projectRoot 'app/core/video_cache.py'))
    if (-not $OnlyCache) { $requiredTools += @((Join-Path $PSScriptRoot 'cinevault_backup.py'), (Join-Path $PSScriptRoot 'cinevault_cleanup.py')) }
    foreach ($required in $requiredTools) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Outil absent : $required" }
    }
    $existing = Get-ScheduledTask -TaskPath '\' -TaskName $definition.Name -ErrorAction SilentlyContinue
    if ($existing) {
        $existingXml = [xml](Export-ScheduledTask -TaskPath '\' -TaskName $definition.Name)
        if ($existingXml.Task.RegistrationInfo.Author -ne 'CineVault' -or
            $existingXml.Task.Actions.Exec.Arguments -notlike ('*' + $runner + '*')) {
            throw "Une autre tache utilise ce nom, aucun remplacement : $($definition.Name)"
        }
    }
    Register-ScheduledTask -TaskPath '\' -TaskName $definition.Name -Xml $taskXml -Force -ErrorAction Stop | Out-Null
    $info = Get-ScheduledTaskInfo -TaskPath '\' -TaskName $definition.Name -ErrorAction Stop
    [PSCustomObject]@{Task=$definition.Name; Mode=$definition.Mode; NextRun=$info.NextRunTime; Applied=$true}
}

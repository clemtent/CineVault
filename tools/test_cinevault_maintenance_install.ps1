$ErrorActionPreference = 'Stop'
$installer = Join-Path $PSScriptRoot 'install_cinevault_maintenance.ps1'
# Sans -Apply, aucun appel au planificateur ni ecriture sur Q:.
$all = @(. $installer)
if ($all.Count -ne 3) { throw 'Trois definitions attendues.' }
if ($all[0].Task -ne 'CineVault - Sauvegarde hebdomadaire' -or $all[0].Mode -ne 'weekly' -or $all[0].Time -ne '03:00:00') { throw 'Sauvegarde hebdomadaire modifiee.' }
if ($all[1].Task -ne 'CineVault - Tri mensuel' -or $all[1].Mode -ne 'monthly' -or $all[1].Time -ne '04:00:00') { throw 'Tri mensuel modifie.' }
if ($all | Where-Object { $_.Applied }) { throw 'Une simulation a applique une tache.' }
$cache = @(. $installer -OnlyCache)
if ($cache.Count -ne 1 -or $cache[0].Mode -ne 'hls' -or $cache[0].Task -ne 'CineVault - Cache vidéo temporaire') { throw 'OnlyCache doit ignorer les deux taches existantes.' }
$xml = [xml]$taskXml
$task = $xml.Task
if ($task.Triggers.TimeTrigger.Repetition.Interval -ne 'PT2H') { throw 'Repetition de deux heures absente.' }
if ($task.Triggers.TimeTrigger.Repetition.StopAtDurationEnd -ne 'false') { throw 'La repetition ne doit pas interrompre le nettoyage.' }
if ([DateTime]$task.Triggers.TimeTrigger.StartBoundary -lt [DateTime]::Now.AddMinutes(10)) { throw 'Premier depart differe absent.' }
if ($task.Principals.Principal.LogonType -ne 'InteractiveToken') { throw 'Principal interactif attendu.' }
if ($task.Settings.MultipleInstancesPolicy -ne 'IgnoreNew' -or $task.Settings.WakeToRun -ne 'false' -or $task.Settings.StartWhenAvailable -ne 'true') { throw 'Protections du declenchement perdues.' }
if ($task.Settings.AllowHardTerminate -ne 'false' -or $task.Settings.ExecutionTimeLimit -ne 'PT30M') { throw 'Duree/protection de terminaison incorrecte.' }
if ($task.Actions.Exec.Arguments -notmatch ' hls --apply$') { throw 'Mauvais outil de nettoyage.' }
if ($task.Actions.Exec.WorkingDirectory -ne $projectRoot) { throw 'Mauvaise racine de travail.' }
[PSCustomObject]@{ Ok=$true; Definitions=3; OnlyCache=1; Interval='PT2H'; NativeTasksChanged=0; WakeToRun=$false }

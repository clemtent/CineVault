; Installeur CinéVault Serveur (paquet autonome : console + serveur + Python + ffmpeg).
; VERSION PUBLIQUE (celle qu'on distribue, par défaut) : sans clés perso.
; 1) .venv\Scripts\python.exe tools\build_server_standalone.py --public
; 2) "%LOCALAPPDATA%\Programs\Inno Setup 6\ISCC.exe" tools\installer\CineVault-Serveur.iss
;    → dist\serveur\CineVault-Serveur-Setup-<version>.exe
; Version perso (paquet « Autonome », avec tes clés : à NE PAS distribuer) :
;    build_server_standalone.py sans --public, puis ISCC /DEdition=Autonome …
;    → dist\serveur\CineVault-Serveur-Setup-Perso-<version>.exe
; Autre version : ISCC /DAppVersion=1.12.0 …
; Signature du code (certificat requis) : ajouter dans [Setup] « SignTool=cinevault » et
; lancer ISCC /Scinevault="signtool.exe sign /fd sha256 /tr <horodatage> /td sha256 $f" …
;
; Installation PAR UTILISATEUR (pas de droits admin) dans %LOCALAPPDATA%\Programs : le serveur
; écrit ses bases dans server\cache, qui doit rester modifiable. Ces données ne sont jamais
; supprimées par la désinstallation (fichiers créés après l'installation).

#ifndef AppVersion
  #define AppVersion "1.11.0"
#endif
#ifndef Edition
  #define Edition "Public"
#endif
; Chemins relatifs à la racine du projet (SourceDir) : avec « tools\installer\..\..\ » devant,
; les fichiers Python les plus profonds dépassaient la limite Windows de 260 caractères.
#define Source "dist\serveur\CineVault-Serveur-" + Edition + "-" + AppVersion
#if Edition == "Public"
  #define SetupName "CineVault-Serveur-Setup-" + AppVersion
#else
  #define SetupName "CineVault-Serveur-Setup-Perso-" + AppVersion
#endif

[Setup]
SourceDir=..\..
AppId={{6C1B7E0A-3F7B-4C55-9A0E-5C1E7A0B5E21}
AppName=CinéVault Serveur
AppVersion={#AppVersion}
AppPublisher=CinéVault
DefaultDirName={localappdata}\Programs\CineVault Serveur
DefaultGroupName=CinéVault Serveur
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=dist\serveur
OutputBaseFilename={#SetupName}
SetupIconFile=server_console\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\CineVault-Serveur.exe
InfoBeforeFile={#Source}\LICENCES-TIERS.txt
Compression=lzma2/ultra64
SolidCompression=yes
LZMANumBlockThreads=4
; ISCC est 32 bits : la compression ultra d'~800 Mo manque de mémoire dans son processus.
; islzma64.exe compresse à côté, en 64 bits.
LZMAUseSeparateProcess=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "fr"; MessagesFile: "compiler:Languages\French.isl"

[Tasks]
Name: "desktopicon"; Description: "Créer un raccourci sur le Bureau"; GroupDescription: "Raccourcis :"
Name: "startup"; Description: "Démarrer CinéVault Serveur avec Windows"; GroupDescription: "Démarrage :"

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs; \
  Excludes: "server\cache\*,server\logs\*,*\__pycache__\*"

[Dirs]
Name: "{app}\server\cache"
Name: "{app}\server\logs"
Name: "{app}\server\media"

[Icons]
Name: "{group}\CinéVault Serveur"; Filename: "{app}\CineVault-Serveur.exe"
Name: "{group}\Licences des composants"; Filename: "{app}\LICENCES-TIERS.txt"
Name: "{group}\Désinstaller CinéVault Serveur"; Filename: "{uninstallexe}"
Name: "{userdesktop}\CinéVault Serveur"; Filename: "{app}\CineVault-Serveur.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; \
  ValueName: "CineVaultServer"; ValueData: """{app}\CineVault-Serveur.exe"" --startup"; \
  Flags: uninsdeletevalue; Tasks: startup

[Run]
Filename: "{app}\CineVault-Serveur.exe"; Description: "Lancer CinéVault Serveur"; \
  Flags: nowait postinstall skipifsilent

[UninstallRun]
; Arrête UNIQUEMENT les programmes de ce dossier (console, Python du serveur, ffmpeg) avant de
; retirer les fichiers — jamais une autre installation de CinéVault sur le même PC.
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; \
  Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""Get-CimInstance Win32_Process | Where-Object {{ $_.ExecutablePath -like '{app}\*' }} | ForEach-Object {{ Stop-Process -Id $_.ProcessId -Force }}"""; \
  Flags: runhidden; RunOnceId: "StopBundled"

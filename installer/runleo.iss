#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
[Setup]
AppId={{9E0C2B5E-6E0B-4C6C-9B5D-2D7D3B1C7A41}
AppName=RunLeo
AppVersion={#AppVersion}
AppPublisher=lnikitin
DefaultDirName={autopf}\RunLeo
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\dist
OutputBaseFilename=RunLeo-Setup
SetupIconFile=..\rust\windows\ui\icon.ico
UninstallDisplayIcon={app}\RunLeo.exe
Compression=lzma2
SolidCompression=yes
CloseApplications=force

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.Autostart=Start with Windows (for reminders set on other devices)
ru.Autostart=Запускать вместе с Windows (для напоминаний с других устройств)
en.OpenApp=Open RunLeo
ru.OpenApp=Открыть RunLeo

[Tasks]
Name: autostart; Description: "{cm:Autostart}"; Flags: unchecked

[InstallDelete]
; The files of the versions made with Flutter
Type: filesandordirs; Name: "{app}\data"
Type: files; Name: "{app}\*.dll"

[Files]
Source: "..\rust\target\release\RunLeo.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\RunLeo"; Filename: "{app}\RunLeo.exe"; AppUserModelID: "LNikitin.RunLeo"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "RunLeo"; ValueData: """{app}\RunLeo.exe"" --minimized"; Tasks: autostart; Flags: uninsdeletevalue

[Run]
Filename: "{app}\RunLeo.exe"; Description: "{cm:OpenApp}"; Flags: postinstall nowait skipifsilent

[UninstallRun]
; Quits, takes the planned reminders back and forgets the links runleo://. The tasks stay in %LOCALAPPDATA%\RunLeo.
Filename: "{app}\RunLeo.exe"; Parameters: "--uninstall"; RunOnceId: "forget"

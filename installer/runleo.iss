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
SetupIconFile=..\client\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\runleo.exe
Compression=lzma2
SolidCompression=yes
CloseApplications=force

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.Autostart=Start with Windows (needed for reminders)
ru.Autostart=Запускать вместе с Windows (нужно для напоминаний)
en.OpenApp=Open RunLeo
ru.OpenApp=Открыть RunLeo

[Tasks]
Name: autostart; Description: "{cm:Autostart}"

[Files]
Source: "..\client\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{autoprograms}\RunLeo"; Filename: "{app}\runleo.exe"; AppUserModelID: "LNikitin.RunLeo"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "RunLeo"; ValueData: """{app}\runleo.exe"" --minimized"; Tasks: autostart; Flags: uninsdeletevalue

[Run]
Filename: "{app}\runleo.exe"; Description: "{cm:OpenApp}"; Flags: postinstall nowait skipifsilent

[UninstallRun]
Filename: "taskkill"; Parameters: "/f /im runleo.exe"; Flags: runhidden; RunOnceId: "stop"

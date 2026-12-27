#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
[Setup]
AppId={{9E0C2B5E-6E0B-4C6C-9B5D-2D7D3B1C7A41}
AppName=Asterleo
AppVersion={#AppVersion}
AppPublisher=lnikitin
DefaultDirName={autopf}\Asterleo
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\dist
OutputBaseFilename=Asterleo-Setup
SetupIconFile=..\rust\windows\ui\icon.ico
UninstallDisplayIcon={app}\Asterleo.exe
Compression=lzma2
SolidCompression=yes
CloseApplications=force

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.Autostart=Start with Windows (for reminders set on other devices)
ru.Autostart=Запускать вместе с Windows (для напоминаний с других устройств)
en.OpenApp=Open Asterleo
ru.OpenApp=Открыть Asterleo

[Tasks]
Name: autostart; Description: "{cm:Autostart}"; Flags: unchecked

[InstallDelete]
; The files of the versions made with Flutter
Type: filesandordirs; Name: "{app}\data"
Type: files; Name: "{app}\*.dll"

[Files]
Source: "..\rust\target\release\Asterleo.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Asterleo"; Filename: "{app}\Asterleo.exe"; AppUserModelID: "LNikitin.Asterleo"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "Asterleo"; ValueData: """{app}\Asterleo.exe"" --minimized"; Tasks: autostart; Flags: uninsdeletevalue

[Run]
Filename: "{app}\Asterleo.exe"; Description: "{cm:OpenApp}"; Flags: postinstall nowait skipifsilent
; An update that the program has started itself
Filename: "{app}\Asterleo.exe"; Flags: nowait; Check: OpensAfterwards

[UninstallRun]
; Quits, takes the planned reminders back and forgets the links asterleo://. The tasks stay in %LOCALAPPDATA%\Asterleo.
Filename: "{app}\Asterleo.exe"; Parameters: "--uninstall"; RunOnceId: "forget"

[Code]
function OpensAfterwards: Boolean;
begin
  Result := WizardSilent and (ExpandConstant('{param:open|no}') = 'yes');
end;

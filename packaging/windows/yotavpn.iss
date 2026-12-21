#ifndef AppVersion
  #error AppVersion must be supplied by the release build
#endif
#define Bundle "..\..\app\build\windows\x64\runner\Release"
[Setup]
AppId={{215FEF24-9743-4AAC-AABB-0282A18ACDB8}
AppName=YotaVPN
AppVersion={#AppVersion}
AppPublisher=YotaVPN
AppPublisherURL=https://github.com/assassins377/yotavpn
DefaultDirName={localappdata}\Programs\YotaVPN
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes
UninstallDisplayIcon={app}\yotavpn.exe
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
OutputDir=..\..\app\build\installer
OutputBaseFilename=yotavpn-{#AppVersion}-windows-x64-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
AppMutex=YotaVPN.Window.215FEF24
CloseApplications=no
RestartApplications=no
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{autoprograms}\YotaVPN"; Filename: "{app}\yotavpn.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\YotaVPN"; Filename: "{app}\yotavpn.exe"; WorkingDir: "{app}"; Tasks: desktopicon
[Run]
Filename: "{app}\yotavpn.exe"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,YotaVPN}"; Flags: nowait postinstall skipifsilent unchecked
[Code]
procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Value: String;
  Key: String;
begin
  if Step = usUninstall then begin
    Key := 'Software\Microsoft\Windows\CurrentVersion\Run';
    if RegQueryStringValue(HKCU, Key, 'YotaVPN', Value) then
      if CompareText(Value, '"' + ExpandConstant('{app}\yotavpn.exe') + '"') = 0 then
        RegDeleteValue(HKCU, Key, 'YotaVPN');
  end;
end;

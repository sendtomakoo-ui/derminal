#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef StagingDir
  #define StagingDir "..\..\releases\staging\package"
#endif
#ifnexist "..\..\apps\derminal\windows\runner\resources\app_icon.ico"
  #error DERMINAL app icon is missing: apps/derminal/windows/runner/resources/app_icon.ico
#endif

[Setup]
AppId={{DB929C95-43A3-4FC4-99C8-57181E2DF918}
AppName=DERMINAL
AppVersion={#AppVersion}
AppPublisher=DERMINAL
DefaultDirName={localappdata}\Programs\DERMINAL
DefaultGroupName=DERMINAL
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\releases
OutputBaseFilename=DERMINAL-Setup-Windows-x64
SetupIconFile=..\..\apps\derminal\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\derminal.exe
VersionInfoCompany=DERMINAL
VersionInfoDescription=DERMINAL Windows setup
VersionInfoProductName=DERMINAL
VersionInfoProductVersion={#AppVersion}
VersionInfoVersion={#AppVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked
Name: "starthost"; Description: "Start DERMINAL host at login"; Flags: unchecked

[Files]
Source: "{#StagingDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\DERMINAL"; Filename: "{app}\derminal.exe"
Name: "{autodesktop}\DERMINAL"; Filename: "{app}\derminal.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "DERMINAL Host"; ValueData: """{app}\host\derminal-host.exe"""; Flags: uninsdeletevalue; Tasks: starthost

[UninstallRun]
Filename: "{app}\host\derminal-host.exe"; Parameters: "--shutdown"; Flags: runhidden waituntilterminated skipifdoesntexist; RunOnceId: "ShutdownDerminalHost"

[Messages]
ConfirmUninstall=Are you sure you want to remove %1?%n%nDERMINAL user data, including paired devices and metadata, will be retained.

[Code]
procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpFinished then
    WizardForm.FinishedLabel.Caption :=
      'DERMINAL has been installed. Uninstalling it will retain user data, including paired devices and metadata, in ' +
      ExpandConstant('{localappdata}\DERMINAL') + '.';
end;

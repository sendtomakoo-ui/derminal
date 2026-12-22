#ifndef AppVersion
  #define AppVersion "1.2.3"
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
Name: "starthost"; Description: "Start the DERMINAL host when I sign in"; Flags: unchecked

[Files]
Source: "{#StagingDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\DERMINAL"; Filename: "{app}\derminal.exe"
Name: "{autodesktop}\DERMINAL"; Filename: "{app}\derminal.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "DERMINAL Host"; ValueData: """{app}\host\derminal-host.exe"""; Tasks: starthost
; The app can enable startup later, even if the installer task was skipped.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "DERMINAL Host"; Flags: uninsdeletevalue dontcreatekey

[UninstallRun]
Filename: "{app}\host\derminal-host.exe"; Parameters: "--shutdown"; Flags: runhidden waituntilterminated skipifdoesntexist; RunOnceId: "ShutdownDerminalHost"

[Messages]
ConfirmUninstall=Remove %1?%n%nUninstalling does not delete your DERMINAL data, including device pairings and metadata.

[Code]
function InitializeUninstall: Boolean;
begin
  Result := True;
  if UninstallSilent then Exit;
  if CheckForMutexes('Local\DERMINAL-Host') then
    Result := MsgBox('The DERMINAL host is running. Uninstalling will end all live Claude sessions.' + #13#10#13#10 +
      'Continue uninstalling DERMINAL?',
      mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = wpFinished then
    WizardForm.FinishedLabel.Caption :=
      'Setup is complete. If you uninstall DERMINAL, your data stays in ' +
      ExpandConstant('{localappdata}\DERMINAL') + '. This includes device pairings and metadata.';
end;

#ifndef AppVersion
  #error AppVersion must be supplied by package.ps1
#endif

[Setup]
AppId={{0C2A6765-6935-41D4-AC92-E9122A05BF3B}
AppName=BK Translate
AppVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\BK Translate
DefaultGroupName=BK Translate
PrivilegesRequired=lowest
DisableProgramGroupPage=yes
AppMutex=Local\bktranslation
UninstallDisplayIcon={app}\bktranslation.exe
OutputDir=dist
OutputBaseFilename=BK-Translate-Windows-Setup
SetupIconFile=app.ico
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Files]
Source: "dist\bktranslation.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "dist\README.txt"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\BK Translate"; Filename: "{app}\bktranslation.exe"; WorkingDir: "{app}"

[Code]
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  RunKey, Command, InstalledCommand: string;
begin
  if CurUninstallStep <> usPostUninstall then
    Exit;

  RunKey := 'Software\Microsoft\Windows\CurrentVersion\Run';
  InstalledCommand := '"' + ExpandConstant('{app}\bktranslation.exe') + '" --background';
  if RegQueryStringValue(HKCU, RunKey, 'bktranslation', Command) then
    if CompareText(Command, InstalledCommand) = 0 then
      if not RegDeleteValue(HKCU, RunKey, 'bktranslation') then
        Log('Could not remove the installed BK Translate startup entry.');
end;

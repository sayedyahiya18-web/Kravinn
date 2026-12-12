; Inno Setup script for the Kravinn desktop app.
;
; Produces a single kravinn-setup-<version>.exe. Somebody downloads one file,
; runs it, and Kravinn is installed with a Start Menu entry and a working
; uninstaller — rather than being handed a zip and told to keep the folder
; intact and not to run the exe on its own.
;
; AppVersion and the source folder are passed in by the packaging script, so
; there is no version number written twice.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif

#ifndef OutputDir
  #define OutputDir "..\..\desktop_website\public\downloads"
#endif

[Setup]
AppId={{8F3A5C21-6D74-4E0B-9C58-1B2E7A9D4F60}
AppName=Kravinn
AppVersion={#AppVersion}
AppVerName=Kravinn {#AppVersion}
AppPublisher=Kravinn
DefaultDirName={autopf}\Kravinn
DefaultGroupName=Kravinn
DisableProgramGroupPage=yes
; Per-user by default, so no administrator prompt is needed just to try it.
; Somebody who runs it as admin gets a machine-wide install instead.
PrivilegesRequiredOverridesAllowed=dialog
PrivilegesRequired=lowest
OutputDir={#OutputDir}
OutputBaseFilename=kravinn-setup-{#AppVersion}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; The desktop app is 64-bit only.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayName=Kravinn
UninstallDisplayIcon={app}\Kravinn.exe
; The setup exe itself, as it appears in the Downloads folder.
SetupIconFile=kravinn.ico
; Shown before anything is installed, because a security tool that reads your
; project folder should say so before it is on the machine.
InfoBeforeFile=before-install.txt

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"

[Files]
; The whole build output. A Flutter Windows app needs its DLLs and its data
; directory beside the exe and will not start without them, which is exactly
; the mistake this installer exists to make impossible.
; The Store package is written into this same folder by msix:create and is a
; complete second copy of the app, so it is excluded rather than shipped
; inside the installer.
Source: "{#SourceDir}\*"; DestDir: "{app}"; Excludes: "*.msix"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Kravinn"; Filename: "{app}\Kravinn.exe"
Name: "{group}\Uninstall Kravinn"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Kravinn"; Filename: "{app}\Kravinn.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\Kravinn.exe"; Description: "Open Kravinn now"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Nothing of the user's is removed: the certificate, the approved device list
; and the open-project record live in %APPDATA%\.kravinn, and a reinstall
; should find them. Only what the installer itself created goes.
Type: dirifempty; Name: "{app}"

[Code]
// Refuses to install over a running copy. Overwriting the exe of a running
// process fails halfway and leaves a broken install, so it is worth one clear
// message instead.
function InitializeSetup(): Boolean;
var
  ResultCode: Integer;
begin
  Result := True;
  if Exec('cmd.exe', '/C tasklist /FI "IMAGENAME eq Kravinn.exe" | find /I "Kravinn.exe"',
          '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
  begin
    if ResultCode = 0 then
    begin
      MsgBox('Kravinn is already running.' + #13#10#13#10 +
             'Close it and run this installer again.',
             mbError, MB_OK);
      Result := False;
    end;
  end;
end;

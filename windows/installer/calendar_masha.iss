; Inno Setup script for the Windows installer. CI (builds.yml) calls it with
;   iscc /DAppVersion=1.0.0 /DSourceDir=<Release folder> /DOutDir=<where to write> /DRedist=<vc_redist.x64.exe next to this script, or nothing>
; Per-user install by default (no administrator rights); the user may choose "for all users" in the dialog.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef Redist
  #define Redist ""
#endif
#ifndef OutDir
  #define OutDir "."
#endif

[Setup]
; never change this GUID: Windows uses it to find the previous version and update it in place
AppId={{3F7A52C4-8D1E-4B6A-A0C9-5E2B7D4F9A63}
AppName=Masha's Calendar
AppVersion={#AppVersion}
DefaultDirName={autopf}\Masha's Calendar
DefaultGroupName=Masha's Calendar
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutDir}
OutputBaseFilename=CalendarMasha-windows-x64-setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\calendar_masha.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion
#if Redist != ""
Source: "{#Redist}"; DestDir: "{tmp}"; Flags: deleteafterinstall; Check: NeedsVcRedist
#endif

[Icons]
Name: "{autoprograms}\Masha's Calendar"; Filename: "{app}\calendar_masha.exe"
Name: "{autodesktop}\Masha's Calendar"; Filename: "{app}\calendar_masha.exe"; Tasks: desktopicon

[Run]
#if Redist != ""
Filename: "{tmp}\{#Redist}"; Parameters: "/install /quiet /norestart"; StatusMsg: "Installing the Visual C++ runtime..."; Check: NeedsVcRedist; Flags: waituntilterminated
#endif
Filename: "{app}\calendar_masha.exe"; Description: "Start Masha's Calendar"; Flags: nowait postinstall skipifsilent

[Code]
// Flutter's Windows runner needs the Visual C++ 2015-2022 runtime; most PCs have it, a fresh one may not.
function NeedsVcRedist: Boolean;
var
  Installed: Cardinal;
begin
  Result := not (RegQueryDWordValue(HKLM64, 'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64', 'Installed', Installed) and (Installed = 1));
end;

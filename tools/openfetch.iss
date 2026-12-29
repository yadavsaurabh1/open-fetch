;    OpenFetch
;    Copyright (C) 2026 Saurabh Kumar Yadav
;
;    This program is free software: you can redistribute it and/or modify
;    it under the terms of the GNU General Public License as published by
;    the Free Software Foundation, either version 3 of the License, or
;    (at your option) any later version.
;
;    This program is distributed in the hope that it will be useful,
;    but WITHOUT ANY WARRANTY; without even the implied warranty of
;    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;    GNU General Public License for more details.
;
;    You should have received a copy of the GNU General Public License
;    along with this program.  If not, see <https://www.gnu.org/licenses/>.
;
;    Adapted from OpenAir's installer script (same author, same license) on 29 Dec 2026:
;    OpenFetch has no background service, so those parts are gone, and it waits for the app to
;    save its list before it stops it.

; Inno Setup script for the Windows installer.
;   flutter build windows --release
;   iscc /DVersion=1.0.0 tools\openfetch.iss   ->  build\dist\OpenFetch-Setup.exe
#ifndef Version
  #define Version "1.0.0"
#endif
#define Bundle "..\build\windows\x64\runner\Release"

[Setup]
AppId={{B7A4D1E2-5C38-4F6A-9E21-3D0F8A6C47B9}
AppName=OpenFetch
AppVersion={#Version}
AppPublisher=OpenFetch
DefaultDirName={autopf}\OpenFetch
DefaultGroupName=OpenFetch
DisableProgramGroupPage=yes
; for this user only: an update from inside the app then needs no administrator
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\build\dist
OutputBaseFilename=OpenFetch-Setup
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\openfetch.exe
LicenseFile=..\LICENSE
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=no

[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\OpenFetch"; Filename: "{app}\openfetch.exe"
Name: "{autodesktop}\OpenFetch"; Filename: "{app}\openfetch.exe"; Tasks: desktopicon

[Tasks]
Name: desktopicon; Description: "Create a desktop shortcut"; Flags: unchecked

[Registry]
; OpenFetch adds itself to Run when "Start with the system" is on, and to these when it is made the
; app for magnet links. Uninstalling takes them out again.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "OpenFetch"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\OpenFetch.torrent"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\.torrent\OpenWithProgids"; ValueType: none; ValueName: "OpenFetch.torrent"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\openfetch.exe"; Description: "Open OpenFetch"; Flags: nowait postinstall skipifsilent
; an update from inside the app runs this silently with /relaunch=1 (window) or 2 (by the clock only)
Filename: "{app}\openfetch.exe"; Parameters: "{code:RelaunchArgs}"; Flags: nowait runasoriginaluser; Check: Relaunch

[Code]
function Relaunch: Boolean;
begin
  Result := ExpandConstant('{param:relaunch|0}') <> '0';
end;

function RelaunchArgs(Param: String): String;
begin
  if ExpandConstant('{param:relaunch|0}') = '2' then Result := '--hidden' else Result := '';
end;

function AppRunning(): Boolean;
var
  Locator, Wmi, Found: Variant;
begin
  Result := False;
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Wmi := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Wmi.ExecQuery('SELECT ProcessId FROM Win32_Process WHERE Name = ''openfetch.exe''');
    Result := Found.Count > 0;
  except
  end;
end;

function WaitForApp(Seconds: Integer): Boolean;
var
  I: Integer;
begin
  for I := 1 to Seconds * 4 do
  begin
    if not AppRunning() then
    begin
      Result := True;
      exit;
    end;
    Sleep(250);
  end;
  Result := not AppRunning();
end;

// An update from inside the app starts this and leaves by itself once its list is saved. Started by
// hand over a running copy, that copy is asked to close first and only stopped if it does not.
procedure StopApp();
var
  Code: Integer;
begin
  if WaitForApp(5) then exit;
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/im openfetch.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  if WaitForApp(10) then exit;
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/f /im openfetch.exe', '', SW_HIDE, ewWaitUntilTerminated, Code);
  WaitForApp(5);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  StopApp();
  if AppRunning() then
    Result := 'OpenFetch is still running. Quit it, then run Setup again.';
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
  StopApp();
end;

// The magnet entry only goes when it still points at this copy.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
begin
  if CurUninstallStep <> usPostUninstall then exit;
  if RegQueryStringValue(HKCU, 'Software\Classes\magnet\shell\open\command', '', Command) then
    if Pos(Lowercase(ExpandConstant('{app}')), Lowercase(Command)) > 0 then
      RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\magnet');
end;

// Shared by the IDE (including portable mode) and Packman.
unit WindowsRequirements;

interface

function IsSupportedWindows(MajorVersion: Integer): Boolean;
procedure RequireSupportedWindows(const AppName: string);

implementation

uses
  Winapi.Windows, System.SysUtils;

function IsSupportedWindows(MajorVersion: Integer): Boolean;
begin
  // Windows 10 and 11 both report major version 10.
  Result := MajorVersion >= 10;
end;

procedure RequireSupportedWindows(const AppName: string);
begin
  if IsSupportedWindows(TOSVersion.Major) then
    Exit;
  MessageBox(0, PChar(AppName + ' requires Windows 10 or later.'),
    PChar(AppName), MB_OK or MB_ICONERROR);
  Halt(ERROR_OLD_WIN_VERSION);
end;

end.

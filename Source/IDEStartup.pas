unit IDEStartup;

interface

uses
  System.Classes;

type
  TStartupOptions = record
    Portable: Boolean;
    ConfigDir: string;
    function IniPath(const Executable: string): string;
  end;

function ParseStartupArguments(const CommandLine: string; Files: TStrings = nil): TStartupOptions;

implementation

uses
  System.SysUtils, System.IOUtils, Winapi.Windows, Winapi.ShellAPI;

// Startup and file-open messages must agree about which arguments are files.
function ParseStartupArguments(const CommandLine: string; Files: TStrings): TStartupOptions;
var
  Args, Arg: PPWideChar;
  Count: Integer;
  Item: string;
begin
  Result := Default(TStartupOptions);
  Args := CommandLineToArgvW(PChar(CommandLine), Count);
  if Args = nil then
    Exit;
  try
    Arg := Args;
    Result.Portable := TPath.GetFileNameWithoutExtension(Arg^).EndsWith('portable', True);
    while Count > 1 do begin
      Inc(Arg);
      Dec(Count);
      Item := Arg^;
      if Item = '-c' then begin
        if Count > 1 then begin
          Inc(Arg);
          Dec(Count);
          Result.ConfigDir := Arg^;
        end;
      end else if SameText(Item, '-portable') or SameText(Item, '--portable') or
          SameText(Item, '/portable') then
        Result.Portable := True
      else if Assigned(Files) then
        Files.Add(Item);
    end;
  finally
    LocalFree(HLOCAL(Args));
  end;
end;

function TStartupOptions.IniPath(const Executable: string): string;
var
  Folder, Home: string;
begin
  Folder := ConfigDir;
  if (Folder = '') and not Portable then begin
    Home := TPath.GetHomePath;
    if Home <> '' then begin
      Folder := TPath.Combine(Home, 'Embarcadero\Dev-Cpp');
      if not ForceDirectories(Folder) then
        Folder := '';
    end;
  end;
  if Folder = '' then
    Folder := 'config';
  if not TPath.IsPathRooted(Folder) then
    Folder := TPath.Combine(ExtractFilePath(Executable), Folder);
  Folder := ExpandFileName(Folder);
  TDirectory.CreateDirectory(Folder);
  Result := TPath.Combine(Folder, ChangeFileExt(ExtractFileName(Executable), '.ini'));
end;

end.

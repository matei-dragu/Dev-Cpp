// Compiler discovery for Matei Dev-Cpp. Distributed under the GPL v2 or later.
// Keep probing independent of the IDE, compiler options, and settings storage.
unit CompilerDiscovery;

interface

uses
  System.Classes, System.SysUtils;

type
  TCompilerTarget = record
    Bin, Distribution, GCCVersion, Debugger, Profiler: string;
    Runtime, DefaultRuntime: string;
    NativeBits, Bits: Integer;
    function PrefersRuntime(ModernWindows: Boolean): Boolean;
  end;

function WindresTargetFlags(Bits: Integer): string;
procedure AddCompilerRoots(const Directory: string; Bins: TStrings);
function ProbeCompilers(const Bins: TArray<string>; Unavailable: TStrings;
  Cancelled: TFunc<Boolean> = nil): TArray<TCompilerTarget>;
procedure ReadCompilerDefaults(const Bin, Compiler, Flags: string; Includes, Defines: TStrings);

implementation

uses
  Winapi.Windows, System.IOUtils, System.StrUtils, Version;

type
  // A scratch directory and an isolated child environment per installation.
  TProbe = class
  private
    FBin, FWork, FEnvironment, FFailure: string;
    function Run(const ProgramName, Args: string; out Output: string): Boolean;
    function CheckTarget(var Target: TCompilerTarget): Boolean;
  public
    constructor Create(const Bin: string);
    destructor Destroy; override;
    function Targets(Unavailable: TStrings): TArray<TCompilerTarget>;
  end;

procedure AddCompilerRoots(const Directory: string; Bins: TStrings);

  // Only descend through distribution, optional version, runtime and host.
  // Never walk a drive, project directory or PATH recursively.
  procedure Visit(const Folder: string; Depth: Integer);
  var
    Bin, Child, Leaf: string;
  begin
    Bin := TPath.Combine(Folder, 'bin');
    if DirectoryExists(Bin) then begin
      Bins.Add(Bin);
      Exit;
    end;
    if Depth = 0 then
      Exit;
    for Child in TDirectory.GetDirectories(Folder) do begin
      Leaf := ExtractFileName(Child);
      if (Depth = 4) or SameText(Leaf, 'x86') or SameText(Leaf, 'x64') or
        SameText(Leaf, 'ucrt') or SameText(Leaf, 'msvcrt') or
        ((Depth = 3) and CharInSet(Leaf[1], ['0'..'9'])) then
        Visit(Child, Depth - 1);
    end;
  end;

var
  Root: string;
begin
  Root := ExcludeTrailingPathDelimiter(ExpandFileName(Directory));
  if not DirectoryExists(Root) then
    Exit;
  if SameText(ExtractFileName(Root), 'bin') then
    Bins.Add(Root)
  else if SameText(ExtractFileName(Root), 'toolchains') then
    Visit(Root, 4)
  else
    Visit(Root, 3);
end;

constructor TProbe.Create(const Bin: string);
var
  Work, Win: string;
begin
  inherited Create;
  FBin := Bin;
  Work := TPath.Combine(TPath.GetTempPath, TPath.GetRandomFileName);
  if not CreateDir(Work) then
    RaiseLastOSError;
  FWork := Work;
  Win := System.SysUtils.GetEnvironmentVariable('SystemRoot');
  // Older GDB launchers require both Windows home variables, even for --version.
  FEnvironment := 'APPDATA=' + Work + #0'ComSpec=' + Win + '\System32\cmd.exe'#0 +
    'HOME=' + Work + #0'HOMEDRIVE=' + ExtractFileDrive(Work) + #0 +
    'HOMEPATH=' + Copy(Work, Length(ExtractFileDrive(Work)) + 1, MaxInt) + #0 +
    'LC_ALL=C'#0'LOCALAPPDATA=' + Work + #0 +
    'PATH=' + Bin + ';' + Win + '\System32'#0 +
    'PYTHONDONTWRITEBYTECODE=1'#0'SystemRoot=' + Win + #0 +
    'TEMP=' + Work + #0'TMP=' + Work + #0'USERPROFILE=' + Work + #0'windir=' + Win + #0#0;
end;

destructor TProbe.Destroy;
begin
  if (FWork <> '') and DirectoryExists(FWork) then
    TDirectory.Delete(FWork, True);
  inherited;
end;

function TProbe.Run(const ProgramName, Args: string; out Output: string): Boolean;
var
  Start: TStartupInfo;
  Process: TProcessInformation;
  Security: TSecurityAttributes;
  Exe, Cmd, Log: string;
  Code: DWORD;
  Job: THandle;
begin
  Result := False;
  Output := '';
  FFailure := ProgramName + ' ' + Args;
  Exe := TPath.Combine(FBin, ProgramName);
  if not FileExists(Exe) then
    Exit;
  Cmd := '"' + Exe + '" ' + Args;
  Log := TPath.Combine(FWork, 'output.txt');
  Security := Default(TSecurityAttributes);
  Security.nLength := SizeOf(Security);
  Security.bInheritHandle := True;
  Start := Default(TStartupInfo);
  Start.cb := SizeOf(Start);
  Start.dwFlags := STARTF_USESTDHANDLES;
  // A file avoids deadlocks on verbose GCC output and keeps the wait bounded.
  Start.hStdOutput := CreateFile(PChar(Log), GENERIC_WRITE, FILE_SHARE_READ, @Security,
    CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, 0);
  if Start.hStdOutput = INVALID_HANDLE_VALUE then
    Exit;
  try
    Start.hStdError := Start.hStdOutput;
    Start.hStdInput := CreateFile('NUL', GENERIC_READ, FILE_SHARE_READ or FILE_SHARE_WRITE,
      @Security, OPEN_EXISTING, 0, 0);
    if Start.hStdInput = INVALID_HANDLE_VALUE then
      Exit;
    try
      if not CreateProcess(PChar(Exe), PChar(Cmd), nil, nil, True,
        CREATE_NO_WINDOW or CREATE_UNICODE_ENVIRONMENT or CREATE_SUSPENDED,
        PChar(FEnvironment), PChar(FWork), Start, Process) then begin
        FFailure := FFailure + ' (' + SysErrorMessage(GetLastError) + ')';
        Exit;
      end;
      Job := CreateJobObject(nil, nil);
      try
        // Stop child processes as well if a driver stalls.
        if (Job <> 0) and not AssignProcessToJobObject(Job, Process.hProcess) then begin
          CloseHandle(Job);
          Job := 0;
        end;
        ResumeThread(Process.hThread);
        if WaitForSingleObject(Process.hProcess, 15000) <> WAIT_OBJECT_0 then begin
          if Job <> 0 then
            TerminateJobObject(Job, 1)
          else
            TerminateProcess(Process.hProcess, 1);
          WaitForSingleObject(Process.hProcess, 1000);
          Exit;
        end;
        Result := GetExitCodeProcess(Process.hProcess, Code) and (Code = 0);
      finally
        if Job <> 0 then
          CloseHandle(Job);
        CloseHandle(Process.hThread);
        CloseHandle(Process.hProcess);
      end;
    finally
      CloseHandle(Start.hStdInput);
    end;
  finally
    CloseHandle(Start.hStdOutput);
  end;
  Output := Trim(TFile.ReadAllText(Log, TEncoding.ANSI));
  if not Result and (Output <> '') then
    FFailure := FFailure + sLineBreak + Copy(Output, 1, 300);
end;

function TCompilerTarget.PrefersRuntime(ModernWindows: Boolean): Boolean;
begin
  if ModernWindows then
    Result := (Runtime <> '') and SameText(Runtime, DefaultRuntime)
  else
    Result := SameText(Runtime, 'msvcrt');
end;

function DistributionName(const Bin: string; out Runtime, DefaultRuntime: string): string;
var
  Folder, Leaf, Marker: string;
begin
  Runtime := '';
  DefaultRuntime := '';
  Folder := ExtractFileDir(Bin);
  // Package identity comes from its installation root, never GCC's banner.
  for var I := 1 to 4 do begin
    Leaf := ExtractFileName(Folder);
    if SameText(Leaf, 'ucrt') or SameText(Leaf, 'msvcrt') then begin
      Runtime := UpperCase(Leaf);
      DefaultRuntime := 'ucrt';
      Marker := TPath.Combine(ExtractFileDir(Folder), 'default-runtime.txt');
      if FileExists(Marker) then
        DefaultRuntime := Trim(TFile.ReadAllText(Marker, TEncoding.ASCII));
    end;
    if SameText(Leaf, 'w64devkit') then Exit('w64devkit');
    if SameText(Leaf, 'winlibs') then Exit('WinLibs');
    if SameText(Leaf, 'mingw-builds') then Exit('MinGW-Builds');
    if SameText(Leaf, 'tdm-gcc') or SameText(Leaf, 'TDM-GCC-64') then Exit('TDM-GCC');
    Folder := ExtractFileDir(Folder);
  end;
  Result := ExtractFileName(ExtractFileDir(Bin));
end;

function WindresTargetFlags(Bits: Integer): string;
begin
  // TDM's windres cannot quote its inferred preprocessor path if the
  // installation contains spaces. Resolve GCC on the selected toolchain PATH.
  Result := ' --use-temp-file --preprocessor=gcc.exe --preprocessor-arg=-E' +
    ' --preprocessor-arg=-xc --preprocessor-arg=-DRC_INVOKED';
  case Bits of
    32: Result := Result + ' -F pe-i386 --preprocessor-arg=-m32';
    64: Result := Result + ' -F pe-x86-64 --preprocessor-arg=-m64';
  end;
end;

function TProbe.CheckTarget(var Target: TCompilerTarget): Boolean;
var
  Flag, Output, Link, Exe: string;
begin
  Result := False;
  Flag := '-m' + IntToStr(Target.Bits);
  // A driver may accept -m32 even without the required libraries. Check
  // C, C++, the resource format and the actual linker together, without
  // executing the program or relying on tools from another installation.
  Exe := 'check' + IntToStr(Target.Bits) + '.exe';
  Link := Flag + ' -static -g3 check.cpp check.o resource.o -o ' + Exe;
  if not Run(GCC_PROGRAM, Flag + ' -c check.c -o check.o', Output) or
     not Run(WINDRES_PROGRAM, WindresTargetFlags(Target.Bits) +
       ' -i check.rc -O coff -o resource.o', Output) then
    Exit;
  Target.Profiler := '';
  if Run(GPROF_PROGRAM, '--version', Output) and Run(GPP_PROGRAM, '-pg ' + Link, Output) then
    Target.Profiler := GPROF_PROGRAM
  else if not Run(GPP_PROGRAM, Link, Output) then
    Exit;
  if not FileExists(TPath.Combine(FWork, Exe)) then
    Exit;
  Target.Debugger := '';
  if (Target.Bits = 32) and Run(GDB32_PROGRAM, '-nx -batch --version', Output) then
    Target.Debugger := GDB32_PROGRAM
  else if Run(GDB_PROGRAM, '-nx -batch --version', Output) then
    Target.Debugger := GDB_PROGRAM;
  Result := True;
end;

function TProbe.Targets(Unavailable: TStrings): TArray<TCompilerTarget>;
const
  // Preserve the traditional TDM-GCC slot order on a fresh installation.
  Widths: array[0..1] of Integer = (64, 32);
var
  Target: TCompilerTarget;
  Machine, Multilib: string;
begin
  Result := nil;
  Target.Bin := FBin;
  Target.Distribution := DistributionName(FBin, Target.Runtime, Target.DefaultRuntime);
  if not Run(MAKE_PROGRAM, '--version', Machine) or
     not FileExists(TPath.Combine(FBin, GPP_PROGRAM)) or
     not FileExists(TPath.Combine(FBin, WINDRES_PROGRAM)) or
     not Run(GCC_PROGRAM, '-dumpmachine', Machine) or not ContainsText(Machine, 'mingw') then
    Exit;
  if StartsText('x86_64-', Machine) then
    Target.NativeBits := 64
  else if StartsText('i686-', Machine) or StartsText('i586-', Machine) or
          StartsText('i386-', Machine) or SameText(Machine, 'mingw32') then
    Target.NativeBits := 32
  else
    Exit;
  if not Run(GCC_PROGRAM, '-dumpfullversion', Target.GCCVersion) then
    Run(GCC_PROGRAM, '-dumpversion', Target.GCCVersion);
  if (Target.GCCVersion = '') or not CharInSet(Target.GCCVersion[1], ['0'..'9']) then
    Exit;
  Run(GCC_PROGRAM, '-print-multi-lib', Multilib);
  TFile.WriteAllText(TPath.Combine(FWork, 'check.c'), 'int check(void) { return 0; }', TEncoding.ASCII);
  TFile.WriteAllText(TPath.Combine(FWork, 'check.rc'), 'STRINGTABLE BEGIN 1 "test" END'#13#10, TEncoding.ASCII);
  for var Width in Widths do begin
    if (Width <> Target.NativeBits) and not ContainsStr(Multilib, '@m' + IntToStr(Width)) then
      Continue;
    Target.Bits := Width;
    TFile.WriteAllText(TPath.Combine(FWork, 'check.cpp'),
      'static_assert(sizeof(void*) * 8 == ' + IntToStr(Width) + ', "target");'#13#10 +
      'extern "C" int check(void); int main() { return check(); }', TEncoding.ASCII);
    if CheckTarget(Target) then begin
      Result := Result + [Target];
      if Target.Debugger = '' then
        Unavailable.Add(Format('%s (%d-bit) %s', [FBin, Width, GDB_PROGRAM]));
      if Target.Profiler = '' then
        Unavailable.Add(Format('%s (%d-bit) %s / -pg', [FBin, Width, GPROF_PROGRAM]));
    end else
      Unavailable.Add(Format('%s (%d-bit) %s', [FBin, Width, FFailure]));
  end;
end;

function ProbeCompilers(const Bins: TArray<string>; Unavailable: TStrings;
  Cancelled: TFunc<Boolean>): TArray<TCompilerTarget>;
var
  Probe: TProbe;
  Bin: string;
  Found: TArray<TCompilerTarget>;
  Previous: Integer;
begin
  Result := nil;
  for Bin in Bins do begin
    if Assigned(Cancelled) and Cancelled() then
      Break;
    try
      Probe := TProbe.Create(Bin);
      try
        Previous := Unavailable.Count;
        Found := Probe.Targets(Unavailable);
        if (Length(Found) = 0) and (Unavailable.Count = Previous) then
          Unavailable.Add(Trim(Bin + ' ' + Probe.FFailure));
      finally
        Probe.Free;
      end;
      Result := Result + Found;
    except
      on E: EOSError do Unavailable.Add(Bin + ' (' + E.Message + ')');
      on E: EInOutError do Unavailable.Add(Bin + ' (' + E.Message + ')');
      on E: EStreamError do Unavailable.Add(Bin + ' (' + E.Message + ')');
    end;
  end;
end;

procedure ReadCompilerDefaults(const Bin, Compiler, Flags: string; Includes, Defines: TStrings);
var
  Probe: TProbe;
  Output, Line, Path: string;
  InPaths: Boolean;
begin
  Includes.Clear;
  Defines.Clear;
  if not DirectoryExists(Bin) or (Compiler = '') then
    Exit;
  Probe := TProbe.Create(Bin);
  try
    if not Probe.Run(Compiler, Flags + ' -v -E -dM -x c++ -std=gnu++11 NUL', Output) then
      Exit;
    InPaths := False;
    for Line in Output.Split([#10]) do begin
      if StartsStr('#define ', Line) then
        Defines.Add(TrimRight(Line))
      else if StartsStr('#include <...>', Line) then
        InPaths := True
      else if StartsStr('End of search list.', Line) then
        InPaths := False
      else if InPaths and StartsStr(' ', Line) then begin
        Path := ExpandFileName(StringReplace(Trim(Line), '/', '\', [rfReplaceAll]));
        if DirectoryExists(Path) and (Includes.IndexOf(Path) < 0) then
          Includes.Add(Path);
      end;
    end;
  finally
    Probe.Free;
  end;
end;

end.

unit ConsoleRunner;

interface

const
  ConsoleSwitch = '--devcpp-console';

function RunPausedConsole: Integer;

implementation

uses
  Winapi.Windows, Winapi.Shlwapi, System.SysUtils, System.Diagnostics;

// Let the program handle Ctrl+C and Ctrl+Break without losing the pause.
function HandleConsoleEvent(Event: DWORD): BOOL; stdcall;
begin
  Result := (Event = CTRL_C_EVENT) or (Event = CTRL_BREAK_EVENT);
end;

procedure PrintAndPause(const Message: string);
var
  Text: string;
  Count: DWORD;
  Input: TInputRecord;
begin
  Text := sLineBreak + '--------------------------------' + sLineBreak +
    Message + sLineBreak + 'Press any key to continue . . .';
  WriteConsoleW(GetStdHandle(STD_OUTPUT_HANDLE), PChar(Text), Length(Text), Count, nil);
  while ReadConsoleInputW(GetStdHandle(STD_INPUT_HANDLE), Input, 1, Count) do
    if (Input.EventType = KEY_EVENT) and Input.Event.KeyEvent.bKeyDown and
      not (Input.Event.KeyEvent.wVirtualKeyCode in [VK_SHIFT, VK_CONTROL, VK_MENU]) then
      Break;
end;

// This instance owns its console. It never starts the IDE or loads user settings.
function RunPausedConsole: Integer;
var
  Command, Target: string;
  Startup: TStartupInfo;
  Process: TProcessInformation;
  Code: DWORD;
  Timer: TStopwatch;
begin
  Result := 1;
  if not AllocConsole then
    Exit;
  try
    SetConsoleCtrlHandler(@HandleConsoleEvent, True);
    Target := ParamStr(2);
    if Target = '' then
      Exit;
    SetConsoleTitleW(PChar(Target));
    // Skip only our executable and switch. Preserve the original quoting,
    // empty arguments and backslashes for the child's own argument parser.
    Command := PathGetArgsW(PathGetArgsW(GetCommandLineW));
    Startup := Default(TStartupInfo);
    Startup.cb := SizeOf(Startup);
    Timer := TStopwatch.StartNew;
    if not CreateProcessW(PChar(Target), PChar(Command), nil, nil, False, 0,
        nil, nil, Startup, Process) then begin
      Code := GetLastError;
      PrintAndPause(Format('Failed to execute "%s" (error %u) %s', [Target, Code, SysErrorMessage(Code)]));
      Exit;
    end;
    CloseHandle(Process.hThread);
    try
      if (WaitForSingleObject(Process.hProcess, INFINITE) <> WAIT_OBJECT_0) or
          not GetExitCodeProcess(Process.hProcess, Code) then begin
        PrintAndPause(SysErrorMessage(GetLastError));
        Exit;
      end;
    finally
      CloseHandle(Process.hProcess);
    end;
    Timer.Stop;
    PrintAndPause(Format('Process exited after %.4g seconds with return value %u',
      [Timer.Elapsed.TotalSeconds, Code]));
    Result := Integer(Code);
  finally
    FreeConsole;
  end;
end;

end.

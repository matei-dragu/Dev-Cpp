// Built only in the isolated Delphi test project. Never open the IDE or
// touch the desktop user's settings, shortcuts or console.
procedure TestPortableStartup;
var
  Files: TStringList;
  Options: TStartupOptions;
  Root, Exe: string;
begin
  Root := TPath.Combine(GetCurrentDir, 'portable copy');
  Exe := TPath.Combine(Root, 'devcpp.exe');
  Files := TStringList.Create;
  try
    Options := ParseStartupArguments('"' + Exe + '" -portable "one file.cpp" "two.dev"', Files);
    Check(Options.Portable and (Files.Count = 2) and (Files[0] = 'one file.cpp') and
      (Files[1] = 'two.dev'), 'Portable shortcut arguments');
    Check(Options.IniPath(Exe) = Root + '\config\devcpp.ini', 'Portable config path');
    Check(DirectoryExists(Root + '\config'), 'Missing portable config directory');
    Files.Clear;
    Options := ParseStartupArguments('devcpp.exe -c ".\custom config" --portable test.c', Files);
    Check(Options.Portable and (Files.Count = 1) and (Files[0] = 'test.c'), 'Configuration arguments');
    Check(Options.IniPath(Exe) = Root + '\custom config\devcpp.ini', 'Relative -c base');
    Options := ParseStartupArguments('devcpp.exe -c "' + Root + '\custom config"');
    Check(not Options.Portable and (Options.IniPath(Exe) = Root + '\custom config\devcpp.ini'), 'Absolute -c');
    Check(not ParseStartupArguments('devcpp.exe main.cpp').Portable, 'Unexpected portable startup');
  finally
    Files.Free;
  end;
end;

procedure TestConsole(const Target, Expected: string; ExpectedCode: DWORD; SendInput: Boolean = False);
var
  SI: TStartupInfo;
  PI: TProcessInformation;
  Command, Text: string;
  Count, Code: DWORD;
  Deadline: UInt64;
  procedure PressKey(Value: Char; VirtualKey: Word);
  var
    Key: TInputRecord;
    Written: DWORD;
  begin
    Key := Default(TInputRecord);
    Key.EventType := KEY_EVENT;
    Key.Event.KeyEvent.bKeyDown := True;
    Key.Event.KeyEvent.wRepeatCount := 1;
    Key.Event.KeyEvent.wVirtualKeyCode := VirtualKey;
    Key.Event.KeyEvent.UnicodeChar := Value;
    Win32Check(WriteConsoleInputW(GetStdHandle(STD_INPUT_HANDLE), Key, 1, Written));
  end;
begin
  SI := Default(TStartupInfo);
  SI.cb := SizeOf(SI);
  SI.dwFlags := STARTF_USESHOWWINDOW;
  SI.wShowWindow := SW_HIDE;
  Command := '"' + ParamStr(0) + '" ' + ConsoleSwitch + ' ' + Target;
  Win32Check(CreateProcess(nil, PChar(Command), nil, nil, False, 0, nil, nil, SI, PI));
  CloseHandle(PI.hThread);
  try
    Deadline := GetTickCount64 + 15000;
    while not AttachConsole(PI.dwProcessId) do
      Check((WaitForSingleObject(PI.hProcess, 20) = WAIT_TIMEOUT) and
        (GetTickCount64 < Deadline), 'Runner did not create its console');
    try
      repeat
        Check((WaitForSingleObject(PI.hProcess, 20) = WAIT_TIMEOUT) and
          (GetTickCount64 < Deadline), 'Console did not pause: ' + Text);
        SetLength(Text, 4096);
        Win32Check(ReadConsoleOutputCharacterW(GetStdHandle(STD_OUTPUT_HANDLE), PChar(Text),
          Length(Text), Default(TCoord), Count));
        SetLength(Text, Count);
        if SendInput and Text.Contains('input-ready') then begin
          PressKey('x', Ord('X'));
          PressKey(#13, VK_RETURN);
          SendInput := False;
        end;
      until Text.Contains('Press any key');
      Check(Text.Contains(Expected), 'Unexpected console output: ' + Text);
      Check(not SendInput, 'Program did not request console input');
      PressKey(#13, VK_RETURN);
    finally
      FreeConsole;
    end;
    Check(WaitForSingleObject(PI.hProcess, 10000) = WAIT_OBJECT_0, 'Key did not dismiss the pause');
    Win32Check(GetExitCodeProcess(PI.hProcess, Code));
    Check(Code = ExpectedCode, 'Unexpected console exit code ' + UIntToStr(Code));
  finally
    if WaitForSingleObject(PI.hProcess, 0) = WAIT_TIMEOUT then
      TerminateProcess(PI.hProcess, 1);
    CloseHandle(PI.hProcess);
  end;
end;

procedure TestStop(PauseConsole: Boolean);
var
  Child: THandle;
  Deadline: UInt64;
begin
  devExecutor.ExecuteAndWatch(ParamStr(0), '--test-wait', GetCurrentDir, False, INFINITE, nil, PauseConsole);
  Deadline := GetTickCount64 + 15000;
  try
    while not FileExists('child.pid') do begin
      CheckSynchronize(20);
      Check(devExecutor.Running and (GetTickCount64 < Deadline), 'Console child did not start');
    end;
    Child := OpenProcess(SYNCHRONIZE, False, StrToInt(System.IOUtils.TFile.ReadAllText('child.pid')));
    System.IOUtils.TFile.Delete('child.pid');
    Win32Check(Child <> 0);
    try
      devExecutor.Reset;
      while devExecutor.Running do begin
        CheckSynchronize(20);
        Check(GetTickCount64 < Deadline, 'Stop did not finish');
      end;
      Check(WaitForSingleObject(Child, 5000) = WAIT_OBJECT_0, 'Stop left the program running');
    finally
      CloseHandle(Child);
    end;
  finally
    devExecutor.Free;
  end;
end;

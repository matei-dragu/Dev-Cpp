// Test-only replacement entry point for the isolated Win32 DevCpp build.
// Use the production set manager and INI routines without opening the IDE.
program devcpp;

{$R 'icons.res' 'icons.rc'}
{$R 'DefaultFiles.res' 'DefaultFiles.rc'}
{$R *.res}
{$R 'DevCppVersion.res' 'DevCppVersion.rc'}

uses
  FastMM5, System.SysUtils, System.IOUtils, System.Classes, System.StrUtils,
  devCFG, Version, CppPreprocessor, CompilerDiscovery, Vcl.Forms, BundledFonts,
  WindowsRequirements, Winapi.Windows, IDEStartup, ConsoleRunner, devExec;

procedure Check(Condition: Boolean; const Text: string);
begin
  if not Condition then
    raise Exception.Create(Text);
end;

{$I NativeLaunchTests.inc}

procedure TestCompilerDefines;
var
  Preprocessor: TCppPreprocessor;
  Index: Integer;
begin
  Preprocessor := TCppPreprocessor.Create(nil);
  try
    Preprocessor.AddDefineByLine('define __x86_64__ 1', True);
    Preprocessor.ResetDefines;
    Preprocessor.AddDefineByLine('define LOCAL 1', False);
    Check(Assigned(Preprocessor.GetDefine('__x86_64__', Index)), 'Missing compiler macro');
    Preprocessor.ClearDefines;
    Preprocessor.AddDefineByLine('define __i386__ 1', True);
    Preprocessor.ResetDefines;
    Check(not Assigned(Preprocessor.GetDefine('__x86_64__', Index)), 'Old compiler macro retained');
    Check(not Assigned(Preprocessor.GetDefine('LOCAL', Index)), 'Local macro retained');
    Check(Assigned(Preprocessor.GetDefine('__i386__', Index)), 'New compiler macro missing');
  finally
    Preprocessor.Free;
  end;
end;

procedure TestDiscovery;
var
  Problems, Expected, Names: TStringList;
  Selected, Width: Integer;
  Bin, EnvPath, Key, SavedBin: string;
  Target: TCompilerTarget;
  Item: TdevCompilerSet;
begin
  Problems := TStringList.Create;
  Expected := TStringList.Create;
  Names := TStringList.Create;
  try
    Expected.LoadFromFile('expected.txt');
    EnvPath := GetEnvironmentVariable('PATH');
    devData.INIFileName := TPath.Combine(GetCurrentDir, 'test.ini');
    devData.IsPortable := True;
    devDirs := TdevDirs.Create;
    devCompilerSets := TdevCompilerSets.Create;
    devCompilerSets.LoadSets;
    Check((devCompilerSets.Count = 0) and (devCompilerSets.DefaultSet = nil), 'Empty install');

    devDirs.Exec := IncludeTrailingPathDelimiter(GetCurrentDir);
    devCompilerSets.LoadSets;
    if devCompilerSets.Count <> Expected.Count then begin
      for var I := 0 to devCompilerSets.Count - 1 do
        Names.Add(devCompilerSets[I].Name);
      devCompilerSets.FindSets('', Problems);
      raise Exception.CreateFmt('Expected %d profiles, found %d. %s%s', [Expected.Count,
        Names.Count, Names.CommaText + sLineBreak, Problems.Text]);
    end;
    for var I := 0 to devCompilerSets.Count - 1 do begin
      Item := devCompilerSets[I];
      Check(Expected.IndexOf(Item.Name) >= 0, 'Unexpected profile ' + Item.Name);
      Expected.Delete(Expected.IndexOf(Item.Name));
      if ContainsStr(Item.Name, '32-bit') then Width := 1 else Width := 2;
      Check(Item.GetOption('-') = Width, 'Wrong architecture ' + Item.Name);
      Check(Item.GetOption('-g3') = Ord(EndsStr('Debug', Item.Name)), 'Debug flag ' + Item.Name);
      Check(Item.GetOption('-pg') = Ord(EndsStr('Profiling', Item.Name)), 'Profiling flag ' + Item.Name);
      Check(Item.HasBuildTools and (Item.BinDir.Count = 1) and (Item.ResolveDebuggerPath <> ''),
        'Missing tools ' + Item.Name);
      for var Tool in TArray<string>.Create(Item.gccName, Item.gppName, Item.makeName, Item.windresName, Item.gprofName) do
        Check((Tool <> '') and FileExists(TPath.Combine(Item.BinDir[0], Tool)), 'Missing tool ' + Tool);
    end;
    Item := devCompilerSets.DefaultSet;
    Check(Assigned(Item) and StartsStr('w64devkit ', Item.Name) and EndsStr('64-bit Release', Item.Name),
      'Default profile');
    Check((Item.DefInclude.Count > 0) and (Item.Defines.Count > 0), 'Parser defaults');
    Bin := Item.BinDir[0];
    Item.BinDir[0] := ExpandFileName('missing');
    Check(not Item.HasBuildTools, 'Missing compiler must not use PATH');
    Item.BinDir[0] := Bin;

    // Exercise customizations, a manually added set and an old, untagged
    // installation. Check the indices as well as the selected default.
    Selected := -1;
    for var I := 0 to devCompilerSets.Count - 1 do
      if StartsStr('WinLibs GCC UCRT ', devCompilerSets[I].Name) and
         EndsStr('64-bit Release', devCompilerSets[I].Name) then Selected := I;
    Check(Selected > 0, 'Missing UCRT profile');
    devCompilerSets.DefaultSetIndex := Selected;
    SavedBin := devCompilerSets[Selected].BinDir[0];
    devCompilerSets[Selected].Name := 'Saved UCRT project';
    devCompilerSets[Selected].CDir.Add(ExtractFileDir(SavedBin) + '\include');
    devCompilerSets[Selected].CDir.Add('C:\custom headers');
    Item.Name := 'My custom name';
    Item.LinkOpts := '-static -s';
    Item.SetOption('-g3', 1);
    devCompilerSets.AddSet.Name := 'Manual = private';
    devCompilerSets.SaveSets;
    devData.Write('CompilerSets_0', 'DiscoveryID', '');
    // Simulate an INI written before the runtime directory existed.
    Key := 'CompilerSets_' + IntToStr(Selected);
    for var Field in TArray<string>.Create('DiscoveryID', 'Bins', 'C') do
      devData.Write(Key, Field, ReplaceText(devData.ReadS(Key, Field), '\ucrt\', '\'));
    devCompilerSets.LoadSets(False);
    Check((devCompilerSets.DefaultSetIndex = Selected) and
      (devCompilerSets[Selected].Name = 'Saved UCRT project') and
      SameFileName(devCompilerSets[Selected].BinDir[0], SavedBin), 'Lost previous UCRT selection');
    Check(SameFileName(devCompilerSets[Selected].CDir[0], ExtractFileDir(SavedBin) + '\include') and
      (devCompilerSets[Selected].CDir[1] = 'C:\custom headers'), 'UCRT include path migration');
    for var I := 0 to devCompilerSets.Count - 1 do
      Names.Add(devCompilerSets[I].Name);
    Check(devCompilerSets.FindSets('', Problems) = (Names.Count - 1) div 3, 'Rescan ' + Problems.Text);
    Check(Problems.Count = 0, Problems.Text);
    Check(devCompilerSets.FindSets(Bin, Problems) = 2, 'Explicit bin folder');
    Check(devCompilerSets.FindSets('missing', Problems) = 0, 'Missing directory');
    ForceDirectories(ExpandFileName('broken\bin'));
    Check(devCompilerSets.FindSets('broken\bin', Problems) = 0, 'Broken installation');
    Check(Problems.Count = 1, 'Missing diagnostic');
    devCompilerSets.SaveSets;
    devCompilerSets.LoadSets(False);
    Check(devCompilerSets.Count = Names.Count, 'Duplicate or lost profiles');
    Check(devCompilerSets.DefaultSetIndex = Selected, 'Changed default');
    Check(devCompilerSets[Names.Count - 1].Name = 'Manual = private', 'Manual profile changed');
    for var I := 0 to Names.Count - 1 do
      Check(devCompilerSets[I].Name = Names[I], 'Changed profile order');
    Item := devCompilerSets[Names.IndexOf('My custom name')];
    Check((Item.LinkOpts = '-static -s') and (Item.GetOption('-g3') = 1) and
      SameFileName(Bin, Item.BinDir[0]), 'Changed customized profile');
    devCompilerSets.DeleteSet(0);
    devCompilerSets.LoadSets(False); // Cancel in Compiler Options
    Check((devCompilerSets.Count = Names.Count) and (devCompilerSets[0].Name = Names[0]), 'Cancel lost a profile');
    // Removing an MSVCRT package must not silently change a project's ABI.
    // Simulate a saved profile whose compiler is now missing.
    for var Field in TArray<string>.Create('DiscoveryID', 'Bins', 'C') do
      devData.Write(Key, Field, ReplaceText(devData.ReadS(Key, Field), '\ucrt\', '\msvcrt\'));
    devCompilerSets.LoadSets(False);
    Check(devCompilerSets.FindSets('toolchains\winlibs', Problems) = 2, 'UCRT rescan');
    Item := devCompilerSets.DefaultSet;
    Check((devCompilerSets.DefaultSetIndex = Selected) and
      (Item.Name = 'Saved UCRT project') and not Item.HasBuildTools and
      SameFileName(Item.BinDir[0], ReplaceText(SavedBin, '\ucrt\', '\msvcrt\')),
      'Reassigned an unavailable compiler');
    Check((devCompilerSets.Count = Names.Count + 1) and
      SameFileName(devCompilerSets[Names.Count].BinDir[0], SavedBin) and
      devCompilerSets[Names.Count].HasBuildTools, 'Missing replacement UCRT profile');

    devCompilerSets.ClearSets;
    Problems.Clear;
    Check(devCompilerSets.FindSets('toolchains\winlibs', Problems) = 2, 'WinLibs scan ' + Problems.Text);
    Check(Assigned(devCompilerSets.DefaultSet) and
      ContainsStr(devCompilerSets.DefaultSet.Name, ' UCRT '), 'WinLibs runtime preference');
    Target.DefaultRuntime := 'ucrt';
    Target.Runtime := 'MSVCRT';
    Check(not Target.PrefersRuntime, 'Unexpected MSVCRT preference');
    Target.Runtime := 'UCRT';
    Check(Target.PrefersRuntime, 'UCRT preference');
    Target.DefaultRuntime := 'msvcrt';
    Check(not Target.PrefersRuntime, 'Ignored distribution preference');
    Target.Runtime := '';
    Target.DefaultRuntime := '';
    Check(not Target.PrefersRuntime, 'Unspecified runtime preference');
    Check(GetEnvironmentVariable('PATH') = EnvPath, 'PATH changed');
    System.IOUtils.TFile.WriteAllText('result.txt', Format('[OK] %d profiles, defaults, saved runtimes, rescans and Windows version checks',
      [Names.Count - 1]));
  finally
    Names.Free;
    Expected.Free;
    Problems.Free;
    DestroyOptions;
  end;
end;

begin
  try
    if ParamStr(1) = ConsoleSwitch then begin
      ExitCode := RunPausedConsole;
      Exit;
    end;
    if ParamStr(1) = '--test-args' then begin
      var Args := TStringList.Create;
      try
        ParseStartupArguments(GetCommandLineW, Args);
        Check((Args.Count = 5) and (Args[1] = 'two words') and (Args[2] = '') and
          (Args[3] = 'a"b') and (Args[4] = #$03BB), 'Quoted command line');
        ExitCode := 37;
      finally
        Args.Free;
      end;
      Exit;
    end;
    if ParamStr(1) = '--test-wait' then begin
      System.IOUtils.TFile.WriteAllText('child.tmp', UIntToStr(GetCurrentProcessId));
      System.IOUtils.TFile.Move('child.tmp', 'child.pid');
      Sleep(30000);
      Exit;
    end;
    TestPortableStartup;
    TestConsole('"' + ParamStr(0) + '" --test-args "two words" "" "a\"b" ' + #$03BB, 'return value 37', 37);
    TestConsole('"missing program.exe"', 'Failed to execute', 1);
    TestConsole('"' + GetEnvironmentVariable('ComSpec') +
      '" /d /q /c "set /p reply=input-ready&&exit /b 37"', 'return value 37', 37, True);
    TestStop(False);
    TestStop(True);
    // The working directory differs from the application directory.
    Check(LoadBundledFonts = 0, 'Unexpected bundled fonts in a compiler-only fixture');
    TDirectory.Move(ExtractFilePath(ParamStr(0)) + 'TestFonts', ExtractFilePath(ParamStr(0)) + 'BundledFonts');
    Check(LoadBundledFonts = 2, 'Failed to load the two private fonts');
    Check((Screen.Fonts.IndexOf('Heebo') >= 0) and (Screen.Fonts.IndexOf('Source Code Pro') >= 0),
      'Private fonts unavailable to the IDE');
    Check(LoadBundledFonts = 0, 'Private fonts registered twice');
    Check(devData.InterfaceFont = 'Heebo', 'First-run UI did not select the private font');
    Check(not IsSupportedWindows(6) and not IsSupportedWindows(9) and
      IsSupportedWindows(10) and IsSupportedWindows(11), 'Windows version boundary');
    Check(IsSupportedWindows(TOSVersion.Major), 'Host Windows version detection');
    TestCompilerDefines;
    TestDiscovery;
  except
    on E: Exception do begin
      System.IOUtils.TFile.WriteAllText('result.txt', E.ClassName + ' ' + E.Message);
      ExitCode := 1;
    end;
  end;
end.

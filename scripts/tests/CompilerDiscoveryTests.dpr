// Test-only replacement entry point for the isolated Win32 DevCpp build.
// Use the production set manager and INI routines without opening the IDE.
program devcpp;

{$R 'icons.res' 'icons.rc'}
{$R 'DefaultFiles.res' 'DefaultFiles.rc'}
{$R *.res}
{$R 'DevCppVersion.res' 'DevCppVersion.rc'}

uses
  FastMM5, System.SysUtils, System.IOUtils, System.Classes, System.StrUtils,
  devCFG, Version, CppPreprocessor;

procedure Check(Condition: Boolean; const Text: string);
begin
  if not Condition then
    raise Exception.Create(Text);
end;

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
  Bin, EnvPath: string;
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
    Selected := 1;
    if Selected = devCompilerSets.DefaultSetIndex then Selected := 2;
    devCompilerSets.DefaultSetIndex := Selected;
    Item.Name := 'My custom name';
    Item.LinkOpts := '-static -s';
    Item.SetOption('-g3', 1);
    devCompilerSets.AddSet.Name := 'Manual = private';
    devCompilerSets.SaveSets;
    devData.Write('CompilerSets_0', 'DiscoveryID', '');
    devCompilerSets.LoadSets(False);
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
    Check(GetEnvironmentVariable('PATH') = EnvPath, 'PATH changed');
    System.IOUtils.TFile.WriteAllText('result.txt', Format('[OK] %d profiles, defaults, INI round trip, rescans and failures',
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
    TestCompilerDefines;
    TestDiscovery;
  except
    on E: Exception do begin
      System.IOUtils.TFile.WriteAllText('result.txt', E.ClassName + ' ' + E.Message);
      ExitCode := 1;
    end;
  end;
end.

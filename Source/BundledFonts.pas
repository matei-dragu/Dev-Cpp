unit BundledFonts;

interface

function LoadBundledFonts: Integer;

implementation

uses
  Winapi.Windows, System.SysUtils, Vcl.Forms;

const
  FontFiles: array[0..1] of string = ('Heebo-Regular.ttf', 'SourceCodePro-Regular.ttf');
var
  Loaded: array[Low(FontFiles)..High(FontFiles)] of string;

function LoadBundledFonts: Integer;
var
  I: Integer;
  Path: string;
begin
  Result := 0;
  for I := Low(FontFiles) to High(FontFiles) do
  begin
    if Loaded[I] <> '' then Continue;
    Path := ExtractFilePath(ParamStr(0)) + 'BundledFonts\' + FontFiles[I];
    // Keep fonts enumerable by the IDE, private to this process and optional.
    if FileExists(Path) and (AddFontResourceEx(PChar(Path), FR_PRIVATE, nil) > 0) then
    begin
      Loaded[I] := Path;
      Inc(Result);
    end;
  end;
  if Result > 0 then Screen.ResetFonts;
end;

procedure UnloadBundledFonts;
var
  Path: string;
begin
  for Path in Loaded do
    if Path <> '' then RemoveFontResourceEx(PChar(Path), FR_PRIVATE, nil);
end;

initialization
finalization
  UnloadBundledFonts;
end.

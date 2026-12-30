{
    This file is part of Dev-C++
    Copyright (c) 2004 Bloodshed Software

    Dev-C++ is free software; you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation; either version 2 of the License, or
    (at your option) any later version.

    Dev-C++ is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with Dev-C++; if not, write to the Free Software
    Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
}

unit devExec;

interface

uses
  Windows, Classes, Forms;

type
  {$M+}
  TExecThread = class(TThread)
  private
    fFile: String;
    fPath: String;
    fParams: String;
    fTimeOut: Cardinal;
    fStop: THandle;
    fPauseConsole: Boolean;
    fVisible: boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Execute; override;
  published
    property FileName: String read fFile write fFile;
    property Path: String read fPath write fPath;
    property Params: String read fParams write fParams;
    property TimeOut: Cardinal read fTimeOut write fTimeOut;
    property Visible: boolean read fVisible write fVisible;
  end;

  TdevExecutor = class(TPersistent)
  private
    fExec: TExecThread;
    fIsRunning: boolean;
    fOnTermEvent: TNotifyEvent;
    procedure TerminateEvent(Sender: TObject);
    constructor Create;
  public
    destructor Destroy; override;
    procedure Reset;
    procedure ExecuteAndWatch(sFileName, sParams, sPath: String; bVisible: boolean; iTimeOut: Cardinal; OnTermEvent:
      TNotifyEvent; PauseConsole: Boolean = False);
  published
    property Running: boolean read fIsRunning;
  end;

function devExecutor: TdevExecutor;

implementation

uses
  System.SysUtils, ConsoleRunner;

{ TExecThread }

constructor TExecThread.Create;
begin
  inherited Create(True);
  fStop := CreateEvent(nil, True, False, nil);
  Win32Check(fStop <> 0);
end;

destructor TExecThread.Destroy;
begin
  if fStop <> 0 then
    SetEvent(fStop);
  inherited;
  if fStop <> 0 then
    CloseHandle(fStop);
end;

procedure TExecThread.Execute;
var
  Startup: TStartupInfo;
  Child: TProcessInformation;
  Handles: array[0..1] of THandle;
  Job: THandle;
  Flags, Status: DWORD;
  ApplicationName, Command: string;
begin
  if WaitForSingleObject(fStop, 0) = WAIT_OBJECT_0 then
    Exit;
  Startup := Default(TStartupInfo);
  Startup.cb := SizeOf(Startup);
  Startup.dwFlags := STARTF_USESHOWWINDOW or STARTF_FORCEONFEEDBACK;
  if fVisible then
    Startup.wShowWindow := SW_SHOW
  else
    Startup.wShowWindow := SW_HIDE;

  Job := 0;
  Flags := NORMAL_PRIORITY_CLASS;
  ApplicationName := fFile;
  Command := '"' + fFile + '" ' + fParams;
  if fPauseConsole then begin
    ApplicationName := ParamStr(0);
    Command := '"' + ApplicationName + '" ' + ConsoleSwitch + ' ' + Command;
    // Assign the runner before it can start the program. Stop then reaches
    // both processes, including when the user stops during the pause.
    Flags := Flags or CREATE_SUSPENDED;
    Job := CreateJobObject(nil, nil);
    Win32Check(Job <> 0);
  end;
  try
    Win32Check(CreateProcessW(PChar(ApplicationName), PChar(Command), nil, nil, False,
      Flags, nil, PChar(fPath), Startup, Child));
    try
      if Job <> 0 then begin
        try
          Win32Check(AssignProcessToJobObject(Job, Child.hProcess));
          Win32Check(ResumeThread(Child.hThread) <> DWORD(-1));
        except
          TerminateProcess(Child.hProcess, 1);
          raise;
        end;
      end;
      Handles[0] := Child.hProcess;
      Handles[1] := fStop;
      Status := WaitForMultipleObjects(2, @Handles, False, fTimeOut);
      Win32Check(Status <> WAIT_FAILED);
      if Status = WAIT_OBJECT_0 + 1 then begin
        if Job <> 0 then
          Win32Check(TerminateJobObject(Job, 0))
        else
          Win32Check(TerminateProcess(Child.hProcess, 0));
        WaitForSingleObject(Child.hProcess, INFINITE);
      end;
    finally
      CloseHandle(Child.hThread);
      CloseHandle(Child.hProcess);
    end;
  finally
    if Job <> 0 then
      CloseHandle(Job);
  end;
end;

var
  fDevExecutorSingleton: TdevExecutor;

function devExecutor: TdevExecutor;
begin
  if not Assigned(fDevExecutorSingleton) and not Application.Terminated then
    fDevExecutorSingleton := TdevExecutor.Create;
  Result := fDevExecutorSingleton;
end;

{ TdevExecutor }

constructor TdevExecutor.Create;
begin
  inherited;
end;

destructor TdevExecutor.Destroy;
begin
  fOnTermEvent := nil;
  fExec.Free;
  fDevExecutorSingleton := nil;
  inherited;
end;

procedure TdevExecutor.ExecuteAndWatch(sFileName, sParams, sPath: String;
  bVisible: boolean; iTimeOut: Cardinal; OnTermEvent: TNotifyEvent; PauseConsole: Boolean);
begin
  if fIsRunning then
    Exit;
  FreeAndNil(fExec);
  fExec := TExecThread.Create;
  fExec.fPauseConsole := PauseConsole;
  fIsRunning := True;
  fOnTermEvent := OnTermEvent;
  with fExec do begin
    FileName := sFileName;
    Params := sParams;
    Path := sPath;
    TimeOut := iTimeOut;
    Visible := bVisible;
    OnTerminate := TerminateEvent;
    Start;
  end;
end;

procedure TdevExecutor.Reset;
begin
  if fIsRunning then
    SetEvent(fExec.fStop);
end;

procedure TdevExecutor.TerminateEvent(Sender: TObject);
begin
  fIsRunning := False;
  if Assigned(fOnTermEvent) then begin
    fOnTermEvent(Self);
    if TExecThread(Sender).FatalException is Exception then
      Application.ShowException(Exception(TExecThread(Sender).FatalException));
  end;
end;

end.


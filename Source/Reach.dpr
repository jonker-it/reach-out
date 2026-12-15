program Reach;

uses
  Winapi.Windows,
  Winapi.ShellAPI,
  System.SysUtils,
  System.IniFiles,
  Vcl.Forms,
  Unit2 in 'Unit2.pas' {Form2},
  ReachCrypto in 'ReachCrypto.pas',
  ReachNet in 'ReachNet.pas',
  ReachFrames in 'ReachFrames.pas',
  ReachCapture in 'ReachCapture.pas',
  ReachViewer in 'ReachViewer.pas',
  ReachD2D in 'ReachD2D.pas',
  ReachDiag in 'ReachDiag.pas',
  ReachConsent in 'ReachConsent.pas',
  ReachSession in 'ReachSession.pas',
  ReachAgentLaunch in 'ReachAgentLaunch.pas',
  ReachServiceHost in 'ReachServiceHost.pas',
  ReachServiceUpdate in 'ReachServiceUpdate.pas',
  ReachRdpKeep in 'ReachRdpKeep.pas',
  ReachAgent in 'ReachAgent.pas',
  ReachLogon in 'ReachLogon.pas',
  ReachTheme,
  ReachHelperLink,
  ReachShell,
  ReachButtons,
  ReachUpdateFile,
  ReachUpdate,
  ReachKeyStore,
  ReachUi in 'ReachUi.pas',
  ReachRecent in 'ReachRecent.pas',
  ReachFeedback in 'ReachFeedback.pas',
  ReachSessionReport in 'ReachSessionReport.pas',
  ReachSyncDialog in 'ReachSyncDialog.pas',
  ReachChrome in 'ReachChrome.pas',
  ReachDialog in 'ReachDialog.pas',
  ReachExtensions in 'ReachExtensions.pas',
  Vcl.Themes,
  Vcl.Styles;

{$R *.res}
{$R 'Changes.res' 'Changes.rc'}

/// True when Reach should relaunch itself as administrator at startup. When the
/// Local System support service is running, it supplies remote admin-window
/// access after consent, so the UI stays unelevated and no UAC prompt is needed.
/// /noadmin still forces a normal start for one launch.
function WantAutoElevate: Boolean;
var
  Defaults, User: TIniFile;
  UserIni: string;
begin
  if FindCmdLineSwitch('noadmin', True) or IsProcessElevated or
     ReachServiceRunning then
    Exit(False);
  UserIni := IncludeTrailingPathDelimiter(GetEnvironmentVariable('APPDATA')) +
    'Reach\Reach.ini';
  Defaults := TIniFile.Create(ChangeFileExt(ParamStr(0), '.ini'));
  User := TIniFile.Create(UserIni);
  try
    Result := User.ReadInteger('Admin', 'AutoElevate',
      Defaults.ReadInteger('Admin', 'AutoElevate', 0)) <> 0;
  finally
    User.Free;
    Defaults.Free;
  end;
end;

/// Relaunches Reach with administrator rights (Windows shows the UAC prompt).
/// True when the elevated copy started, so this one should quit. When the user
/// cancels the prompt, returns False and Reach keeps running without admin.
function RelaunchAsAdmin: Boolean;
begin
  // /noadmin so the elevated copy does not try to elevate again; /tray is kept
  // so a copy started with Windows stays in the tray
  if FindCmdLineSwitch('tray', True) then
    Result := ShellExecute(0, 'runas', PChar(ParamStr(0)), '/noadmin /tray', nil,
      SW_SHOWNORMAL) > 32
  else
    Result := ShellExecute(0, 'runas', PChar(ParamStr(0)), '/noadmin', nil,
      SW_SHOWNORMAL) > 32;
end;

/// Started by an update (ReachUpdate) with /waitpid:<n>: wait until the old
/// Reach Out (process n) has quit, so both never hold the same ID at once.
procedure WaitForOldCopy;
var
  I: Integer;
  S: string;
  Pid: Cardinal;
  H: THandle;
begin
  for I := 1 to ParamCount do
  begin
    S := ParamStr(I);
    if SameText(Copy(S, 1, 9), '/waitpid:') then
    begin
      Pid := StrToIntDef(Copy(S, 10, MaxInt), 0);
      if Pid = 0 then
        Exit;
      H := OpenProcess(SYNCHRONIZE, False, Pid);
      if H <> 0 then
      try
        WaitForSingleObject(H, 20000);
      finally
        CloseHandle(H);
      end;
      Exit;
    end;
  end;
end;

var
  GuiMutex: THandle;  // held while this copy runs (ReachGuiMutexName)

begin
  // /applyupdate "<Reach.exe>": Install now in Program Files, run as
  // administrator from the checked download; puts itself in place and quits
  if HandleApplyUpdate then
    Exit;
  WaitForOldCopy;
  // /restartservice: the service updated Reach.exe and stopped; start it again
  // on the new build (ReachServiceUpdate)
  if HandleServiceRestart then
    Exit;
  // /install, /uninstall, /service: the helped-PC support service (see
  // ReachServiceHost). /agent: the agent that service launches into the
  // console session. Otherwise the normal Get help / Deliver help window.
  if HandleServiceCommandLine then
    Exit;
  if FindCmdLineSwitch('agent', True) then
  begin
    RunAgent;
    Exit;
  end;
  // /logon: Reach Out at the Windows sign-in screen, started as SYSTEM by the
  // service after a helper restarted this PC, or when it is always reachable
  // (ReachLogon). Leaves as soon as someone signs in.
  if FindCmdLineSwitch('logon', True) then
  begin
    RunLogonClient;
    Exit;
  end;
  // Only when [Admin] AutoElevate=1: restart elevated before showing the window.
  // If the person cancels the UAC prompt, carry on as a normal program.
  if WantAutoElevate and RelaunchAsAdmin then
    Exit;
  // Marks "Reach Out runs in this session" for the service (service mode). A
  // background copy (service mode, or Start with Windows) quits when one
  // already runs here, so there are never two with the same ID.
  GuiMutex := CreateMutex(nil, False, ReachGuiMutexName);
  if (GetLastError = ERROR_ALREADY_EXISTS) and (FindCmdLineSwitch('servicemode', True) or
    FindCmdLineSwitch('tray', True)) then
    Exit;
  Application.Initialize;
  Application.MainFormOnTaskbar := True;
  // Day or night (Windows10 / Windows10 Dark style) as saved, before any
  // window is made, so nothing changes look in front of the user
  StartStyle;
  Application.CreateForm(TForm2, Form2);
  Application.Run;
end.

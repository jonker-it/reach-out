unit ReachServiceHost;

{ The Reach helped-PC Windows service ("ReachService", display name
  "Reach Support Agent"). It is installed by the admin installer and shown in
  services.msc. Its only job is to keep one local desktop broker running in
  whichever session is on the physical console, so an already active Reach
  session can work with UAC and other secure-desktop screens after the person
  at the PC has consented. It does not create a Reach ID or connect to the
  relay. The person still consents in Reach before support starts.

  One executable does everything through command-line switches, like the relay:
    Reach.exe /install     register the service (auto start)
    Reach.exe /uninstall   remove the service
    Reach.exe /service     run as the service (the SCM calls this)
    Reach.exe /agent        the broker itself (launched by the service)
    Reach.exe /servicestop  stop the service (File > Exit, as administrator)
    Reach.exe /servicestart start it again (as administrator, when a signed-in
                            user may not start it yet)
  Screen and input data stay local between Reach.exe and this broker. }

interface

uses
  Winapi.Windows, Winapi.WinSvc, System.SysUtils,
  ReachAgentLaunch;

const
  ReachServiceName = 'ReachService';
  ReachServiceDisplay = 'Reach Support Agent';
  ReachServiceDesc = 'Provides local secure-desktop capture and input for an ' +
    'already active Reach support session, after consent. It does not create ' +
    'a Reach ID or connect to the relay.';

/// True when the command line is /install, /uninstall or /service; runs the
/// matching action and returns True so the .dpr knows not to start the GUI.
function HandleServiceCommandLine: Boolean;

/// True when the installed Local System support service is running.
function ReachServiceRunning: Boolean;

/// The support service is installed, set to start with Windows (not disabled
/// or manual) and stopped: File > Exit stopped it, or someone else did.
function ReachServiceStoppedButWanted: Boolean;

/// Starts the installed support service as the signed-in user (allowed since
/// the service gives interactive users the right to start it). AAccessDenied:
/// the service still has the old rights, so only an administrator can.
function StartReachServiceAsUser(out AAccessDenied: Boolean): Boolean;

const
  /// Mutex Reach Out holds in its session while its window (or tray icon)
  /// runs; the service looks for "Session\<id>\" + this name.
  ReachGuiMutexName = 'ReachOutGui';

/// Service mode (HKLM\SOFTWARE\Reach Out, KeepReachRunning): the support
/// service keeps Reach Out running in the background for whoever is signed in
/// at the console, so the PC is always reachable. Readable by every user.
function ServiceModeOn: Boolean;

implementation

uses
  System.Win.Registry, System.StrUtils, ReachServiceUpdate, ReachRdpKeep,
  ReachLogon;

const
  ServiceModeKey = 'SOFTWARE\Reach Out';
  ServiceModeValue = 'KeepReachRunning';

function ServiceModeOn: Boolean;
var
  Reg: TRegistry;
begin
  Result := False;
  Reg := TRegistry.Create(KEY_READ or KEY_WOW64_64KEY);
  try
    Reg.RootKey := HKEY_LOCAL_MACHINE;
    try
      if Reg.OpenKeyReadOnly(ServiceModeKey) and Reg.ValueExists(ServiceModeValue) then
        Result := Reg.ReadInteger(ServiceModeValue) <> 0;
    except
      Result := False;
    end;
  finally
    Reg.Free;
  end;
end;

function SetServiceMode(AOn: Boolean): Boolean;
var
  Reg: TRegistry;
begin
  // Reach.exe /servicemodeon or /servicemodeoff, run as administrator from
  // Settings > Service (only administrators may change it)
  Result := False;
  Reg := TRegistry.Create(KEY_WRITE or KEY_WOW64_64KEY);
  try
    Reg.RootKey := HKEY_LOCAL_MACHINE;
    try
      if Reg.OpenKey(ServiceModeKey, True) then
      begin
        Reg.WriteInteger(ServiceModeValue, Ord(AOn));
        Result := True;
        ServiceLog('Service mode turned ' + IfThen(AOn, 'on', 'off'));
      end;
    except
      on E: Exception do
        ServiceLog('Could not change service mode: ' + E.Message);
    end;
  finally
    Reg.Free;
  end;
end;

function UserReachRunning(ASessionId: DWORD): Boolean;
var
  H: THandle;
begin
  // Reach Out (not the agent) holds ReachGuiMutexName in its own session
  H := OpenMutex(SYNCHRONIZE, False, PChar(Format('Session\%d\%s',
    [ASessionId, ReachGuiMutexName])));
  Result := H <> 0;
  if H <> 0 then
    CloseHandle(H);
end;

type
  TWtsSessionInfo = record
    SessionId: DWORD;
    WinStationName: PWideChar;
    State: Integer;
  end;
  PWtsSessionInfo = ^TWtsSessionInfo;

function WtsEnumSessions(hServer: THandle; Reserved, Version: DWORD;
  out ppSessionInfo: PWtsSessionInfo; out pCount: DWORD): BOOL; stdcall;
  external 'wtsapi32.dll' name 'WTSEnumerateSessionsW';
procedure WtsFreeMem(pMemory: Pointer); stdcall;
  external 'wtsapi32.dll' name 'WTSFreeMemory';

/// Reach Out runs for someone in any session, e.g. a Remote Desktop session
/// while the PC's own screen still shows the sign-in screen.
function UserReachRunningAnywhere: Boolean;
var
  Info, P: PWtsSessionInfo;
  Count, I: DWORD;
begin
  Result := False;
  Info := nil;
  Count := 0;
  if not WtsEnumSessions(0, 0, 1, Info, Count) then
    Exit;
  try
    P := Info;
    if Count > 0 then
      for I := 0 to Count - 1 do
      begin
        if (P^.SessionId <> 0) and UserReachRunning(P^.SessionId) then
          Exit(True);
        Inc(P);
      end;
  finally
    WtsFreeMem(Info);
  end;
end;

var
  GStatusHandle: SERVICE_STATUS_HANDLE;
  GStatus: SERVICE_STATUS;
  GStopEvent: THandle;

{ Who may start the service }

const
  // The Windows default rights for a service, plus SERVICE_START (RP) for
  // interactive users: Reach Out, as the signed-in person, starts the service
  // again after File > Exit stopped it. Stopping it still needs an
  // administrator. Starting it only does what it does at every Windows start.
  ServiceSddl = 'D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)' +
    '(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWRPLOCRRC;;;IU)' +
    '(A;;CCLCSWLOCRRC;;;SU)';
  SddlRevision1 = 1;

function ConvertStringSecurityDescriptorToSecurityDescriptorW(
  StringSecurityDescriptor: LPCWSTR; StringSDRevision: DWORD;
  var SecurityDescriptor: PSECURITY_DESCRIPTOR;
  SecurityDescriptorSize: PULONG): BOOL; stdcall;
  external advapi32 name 'ConvertStringSecurityDescriptorToSecurityDescriptorW';
function SetServiceSecurity(hService: SC_HANDLE; dwSecurityInformation: DWORD;
  lpSecurityDescriptor: PSECURITY_DESCRIPTOR): BOOL; stdcall;
  external advapi32 name 'SetServiceObjectSecurity';

/// Lets interactive users start the service (administrator only).
procedure AllowUsersToStartService(ASvc: SC_HANDLE);
var
  SD: PSECURITY_DESCRIPTOR;
begin
  SD := nil;
  if not ConvertStringSecurityDescriptorToSecurityDescriptorW(PChar(ServiceSddl),
    SddlRevision1, SD, nil) then
  begin
    ServiceLog('Service rights: bad SDDL: ' + SysErrorMessage(GetLastError));
    Exit;
  end;
  try
    if not SetServiceSecurity(ASvc, DACL_SECURITY_INFORMATION, SD) then
      ServiceLog('Service rights not changed: ' + SysErrorMessage(GetLastError));
  finally
    LocalFree(HLOCAL(SD));
  end;
end;

{ Install / uninstall }

function InstallService: Boolean;
var
  SCM, Svc: SC_HANDLE;
  Path, Account: string;
  Desc: SERVICE_DESCRIPTION;
begin
  Result := False;
  SCM := OpenSCManager(nil, nil, SC_MANAGER_ALL_ACCESS);
  if SCM = 0 then
  begin
    ServiceLog('OpenSCManager failed: ' + SysErrorMessage(GetLastError));
    Exit;
  end;
  try
    Path := '"' + ParamStr(0) + '" /service';
    Account := 'LocalSystem';
    Svc := CreateService(SCM, ReachServiceName, ReachServiceDisplay,
      SERVICE_ALL_ACCESS, SERVICE_WIN32_OWN_PROCESS, SERVICE_AUTO_START,
      SERVICE_ERROR_NORMAL, PChar(Path), nil, nil, nil, PChar(Account), nil);
    if Svc = 0 then
    begin
      if GetLastError = ERROR_SERVICE_EXISTS then
      begin
        // An upgrade may move Reach.exe or replace an older service setup.
        // Keep the service pointed at this protected installation and make its
        // LocalSystem identity explicit instead of trusting old configuration.
        Svc := OpenService(SCM, ReachServiceName, SERVICE_CHANGE_CONFIG);
        if Svc = 0 then
        begin
          ServiceLog('OpenService for update failed: ' +
            SysErrorMessage(GetLastError));
          Exit;
        end;
        try
          if not ChangeServiceConfig(Svc, SERVICE_WIN32_OWN_PROCESS,
            SERVICE_AUTO_START, SERVICE_ERROR_NORMAL, PChar(Path), nil, nil,
            nil, PChar(Account), nil, PChar(ReachServiceDisplay)) then
          begin
            ServiceLog('ChangeServiceConfig failed: ' +
              SysErrorMessage(GetLastError));
            Exit;
          end;
          Desc.lpDescription := PChar(ReachServiceDesc);
          ChangeServiceConfig2(Svc, SERVICE_CONFIG_DESCRIPTION, @Desc);
          Result := True;
          ServiceLog('Service updated; account LocalSystem, automatic start');
        finally
          CloseServiceHandle(Svc);
        end;
      end
      else
        ServiceLog('CreateService failed: ' + SysErrorMessage(GetLastError));
      Exit;
    end;
    try
      Desc.lpDescription := PChar(ReachServiceDesc);
      ChangeServiceConfig2(Svc, SERVICE_CONFIG_DESCRIPTION, @Desc);
      Result := True;
      ServiceLog('Service installed; account LocalSystem, automatic start');
      AllowUsersToStartService(Svc);  // Reach Out starts it again after Exit
      AllowSoftwareSas;  // Ctrl+Alt+Del from the helper (ReachLogon)
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

function StartInstalledService: Boolean;
var
  SCM, Svc: SC_HANDLE;
  Args: LPCWSTR;
begin
  Result := False;
  SCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
  if SCM = 0 then
  begin
    ServiceLog('OpenSCManager for service start failed: ' +
      SysErrorMessage(GetLastError));
    Exit;
  end;
  try
    Svc := OpenService(SCM, ReachServiceName, SERVICE_START);
    if Svc = 0 then
    begin
      ServiceLog('OpenService for start failed: ' +
        SysErrorMessage(GetLastError));
      Exit;
    end;
    try
      Args := nil;
      Result := StartService(Svc, 0, Args) or
        (GetLastError = ERROR_SERVICE_ALREADY_RUNNING);
      if Result then
        ServiceLog('Service start requested')
      else
        ServiceLog('StartService failed: ' + SysErrorMessage(GetLastError));
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

/// Gives an installed service the rights of ServiceSddl (an upgrade over an
/// older install, or /servicestop and /servicestart).
procedure SetUserStartRights;
var
  SCM, Svc: SC_HANDLE;
begin
  SCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
  if SCM = 0 then
    Exit;
  try
    Svc := OpenService(SCM, ReachServiceName, WRITE_DAC or READ_CONTROL);
    if Svc = 0 then
      Exit;
    try
      AllowUsersToStartService(Svc);
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

/// Reach.exe /servicestop (as administrator, from File > Exit): stops the
/// service and waits up to 15 s until it has. True when it is stopped.
function StopServiceNow: Boolean;
var
  SCM, Svc: SC_HANDLE;
  Status: SERVICE_STATUS;
  Until_: UInt64;
begin
  Result := False;
  SetUserStartRights;  // so Reach Out may start it again without admin
  SCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
  if SCM = 0 then
    Exit;
  try
    Svc := OpenService(SCM, ReachServiceName, SERVICE_STOP or SERVICE_QUERY_STATUS);
    if Svc = 0 then
      Exit(GetLastError = ERROR_SERVICE_DOES_NOT_EXIST);
    try
      if not ControlService(Svc, SERVICE_CONTROL_STOP, Status) and
        (GetLastError <> ERROR_SERVICE_NOT_ACTIVE) then
      begin
        ServiceLog('Stop requested by Reach Out failed: ' +
          SysErrorMessage(GetLastError));
        Exit;
      end;
      Until_ := GetTickCount64 + 15000;
      repeat
        if QueryServiceStatus(Svc, Status) and
          (Status.dwCurrentState = SERVICE_STOPPED) then
        begin
          ServiceLog('Service stopped from Reach Out (File > Exit)');
          Exit(True);
        end;
        Sleep(250);
      until GetTickCount64 >= Until_;
      ServiceLog('Service did not stop within 15 s (File > Exit)');
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

function ReachServiceStoppedButWanted: Boolean;
var
  SCM, Svc: SC_HANDLE;
  Status: SERVICE_STATUS;
  Config: LPQUERY_SERVICE_CONFIG;
  Need: DWORD;
begin
  Result := False;
  SCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
  if SCM = 0 then
    Exit;
  try
    Svc := OpenService(SCM, ReachServiceName, SERVICE_QUERY_STATUS or
      SERVICE_QUERY_CONFIG);
    if Svc = 0 then
      Exit;  // not installed
    try
      if not QueryServiceStatus(Svc, Status) or
        (Status.dwCurrentState <> SERVICE_STOPPED) then
        Exit;
      Need := 0;
      QueryServiceConfig(Svc, nil, 0, Need);
      if Need = 0 then
        Exit;
      GetMem(Config, Need);
      try
        if QueryServiceConfig(Svc, Config, Need, Need) then
          Result := Config^.dwStartType = SERVICE_AUTO_START;
      finally
        FreeMem(Config);
      end;
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

function StartReachServiceAsUser(out AAccessDenied: Boolean): Boolean;
var
  SCM, Svc: SC_HANDLE;
  Args: LPCWSTR;
begin
  Result := False;
  AAccessDenied := False;
  SCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
  if SCM = 0 then
    Exit;
  try
    Svc := OpenService(SCM, ReachServiceName, SERVICE_START);
    if Svc = 0 then
    begin
      AAccessDenied := GetLastError = ERROR_ACCESS_DENIED;
      Exit;
    end;
    try
      Args := nil;
      Result := StartService(Svc, 0, Args) or
        (GetLastError = ERROR_SERVICE_ALREADY_RUNNING);
      if not Result then
        AAccessDenied := GetLastError = ERROR_ACCESS_DENIED;
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

function UninstallService: Boolean;
var
  SCM, Svc: SC_HANDLE;
  Status: SERVICE_STATUS;
begin
  Result := False;
  SCM := OpenSCManager(nil, nil, SC_MANAGER_ALL_ACCESS);
  if SCM = 0 then
    Exit;
  try
    Svc := OpenService(SCM, ReachServiceName, SERVICE_ALL_ACCESS);
    if Svc = 0 then
      Exit(True);  // not installed
    try
      ControlService(Svc, SERVICE_CONTROL_STOP, Status);
      Result := DeleteService(Svc);
      if Result then
        ServiceLog('Service removed');
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

{ The service itself }

function ReachServiceRunning: Boolean;
var
  SCM, Svc: SC_HANDLE;
  Status: SERVICE_STATUS;
begin
  Result := False;
  SCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
  if SCM = 0 then
    Exit;
  try
    Svc := OpenService(SCM, ReachServiceName, SERVICE_QUERY_STATUS);
    if Svc = 0 then
      Exit;
    try
      Result := QueryServiceStatus(Svc, Status) and
        (Status.dwCurrentState = SERVICE_RUNNING);
    finally
      CloseServiceHandle(Svc);
    end;
  finally
    CloseServiceHandle(SCM);
  end;
end;

procedure SetState(AState: DWORD; AWaitHintMs: DWORD = 0);
begin
  GStatus.dwCurrentState := AState;
  if AState = SERVICE_START_PENDING then
    GStatus.dwControlsAccepted := 0
  else
    GStatus.dwControlsAccepted := SERVICE_ACCEPT_STOP or SERVICE_ACCEPT_SHUTDOWN;
  GStatus.dwWaitHint := AWaitHintMs;
  SetServiceStatus(GStatusHandle, GStatus);
end;

procedure ServiceHandler(AControl: DWORD); stdcall;
begin
  case AControl of
    SERVICE_CONTROL_STOP, SERVICE_CONTROL_SHUTDOWN:
      begin
        SetState(SERVICE_STOP_PENDING, 5000);
        SetEvent(GStopEvent);
      end;
    SERVICE_CONTROL_INTERROGATE:
      SetServiceStatus(GStatusHandle, GStatus);
  end;
end;

/// Keeps one agent alive in the active console session, relaunching it when the
/// session changes or the agent exits. Returns when GStopEvent is signalled.
procedure SuperviseAgent;
var
  Agent: THandle;
  AgentSession, Current: DWORD;
  Wait: DWORD;
  NextUserStart: UInt64;
  UserSince: UInt64;        // someone is signed in on the screen since (0 = no)
  TicketStartDone: Boolean; // Reach Out was started once for a restart ticket
  TicketStart: Boolean;
  // Sign-in screen client (Reach.exe /logon, ReachLogon)
  Logon: THandle;
  LogonSession: DWORD;
  LogonQuitAt, NextLogonTry: UInt64;
  LogonWhy, LastLogonWhy: string;
  QuitEvent, SasEvent: THandle;
  Handles: array[0..1] of THandle;
  HandleCount: DWORD;
  SignedIn: Boolean;
begin
  Agent := 0;
  AgentSession := $FFFFFFFF;
  NextUserStart := GetTickCount64 + 5000;  // let Windows finish the sign-in first
  UserSince := 0;
  TicketStartDone := False;
  Logon := 0;
  LogonSession := $FFFFFFFF;
  LogonQuitAt := 0;
  NextLogonTry := 0;
  QuitEvent := CreateSystemEvent(LogonQuitEventName);
  SasEvent := CreateSystemEvent(LogonSasEventName);
  AllowSoftwareSas;
  StartLogonServicePipe;  // Reach Out in Remote Desktop sessions (ReachLogon)
  ServiceUpdateStart;
  repeat
    Current := ActiveConsoleSession;

    // Agent gone? forget it.
    if (Agent <> 0) and (WaitForSingleObject(Agent, 0) = WAIT_OBJECT_0) then
    begin
      CloseHandle(Agent);
      Agent := 0;
    end;

    // Console session changed: drop the old agent so a fresh one takes the new
    // desktop (e.g. after a logon, logoff or fast-user-switch).
    if (Agent <> 0) and (Current <> AgentSession) then
    begin
      TerminateProcess(Agent, 0);
      CloseHandle(Agent);
      Agent := 0;
      ServiceLog('Console session changed to ' + IntToStr(Current) +
        '; relaunching agent');
    end;

    // No agent and a real session on the console: launch one.
    if (Agent = 0) and (Current <> $FFFFFFFF) then
      if LaunchAgentInSession(Current, '', Agent) then
        AgentSession := Current
      else
        Agent := 0;  // try again next tick

    // Service mode: Reach Out runs (in the tray) for whoever is signed in at
    // the console, started again when it was closed. Not more often than every
    // 15 s, so a Reach Out that cannot start does not make this loop busy.
    // Also once after a helper restarted this PC (a restart ticket waits): the
    // helper must find Reach Out again after the sign-in, even when it does
    // not start with Windows. A moment after the sign-in, so a Reach Out that
    // does start with Windows comes first.
    if (Current <> $FFFFFFFF) and SessionHasUser(Current) then
    begin
      if UserSince = 0 then
        UserSince := GetTickCount64;
    end
    else
      UserSince := 0;
    TicketStart := not TicketStartDone and (UserSince <> 0) and
      (GetTickCount64 - UserSince >= 8000) and not ServiceModeOn and
      not UserReachRunning(Current) and RestartTicketPending;
    if TicketStart then
    begin
      TicketStartDone := True;
      ServiceLog('Sign-in screen: starting Reach Out for the signed-in person, ' +
        'so the helper who restarted this PC can come back');
    end;
    if (Current <> $FFFFFFFF) and (GetTickCount64 >= NextUserStart) and
      (ServiceModeOn or TicketStart) and not UserReachRunning(Current) then
    begin
      LaunchUserReachInSession(Current);
      NextUserStart := GetTickCount64 + 15000;
    end;

    // Sign-in screen: nobody signed in on the screen and a helper may connect
    // (restart ticket, or unattended): run Reach Out there as SYSTEM until
    // someone signs in. It leaves by itself; the quit event and, after a few
    // seconds, TerminateProcess are the backup.
    if (Logon <> 0) and (WaitForSingleObject(Logon, 0) = WAIT_OBJECT_0) then
    begin
      CloseHandle(Logon);
      Logon := 0;
      LogonQuitAt := 0;
    end;
    // Signed in on the screen, or Reach Out already runs for someone in a
    // Remote Desktop session: that copy has the kept ID, the sign-in screen
    // copy must not take it back
    SignedIn := (Current = $FFFFFFFF) or SessionHasUser(Current) or
      UserReachRunningAnywhere;
    if SignedIn and (Current <> $FFFFFFFF) and (LastLogonWhy <> 'signed in') then
    begin
      // Once per sign-in: the sign-in screen copy is not needed now
      LastLogonWhy := 'signed in';
      ServiceLog(Format('Sign-in screen: someone is signed in (on the screen, ' +
        'session %d, or Reach Out runs in a Remote Desktop session)', [Current]));
    end
    else if not SignedIn and (LastLogonWhy = 'signed in') then
      LastLogonWhy := '';
    if (Logon <> 0) and (SignedIn or (Current <> LogonSession)) then
    begin
      if LogonQuitAt = 0 then
      begin
        if QuitEvent <> 0 then
          SetEvent(QuitEvent);
        LogonQuitAt := GetTickCount64 + 6000;
      end
      else if GetTickCount64 >= LogonQuitAt then
      begin
        TerminateProcess(Logon, 0);
        CloseHandle(Logon);
        Logon := 0;
        LogonQuitAt := 0;
        ServiceLog('Sign-in screen copy did not leave; stopped');
      end;
    end;
    if (Logon = 0) and not SignedIn and (GetTickCount64 >= NextLogonTry) then
    begin
      NextLogonTry := GetTickCount64 + 10000;
      if not LogonClientWhy(LogonWhy) then
      begin
        // Say once (per change) why nobody is waiting at the sign-in screen
        if LogonWhy <> LastLogonWhy then
          ServiceLog(Format('Sign-in screen (session %d, nobody signed in): ' +
            'Reach Out not started, %s', [Current, LogonWhy]));
        LastLogonWhy := LogonWhy;
      end
      else
      begin
        LastLogonWhy := '';
        if QuitEvent <> 0 then
          ResetEvent(QuitEvent);
        if LaunchSystemInSession(Current, '/logon', Logon) then
          LogonSession := Current
        else
          Logon := 0;
      end;
    end;

    // A Remote Desktop session with Reach Out was disconnected: move it to the
    // console so its screen keeps going (ReachRdpKeep); the agent follows it
    // through the console-session check above
    KeepRdpSessionsDrawing;

    // A new Reach.exe is in place (ReachServiceUpdate): stop, so the restart
    // helper starts the service again on the new build
    if ServiceUpdateRestartNow then
      Break;

    // Wait for the stop event, or a Ctrl+Alt+Del asked by the desktop broker
    // for a helper (SendSAS only works from a service)
    Handles[0] := GStopEvent;
    HandleCount := 1;
    if SasEvent <> 0 then
    begin
      Handles[1] := SasEvent;
      HandleCount := 2;
    end;
    Wait := WaitForMultipleObjects(HandleCount, PWOHandleArray(@Handles), False, 2000);
    if Wait = WAIT_OBJECT_0 + 1 then
    begin
      ResetEvent(SasEvent);
      SendSasNow;
    end;
  until Wait = WAIT_OBJECT_0;

  if Logon <> 0 then
  begin
    if QuitEvent <> 0 then
      SetEvent(QuitEvent);
    if WaitForSingleObject(Logon, 4000) <> WAIT_OBJECT_0 then
      TerminateProcess(Logon, 0);
    CloseHandle(Logon);
  end;
  StopLogonServicePipe;
  if QuitEvent <> 0 then
    CloseHandle(QuitEvent);
  if SasEvent <> 0 then
    CloseHandle(SasEvent);
  if Agent <> 0 then
  begin
    TerminateProcess(Agent, 0);
    CloseHandle(Agent);
  end;
end;

procedure ServiceMain(dwArgc: DWORD; lpszArgv: PLPWSTR); stdcall;
begin
  FillChar(GStatus, SizeOf(GStatus), 0);
  GStatus.dwServiceType := SERVICE_WIN32_OWN_PROCESS;
  GStatusHandle := RegisterServiceCtrlHandler(ReachServiceName, @ServiceHandler);
  if GStatusHandle = 0 then
    Exit;
  GStopEvent := CreateEvent(nil, True, False, nil);
  SetState(SERVICE_START_PENDING, 3000);
  SetState(SERVICE_RUNNING);
  ServiceLog('Service started');
  try
    SuperviseAgent;
  except
    on E: Exception do
      ServiceLog('Service loop error: ' + E.Message);
  end;
  ServiceLog('Service stopping');
  CloseHandle(GStopEvent);
  SetState(SERVICE_STOPPED);
end;

function RunService: Boolean;
var
  Table: array[0..1] of SERVICE_TABLE_ENTRY;
begin
  Table[0].lpServiceName := PChar(ReachServiceName);
  Table[0].lpServiceProc := @ServiceMain;
  Table[1].lpServiceName := nil;
  Table[1].lpServiceProc := nil;
  Result := StartServiceCtrlDispatcher(Table[0]);
  if not Result then
    ServiceLog('StartServiceCtrlDispatcher failed: ' +
      SysErrorMessage(GetLastError));
end;

function HandleServiceCommandLine: Boolean;
begin
  Result := True;
  if FindCmdLineSwitch('install', True) then
  begin
    if not InstallService or not StartInstalledService then
      ExitCode := 1
    else
      SetUserStartRights;  // also on an upgrade over an older install
  end
  else if FindCmdLineSwitch('servicestop', True) then
  begin
    if not StopServiceNow then
      ExitCode := 1;
  end
  else if FindCmdLineSwitch('servicestart', True) then
  begin
    SetUserStartRights;
    if not StartInstalledService then
      ExitCode := 1;
  end
  else if FindCmdLineSwitch('uninstall', True) then
  begin
    if not UninstallService then
      ExitCode := 1;
  end
  else if FindCmdLineSwitch('servicemodeon', True) then
  begin
    if not SetServiceMode(True) then
      ExitCode := 1;
  end
  else if FindCmdLineSwitch('servicemodeoff', True) then
  begin
    if not SetServiceMode(False) then
      ExitCode := 1;
  end
  else if FindCmdLineSwitch('service', True) then
  begin
    if not RunService then
      ExitCode := 1;
  end
  else
    Result := False;
end;

end.

unit ReachCapture;

{ Screen capture and input replay for the PC being helped, and the matching
  decoder for the helper's viewer.

  An update is a zlib blob of:
    [width:2][height:2][tiles:2] then per tile [x:2][y:2][w:2][h:2][w*h*3 BGR]
  Only 64x64 tiles that changed since the previous capture are included,
  unless a full frame is asked for. }

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, System.Types, System.ZLib,
  Vcl.Graphics, ReachFrames;

type
  TScreenCapturer = class
  private
    FCur: TBitmap;
    FPrev: TBitmap;
    FForceAll: Boolean;  // a full-screen sweep is in progress
    FSweep: Integer;     // next tile index of that sweep
    FDiag: string;       // what the last CaptureUpdate did (diagnostics)
    FDup: TObject;       // graphics-card capture (TDesktopDup), nil = use GDI
    FDupNextTry: UInt64; // when to try setting up graphics-card capture again
    FSource: string;     // 'gpu' or 'gdi': how the last picture was taken
    FSame: Boolean;      // the last Grab found nothing new (graphics-card capture)
    FArea: TRect;        // the screen being shared; empty = the main screen
    FAllowSecureDesktop: Boolean; // only the privileged service capture worker
    FVidW, FVidH: Integer; // size of the last video picture in FPrev, 0 = none
    /// Takes the current picture of the shared screen into FCur, cursor drawn in.
    function Grab(out W, H: Integer): Boolean;
  public
    property Diag: string read FDiag;
    /// 'gpu' or 'gdi': how the last picture was taken
    property Source: string read FSource;
    property AllowSecureDesktop: Boolean read FAllowSecureDesktop
      write FAllowSecureDesktop;
    constructor Create;
    destructor Destroy; override;
    /// Shares the screen at ARect (physical desktop coordinates), or the main
    /// screen when ARect is empty. Input is replayed onto the same screen.
    procedure SetArea(const ARect: TRect);
    /// Captures the primary screen. Returns the changed tiles as a compressed
    /// update, or an empty array when nothing changed.
    function CaptureUpdate(AFull: Boolean): TBytes;
    /// For H.264: takes the whole screen. True with the picture (BGRA rows,
    /// AStride apart, may be negative) when it changed or AFull is set.
    function CaptureVideo(AFull: Boolean; out ABits: PByte;
      out AStride, AW, AH: Integer): Boolean;
    /// For H.264: the picture the last CaptureVideo returned (still the same
    /// screen), so it can be encoded again to sharpen it after movement
    /// stopped. False when there is none (or the screen size changed).
    function LastVideo(out ABits: PByte; out AStride, AW, AH: Integer): Boolean;
  end;

/// Applies an update from CaptureUpdate to ABitmap, resizing it if needed.
procedure ApplyUpdate(ABitmap: TBitmap; const ABlob: TBytes);

/// False while Windows shows the secure desktop (a UAC prompt or the sign-in
/// screen), which a normal program cannot see.
function UserDesktopActive: Boolean;

/// Replays one input event on this PC with SendInput. Positions are relative
/// to the shared screen (see TScreenCapturer.SetArea).
procedure ReplayInput(const AEvent: TInputEvent);

/// Gaming mode: refresh rate (Hz) of the shared screen; 60 when Windows does
/// not say.
function SharedRefreshRate: Integer;

/// Gaming mode: True when a program (usually a game that took the mouse) has
/// hidden the mouse pointer on this PC.
function PointerHidden: Boolean;

/// A PC whose monitor is off or unplugged: Windows sees no screen and drops the
/// desktop to 640x480 or 800x600, which is what the helper then gets (already
/// at the sign-in screen). When the main screen is that small, this switches it
/// to the last good size seen on this PC, else 1920x1080, else the largest mode
/// the graphics card offers - for now only, not saved: the next monitor change
/// or restart puts Windows' own choice back. A normal size is remembered.
/// True when the size was changed; AInfo says what happened (for the log, ''
/// when there was nothing to do).
function FixHeadlessScreen(out AInfo: string): Boolean;

/// Starts the local privileged desktop broker used by ReachService's /agent
/// process. It does not register with the relay or create a Reach ID.
procedure StartPrivilegedDesktopAgent(ASessionId: DWORD);
procedure StopPrivilegedDesktopAgent;

/// Lets the current, already-consented Reach host session use privileged input
/// and secure-desktop capture. False revokes that session's broker permission.
procedure SetPrivilegedInputAllowed(AAllowed: Boolean);

/// True when the preinstalled system broker is reachable in this session.
function PrivilegedDesktopAgentAvailable: Boolean;

/// Top-left corner of the shared screen in physical desktop coordinates.
function SharedOrigin: TPoint;

const
  // Broker pipe commands for the sign-in screen support (ReachLogon). The
  // broker hands them to GBrokerExtra; 1 to 4 are this unit's own.
  BrokerCmdLogonConfig = 10;  // UTF-8 key=value lines; empty = forget
  BrokerCmdLogonTicket = 11;  // 'ticket=<64 hex>' (allowed session only)
  BrokerCmdLogonCheck  = 12;  // 'ticket=<64 hex>' [+ 'consume=1']; answer [ok:1]
  BrokerCmdSas         = 13;  // Ctrl+Alt+Del (allowed session only)

type
  /// Runs in the SYSTEM desktop broker for commands 10 and up. AAllowed: the
  /// client's Reach session was allowed (consent or unattended).
  TBrokerExtraHandler = function(ACommand: Byte; const ARequest: TBytes;
    AAllowed: Boolean; out AResponse: TBytes): Boolean;

var
  GBrokerExtra: TBrokerExtraHandler = nil;
  /// IT checks (ReachProbe): commands 20 to 22, admin work for the helper
  /// (clean system folders, end an elevated program, startup for all users).
  GBrokerProbe: TBrokerExtraHandler = nil;
  /// IT scripts (ReachScripts): commands 23 to 29, run a script as SYSTEM.
  GBrokerScript: TBrokerExtraHandler = nil;

/// Sends one command to the desktop broker of this session and waits for the
/// answer. False when there is no broker or it refused. The pipe is closed
/// again afterwards unless an allowed session holds it.
function BrokerCall(ACommand: Byte; const ARequest: TBytes;
  out AResponse: TBytes): Boolean;

implementation

uses
  Winapi.D3DCommon, Winapi.D3D11, Winapi.DXGI, Winapi.DXGI1_2, Winapi.DxgiType,
  Winapi.DxgiFormat, Winapi.ActiveX, Winapi.MultiMon, System.IOUtils, System.Win.Registry,
  ReachAgentLaunch;

const
  MOUSEEVENTF_XDOWN = $0080;  // not in Winapi.Windows
  MOUSEEVENTF_XUP   = $0100;

const
  TileSize = 64;
  DxgiWaitTimeout = HRESULT($887A0027);  // DXGI_ERROR_WAIT_TIMEOUT: no new frame
  MouseVirtualDesk = $4000;  // MOUSEEVENTF_VIRTUALDESK, not in Winapi.Windows
  // Most changed tiles to put in one frame. Keeps each frame small enough to
  // cross the UDP link reliably; larger changes spread over several frames.
  MaxTilesPerFrame = 64;
  // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
  DpiContextPerMonitorV2 = -4;
  PipeRejectRemoteClients = $00000008;
  PipeFirstInstance = $00080000;
  PipeCmdCapture = 1;
  PipeCmdInput = 2;
  PipeCmdAllow = 3;
  PipeCmdProbe = 4;
  PipeMaxPayload = 16 * 1024 * 1024;
  ProcessQueryLimitedInformation = $1000;

type
  TPipeRequest = packed record
    Command: Byte;
    Length: Cardinal;
  end;

  TPipeResponse = packed record
    Status: Byte;
    Length: Cardinal;
  end;

  TPipeCaptureRequest = packed record
    Full: Byte;
    Area: TRect;
  end;

  TPipeInputRequest = packed record
    Event: TInputEvent;
    Area: TRect;
  end;

  TGetNamedPipeClientProcessId = function(hNamedPipe: THandle;
    var ClientProcessId: ULONG): BOOL; stdcall;
var
  GPipeLock: TRTLCriticalSection;
  GPipeClient: THandle;
  GPipeSession: DWORD;
  GPipeAllowed: Boolean;
  GPipeRequested: Boolean;
  GAllowedHostSessions: Integer;
  GPipeName: string;
  GLastBrokerDiagAt: UInt64;

procedure BrokerDiagnostic(const AText: string);
var
  Dir, FileName: string;
begin
  if (GLastBrokerDiagAt <> 0) and
     (GetTickCount64 - GLastBrokerDiagAt < 10000) then
    Exit;
  GLastBrokerDiagAt := GetTickCount64;
  try
    Dir := TPath.Combine(GetEnvironmentVariable('LOCALAPPDATA'), 'Reach');
    TDirectory.CreateDirectory(Dir);
    FileName := TPath.Combine(Dir, 'ReachBroker.log');
    TFile.AppendAllText(FileName,
      FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + '  ' + AText + sLineBreak,
      TEncoding.UTF8);
  except
    // Diagnostics must never prevent a normal Reach session from starting.
  end;
end;

function GetNamedPipeClientProcessId(hNamedPipe: THandle;
  var ClientProcessId: ULONG): BOOL; stdcall;
  external 'kernel32.dll' name 'GetNamedPipeClientProcessId';

function ConvertStringSecurityDescriptorToSecurityDescriptorW(
  StringSecurityDescriptor: PWideChar; StringSDRevision: DWORD;
  var SecurityDescriptor: Pointer; SecurityDescriptorSize: PDWORD): BOOL; stdcall;
  external 'advapi32.dll' name 'ConvertStringSecurityDescriptorToSecurityDescriptorW';

function CancelSynchronousIo(hThread: THandle): BOOL; stdcall;
  external 'kernel32.dll' name 'CancelSynchronousIo';

function QueryProcessImagePath(hProcess: THandle; dwFlags: DWORD;
  lpExeName: PWideChar; var lpdwSize: DWORD): BOOL; stdcall;
  external 'kernel32.dll' name 'QueryFullProcessImageNameW';

procedure CloseBrokerPipe; forward;

function ReadExact(AHandle: THandle; var ABuffer; ACount: DWORD): Boolean;
var
  Done, Total: DWORD;
  P: PByte;
begin
  Result := False;
  Total := 0;
  P := @ABuffer;
  while Total < ACount do
  begin
    if not ReadFile(AHandle, P[Total], ACount - Total, Done, nil) or
       (Done = 0) then
      Exit;
    Inc(Total, Done);
  end;
  Result := True;
end;

function WriteExact(AHandle: THandle; const ABuffer; ACount: DWORD): Boolean;
var
  Done, Total: DWORD;
  P: PByte;
begin
  Result := False;
  Total := 0;
  P := @ABuffer;
  while Total < ACount do
  begin
    if not WriteFile(AHandle, P[Total], ACount - Total, Done, nil) or
       (Done = 0) then
      Exit;
    Inc(Total, Done);
  end;
  Result := True;
end;

function OpenBrokerPipe: Boolean;
var
  SessionId: DWORD;
begin
  Result := False;
  if GPipeClient <> INVALID_HANDLE_VALUE then
    Exit(True);
  if not ProcessIdToSessionId(GetCurrentProcessId, SessionId) then
    Exit;
  GPipeName := Format('\\.\pipe\ReachDesktop-%d', [SessionId]);
  if not WaitNamedPipe(PChar(GPipeName), 0) then
  begin
    BrokerDiagnostic(Format('No available broker pipe %s (error %d)',
      [GPipeName, GetLastError]));
    Exit;
  end;
  GPipeClient := CreateFile(PChar(GPipeName), GENERIC_READ or GENERIC_WRITE,
    0, nil, OPEN_EXISTING, 0, 0);
  Result := GPipeClient <> INVALID_HANDLE_VALUE;
  if not Result then
  begin
    BrokerDiagnostic(Format('Could not open broker pipe %s (error %d)',
      [GPipeName, GetLastError]));
    Exit;
  end;

  // The user-mode client cannot query a LocalSystem process's session on some
  // Windows configurations. Trust the session-specific, SYSTEM-created pipe;
  // the broker independently validates the client's session and image path.
  GPipeSession := SessionId;
  Result := True;
end;

procedure CloseBrokerPipe;
begin
  if GPipeClient <> INVALID_HANDLE_VALUE then
  begin
    CloseHandle(GPipeClient);
    GPipeClient := INVALID_HANDLE_VALUE;
  end;
  GPipeAllowed := False;
end;

function BrokerRequest(ACommand: Byte; const ARequest: TBytes;
  out AResponse: TBytes): Boolean;
var
  Req: TPipeRequest;
  Res: TPipeResponse;
begin
  Result := False;
  AResponse := nil;
  if Length(ARequest) > PipeMaxPayload then
    Exit;
  Req.Command := ACommand;
  Req.Length := Length(ARequest);
  if not OpenBrokerPipe or not WriteExact(GPipeClient, Req, SizeOf(Req)) then
  begin
    CloseBrokerPipe;
    Exit;
  end;
  if (Length(ARequest) > 0) and
     not WriteExact(GPipeClient, ARequest[0], Length(ARequest)) then
  begin
    CloseBrokerPipe;
    Exit;
  end;
  if not ReadExact(GPipeClient, Res, SizeOf(Res)) or
     (Res.Length > PipeMaxPayload) then
  begin
    CloseBrokerPipe;
    Exit;
  end;
  SetLength(AResponse, Res.Length);
  if (Res.Length > 0) and
     not ReadExact(GPipeClient, AResponse[0], Res.Length) then
  begin
    CloseBrokerPipe;
    Exit;
  end;
  Result := Res.Status = 0;
end;

function EnableBrokerLocked: Boolean;
var
  Data, Response: TBytes;
begin
  Result := False;
  if not GPipeRequested then
    Exit;
  SetLength(Data, 1);
  Data[0] := 1;
  GPipeAllowed := BrokerRequest(PipeCmdAllow, Data, Response);
  Result := GPipeAllowed;
end;

function BrokerClientIsReach(AHandle: THandle; ASessionId: DWORD;
  out AReason: string): Boolean;
var
  GetPid: TGetNamedPipeClientProcessId;
  Pid, ClientSession: ULONG;
  Proc: THandle;
  Buf: array[0..MAX_PATH * 4] of Char;
  N: DWORD;
  Err: DWORD;
  ReachPath, ClientPath: string;
begin
  Result := False;
  AReason := '';
  Pid := 0;
  GetPid := GetProcAddress(GetModuleHandle(kernel32),
    'GetNamedPipeClientProcessId');
  if not Assigned(GetPid) then
  begin
    AReason := 'GetNamedPipeClientProcessId is unavailable';
    Exit;
  end;
  if not GetPid(AHandle, Pid) or (Pid = 0) then
  begin
    Err := GetLastError;
    AReason := Format('Could not read client PID (error %d)', [Err]);
    Exit;
  end;
  if not ProcessIdToSessionId(Pid, ClientSession) then
  begin
    Err := GetLastError;
    AReason := Format('Could not read client session for PID %d (error %d)',
      [Pid, Err]);
    Exit;
  end;
  if ClientSession <> ASessionId then
  begin
    AReason := Format('Client PID %d is in session %d; broker is in session %d',
      [Pid, ClientSession, ASessionId]);
    Exit;
  end;
  Proc := OpenProcess(ProcessQueryLimitedInformation, False, Pid);
  if Proc = 0 then
  begin
    Err := GetLastError;
    AReason := Format('Could not query client PID %d (error %d)', [Pid, Err]);
    Exit;
  end;
  try
    N := Length(Buf);
    if not QueryProcessImagePath(Proc, 0, PWideChar(@Buf[0]), N) then
    begin
      Err := GetLastError;
      AReason := Format('Could not read image path for client PID %d (error %d)',
        [Pid, Err]);
      Exit;
    end;
    ClientPath := ExpandFileName(string(Buf));
    ReachPath := ExpandFileName(ParamStr(0));
    Result := SameText(ClientPath, ReachPath);
    if not Result then
      AReason := Format('Client PID %d path "%s" differs from broker path "%s"',
        [Pid, ClientPath, ReachPath]);
  finally
    CloseHandle(Proc);
  end;
end;

function InputDesktopHandle(out AName: string): HDESK;
var
  Buf: array[0..255] of Char;
  Needed: DWORD;
begin
  Result := OpenInputDesktop(0, False, GENERIC_READ or GENERIC_WRITE or
    DESKTOP_SWITCHDESKTOP or DESKTOP_CREATEWINDOW);
  AName := '';
  if Result <> 0 then
  begin
    Needed := 0;
    if GetUserObjectInformation(Result, UOI_NAME, @Buf[0], SizeOf(Buf), Needed) then
      AName := Buf;
  end;
end;

type
  TPrivilegedDesktopThread = class(TThread)
  private
    FSessionId: DWORD;
    FDesktop: HDESK;
    FDesktopName: string;
    FCapturer: TScreenCapturer;
    FAllowed: Boolean;
    FPipe: THandle;
    function AttachInputDesktop: Boolean;
    function HandleRequest(ACommand: Byte; const ARequest: TBytes;
      out AResponse: TBytes): Boolean;
    procedure ServeClient(AHandle: THandle);
  protected
    procedure Execute; override;
  public
    constructor Create(ASessionId: DWORD);
    destructor Destroy; override;
  end;

var
  GPrivilegedThread: TPrivilegedDesktopThread;

type
  TTileHeader = packed record
    X, Y, W, H: Word;
  end;

  TSetThreadDpiAwarenessContext = function(AContext: NativeInt): NativeInt; stdcall;

var
  GSetDpiContext: TSetThreadDpiAwarenessContext;
  GSetDpiContextLoaded: Boolean;
  GArea: TRect;  // shared screen for input replay; empty = the main screen

/// Switches this thread to per-monitor DPI awareness and returns the old
/// setting (0 when Windows is too old to have it). Screen size, capture and
/// input replay then always use real pixels, whatever DPI mode the calling
/// code or window happens to be in, so the picture never changes size from one
/// capture to the next.
function EnterPhysicalPixels: NativeInt;
begin
  if not GSetDpiContextLoaded then
  begin
    @GSetDpiContext := GetProcAddress(GetModuleHandle(user32),
      'SetThreadDpiAwarenessContext');
    GSetDpiContextLoaded := True;
  end;
  if Assigned(GSetDpiContext) then
    Result := GSetDpiContext(DpiContextPerMonitorV2)
  else
    Result := 0;
end;

procedure LeavePhysicalPixels(AOld: NativeInt);
begin
  if (AOld <> 0) and Assigned(GSetDpiContext) then
    GSetDpiContext(AOld);
end;

/// True when the normal user desktop is the one receiving input. It is False
/// while Windows shows the secure desktop (a UAC prompt or the sign-in screen),
/// which a normal program cannot capture. Capturing anyway gives a dimmed or
/// stale picture that flickers, so the caller holds the last frame instead.
function UserDesktopActive: Boolean;
var
  Desk: HDESK;
  Name: array[0..63] of Char;
  Needed: DWORD;
begin
  // Only the secure desktop ("Winlogon": a UAC prompt, the sign-in or lock
  // screen) is off limits. Everything else, including when an elevated window is
  // in front, is captured normally. If we cannot tell, we capture rather than
  // freeze the picture - a brief dim during a prompt is far better than a stuck
  // screen whenever an admin window has focus.
  Desk := OpenInputDesktop(0, False, GENERIC_READ);
  if Desk = 0 then
  begin
    // When the elevated broker has been authorized for this session, an
    // inaccessible input desktop is treated as secure and delegated to it.
    Exit(not GPipeAllowed);
  end;
  try
    Needed := 0;
    if GetUserObjectInformation(Desk, UOI_NAME, @Name[0], SizeOf(Name), Needed) then
      Result := not SameText(Name, 'Winlogon')
    else
      Result := True;
  finally
    CloseDesktop(Desk);
  end;
end;

/// Size of the primary screen in real pixels.
procedure PrimaryScreenSize(out W, H: Integer);
var
  Old: NativeInt;
begin
  Old := EnterPhysicalPixels;
  try
    W := GetSystemMetrics(SM_CXSCREEN);
    H := GetSystemMetrics(SM_CYSCREEN);
  finally
    LeavePhysicalPixels(Old);
  end;
end;

/// First scanline and the byte distance to the next one (negative for
/// bottom-up bitmaps). Avoids calling ScanLine for every row.
procedure GetRows(ABitmap: TBitmap; out ARow0: PByte; out AStride: NativeInt);
begin
  ARow0 := ABitmap.ScanLine[0];
  AStride := NativeInt(ABitmap.ScanLine[1]) - NativeInt(ARow0);
end;

type
  /// Screen capture through the graphics card (DXGI Desktop Duplication, Windows
  /// 8 and later). Much cheaper than GDI's BitBlt of the whole screen, which
  /// forces a slow read-back every frame. Primary screen only, like the GDI path.
  TDesktopDup = class
  private
    FDevice: ID3D11Device;
    FContext: ID3D11DeviceContext;
    FDup: IDXGIOutputDuplication;
    FStaging: ID3D11Texture2D;
    FW, FH: Integer;
    FClean: TBytes;      // the last screen picture, BGRA, without the cursor
    FHaveClean: Boolean;
    FDelivered: Boolean; // FClean was copied into the bitmap at least once
  public
    /// Raises when graphics-card capture is not possible here.
    constructor Create(AX, AY, AW, AH: Integer);
    /// Puts the current screen into ABitmap (AW x AH, pf32bit). False when no
    /// picture is available yet; ALost then says whether this capture is broken
    /// (a desktop switch or resolution change) and must be set up again.
    /// ASame: Windows reported nothing new (no picture, no mouse move) since
    /// the last call, so ABitmap was left as it was (it already holds it).
    function CopyTo(ABitmap: TBitmap; out ALost, ASame: Boolean): Boolean;
  end;

procedure DxCheck(AHr: HRESULT; const AWhat: string);
begin
  if Failed(AHr) then
    raise Exception.CreateFmt('%s failed (0x%.8x)', [AWhat, Cardinal(AHr)]);
end;

constructor TDesktopDup.Create(AX, AY, AW, AH: Integer);
var
  Level: D3D_FEATURE_LEVEL;
  DxgiDev: IDXGIDevice;
  Adapter: IDXGIAdapter;
  Output: IDXGIOutput;
  Output1: IDXGIOutput1;
  OutDesc: TDXGIOutputDesc;
  DupDesc: DXGI_OUTDUPL_DESC;
  TexDesc: D3D11_TEXTURE2D_DESC;
  I: UINT;
  Found: Boolean;
begin
  inherited Create;
  FW := AW;
  FH := AH;
  DxCheck(D3D11CreateDevice(nil, D3D_DRIVER_TYPE_HARDWARE, 0,
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, nil, 0, D3D11_SDK_VERSION, FDevice, Level,
    FContext), 'D3D11CreateDevice');
  if not Supports(FDevice, IDXGIDevice, DxgiDev) then
    raise Exception.Create('No DXGI device');
  DxCheck(DxgiDev.GetAdapter(Adapter), 'GetAdapter');
  // The shared screen is the output whose desktop starts at AX,AY (0,0 = main)
  Found := False;
  I := 0;
  while Adapter.EnumOutputs(I, Output) = S_OK do
  begin
    if Succeeded(Output.GetDesc(OutDesc)) and OutDesc.AttachedToDesktop then
      if (OutDesc.DesktopCoordinates.Left = AX) and
         (OutDesc.DesktopCoordinates.Top = AY) then
      begin
        Found := True;
        Break;
      end;
    Output := nil;
    Inc(I);
  end;
  if not Found then
    raise Exception.Create('That screen is not on this graphics card');
  if not Supports(Output, IDXGIOutput1, Output1) then
    raise Exception.Create('No IDXGIOutput1');
  DxCheck(Output1.DuplicateOutput(FDevice, FDup), 'DuplicateOutput');
  FDup.GetDesc(DupDesc);
  if (DupDesc.ModeDesc.Width <> UINT(AW)) or (DupDesc.ModeDesc.Height <> UINT(AH)) or
     ((DupDesc.Rotation <> DXGI_MODE_ROTATION_IDENTITY) and
      (DupDesc.Rotation <> DXGI_MODE_ROTATION_UNSPECIFIED)) then
    raise Exception.Create('Screen size or rotation not supported');
  // A CPU-readable copy of the screen texture
  FillChar(TexDesc, SizeOf(TexDesc), 0);
  TexDesc.Width := AW;
  TexDesc.Height := AH;
  TexDesc.MipLevels := 1;
  TexDesc.ArraySize := 1;
  TexDesc.Format := DXGI_FORMAT_B8G8R8A8_UNORM;
  TexDesc.SampleDesc.Count := 1;
  TexDesc.Usage := D3D11_USAGE_STAGING;
  TexDesc.CPUAccessFlags := D3D11_CPU_ACCESS_READ;
  DxCheck(FDevice.CreateTexture2D(TexDesc, nil, FStaging), 'CreateTexture2D');
  SetLength(FClean, AW * AH * 4);
end;

function TDesktopDup.CopyTo(ABitmap: TBitmap; out ALost, ASame: Boolean): Boolean;
var
  Info: DXGI_OUTDUPL_FRAME_INFO;
  Res: IDXGIResource;
  Tex: ID3D11Texture2D;
  Hr: HRESULT;
  Mapped: D3D11_MAPPED_SUBRESOURCE;
  Row: Integer;
  Src, Row0: PByte;
  Stride: NativeInt;
begin
  Result := False;
  ALost := False;
  ASame := False;
  Res := nil;
  Hr := FDup.AcquireNextFrame(0, Info, Res);
  if Hr = DxgiWaitTimeout then
  begin
    // Nothing new on screen and the mouse did not move either: the bitmap
    // still holds the last picture. Gaming mode asks hundreds of times a
    // second, so skipping the 8 MB copy (and the compare after it) matters.
    if FHaveClean and FDelivered and (ABitmap.Width = FW) and (ABitmap.Height = FH) then
    begin
      ASame := True;
      Result := True;
      Exit;
    end;
  end
  else if Failed(Hr) then
  begin
    ALost := True;
    Exit;
  end
  else
    try
      // LastPresentTime 0 means only the mouse moved; the picture is the same
      if ((Info.LastPresentTime.QuadPart <> 0) or not FHaveClean) and
         Supports(Res, ID3D11Texture2D, Tex) then
      begin
        FContext.CopyResource(FStaging, Tex);
        if Succeeded(FContext.Map(FStaging, 0, D3D11_MAP_READ, 0, Mapped)) then
          try
            Src := Mapped.pData;
            for Row := 0 to FH - 1 do
              Move((Src + NativeInt(Row) * NativeInt(Mapped.RowPitch))^,
                FClean[Row * FW * 4], FW * 4);
            FHaveClean := True;
          finally
            FContext.Unmap(FStaging, 0);
          end;
      end;
    finally
      Tex := nil;
      Res := nil;
      FDup.ReleaseFrame;
    end;
  if not FHaveClean or (ABitmap.Width <> FW) or (ABitmap.Height <> FH) then
    Exit;
  GetRows(ABitmap, Row0, Stride);
  for Row := 0 to FH - 1 do
    Move(FClean[Row * FW * 4], (Row0 + NativeInt(Row) * Stride)^, FW * 4);
  FDelivered := True;
  Result := True;
end;

{ TScreenCapturer }

constructor TScreenCapturer.Create;
begin
  inherited Create;
  FAllowSecureDesktop := False;
  FCur := TBitmap.Create;
  FCur.PixelFormat := pf32bit;
  FPrev := TBitmap.Create;
  FPrev.PixelFormat := pf32bit;
  FForceAll := True;  // first frame is a full picture
  // A new session starts on the main screen. GArea outlives the previous
  // session's capturer, so without this a screen picked then would still
  // offset the input of this session.
  GArea := Rect(0, 0, 0, 0);
end;

procedure TScreenCapturer.SetArea(const ARect: TRect);
begin
  FArea := ARect;
  GArea := ARect;
  FreeAndNil(FDup);     // graphics-card capture is per screen: set it up again
  FDupNextTry := 0;
  FCur.SetSize(0, 0);   // forces a full picture of the new screen
end;

function SharedOrigin: TPoint;
begin
  if GArea.IsEmpty then
    Result := Point(0, 0)
  else
    Result := GArea.TopLeft;
end;

destructor TScreenCapturer.Destroy;
begin
  FDup.Free;
  FCur.Free;
  FPrev.Free;
  inherited;
end;

{ TPrivilegedDesktopThread }

constructor TPrivilegedDesktopThread.Create(ASessionId: DWORD);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FSessionId := ASessionId;
  FDesktop := 0;
  FPipe := INVALID_HANDLE_VALUE;
  FCapturer := nil;
end;

destructor TPrivilegedDesktopThread.Destroy;
begin
  FCapturer.Free;
  if FDesktop <> 0 then
    CloseDesktop(FDesktop);
  inherited;
end;

function TPrivilegedDesktopThread.AttachInputDesktop: Boolean;
var
  Desk: HDESK;
  Name: string;
begin
  Result := False;
  Desk := InputDesktopHandle(Name);
  if Desk = 0 then
    Exit;
  if (FDesktop <> 0) and SameText(Name, FDesktopName) then
  begin
    CloseDesktop(Desk);
    Exit(True);
  end;
  if not SetThreadDesktop(Desk) then
  begin
    CloseDesktop(Desk);
    Exit;
  end;
  if FDesktop <> 0 then
    CloseDesktop(FDesktop);
  FDesktop := Desk;
  FDesktopName := Name;
  Result := True;
end;

function TPrivilegedDesktopThread.HandleRequest(ACommand: Byte;
  const ARequest: TBytes; out AResponse: TBytes): Boolean;
var
  Allowed: Byte;
  Event: TInputEvent;
  CaptureRequest: TPipeCaptureRequest;
  InputRequest: TPipeInputRequest;
begin
  Result := False;
  AResponse := nil;
  case ACommand of
    PipeCmdProbe:
      begin
        Result := Length(ARequest) = 0;
      end;
    PipeCmdAllow:
      begin
        if Length(ARequest) <> 1 then
          Exit;
        Allowed := ARequest[0];
        if Allowed > 1 then
          Exit;
        FAllowed := Allowed <> 0;
        Result := True;
      end;
    PipeCmdCapture:
      begin
        if not FAllowed or (Length(ARequest) <> SizeOf(CaptureRequest)) or
           not AttachInputDesktop then
          Exit;
        Move(ARequest[0], CaptureRequest, SizeOf(CaptureRequest));
        if FCapturer = nil then
        begin
          FCapturer := TScreenCapturer.Create;
          FCapturer.AllowSecureDesktop := True;
        end;
        if (FCapturer.FArea.Left <> CaptureRequest.Area.Left) or
           (FCapturer.FArea.Top <> CaptureRequest.Area.Top) or
           (FCapturer.FArea.Right <> CaptureRequest.Area.Right) or
           (FCapturer.FArea.Bottom <> CaptureRequest.Area.Bottom) then
          FCapturer.SetArea(CaptureRequest.Area);
        AResponse := FCapturer.CaptureUpdate(CaptureRequest.Full <> 0);
        Result := True;
      end;
    PipeCmdInput:
      begin
        if not FAllowed or (Length(ARequest) <> SizeOf(InputRequest)) or
           not AttachInputDesktop then
          Exit;
        Move(ARequest[0], InputRequest, SizeOf(InputRequest));
        if FCapturer = nil then
        begin
          FCapturer := TScreenCapturer.Create;
          FCapturer.AllowSecureDesktop := True;
        end;
        if (FCapturer.FArea.Left <> InputRequest.Area.Left) or
           (FCapturer.FArea.Top <> InputRequest.Area.Top) or
           (FCapturer.FArea.Right <> InputRequest.Area.Right) or
           (FCapturer.FArea.Bottom <> InputRequest.Area.Bottom) then
          FCapturer.SetArea(InputRequest.Area);
        Event := InputRequest.Event;
        ReplayInput(Event);  // this process is the service-side SYSTEM broker
        Result := True;
      end;
  else
    // Sign-in screen support (ReachLogon): settings, restart tickets, SAS
    if (ACommand >= 20) and (ACommand <= 22) then
    begin
      if Assigned(GBrokerProbe) then
        Result := GBrokerProbe(ACommand, ARequest, FAllowed, AResponse);
    end
    else if (ACommand >= 23) and (ACommand <= 29) then
    begin
      if Assigned(GBrokerScript) then
        Result := GBrokerScript(ACommand, ARequest, FAllowed, AResponse);
    end
    else if (ACommand >= BrokerCmdLogonConfig) and Assigned(GBrokerExtra) then
      Result := GBrokerExtra(ACommand, ARequest, FAllowed, AResponse);
  end;
end;

procedure TPrivilegedDesktopThread.ServeClient(AHandle: THandle);
var
  Req: TPipeRequest;
  Res: TPipeResponse;
  RequestData, ResponseData: TBytes;
  OK: Boolean;
begin
  FAllowed := False;
  while not Terminated do
  begin
    if not ReadExact(AHandle, Req, SizeOf(Req)) or
       (Req.Length > PipeMaxPayload) then
      Break;
    SetLength(RequestData, Req.Length);
    if (Req.Length > 0) and
       not ReadExact(AHandle, RequestData[0], Req.Length) then
      Break;
    try
      OK := HandleRequest(Req.Command, RequestData, ResponseData);
    except
      OK := False;
      ResponseData := nil;
    end;
    Res.Status := Ord(not OK);
    Res.Length := Length(ResponseData);
    if not WriteExact(AHandle, Res, SizeOf(Res)) then
      Break;
    if (Res.Length > 0) and
       not WriteExact(AHandle, ResponseData[0], Res.Length) then
      Break;
  end;
  FAllowed := False;
end;

procedure TPrivilegedDesktopThread.Execute;
var
  SA: SECURITY_ATTRIBUTES;
  SecurityDescriptor: Pointer;
  SDSize: DWORD;
  PipeName: string;
  Connected: BOOL;
  Hr: HRESULT;
  LastPipeError: DWORD;
  LastPipeErrorAt, LastRejectedClientAt: UInt64;
  PipeReadyLogged: Boolean;
  RejectReason: string;
begin
  Hr := CoInitializeEx(nil, COINIT_MULTITHREADED);
  FCapturer := TScreenCapturer.Create;
  FCapturer.AllowSecureDesktop := True;
  PipeName := Format('\\.\pipe\ReachDesktop-%d', [FSessionId]);
  LastPipeErrorAt := 0;
  LastRejectedClientAt := 0;
  PipeReadyLogged := False;
  SecurityDescriptor := nil;
  SDSize := 0;
  try
    if not ConvertStringSecurityDescriptorToSecurityDescriptorW(
      'D:P(A;;GA;;;SY)(A;;GRGW;;;IU)', 1, SecurityDescriptor, @SDSize) then
    begin
      ServiceLog('Desktop broker security descriptor failed: ' +
        SysErrorMessage(GetLastError));
      Exit;
    end;
    try
      FillChar(SA, SizeOf(SA), 0);
      SA.nLength := SizeOf(SA);
      SA.lpSecurityDescriptor := SecurityDescriptor;
      SA.bInheritHandle := False;
      while not Terminated do
      begin
        FPipe := CreateNamedPipe(PChar(PipeName), PIPE_ACCESS_DUPLEX or
          PipeFirstInstance,
          PIPE_TYPE_BYTE or PIPE_READMODE_BYTE or PIPE_WAIT or
          PipeRejectRemoteClients, 1, 1024 * 1024, 64 * 1024, 1000, @SA);
        if FPipe = INVALID_HANDLE_VALUE then
        begin
          LastPipeError := GetLastError;
          if (LastPipeErrorAt = 0) or
             (GetTickCount64 - LastPipeErrorAt >= 10000) then
          begin
            ServiceLog('Desktop broker pipe creation failed in session ' +
              IntToStr(FSessionId) + ': ' + SysErrorMessage(LastPipeError));
            LastPipeErrorAt := GetTickCount64;
          end;
          Sleep(1000);
          Continue;
        end;
        if not PipeReadyLogged then
        begin
          ServiceLog('Desktop broker pipe ready in session ' +
            IntToStr(FSessionId));
          PipeReadyLogged := True;
        end;
        Connected := ConnectNamedPipe(FPipe, nil) or
          (GetLastError = ERROR_PIPE_CONNECTED);
        if Connected then
        begin
          if BrokerClientIsReach(FPipe, FSessionId, RejectReason) then
            ServeClient(FPipe)
          else if (LastRejectedClientAt = 0) or
                  (GetTickCount64 - LastRejectedClientAt >= 10000) then
          begin
            ServiceLog('Desktop broker rejected a client: ' + RejectReason);
            LastRejectedClientAt := GetTickCount64;
          end;
        end;
        DisconnectNamedPipe(FPipe);
        CloseHandle(FPipe);
        FPipe := INVALID_HANDLE_VALUE;
      end;
    finally
      LocalFree(HLOCAL(SecurityDescriptor));
    end;
  finally
    if FPipe <> INVALID_HANDLE_VALUE then
    begin
      CloseHandle(FPipe);
      FPipe := INVALID_HANDLE_VALUE;
    end;
    if Succeeded(Hr) then
      CoUninitialize;
  end;
end;

procedure StartPrivilegedDesktopAgent(ASessionId: DWORD);
begin
  if GPrivilegedThread <> nil then
  begin
    if WaitForSingleObject(GPrivilegedThread.Handle, 0) <> WAIT_OBJECT_0 then
      Exit;
    FreeAndNil(GPrivilegedThread);
  end;
  GPrivilegedThread := TPrivilegedDesktopThread.Create(ASessionId);
  GPrivilegedThread.Start;
end;

procedure StopPrivilegedDesktopAgent;
begin
  if GPrivilegedThread = nil then
    Exit;
  GPrivilegedThread.Terminate;
  CancelSynchronousIo(GPrivilegedThread.Handle);
  WaitForSingleObject(GPrivilegedThread.Handle, INFINITE);
  FreeAndNil(GPrivilegedThread);
end;

procedure SetPrivilegedInputAllowed(AAllowed: Boolean);
var
  Data, Response: TBytes;
  AllowedByte: Byte;
begin
  EnterCriticalSection(GPipeLock);
  try
    if AAllowed then
    begin
      Inc(GAllowedHostSessions);
      GPipeRequested := True;
      AllowedByte := 1;
      SetLength(Data, 1);
      Data[0] := AllowedByte;
      GPipeAllowed := BrokerRequest(PipeCmdAllow, Data, Response);
    end
    else
    begin
      if GAllowedHostSessions > 0 then
        Dec(GAllowedHostSessions);
      if GAllowedHostSessions = 0 then
      begin
        GPipeRequested := False;
        AllowedByte := 0;
        SetLength(Data, 1);
        Data[0] := AllowedByte;
        if GPipeClient <> INVALID_HANDLE_VALUE then
          BrokerRequest(PipeCmdAllow, Data, Response);
        GPipeAllowed := False;
        CloseBrokerPipe;
      end;
    end;
  finally
    LeaveCriticalSection(GPipeLock);
  end;
end;

function BrokerCall(ACommand: Byte; const ARequest: TBytes;
  out AResponse: TBytes): Boolean;
begin
  EnterCriticalSection(GPipeLock);
  try
    Result := BrokerRequest(ACommand, ARequest, AResponse);
    if not GPipeAllowed then
      CloseBrokerPipe;  // the sole pipe instance must stay free for others
  finally
    LeaveCriticalSection(GPipeLock);
  end;
end;

function PrivilegedDesktopAgentAvailable: Boolean;
var
  Response: TBytes;
begin
  EnterCriticalSection(GPipeLock);
  try
    Result := GPipeAllowed or BrokerRequest(PipeCmdProbe, nil, Response);
    if not GPipeAllowed then
      CloseBrokerPipe; // the probe must not hold the sole service pipe instance
  finally
    LeaveCriticalSection(GPipeLock);
  end;
end;

function TScreenCapturer.Grab(out W, H: Integer): Boolean;
var
  DC: HDC;
  OldDpi: NativeInt;
  Ok: BOOL;
  Lost: Boolean;
  OX, OY: Integer;    // top-left of the shared screen on the desktop
  Ci: TCursorInfo;
  Ii: TIconInfo;
begin
  Result := False;
  // While a UAC prompt or the sign-in screen is up, this (non-SYSTEM) program
  // cannot see it. Hold the last good picture rather than sending a dimmed or
  // frozen one, which is what made the helper's view flash during UAC prompts.
  if not UserDesktopActive and not FAllowSecureDesktop then
  begin
    FDiag := 'skip: secure desktop';
    Exit;
  end;
  if FArea.IsEmpty then
  begin
    PrimaryScreenSize(W, H);
    OX := 0;
    OY := 0;
  end
  else
  begin
    W := FArea.Width;
    H := FArea.Height;
    OX := FArea.Left;
    OY := FArea.Top;
  end;
  if (W < 2) or (H < 2) then
  begin
    FDiag := 'skip: bad size';
    Exit;
  end;
  if (FCur.Width <> W) or (FCur.Height <> H) then
  begin
    FCur.SetSize(W, H);
    FPrev.SetSize(W, H);
    FForceAll := True;   // the whole new-sized screen must be sent
    FSweep := 0;
    FreeAndNil(FDup);    // set up graphics-card capture again for the new size
    FDupNextTry := 0;
  end;

  OldDpi := EnterPhysicalPixels;
  try
    // Graphics-card capture first; GDI's BitBlt when that is not possible
    Ok := False;
    FSame := False;
    if (FDup = nil) and (TThread.GetTickCount64 >= FDupNextTry) then
      try
        FDup := TDesktopDup.Create(OX, OY, W, H);
      except
        FDup := nil;
        FDupNextTry := TThread.GetTickCount64 + 5000;  // not here; try again later
      end;
    if FDup <> nil then
    begin
      Ok := TDesktopDup(FDup).CopyTo(FCur, Lost, FSame);
      if Lost then
      begin
        // Desktop switch (UAC, lock) or resolution change: set it up again
        FreeAndNil(FDup);
        FDupNextTry := TThread.GetTickCount64 + 500;
      end;
    end;
    if Ok then
      FSource := 'gpu'
    else
    begin
      FSource := 'gdi';
      DC := GetDC(0);
      try
        Ok := BitBlt(FCur.Canvas.Handle, 0, 0, W, H, DC, OX, OY, SRCCOPY);
      finally
        ReleaseDC(0, DC);
      end;
    end;
    // BitBlt does not include the mouse pointer. Draw it in, so the helper sees
    // the cursor move - without it a still screen looks frozen even though the
    // link is fine, which reads as "not responsive". Wrapped so a failure here can
    // never abort the whole capture (that would stop all frames). Not when
    // nothing changed: FCur already has the pointer at that same place.
    if Ok and not FSame then
    try
      Ci.cbSize := SizeOf(Ci);
      if GetCursorInfo(Ci) and (Ci.flags = CURSOR_SHOWING) and (Ci.hCursor <> 0) then
      begin
        FillChar(Ii, SizeOf(Ii), 0);
        if GetIconInfo(Ci.hCursor, Ii) then
        begin
          DrawIconEx(FCur.Canvas.Handle, Ci.ptScreenPos.X - OX - Integer(Ii.xHotspot),
            Ci.ptScreenPos.Y - OY - Integer(Ii.yHotspot), Ci.hCursor, 0, 0, 0, 0, DI_NORMAL);
          if Ii.hbmColor <> 0 then
            DeleteObject(Ii.hbmColor);
          if Ii.hbmMask <> 0 then
            DeleteObject(Ii.hbmMask);
        end;
      end;
    except
      // ignore cursor-draw problems; the frame itself is fine
    end;
  finally
    LeavePhysicalPixels(OldDpi);
  end;
  if not Ok then
  begin
    FDiag := 'skip: BitBlt failed';
    Exit;  // capture failed (e.g. a desktop switch this instant): keep the last
  end;
  Result := True;
end;

function TScreenCapturer.CaptureVideo(AFull: Boolean; out ABits: PByte;
  out AStride, AW, AH: Integer): Boolean;
var
  W, H, Row: Integer;
  CurRow0, PrevRow0: PByte;
  CurStride, PrevStride: NativeInt;
  Changed: Boolean;
begin
  // H.264 needs the whole picture; only say "encode" when something changed
  Result := False;
  if not UserDesktopActive then
    Exit; // secure-desktop frames are requested from the privileged broker as tiles
  if not Grab(W, H) then
    Exit;
  GetRows(FCur, CurRow0, CurStride);
  GetRows(FPrev, PrevRow0, PrevStride);
  Changed := AFull or FForceAll;
  if FSame and not Changed then
  begin
    FDiag := Format('%s, video, no change (W=%d H=%d)', [FSource, W, H]);
    Exit;  // Windows says nothing new: no need to compare 8 MB
  end;
  if not Changed then
    for Row := 0 to H - 1 do
      if not CompareMem(CurRow0 + Row * CurStride, PrevRow0 + Row * PrevStride,
        W * 4) then
      begin
        Changed := True;
        Break;
      end;
  if not Changed then
  begin
    FDiag := Format('%s, video, no change (W=%d H=%d)', [FSource, W, H]);
    Exit;
  end;
  for Row := 0 to H - 1 do
    Move((CurRow0 + Row * CurStride)^, (PrevRow0 + Row * PrevStride)^, W * 4);
  FForceAll := False;
  FSweep := 0;
  FDiag := Format('%s, video frame (W=%d H=%d)', [FSource, W, H]);
  FVidW := W;
  FVidH := H;
  ABits := CurRow0;
  AStride := CurStride;
  AW := W;
  AH := H;
  Result := True;
end;

function TScreenCapturer.LastVideo(out ABits: PByte; out AStride, AW,
  AH: Integer): Boolean;
var
  Stride: NativeInt;
begin
  Result := (FVidW > 0) and not FForceAll and (FPrev.Width = FVidW) and
    (FPrev.Height = FVidH);
  if not Result then
    Exit;
  GetRows(FPrev, ABits, Stride);
  AStride := Stride;
  AW := FVidW;
  AH := FVidH;
end;

function TScreenCapturer.CaptureUpdate(AFull: Boolean): TBytes;
var
  W, H, TX, TY, Row, Col: Integer;
  TilesX, TilesY, TotalTiles, Idx: Integer;
  CurRow0, PrevRow0, Src, Old: PByte;
  CurStride, PrevStride: NativeInt;
  Tile: TTileHeader;
  Changed: Boolean;
  Count, Size: Word;
  Raw: TMemoryStream;
  RawBytes: TBytes;
  Line: TBytes;
begin
  Result := nil;
  FVidW := 0;  // tiles change FPrev: no video picture to sharpen any more
  if not UserDesktopActive and not FAllowSecureDesktop then
  begin
    EnterCriticalSection(GPipeLock);
    try
      if not GPipeAllowed then
        EnableBrokerLocked;
      if GPipeAllowed then
      begin
        SetLength(RawBytes, SizeOf(TPipeCaptureRequest));
        FillChar(RawBytes[0], SizeOf(TPipeCaptureRequest), 0);
        RawBytes[0] := Ord(AFull);
        Move(GArea, RawBytes[SizeOf(Byte)], SizeOf(GArea));
        if BrokerRequest(PipeCmdCapture, RawBytes, Result) then
          Exit;
        CloseBrokerPipe;
      end;
    finally
      LeaveCriticalSection(GPipeLock);
    end;
    Exit; // never fall back to the ordinary process on Winlogon
  end;
  if not Grab(W, H) then
    Exit;

  GetRows(FCur, CurRow0, CurStride);
  GetRows(FPrev, PrevRow0, PrevStride);
  SetLength(Line, TileSize * 3);

  if AFull then
  begin
    FForceAll := True;   // (re)start a full sweep from the top
    FSweep := 0;
  end;

  TilesX := (W + TileSize - 1) div TileSize;
  TilesY := (H + TileSize - 1) div TileSize;
  TotalTiles := TilesX * TilesY;

  Raw := TMemoryStream.Create;
  try
    Size := W;
    Raw.WriteBuffer(Size, 2);
    Size := H;
    Raw.WriteBuffer(Size, 2);
    Count := 0;
    Raw.WriteBuffer(Count, 2);  // filled in below

    // At most MaxTilesPerFrame tiles per frame. A big change (minimizing a
    // window repaints almost the whole screen) is sent as several small frames
    // instead of one huge one, which would overrun buffers and stall the
    // session. FPrev tracks only the tiles actually sent, so unsent changes come
    // out on the next frames. A full sweep (AFull) is likewise spread out and
    // continues from FSweep.
    if FForceAll then
      Idx := FSweep
    else
      Idx := 0;
    while (Idx < TotalTiles) and (Count < MaxTilesPerFrame) do
    begin
      TX := (Idx mod TilesX) * TileSize;
      TY := (Idx div TilesX) * TileSize;
      Tile.X := TX;
      Tile.Y := TY;
      Tile.W := W - TX;
      if Tile.W > TileSize then
        Tile.W := TileSize;
      Tile.H := H - TY;
      if Tile.H > TileSize then
        Tile.H := TileSize;

      Changed := FForceAll;
      if not Changed then
        for Row := TY to TY + Tile.H - 1 do
          if not CompareMem(CurRow0 + Row * CurStride + TX * 4,
            PrevRow0 + Row * PrevStride + TX * 4, Tile.W * 4) then
          begin
            Changed := True;
            Break;
          end;

      if Changed then
      begin
        Raw.WriteBuffer(Tile, SizeOf(Tile));
        for Row := TY to TY + Tile.H - 1 do
        begin
          Src := CurRow0 + Row * CurStride + TX * 4;
          Old := @Line[0];
          for Col := 0 to Tile.W - 1 do
          begin
            Old[0] := Src[0];
            Old[1] := Src[1];
            Old[2] := Src[2];
            Inc(Old, 3);
            Inc(Src, 4);
          end;
          Raw.WriteBuffer(Line[0], Tile.W * 3);
          // This tile is now sent: update the baseline so it is not resent
          Move((CurRow0 + Row * CurStride + TX * 4)^,
            (PrevRow0 + Row * PrevStride + TX * 4)^, Tile.W * 4);
        end;
        Inc(Count);
      end;
      Inc(Idx);
    end;

    if FForceAll then
      if Idx >= TotalTiles then
      begin
        FForceAll := False;  // the full sweep is done
        FSweep := 0;
      end
      else
        FSweep := Idx;       // continue the sweep next frame

    if Count = 0 then
    begin
      FDiag := Format('%s, no change (W=%d H=%d)', [FSource, W, H]);
      Exit;
    end;
    FDiag := Format('%s, sent %d tiles (W=%d H=%d)', [FSource, Count, W, H]);
    Raw.Position := 4;
    Raw.WriteBuffer(Count, 2);
    SetLength(RawBytes, Raw.Size);
    Move(Raw.Memory^, RawBytes[0], Raw.Size);
  finally
    Raw.Free;
  end;
  ZCompress(RawBytes, Result, zcFastest);
end;

procedure ApplyUpdate(ABitmap: TBitmap; const ABlob: TBytes);
var
  Raw: TBytes;
  P, I, Row, Col: Integer;
  W, H, Count: Word;
  Tile: TTileHeader;
  Row0, Dst: PByte;
  Stride: NativeInt;
begin
  ZDecompress(ABlob, Raw);
  if Length(Raw) < 6 then
    raise Exception.Create('Screen update too short');
  Move(Raw[0], W, 2);
  Move(Raw[2], H, 2);
  Move(Raw[4], Count, 2);
  if (W < 2) or (H < 2) then
    raise Exception.Create('Bad screen size');
  if (ABitmap.Width <> W) or (ABitmap.Height <> H) or
     (ABitmap.PixelFormat <> pf32bit) then
  begin
    // New size (first picture, or the other screen changed resolution). The host
    // sends a full picture in several small frames, so this first one covers
    // only part of the screen: start from black and let the next frames fill
    // the rest in. (Size jitter, the old reason to refuse this, cannot happen
    // any more now the host always captures in real pixels.)
    ABitmap.PixelFormat := pf32bit;
    ABitmap.SetSize(W, H);
    // The tiles below cover only part of this first frame; black the rest so the
    // not-yet-received areas are plain black, not leftover memory.
    ABitmap.Canvas.Brush.Color := clBlack;
    ABitmap.Canvas.FillRect(Rect(0, 0, W, H));
  end;
  GetRows(ABitmap, Row0, Stride);

  P := 6;
  for I := 1 to Count do
  begin
    if P + SizeOf(Tile) > Length(Raw) then
      raise Exception.Create('Screen update cut short');
    Move(Raw[P], Tile, SizeOf(Tile));
    Inc(P, SizeOf(Tile));
    if (Tile.X + Tile.W > W) or (Tile.Y + Tile.H > H) or
       (P + Tile.W * Tile.H * 3 > Length(Raw)) then
      raise Exception.Create('Bad tile in screen update');
    for Row := Tile.Y to Tile.Y + Tile.H - 1 do
    begin
      Dst := Row0 + Row * Stride + Tile.X * 4;
      for Col := 0 to Tile.W - 1 do
      begin
        Dst[0] := Raw[P];
        Dst[1] := Raw[P + 1];
        Dst[2] := Raw[P + 2];
        Dst[3] := 0;
        Inc(Dst, 4);
        Inc(P, 3);
      end;
    end;
  end;
  ABitmap.Modified := True;
end;

function IsExtendedKey(AKey: Word): Boolean;
begin
  case AKey of
    VK_INSERT, VK_DELETE, VK_HOME, VK_END, VK_PRIOR, VK_NEXT,
    VK_LEFT, VK_RIGHT, VK_UP, VK_DOWN, VK_LWIN, VK_RWIN, VK_APPS,
    VK_DIVIDE, VK_NUMLOCK, VK_RCONTROL, VK_RMENU, VK_SNAPSHOT:
      Result := True;
  else
    Result := False;
  end;
end;

function SharedRefreshRate: Integer;
var
  Old: NativeInt;
  P: TPoint;
  Mon: HMONITOR;
  Info: TMonitorInfoEx;
  Mode: TDevMode;
begin
  Result := 60;
  Old := EnterPhysicalPixels;
  try
    if GArea.IsEmpty then
      P := Point(0, 0)  // the main screen
    else
      P := Point(GArea.Left + GArea.Width div 2, GArea.Top + GArea.Height div 2);
    Mon := MonitorFromPoint(P, MONITOR_DEFAULTTOPRIMARY);
    FillChar(Info, SizeOf(Info), 0);
    Info.cbSize := SizeOf(Info);
    if (Mon = 0) or not GetMonitorInfo(Mon, PMonitorInfo(@Info)) then
      Exit;
    FillChar(Mode, SizeOf(Mode), 0);
    Mode.dmSize := SizeOf(Mode);
    if EnumDisplaySettings(Info.szDevice, DWORD(-1) {ENUM_CURRENT_SETTINGS}, Mode) and
       (Mode.dmDisplayFrequency > 1) then  // 0 and 1 mean "the hardware default"
      Result := Mode.dmDisplayFrequency;
  finally
    LeavePhysicalPixels(Old);
  end;
end;

const
  ScreenKey = 'Software\Reach';
  ScreenValue = 'LastGoodScreen';  // "2560x1440"

function FixHeadlessScreen(out AInfo: string): Boolean;
var
  Old: NativeInt;
  Mon: HMONITOR;
  Info: TMonitorInfoEx;
  Cur, Mode, Best: TDevMode;
  I: DWORD;
  GoodW, GoodH, Score, BestScore: Integer;
  Reg: TRegistry;
  S: string;
  P: Integer;
  Res: Longint;
begin
  Result := False;
  AInfo := '';
  Old := EnterPhysicalPixels;
  try
    Mon := MonitorFromPoint(Point(0, 0), MONITOR_DEFAULTTOPRIMARY);
    FillChar(Info, SizeOf(Info), 0);
    Info.cbSize := SizeOf(Info);
    if (Mon = 0) or not GetMonitorInfo(Mon, PMonitorInfo(@Info)) then
      Exit;
    FillChar(Cur, SizeOf(Cur), 0);
    Cur.dmSize := SizeOf(Cur);
    if not EnumDisplaySettings(Info.szDevice, DWORD(-1) {ENUM_CURRENT_SETTINGS}, Cur) then
      Exit;
    GoodW := 0;
    GoodH := 0;
    Reg := TRegistry.Create(KEY_READ or KEY_WRITE);
    try
      Reg.RootKey := HKEY_CURRENT_USER;
      if Reg.OpenKey(ScreenKey, True) then
      begin
        if (Cur.dmPelsWidth >= 1024) and (Cur.dmPelsHeight >= 720) then
        begin
          // A real screen: remember its size for a later time without one
          S := Format('%dx%d', [Cur.dmPelsWidth, Cur.dmPelsHeight]);
          try
            if Reg.ReadString(ScreenValue) <> S then
              Reg.WriteString(ScreenValue, S);
          except
          end;
          Exit;
        end;
        try
          S := Reg.ReadString(ScreenValue);
        except
          S := '';
        end;
        P := Pos('x', S);
        if P > 0 then
        begin
          GoodW := StrToIntDef(Copy(S, 1, P - 1), 0);
          GoodH := StrToIntDef(Copy(S, P + 1, 8), 0);
        end;
      end
      else if (Cur.dmPelsWidth >= 1024) and (Cur.dmPelsHeight >= 720) then
        Exit;
    finally
      Reg.Free;
    end;
    // The screen is 640x480, 800x600 or so: pick a better mode the card offers
    BestScore := -1;
    FillChar(Best, SizeOf(Best), 0);
    I := 0;
    FillChar(Mode, SizeOf(Mode), 0);
    Mode.dmSize := SizeOf(Mode);
    while EnumDisplaySettings(Info.szDevice, I, Mode) do
    begin
      Inc(I);
      if (Mode.dmBitsPerPel < 24) or (Mode.dmPelsWidth <= Cur.dmPelsWidth) or
         (Mode.dmPelsHeight < Cur.dmPelsHeight) then
        Continue;
      if (Integer(Mode.dmPelsWidth) = GoodW) and (Integer(Mode.dmPelsHeight) = GoodH) then
        Score := 3000000
      else if (Mode.dmPelsWidth = 1920) and (Mode.dmPelsHeight = 1080) then
        Score := 2000000
      else if Mode.dmPelsWidth <= 1920 then
        Score := Integer(Mode.dmPelsWidth * Mode.dmPelsHeight div 4)  // under 1 million
      else
        Score := 0;
      Score := Score * 4;
      if Mode.dmDisplayFrequency = 60 then
        Inc(Score, 2)  // the same size at several rates: 60 Hz
      else if Mode.dmBitsPerPel = 32 then
        Inc(Score, 1);
      if Score > BestScore then
      begin
        BestScore := Score;
        Best := Mode;
      end;
      FillChar(Mode, SizeOf(Mode), 0);
      Mode.dmSize := SizeOf(Mode);
    end;
    if BestScore < 0 then
    begin
      AInfo := Format('screen is %dx%d (no monitor?) and the graphics card ' +
        'offers nothing larger; a display emulator plug helps here',
        [Cur.dmPelsWidth, Cur.dmPelsHeight]);
      Exit;
    end;
    Best.dmFields := DM_PELSWIDTH or DM_PELSHEIGHT or DM_BITSPERPEL;
    if Best.dmDisplayFrequency > 1 then
      Best.dmFields := Best.dmFields or DM_DISPLAYFREQUENCY;
    // Flags 0: for now only, not written to the registry
    Res := ChangeDisplaySettingsEx(Info.szDevice, Best, 0, 0, nil);
    Result := Res = DISP_CHANGE_SUCCESSFUL;
    if Result then
      AInfo := Format('screen was %dx%d (no monitor?), set to %dx%d',
        [Cur.dmPelsWidth, Cur.dmPelsHeight, Best.dmPelsWidth, Best.dmPelsHeight])
    else
      AInfo := Format('screen is %dx%d (no monitor?), setting %dx%d failed (%d)',
        [Cur.dmPelsWidth, Cur.dmPelsHeight, Best.dmPelsWidth, Best.dmPelsHeight, Res]);
  finally
    LeavePhysicalPixels(Old);
  end;
end;

function PointerHidden: Boolean;
var
  Ci: TCursorInfo;
begin
  Ci.cbSize := SizeOf(Ci);
  Result := GetCursorInfo(Ci) and
    (((Ci.flags and CURSOR_SHOWING) = 0) or (Ci.hCursor = 0));
end;

procedure ReplayInput(const AEvent: TInputEvent);
const
  DownFlags: array[0..2] of DWORD =
    (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_MIDDLEDOWN);
  UpFlags: array[0..2] of DWORD =
    (MOUSEEVENTF_LEFTUP, MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_MIDDLEUP);
var
  Inp: TInput;
  W, H, VX, VY: Integer;
  Old: NativeInt;
  BrokerData, BrokerResponse: TBytes;
begin
  if GPipeRequested and not GPipeAllowed then
  begin
    EnterCriticalSection(GPipeLock);
    try
      EnableBrokerLocked;
    finally
      LeaveCriticalSection(GPipeLock);
    end;
  end;
  if GPipeAllowed then
  begin
    EnterCriticalSection(GPipeLock);
    try
      SetLength(BrokerData, SizeOf(TPipeInputRequest));
      FillChar(BrokerData[0], SizeOf(TPipeInputRequest), 0);
      Move(AEvent, BrokerData[0], SizeOf(AEvent));
      Move(GArea, BrokerData[SizeOf(AEvent)], SizeOf(GArea));
      if BrokerRequest(PipeCmdInput, BrokerData, BrokerResponse) then
        Exit;
      CloseBrokerPipe;
    finally
      LeaveCriticalSection(GPipeLock);
    end;
    if not UserDesktopActive then
      Exit; // failed privileged injection on secure desktop; do not fake success
  end;
  FillChar(Inp, SizeOf(Inp), 0);
  case AEvent.Kind of
    ikMouseMove, ikMouseDown, ikMouseUp, ikWheel:
      begin
        Inp.Itype := INPUT_MOUSE;
        if GArea.IsEmpty then
        begin
          // Absolute coordinates run from 0 to 65535 across the main screen,
          // in the same real pixels the picture was captured in
          PrimaryScreenSize(W, H);
          Inp.mi.dx := MulDiv(AEvent.X, 65535, W - 1);
          Inp.mi.dy := MulDiv(AEvent.Y, 65535, H - 1);
          Inp.mi.dwFlags := MOUSEEVENTF_MOVE or MOUSEEVENTF_ABSOLUTE;
        end
        else
        begin
          // Another screen: 0 to 65535 then spans the whole desktop
          Old := EnterPhysicalPixels;
          try
            VX := GetSystemMetrics(SM_XVIRTUALSCREEN);
            VY := GetSystemMetrics(SM_YVIRTUALSCREEN);
            W := GetSystemMetrics(SM_CXVIRTUALSCREEN);
            H := GetSystemMetrics(SM_CYVIRTUALSCREEN);
          finally
            LeavePhysicalPixels(Old);
          end;
          Inp.mi.dx := MulDiv(AEvent.X + GArea.Left - VX, 65535, W - 1);
          Inp.mi.dy := MulDiv(AEvent.Y + GArea.Top - VY, 65535, H - 1);
          Inp.mi.dwFlags := MOUSEEVENTF_MOVE or MOUSEEVENTF_ABSOLUTE or
            MouseVirtualDesk;
        end;
        case AEvent.Kind of
          ikMouseDown:
            if (AEvent.Data >= 0) and (AEvent.Data <= 2) then
              Inp.mi.dwFlags := Inp.mi.dwFlags or DownFlags[AEvent.Data];
          ikMouseUp:
            if (AEvent.Data >= 0) and (AEvent.Data <= 2) then
              Inp.mi.dwFlags := Inp.mi.dwFlags or UpFlags[AEvent.Data];
          ikWheel:
            begin
              Inp.mi.dwFlags := Inp.mi.dwFlags or MOUSEEVENTF_WHEEL;
              Inp.mi.mouseData := DWORD(AEvent.Data);
            end;
        end;
      end;
    ikKeyDown, ikKeyUp:
      begin
        Inp.Itype := INPUT_KEYBOARD;
        Inp.ki.wVk := Word(AEvent.Data);
        Inp.ki.wScan := MapVirtualKey(Word(AEvent.Data), 0);
        if AEvent.Kind = ikKeyUp then
          Inp.ki.dwFlags := KEYEVENTF_KEYUP;
        if IsExtendedKey(Word(AEvent.Data)) then
          Inp.ki.dwFlags := Inp.ki.dwFlags or KEYEVENTF_EXTENDEDKEY;
      end;
    // Gaming mode: the mouse moved by (X, Y) counts, wherever the pointer is.
    // Games read these through raw input / DirectInput as they would from a
    // real mouse; no absolute jump that would spin the camera.
    ikMouseRel:
      begin
        Inp.Itype := INPUT_MOUSE;
        Inp.mi.dx := AEvent.X;
        Inp.mi.dy := AEvent.Y;
        Inp.mi.dwFlags := MOUSEEVENTF_MOVE;
      end;
    // Gaming mode: a button where the pointer is now (no move first)
    ikMouseButton:
      begin
        Inp.Itype := INPUT_MOUSE;
        case AEvent.Data and $FF of
          0..2:
            if (AEvent.Data and gbUp) <> 0 then
              Inp.mi.dwFlags := UpFlags[AEvent.Data and $FF]
            else
              Inp.mi.dwFlags := DownFlags[AEvent.Data and $FF];
          3, 4:
            begin
              if (AEvent.Data and gbUp) <> 0 then
                Inp.mi.dwFlags := MOUSEEVENTF_XUP
              else
                Inp.mi.dwFlags := MOUSEEVENTF_XDOWN;
              Inp.mi.mouseData := DWORD((AEvent.Data and $FF) - 2);  // XBUTTON1 = 1, XBUTTON2 = 2
            end;
        else
          Exit;
        end;
      end;
    // Gaming mode: the wheel where the pointer is now; X = 1 for the sideways wheel
    ikMouseWheelHere:
      begin
        Inp.Itype := INPUT_MOUSE;
        if AEvent.X = 1 then
          Inp.mi.dwFlags := MOUSEEVENTF_HWHEEL
        else
          Inp.mi.dwFlags := MOUSEEVENTF_WHEEL;
        Inp.mi.mouseData := DWORD(AEvent.Data);
      end;
    // Gaming mode: keys by scan code (the key's place on the keyboard), which
    // is what games read; Data = scan code, plus gsExtended for E0 keys
    ikScanDown, ikScanUp:
      begin
        Inp.Itype := INPUT_KEYBOARD;
        Inp.ki.wVk := 0;
        Inp.ki.wScan := Word(AEvent.Data and $FF);
        Inp.ki.dwFlags := KEYEVENTF_SCANCODE;
        if (AEvent.Data and gsExtended) <> 0 then
          Inp.ki.dwFlags := Inp.ki.dwFlags or KEYEVENTF_EXTENDEDKEY;
        if AEvent.Kind = ikScanUp then
          Inp.ki.dwFlags := Inp.ki.dwFlags or KEYEVENTF_KEYUP;
      end;
  else
    Exit;
  end;
  SendInput(1, Inp, SizeOf(Inp));
end;

initialization
  InitializeCriticalSection(GPipeLock);
  GPipeClient := INVALID_HANDLE_VALUE;
  GPipeAllowed := False;
  GPipeRequested := False;
  GAllowedHostSessions := 0;
  GPipeSession := $FFFFFFFF;

finalization
  EnterCriticalSection(GPipeLock);
  try
    CloseBrokerPipe;
    StopPrivilegedDesktopAgent;
  finally
    LeaveCriticalSection(GPipeLock);
  end;
  DeleteCriticalSection(GPipeLock);

end.

unit ReachSession;

{ One screen sharing session on top of a connected TReachClient.
  On the PC being helped (host) it asks View only / Allow control / Deny,
  then captures the screen about 10 times a second, replays the helper's
  input only when control was allowed, and shows an always-on-top bar with
  Pause and Stop.
  On the helper's PC (viewer) it opens the viewer window.
  Create it when the client connects and free it when the client
  disconnects. }

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, System.SyncObjs,
  System.UITypes, System.Generics.Collections, Winapi.MMSystem, Vcl.Graphics, Vcl.ExtCtrls, Vcl.Dialogs, Vcl.Forms, IdGlobal,
  ReachNet, ReachFrames, ReachCapture, ReachViewer, ReachConsent, ReachTools, ReachMF, ReachAudio;

type
  /// Lets queued work see whether its session was freed in the meantime.
  ISessionGuard = interface
    ['{6B0C2E1D-7E4A-4C49-9A51-3C1F0E9D2A47}']
    function IsAlive: Boolean;
    procedure Kill;
  end;

  /// Helper: one whole IT check answer from the helped PC (ReachProbe format).
  TProbeResultEvent = procedure(Sender: TObject; const AText: string) of object;
  /// Helper: output of a script on the helped PC (ReachScripts). AKind is
  /// start, out, reconnect, done (AText = exit code) or err.
  TScriptOutputEvent = procedure(Sender: TObject; const AId, AKind,
    AText: string) of object;

  TReachSession = class
  private
    FClient: TReachClient;
    FIsViewer: Boolean;
    FGuard: ISessionGuard;
    // Host
    FCapturer: TScreenCapturer;
    FFrameTx: TFrameWindowSender;  // one frame in flight, or several (capPipeline)
    FInputRx: TInputReceiver;
    FUnattended: Boolean;    // owner allowed sessions without the consent prompt
    FAllowed: Boolean;
    FMode: Byte;             // modeViewOnly or modeControl, as the person chose
    FWantFull: Boolean;
    FCaptureTimer: TTimer;
    FSendTimer: TTimer;
    FTxLock: TCriticalSection;  // guards FFrameTx (harmless now all runs on the main thread)
    FModeTicks: Integer;
    FStopBar: TStopBar;
    FWasSecure: Boolean;     // last known "secure desktop up" state, for the viewer
    FFrameStarted: UInt64;   // tick when the frame in flight began
    FOldWallpaper: string;   // wallpaper to put back when the session ends
    FWallpaperCleared: Boolean;
    FFramesSent: Int64;      // frames the host has started sending (diagnostics)
    FInputsRx: Int64;        // input packets the host has received (diagnostics)
    FHeldDown: TInputEvent;  // a press on Reach's own window, held for its release
    FHasHeldDown: Boolean;
    FLastCapture: Cardinal;  // timeGetTime of the last capture, for the fps cap
    FFineTimers: Boolean;    // timeBeginPeriod(1) is active for this session
    // Frame rate level, chosen by what the link and this PC manage
    // (CheckFrameRate): 0 = 30 a second, 1 = 60 (the start), 2 = FTopFps (up
    // to 120, gaming mode only, and only once 60 runs cleanly)
    FLevel: Integer;
    FRateWhy: string;        // CheckFrameRate's last look, for the heartbeat line
    FFrameGapMs: Cardinal;   // at least this long between two captures
    FLevelSince: UInt64;     // when the current level started
    FRetryUpAt: UInt64;      // after a drop: not up again before this tick
    FRetryDelayMs: Cardinal; // how long to stay down after the next drop
    FBad, FGood: Integer;    // checks in a row that call for a change
    // Gaming mode (mkGaming): faster pacing, fastest encoder setting, fewer
    // frames in flight; only on the direct link
    FGaming: Boolean;
    FTopFps: Integer;        // highest rate: the screen's refresh rate, at most 120
    FScreenHz: Integer;
    FPacer: TObject;         // TGamePacer while gaming mode is on
    FPointerHidden: Boolean; // a game hid the mouse pointer (told to the viewer)
    // Viewer side of gaming mode
    FHostGaming: Integer;    // last mkGaming flags from the host, -1 = none yet
    FHostGamingTop: Integer; // its top frame rate
    FRelX, FRelY: Integer;   // raw mouse counts not sent yet (gathered a few ms)
    FRelSent: Cardinal;      // timeGetTime when counts were last sent
    FStatStart: UInt64;      // this measurement began
    FStatAcked: Integer;     // frames the viewer confirmed
    FStatWanted: Integer;    // capture ticks that were due
    FStatBlocked: Integer;   // ... of which found no room (frames in flight)
    FStatCaptures: Integer;  // captures that gave a frame
    FStatEncodeMs: Cardinal; // their capture + encode time together
    FStatGrabMs: Cardinal;   // of that, taking the picture off the screen
    // Both sides: chat, clipboard, files, screens, restart (ReachTools)
    FChannel: TMsgChannel;
    FTools: TSessionTools;
    FChanTimer: TTimer;
    FChanStatAt: UInt64;     // last [chan] line in the log
    FChanStatBytes, FChanStatIn: Int64;
    // H.264 video instead of picture tiles, when both PCs can (ReachMF)
    FVideoWanted: Boolean;   // host: the helper's PC can show H.264
    FVideoFailed: Boolean;   // host: no encoder here; stay with tiles
    FOnSecureDesktop: Boolean;  // host: UAC / sign-in screen up; tiles meanwhile
    FEncoder: TH264Encoder;
    FEncW, FEncH: Integer;
    FEncBudget: Integer;     // bytes one frame may take at the normal bitrate
    // Sharpening after movement (scrolling): the last picture is encoded again
    // a few times once the screen is still, so the blur of the moving frames
    // goes away within a fraction of a second
    FRefineLeft: Integer;    // repeat frames still to send (0 = sharp / idle)
    FRefineSmall: Integer;   // small repeat frames in a row (converged)
    FIdleAt: Cardinal;       // timeGetTime of the last still-screen frame
    FBlobStill: Boolean;     // CaptureBlob's frame repeats a still picture
    FMotionAt: Cardinal;     // timeGetTime of the last changed picture
    FDecoder: TH264Decoder;  // viewer
    FDecW, FDecH: Integer;
    // Sound from the helped PC (ReachAudio)
    FAudioOn: Boolean;       // host: the helper wants the sound (not muted)
    FAudioFailed: Boolean;   // host: nothing to record here
    FAudioCap: TLoopbackCapture;
    FAudioSeq: Cardinal;
    FPlayer: TAudioPlayer;   // viewer
    FPlayerFailed: Boolean;
    FMuted: Boolean;
    FLastEdgeSwitch: UInt64; // viewer: when the mouse last moved us to another screen
    // Helped PC: wait a moment for the helper's profile before asking the person
    FConsentTimer: TTimer;
    FConsentStarted: Boolean;
    FEarly: TList<TChannelMsg>;  // messages that came before the person allowed
    FOnHelperInfo: TNotifyEvent;
    FOnAllowed: TNotifyEvent;
    FKeepWallpaper: Boolean; // helped PC: the helper wants to see the background
    // Viewer
    FViewer: TViewerForm;
    FViewerCaption: string;
    FViewerMode: Integer;    // last PKT_MODE from the host, -1 before any
    FViewerAdmin: Integer;   // its admin byte: 1 admin windows ready, 0 not, -1 unknown
    FInfoMode: string;       // last mode text on the session bar (ViewerInfo)
    FFrameRx: TFrameReceiver;        // PKT_FRAME_CHUNK: an older helped PC
    FFrameRx2: TFrameWindowReceiver; // PKT_FRAME_CHUNK2: several frames at once
    FInputTx: TInputSender;
    FGotFrame: Boolean;
    FViewerTimer: TTimer;
    FViewerTicks: Integer;
    FNackTimer: TTimer;      // quick check for a stalled frame (NackTimer)
    FLastFrameTick: UInt64;  // when the viewer last got a complete picture
    // Sign-in screen support (ReachLogon)
    FTicket: string;         // host: the restart ticket the helper showed (hex)
    FRestartMsg: TChannelMsg; // host: the restart, held until the ticket is out
    FRestartTimer: TTimer;
    FLeaveTimer: TTimer;     // helper: the other PC restarts, leave in a moment
    FHandedOver: Boolean;    // helper: someone signed in there (mkLogonHandover)
    FRestartAt: UInt64;
    FRestartTicketDone: Boolean;  // host: the ticket step of a restart is over
    FRestartScript: TProc;   // host: instead of the restart, start this script
    FScriptReconnect: Boolean;  // helper: a script drops the connection on purpose
    FCtrlDown, FAltDown: Boolean;  // host: for Ctrl+Alt+End = Ctrl+Alt+Del
    // IT checks (ReachProbe on the helped PC, ReachItMenu on the helper's)
    FProbeIn: TBytes;        // parts of a request / answer so far
    FOnProbeResult: TProbeResultEvent;
    FOnProbeGone: TNotifyEvent;
    FScriptIn: TBytes;       // parts of a script / its output so far
    FOnScriptOutput: TScriptOutputEvent;
    FOnScriptGone: TNotifyEvent;
    procedure ProbeMsg(const AMsg: TChannelMsg);
    procedure ScriptMsg(const AMsg: TChannelMsg);
    procedure StartTicketWait;
    procedure PrepareRestart(const AMsg: TChannelMsg);
    procedure MakeRestartTicket;
    procedure RestartTimer(Sender: TObject);
    procedure RestartTicketMsg(const AMsg: TChannelMsg);
    procedure LeaveTimer(Sender: TObject);
    procedure SendStoredTicket;
    procedure SendCtrlAltDel;
    procedure ClearWallpaper;
    procedure RestoreWallpaper;
    procedure CheckHeadlessScreen;
    procedure Send(const AData: TIdBytes);
    procedure ClientData(Sender: TObject; const AData: TIdBytes);
    procedure ClientPathChanged(Sender: TObject);
    procedure ChanStats;
    procedure HostData(const AData: TIdBytes);
    procedure HostReplay(const AEvent: TInputEvent);
    procedure ViewerData(const AData: TIdBytes);
    procedure AskPermission;
    function CurrentMode: Byte;
    procedure SendMode;
    procedure CapturePass;   // one capture tick
    procedure TryCapture(AFromAck: Boolean);
    procedure CheckFrameRate;
    procedure SetLevel(ALevel: Integer; const AWhy: string);
    function LevelFps(ALevel: Integer): Integer;
    function MaxLevel: Integer;
    function TooSlowMs: Double;
    function CleanMs: Double;
    procedure SetGaming(AOn: Boolean);
    procedure SendGamingState(AExtra: Byte);
    procedure GamingTick(Sender: TObject);
    procedure GamingCheck;
    procedure ViewerGaming(Sender: TObject; AValue: Boolean);
    procedure ViewerGamingMsg(const AData: TBytes);
    procedure UpdateViewerGaming;
    procedure FlushRel;
    procedure ShowFrame(const ABlob: TBytes);
    procedure SendPass;      // drain the current frame's chunks
    procedure CaptureTimer(Sender: TObject);
    procedure SendTimer(Sender: TObject);
    procedure ViewerTimer(Sender: TObject);
    procedure NackTimer(Sender: TObject);
    procedure ViewerInfo(const AMode: string);
    procedure ViewerInput(AKind: Byte; AX, AY: SmallInt; AData: Integer);
    procedure ViewerClosed(Sender: TObject);
    procedure DisconnectLater;
    procedure ChanTimer(Sender: TObject);
    procedure ViewerChat(Sender: TObject);
    procedure ViewerSendFiles(Sender: TObject; const AFiles: TArray<string>);
    procedure ViewerPickScreen(Sender: TObject; AIndex: Integer);
    procedure ViewerRestart(Sender: TObject);
    procedure ToolsMonitors(Sender: TObject);
    procedure ToolsPickMonitor(Sender: TObject; const AArea: TRect);
    function GetRestartAsked: Boolean;
    function CaptureBlob: TBytes;
    procedure ShowVideo(const ABlob: TBytes);
    procedure VideoUnavailable;
    procedure SendAudio;
    procedure PlayAudio(const AData: TIdBytes);
    procedure ViewerMute(Sender: TObject; AValue: Boolean);
    procedure ViewerShowThumbs(Sender: TObject; AValue: Boolean);
    procedure ViewerCancelSend(Sender: TObject);
    procedure ViewerEdge(Sender: TObject; ADir: Integer; AFracY: Double);
    procedure ChannelMsg(const Msg: TChannelMsg);
    procedure ViewerElevate(Sender: TObject);
    procedure ToolsProfile(Sender: TObject);
    procedure ConsentTimer(Sender: TObject);
    procedure StartConsent;
    function HelperTitle: string;
    function GetHelperName: string;
    function GetHelperPicture: TBitmap;
    procedure ToolsThumb(Sender: TObject; AIndex: Integer);
    procedure ToolsSendProgress(Sender: TObject; const AName: string;
      ADone, ATotal: Int64; ALeft: Integer);
  public
    constructor Create(AClient: TReachClient; AIsViewer: Boolean;
      AUnattended: Boolean = False);
    destructor Destroy; override;
    /// Opens the chat and files window.
    procedure ShowTools;
    /// The helper asked the other PC to restart: reconnect when it is back.
    property RestartAsked: Boolean read GetRestartAsked;
    /// Helped PC: the helper's name and picture (nil = none), once they arrive;
    /// OnHelperInfo fires then.
    property HelperName: string read GetHelperName;
    property HelperPicture: TBitmap read GetHelperPicture;
    property OnHelperInfo: TNotifyEvent read FOnHelperInfo write FOnHelperInfo;
    /// Helped PC: the person allowed the session (or it is unattended).
    property OnAllowed: TNotifyEvent read FOnAllowed write FOnAllowed;
    /// Sign-in screen copy: tells the helper it leaves because someone signed
    /// in, so the helper's Reach Out reconnects to the person's own copy.
    procedure SendLogonHandover;
    /// Chat, file and command messages not yet delivered to the other PC.
    function Backlog: Integer;
    /// Helper: sends an IT check request ('<id> TAB <command> [TAB <arg>]');
    /// the answer comes to OnProbeResult.
    procedure SendProbe(const ARequest: string);
    /// Helper: True for the helper's side of a session.
    function IsViewer: Boolean;
    /// The connection to the server this session runs on (its license level:
    /// Pro features such as the IT menu).
    property Client: TReachClient read FClient;
    /// The other PC's ID as shown ('123 456 789').
    function PartnerLabel: string;
    property OnProbeResult: TProbeResultEvent read FOnProbeResult write FOnProbeResult;
    /// Helper: runs a script on the helped PC (full control needed there);
    /// output comes to OnScriptOutput.
    procedure SendScript(const AId: string; AAdmin, AReconnect: Boolean;
      const AName, AText: string);
    /// Helper: stops a script started with SendScript.
    procedure StopRemoteScript(const AId: string);
    /// Helper: the connection drops because of a script (network reset);
    /// Reach Out connects again by itself.
    property ScriptReconnect: Boolean read FScriptReconnect;
    /// Helper: the sign-in screen copy on the other PC left because someone
    /// signed in there; that person's Reach Out is back within seconds.
    property HandedOver: Boolean read FHandedOver;
    property OnScriptOutput: TScriptOutputEvent read FOnScriptOutput write FOnScriptOutput;
    /// Fires while the session is freed, so script windows let go of it.
    property OnScriptGone: TNotifyEvent read FOnScriptGone write FOnScriptGone;
    /// Fires while the session is freed, so an IT window lets go of it.
    property OnProbeGone: TNotifyEvent read FOnProbeGone write FOnProbeGone;
  end;

type
  /// When set, a new helper viewer window is handed to this instead of being
  /// shown on its own, so the main window can put it in a tab. The handler
  /// takes over showing the window.
  TViewerHostProc = reference to procedure(AViewer: TViewerForm; const ACaption: string);

var
  /// Helper: move to the other PC's next screen when the mouse pushes against the
  /// left or right edge of the picture (Options menu; saved in Reach.ini).
  GEdgeSwitch: Boolean = True;
  /// Helper: ask the helped PC to hide its desktop background during the session
  /// (much less to send, so faster); Settings > General.
  GHideWallpaper: Boolean = True;
  /// Set by the main window to collect viewer windows into tabs; nil = each
  /// session opens its own window.
  GViewerHost: TViewerHostProc = nil;

type
  TRestartTicketCheck = function(const ATicketHex: string; AConsume: Boolean): Boolean;
  TRestartTicketSave = function(const ATicketHex: string): Boolean;
  TLogonPrepare = procedure(AClient: TReachClient);
  TLogonSas = function: Boolean;

var
  /// Sign-in screen support, set up by ReachLogon. GLogonMode: this copy runs
  /// as SYSTEM at the Windows sign-in screen; it never asks for consent and
  /// only lets in a helper with a valid restart ticket (or unattended).
  GLogonMode: Boolean = False;
  /// True when ATicketHex is the restart ticket this PC made; AConsume uses it up.
  GCheckRestartTicket: TRestartTicketCheck = nil;
  /// Keeps a new restart ticket (its hash, for 15 minutes) for the sign-in screen.
  GSaveRestartTicket: TRestartTicketSave = nil;
  /// Hands the server, kept ID and license to the sign-in screen client now.
  GPrepareLogon: TLogonPrepare = nil;
  /// Ctrl+Alt+Del on this PC (the service calls SendSAS).
  GSendSas: TLogonSas = nil;

type
  /// Output of a script run on the helped PC: AKind is out, done or err.
  TScriptOutputProc = reference to procedure(const AKind, AText: string);
  TProbeRunFunc = function(const ARequest: string; ACanAct: Boolean): string;
  TScriptStartProc = procedure(const AId: string; AAdmin: Boolean;
    const AText: string; const AOnOutput: TScriptOutputProc);
  TScriptStopProc = procedure(const AId: string);

var
  /// IT checks and scripts on the helped PC. Set by the Pro units ReachProbe
  /// and ReachScripts (Source\Pro) when they are built in; nil in the open
  /// (free) build, which then tells the helper these are not available.
  GProbeRun: TProbeRunFunc = nil;
  GScriptStart: TScriptStartProc = nil;
  GScriptStop: TScriptStopProc = nil;

implementation

uses
  Winapi.Messages, System.IniFiles, System.StrUtils, System.Math, ReachCrypto;

const
  RestartLeaveMs = 2500;      // helper: close the session this long after "restarting"
  RestartGraceMs = 3000;      // helped PC: at most this long to get the ticket out
  RestartPinWaitMs = 5000;    // helped PC: at most this long for the kept ID
  LogonTicketWaitMs = 10000;  // sign-in screen: wait this long for the ticket
  TicketKeepMs = 20 * 60 * 1000;  // helper: keep a restart ticket this long

type
  TStoredTicket = record
    Ticket: TBytes;
    Expires: UInt64;
  end;

var
  // Helper: restart tickets per helped PC ID (sign-in screen after a restart)
  GRestartTickets: TDictionary<string, TStoredTicket>;

const
  // Look for changes ~120 times a second; Gap60Ms/Gap30Ms set the real rate.
  // A WM_TIMER only fires on the system clock tick: at the default 15.6 ms
  // tick a 16 ms timer comes every 31 ms (~30 frames a second at most), an
  // 8 ms one every 15.6 ms, so 60 still works when Windows ignores
  // timeBeginPeriod (Windows 11 does for a minimized program).
  CaptureIntervalMs = 8;
  // A new frame starts as soon as there is room (the last one is confirmed,
  // or with capPipeline fewer than MaxFramesInFlight are moving), but no
  // sooner than this after the one before: ~60 or ~30 a second
  Gap60Ms = 14;
  Gap30Ms = 30;
  // CheckFrameRate: every 2 s it looks at what happened. A look with fewer
  // than MinJudgeCaptures frames (a still screen, typing in Word) says
  // nothing either way: a few key frames are slow and would mislead. At 60 two
  // bad looks in a row (more than a quarter of the due captures found no
  // room, or a capture + encode took over 13 ms) go to 30; at 30 two clean
  // looks go back to 60, at the earliest after the retry time (6 s, doubling
  // up to 30 s; back to 6 s once 60 has held for 30 s)
  FpsCheckMs = 2000;
  MinJudgeCaptures = 20;
  BlockedTooMuch = 0.25;
  BlockedClean = 0.05;
  EncodeTooSlowMs = 13;
  EncodeCleanMs = 11;
  FirstRetry60Ms = 6000;
  MaxRetry60Ms = 30000;
  Steady60Ms = 30000;
  SendIntervalMs = 10;      // 40 chunks / 10 ms ~= 4.8 MB/s, gentle on the buffers
  BurstChunks = 40;         // too many at once overruns the receive buffer and
                            // triggers a resend storm (the window-move hang)
  ViewerIntervalMs = 100;
  NackCheckMs = 10;       // how often the viewer looks for a stalled frame
  RelGatherMs = 3;        // gaming mode: send gathered mouse counts this often
  NackQuietMs = 20;       // no chunk this long while a frame is incomplete: NACK
  ChanIntervalMs = 10;      // chat/clipboard/file messages: send and resend
  ProfileWaitMs = 2000;     // helped PC: wait this long for the helper's profile
  EdgeCooldownMs = 700;     // after an edge switch, no other one this soon
  EdgeSlack = 16;           // screens this close count as next to each other
  ModeEveryTicks = 200;     // repeat PKT_MODE every ~1.6 s in case it got lost
  HeartbeatTicks = 250;     // a host line in the log every ~2 s
  StuckFrameMs = 2000;      // a frame that will not complete is abandoned, then a
                            // fresh full frame is captured, so nothing hangs

type
  TSessionGuard = class(TInterfacedObject, ISessionGuard)
  private
    FAlive: Boolean;
  public
    constructor Create;
    function IsAlive: Boolean;
    procedure Kill;
  end;

constructor TSessionGuard.Create;
begin
  inherited Create;
  FAlive := True;
end;

function TSessionGuard.IsAlive: Boolean;
begin
  Result := FAlive;
end;

procedure TSessionGuard.Kill;
begin
  FAlive := False;
end;

const
  GamingTickMs = 2;          // gaming mode: look for a new frame this often
  GamingFramesInFlight = 3;  // fewer frames queued on the link: less delay
  GamingCheckTicks = 6;      // ~ every 50-90 ms: pointer hidden? still direct?
  WM_GAMETICK = WM_APP + 71;

type
  /// Gaming mode, helped PC: a tick every GamingTickMs on the main thread. A
  /// WM_TIMER cannot do this: Windows gives it at least 10 ms, and 15.6 ms
  /// while Reach Out is minimized (as it is during a session). A thread with a
  /// high-resolution waitable timer (Windows 10 1803 and later) is not held
  /// back that way; it posts a message, at most one waiting at a time.
  TGamePacer = class(TThread)
  private
    FWnd: HWND;
    FPending: Integer;
    FOnTick: TNotifyEvent;
    procedure WndProc(var Msg: TMessage);
  protected
    procedure Execute; override;
  public
    constructor Create(AOnTick: TNotifyEvent);
    destructor Destroy; override;
  end;

constructor TGamePacer.Create(AOnTick: TNotifyEvent);
begin
  // Not suspended: AfterConstruction starts the thread once this constructor
  // has set the fields (Start in here as well raised "Cannot call Start on a
  // running or suspended thread" and left gaming mode half on)
  inherited Create(False);
  FOnTick := AOnTick;
  FWnd := AllocateHWnd(WndProc);
  Priority := tpHigher;
end;

destructor TGamePacer.Destroy;
begin
  Terminate;
  WaitFor;
  DeallocateHWnd(FWnd);
  inherited;
end;

procedure TGamePacer.Execute;
const
  CREATE_WAITABLE_TIMER_HIGH_RESOLUTION = $00000002;
  TIMER_ALL_ACCESS = $001F0003;
var
  Timer: THandle;
  Due: TLargeInteger;
begin
  Timer := CreateWaitableTimerEx(nil, nil, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
    TIMER_ALL_ACCESS);
  if Timer = 0 then  // older Windows: a normal one (1 ms with timeBeginPeriod)
    Timer := CreateWaitableTimer(nil, False, nil);
  try
    while not Terminated do
    begin
      if Timer <> 0 then
      begin
        Due := -GamingTickMs * 10000;  // relative, in 100 ns steps
        if SetWaitableTimer(Timer, Due, 0, nil, nil, False) then
          WaitForSingleObject(Timer, 50)
        else
          Sleep(1);
      end
      else
        Sleep(1);
      if not Terminated and (InterlockedCompareExchange(FPending, 1, 0) = 0) then
        PostMessage(FWnd, WM_GAMETICK, 0, 0);
    end;
  finally
    if Timer <> 0 then
      CloseHandle(Timer);
  end;
end;

procedure TGamePacer.WndProc(var Msg: TMessage);
begin
  if Msg.Msg = WM_GAMETICK then
  begin
    InterlockedExchange(FPending, 0);
    try
      if Assigned(FOnTick) then
        FOnTick(Self);
    except
      // a failed capture must not stop the pacing
    end;
  end
  else
    Msg.Result := DefWindowProc(FWnd, Msg.Msg, Msg.WParam, Msg.LParam);
end;

function NewTimer(AInterval: Cardinal; AHandler: TNotifyEvent): TTimer;
begin
  Result := TTimer.Create(nil);
  Result.Enabled := False;
  Result.Interval := AInterval;
  Result.OnTimer := AHandler;
end;

/// Appends a timestamped line to %APPDATA%\Reach\Reach.log. Used to find where a
/// freeze happens: a long gap between lines shows the main thread was stuck, and
/// the last line before the gap says what it was doing.
procedure DiagLog(const S: string);
var
  F: TextFile;
  Path: string;
begin
  try
    Path := IncludeTrailingPathDelimiter(GetEnvironmentVariable('APPDATA')) +
      'Reach\Reach.log';
    AssignFile(F, Path);
    if FileExists(Path) then
      Append(F)
    else
      Rewrite(F);
    try
      WriteLn(F, FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Now) + '  [sess] ' + S);
    finally
      CloseFile(F);
    end;
  except
    // diagnostics must never get in the way
  end;
end;

/// Changes the desktop wallpaper on a short background thread, so the broadcast
/// Windows sends to every window can never freeze Reach's own window.
procedure SetWallpaperAsync(const APath: string);
begin
  TThread.CreateAnonymousThread(
    procedure
    var
      P: string;
    begin
      P := APath;
      SystemParametersInfo(SPI_SETDESKWALLPAPER, 0, PChar(P), SPIF_SENDCHANGE);
    end).Start;
end;

{ TReachSession }

constructor TReachSession.Create(AClient: TReachClient; AIsViewer: Boolean;
  AUnattended: Boolean = False);
begin
  inherited Create;
  FClient := AClient;
  FIsViewer := AIsViewer;
  FUnattended := AUnattended;
  FGuard := TSessionGuard.Create;
  FClient.OnData := ClientData;
  FClient.OnPathChanged := ClientPathChanged;
  // Windows timers normally tick in ~16 ms steps, so a 10 ms send timer really
  // ran every 16 ms and a 5 ms receive timer the same. 1 ms steps for the length
  // of the session make every loop run at its real speed: a smoother picture.
  FFineTimers := timeBeginPeriod(1) = TIMERR_NOERROR;

  if FIsViewer then
  begin
    FViewerMode := -1;
    FViewerAdmin := -1;
    FHostGaming := -1;
    FFrameRx := TFrameReceiver.Create;
    FFrameRx2 := TFrameWindowReceiver.Create;
    FInputTx := TInputSender.Create;
    FViewerCaption := 'Reach Out - ' + FormatReachID(FClient.PartnerID) +
      ' - check number ' + FClient.CheckNumber;
    FViewer := TViewerForm.CreateViewer(FViewerCaption + ' - waiting for permission');
    ViewerInfo('waiting for permission');
    FViewer.OnInput := ViewerInput;
    FViewer.OnUserClose := ViewerClosed;
    FViewer.OnChat := ViewerChat;
    FViewer.OnSendFiles := ViewerSendFiles;
    FViewer.OnPickScreen := ViewerPickScreen;
    FViewer.OnRestart := ViewerRestart;
    FViewer.OnGaming := ViewerGaming;
    if Assigned(GViewerHost) then
      GViewerHost(FViewer, FormatReachID(FClient.PartnerID))  // into a tab
    else
      FViewer.Show;         // its own window
    FLastFrameTick := TThread.GetTickCount64;
    FViewerTimer := NewTimer(ViewerIntervalMs, ViewerTimer);
    FViewerTimer.Enabled := True;
    // Asks for lost chunks as soon as a frame stalls (the host waits for that
    // before it sends the next frame; on Wi-Fi the 100 ms tick cost frames)
    FNackTimer := NewTimer(NackCheckMs, NackTimer);
    FNackTimer.Enabled := True;
    Send(MakePacket(PKT_WANT_FULL));
  end
  else
  begin
    FCapturer := TScreenCapturer.Create;
    // One frame at a time until the helper's PC says it takes more (mkCaps)
    FFrameTx := TFrameWindowSender.Create;
    FFrameTx.MaxInFlight := MaxFramesInFlight;
    FLevel := 1;
    FFrameGapMs := Gap60Ms;
    FLevelSince := TThread.GetTickCount64;
    FRetryDelayMs := FirstRetry60Ms;
    FTopFps := 60;
    FScreenHz := 60;
    FInputRx := TInputReceiver.Create;
    FTxLock := TCriticalSection.Create;
    // Wait briefly for the helper's name and picture, so the question can show
    // them (StartConsent; ToolsProfile asks at once when they arrive)
    FEarly := TList<TChannelMsg>.Create;
    FConsentTimer := NewTimer(ProfileWaitMs, ConsentTimer);
    // At the sign-in screen nobody can answer: wait for the helper's restart
    // ticket instead (it normally comes first), and leave the wallpaper alone
    if GLogonMode then
    begin
      FKeepWallpaper := True;
      if not FUnattended then
        FConsentTimer.Interval := LogonTicketWaitMs;
    end;
    FConsentTimer.Enabled := True;
  end;
  // Chat, clipboard, files, screens and restart, on both sides
  FChannel := TMsgChannel.Create;
  FTools := TSessionTools.Create(FChannel, FIsViewer, FClient.PartnerID,
    FClient.PartnerName);
  if FIsViewer then
  begin
    FTools.OnMonitors := ToolsMonitors;
    FTools.OnThumb := ToolsThumb;
    FTools.OnSendProgress := ToolsSendProgress;
    FViewer.OnMute := ViewerMute;
    FViewer.OnShowThumbs := ViewerShowThumbs;
    FViewer.OnGetThumb := FTools.Thumb;
    FViewer.OnCancelSend := ViewerCancelSend;
    FViewer.OnEdge := ViewerEdge;
    FViewer.OnElevate := ViewerElevate;
  end
  else
  begin
    FTools.OnPickMonitor := ToolsPickMonitor;
    FTools.OnProfile := ToolsProfile;
  end;
  FChanTimer := NewTimer(ChanIntervalMs, ChanTimer);
  FChanTimer.Enabled := True;
  // Back after restarting that PC: show its restart ticket first, so it lets
  // us in at the sign-in screen (and after the sign-in) without asking
  if FIsViewer then
    SendStoredTicket;
  // Tell the helped PC whether we can show H.264 video (it decides to use it),
  // and that we take several frames in flight
  if FIsViewer then
    try
      FChannel.Post(mkCaps, TBytes.Create(Byte(capPipeline or
        (Ord(MFAvailable) * capH264))));
    except
      FChannel.Post(mkCaps, TBytes.Create(capPipeline));
    end;
  // And ask for the other PC's sound
  if FIsViewer then
  begin
    FChannel.Post(mkAudio, TBytes.Create(1));
    FTools.SendProfile;  // my name and picture, for the person being helped
    FChannel.Post(mkWallpaper, TBytes.Create(Byte(Ord(GHideWallpaper))));
  end;
  DiagLog(Format('session created (viewer=%s)', [BoolToStr(FIsViewer, True)]));
end;

destructor TReachSession.Destroy;
begin
  DiagLog('destroy begin');
  if Assigned(FOnProbeGone) then
    FOnProbeGone(Self);
  FOnProbeResult := nil;
  FOnScriptOutput := nil;
  if Assigned(FOnScriptGone) then
    FOnScriptGone(Self);
  FOnScriptGone := nil;
  if not FIsViewer and FAllowed then
    SetPrivilegedInputAllowed(False);
  FGuard.Kill;
  FRestartTimer.Free;
  FLeaveTimer.Free;
  FClient.OnData := nil;
  FClient.OnPathChanged := nil;
  FChanTimer.Free;
  FConsentTimer.Free;
  FEarly.Free;
  FTools.Free;      // also writes the session report
  FChannel.Free;
  FEncoder.Free;
  FDecoder.Free;
  FAudioCap.Free;
  FPlayer.Free;
  FPacer.Free;      // gaming mode's thread first: its ticks use the capturer
  FPacer := nil;
  FCaptureTimer.Free;
  FSendTimer.Free;
  RestoreWallpaper;  // put the person's wallpaper back
  FViewerTimer.Free;
  FNackTimer.Free;
  DiagLog('destroy: freeing viewer/capturer');
  if FViewer <> nil then
    FViewer.FreeSafely;  // not under its open Send files / Restart dialog
  FStopBar.Free;
  FCapturer.Free;
  FFrameTx.Free;
  FInputRx.Free;
  FFrameRx.Free;
  FFrameRx2.Free;
  FInputTx.Free;
  FTxLock.Free;
  if FFineTimers then
    timeEndPeriod(1);
  DiagLog('destroy end');
  inherited;
end;

procedure TReachSession.Send(const AData: TIdBytes);
begin
  if Length(AData) > 0 then
    FClient.SendData(AData);
end;

procedure TReachSession.DisconnectLater;
var
  G: ISessionGuard;
  C: TReachClient;
begin
  // Disconnecting frees this session, so never do it from inside its own events
  G := FGuard;
  C := FClient;
  TThread.ForceQueue(nil,
    procedure
    begin
      if G.IsAlive then
        C.Disconnect;
    end);
end;

procedure TReachSession.ClearWallpaper;
var
  Buf: array[0..MAX_PATH] of Char;
begin
  // Blanking the desktop wallpaper during a session makes the picture far cheaper
  // to send: a plain background compresses to almost nothing, so a minimize or a
  // redraw after a UAC prompt is small instead of a full photo. Restored at the
  // end.
  FillChar(Buf, SizeOf(Buf), 0);
  if SystemParametersInfo(SPI_GETDESKWALLPAPER, Length(Buf), @Buf[0], 0) then
    FOldWallpaper := Buf
  else
    FOldWallpaper := '';
  FWallpaperCleared := True;
  SetWallpaperAsync('');  // off the main thread
end;

procedure TReachSession.RestoreWallpaper;
begin
  if not FWallpaperCleared then
    Exit;
  FWallpaperCleared := False;
  SetWallpaperAsync(FOldWallpaper);
end;

/// Helped PC with its monitor off or unplugged: Windows dropped the desktop to
/// 640x480 or so. Give it a usable size again (ReachCapture.FixHeadlessScreen);
/// the capture picks up the new size by itself.
procedure TReachSession.CheckHeadlessScreen;
var
  Info: string;
begin
  try
    FixHeadlessScreen(Info);
    if Info <> '' then
      DiagLog('screen: ' + Info);
  except
    on E: Exception do
      DiagLog('screen check failed: ' + E.Message);
  end;
end;

procedure TReachSession.AskPermission;
var
  G: ISessionGuard;
  Answer: TConsentAnswer;
  Msg: TChannelMsg;
begin
  G := FGuard;
  if FUnattended then
    // This PC's owner turned on unattended access, so the session starts without
    // the question.
    Answer := caControl
  else if GLogonMode then
  begin
    // The sign-in screen: nobody here to ask. Only the helper who restarted
    // this PC, with the ticket it was given, gets in.
    if (FTicket <> '') and Assigned(GCheckRestartTicket) and
      GCheckRestartTicket(FTicket, False) then
      Answer := caControl
    else
    begin
      DiagLog('sign-in screen: no valid restart ticket, session refused');
      Answer := caDeny;
    end;
  end
  else if (FTicket <> '') and Assigned(GCheckRestartTicket) and
    GCheckRestartTicket(FTicket, True) then
  begin
    // The helper who restarted this PC, back after the sign-in: no question
    // (the ticket is used up now)
    DiagLog('restart ticket accepted after the sign-in');
    Answer := caControl;
  end
  else
    Answer := AskConsent(HelperTitle, FClient.PeerAddress, FClient.CheckNumber,
      FTools.HelperPicture);
  if not G.IsAlive then
    Exit;  // the partner left while the question was open
  case Answer of
    caControl:
      FMode := modeControl;
    caViewOnly:
      FMode := modeViewOnly;
  else
    DisconnectLater;
    Exit;
  end;
  FAllowed := True;
  // Reach remains responsible for the relay, peer identity and consent. The
  // preinstalled service only performs the local input/capture operations that
  // this explicitly allowed session cannot do at higher integrity.
  SetPrivilegedInputAllowed(True);
  FWantFull := True;
  SendMode;
  if Assigned(FOnAllowed) then
    FOnAllowed(Self);  // e.g. the main window gets out of the way
  FTools.Announce;  // tell the helper this PC's name and screens
  SendGamingState(0);  // and that this PC has gaming mode (an older one says nothing)
  // What the helper sent before the person allowed it (e.g. a chat line)
  for Msg in FEarly do
    ChannelMsg(Msg);
  FEarly.Clear;

  // The always-on-top Stop bar is gone: it fought elevated windows for z-order
  // and froze the app when an admin window opened during a session. The person
  // ends a session with the Disconnect button in the main Reach window instead.
  if not FKeepWallpaper then
    ClearWallpaper;
  CheckHeadlessScreen;  // monitor off: not a 640x480 picture for the helper

  FCaptureTimer := NewTimer(CaptureIntervalMs, CaptureTimer);
  FSendTimer := NewTimer(SendIntervalMs, SendTimer);
  FCaptureTimer.Enabled := True;
  FSendTimer.Enabled := True;
end;

function TReachSession.CurrentMode: Byte;
begin
  if (FStopBar <> nil) and FStopBar.Paused then
    Result := modePaused
  else
    Result := FMode;
end;

function SessWtsQuery(hServer: THandle; SessionId: DWORD; InfoClass: Integer;
  out ppBuffer: Pointer; out pBytesReturned: DWORD): BOOL; stdcall;
  external 'wtsapi32.dll' name 'WTSQuerySessionInformationW';
procedure SessWtsFree(pMemory: Pointer); stdcall;
  external 'wtsapi32.dll' name 'WTSFreeMemory';

/// This process runs in a session that is disconnected (a Remote Desktop
/// session whose window was closed): Windows does not draw its desktop.
function RdpSessionDisconnected: Boolean;
const
  CurrentSession = DWORD($FFFFFFFF);
  InfoConnectState = 8;
  StateDisconnected = 4;
var
  Buf: Pointer;
  Len: DWORD;
begin
  Result := False;
  Buf := nil;
  if SessWtsQuery(0, CurrentSession, InfoConnectState, Buf, Len) and (Buf <> nil) then
    try
      Result := (Len >= SizeOf(Integer)) and (PInteger(Buf)^ = StateDisconnected);
    finally
      SessWtsFree(Buf);
    end;
end;

procedure TReachSession.SendMode;
var
  P: TIdBytes;
  AdminReady: Boolean;
begin
  // [PKT_MODE][mode][1 if admin windows are available][1 if a UAC/sign-in prompt is up]
  // The LocalSystem desktop broker provides admin-window access without making
  // the full Reach client run elevated or prompting for UAC.
  SetLength(P, 4);
  P[0] := PKT_MODE;
  P[1] := CurrentMode;
  AdminReady := IsProcessElevated or PrivilegedDesktopAgentAvailable;
  P[2] := Ord(AdminReady);
  FWasSecure := not UserDesktopActive;
  P[3] := Ord(FWasSecure);
  // 2: this Reach Out runs in a Remote Desktop session whose window is closed;
  // Windows draws no picture then (an older helper shows no banner for it)
  if RdpSessionDisconnected then
    P[3] := 2;
  Send(P);
end;

procedure TReachSession.ChanStats;
var
  Now_: UInt64;
  Secs: Double;
begin
  // Every 2 s while messages (files) move: speed and how the channel copes
  Now_ := TThread.GetTickCount64;
  if Now_ - FChanStatAt < 2000 then
    Exit;
  Secs := (Now_ - FChanStatAt) / 1000;
  if (FChanStatAt <> 0) and ((FChannel.StatBytesOut - FChanStatBytes > 20000) or
     (FChannel.StatMsgsIn - FChanStatIn > 20)) then
    DiagLog(Format('[chan] out=%d KB/s in=%d msg/s window=%d backlog=%d srtt=%d ms ' +
      'rto=%d ms resends timeout=%d fast=%d spurious=%d dup-in=%d rate-limit=%d %s',
      [Round((FChannel.StatBytesOut - FChanStatBytes) / 1024 / Secs),
       Round((FChannel.StatMsgsIn - FChanStatIn) / Secs), FChannel.Window,
       FChannel.Backlog, FChannel.SrttMs, FChannel.RtoMs,
       FChannel.StatResendTimeout, FChannel.StatResendFast,
       FChannel.StatSpurious, FChannel.StatDupIn,
       FChannel.RateLimit, IfThen(FClient.ViaRelay, 'relay', 'direct')]));
  FChanStatAt := Now_;
  FChanStatBytes := FChannel.StatBytesOut;
  FChanStatIn := FChannel.StatMsgsIn;
end;

procedure TReachSession.ClientPathChanged(Sender: TObject);
begin
  // Relay -> direct (or back) during the session: "direct" / "through the
  // server" on the session bar; the message pacing follows in ChanTimer
  if FIsViewer then
    ViewerInfo(FInfoMode);
end;

procedure TReachSession.ClientData(Sender: TObject; const AData: TIdBytes);
var
  Msg: TChannelMsg;
  P: TIdBytes;
begin
  if Length(AData) = 0 then
    Exit;
  // Chat, clipboard, files and commands
  if (AData[0] = PKT_MSG) or (AData[0] = PKT_MSG_ACK) then
  begin
    if AData[0] = PKT_MSG_ACK then
    begin
      FChannel.HandleAck(AData);
      // Room in the window: send the next messages now, not on the next tick
      for P in FChannel.Poll do
        Send(P);
    end
    else
    begin
      for Msg in FChannel.HandleMsg(AData) do
        if FIsViewer or FAllowed or (Msg.Kind in [mkCaps, mkAudio, mkProfile,
          mkProfilePic, mkWallpaper, mkRestartTicket]) then
          ChannelMsg(Msg)
        else
          // Before the person allows the session only the helper's profile and
          // settings are taken; everything else waits until then
          FEarly.Add(Msg);
      // Acknowledge every few messages (at once after a gap), so the sender's
      // window keeps moving without waiting for the timers on both sides
      if FChannel <> nil then
      begin
        P := FChannel.TakeAck;
        if P <> nil then
          Send(P);
      end;
    end;
    Exit;
  end;
  if FIsViewer then
    ViewerData(AData)
  else
    HostData(AData);
end;

procedure TReachSession.ChannelMsg(const Msg: TChannelMsg);
begin
  // Sign-in screen support
  if Msg.Kind = mkRestartTicket then
  begin
    RestartTicketMsg(Msg);
    Exit;
  end;
  if Msg.Kind = mkLogonHandover then
  begin
    if FIsViewer then
    begin
      FTools.MarkRestartAsked;  // reconnect once the person's Reach Out runs
      FHandedOver := True;
      ViewerInfo('signed in - reconnecting');
    end;
    Exit;
  end;
  // As SYSTEM at the sign-in screen: no chat, clipboard, files or elevation
  if not FIsViewer and GLogonMode and (Msg.Kind in [mkChat, mkClipboard,
    mkFileOffer, mkFileData, mkFileEnd, mkFileCancel, mkElevate, mkClipImage,
    mkClipFiles, mkClipFetch, mkClipFileOffer, mkClipFilesDone, mkFileRefuse]) then
    Exit;
  if Msg.Kind = mkCaps then
  begin
    // The helper's PC says whether it can show H.264 video, and whether it
    // takes several frames in flight (an older one, or the Mac, takes one)
    if not FIsViewer and (Length(Msg.Data) >= 1) then
    begin
      FVideoWanted := (Msg.Data[0] and capH264) <> 0;
      FTxLock.Enter;
      try
        FFrameTx.Legacy := (Msg.Data[0] and capPipeline) = 0;  // a change cancels
      finally
        FTxLock.Leave;
      end;
      FWantFull := True;
      DiagLog(Format('helper can show H.264: %s, several frames in flight: %s',
        [BoolToStr(FVideoWanted, True), BoolToStr(not FFrameTx.Legacy, True)]));
    end;
  end
  else if Msg.Kind = mkWallpaper then
  begin
    // The helper's choice: plain black desktop (faster) or the person's own
    if not FIsViewer and (Length(Msg.Data) >= 1) then
    begin
      FKeepWallpaper := Msg.Data[0] = 0;
      if FAllowed then
        if FKeepWallpaper then
          RestoreWallpaper
        else if not FWallpaperCleared then
          ClearWallpaper;
    end;
  end
  else if Msg.Kind = mkAudio then
  begin
    // The helper turned the sound on or off (mute)
    if not FIsViewer and (Length(Msg.Data) >= 1) then
    begin
      FAudioOn := Msg.Data[0] <> 0;
      if not FAudioOn then
        FreeAndNil(FAudioCap);
    end;
  end
  else if Msg.Kind = mkGaming then
  begin
    if FIsViewer then
      ViewerGamingMsg(Msg.Data)
    else if Length(Msg.Data) >= 1 then
      SetGaming(Msg.Data[0] <> 0);
  end
  else if Msg.Kind in [mkProbe, mkProbeResult] then
    ProbeMsg(Msg)
  else if Msg.Kind in [mkScript, mkScriptOut, mkScriptStop] then
    ScriptMsg(Msg)
  // A restart needs full control, not view only; first a restart ticket for
  // the sign-in screen goes to the helper
  else if not FIsViewer and (Msg.Kind = mkRestart) and
    (CurrentMode = modeControl) then
    PrepareRestart(Msg)
  else if FIsViewer or not (Msg.Kind in [mkRestart, mkElevate]) or
    (CurrentMode = modeControl) then
    FTools.HandleMessage(Msg);
end;

procedure TReachSession.ToolsProfile(Sender: TObject);
begin
  // The helper's name and picture are here: ask the person now (instead of
  // waiting for ProfileWaitMs), and show them in the main window
  StartConsent;
  if Assigned(FOnHelperInfo) then
    FOnHelperInfo(Self);
end;

procedure TReachSession.ConsentTimer(Sender: TObject);
begin
  StartConsent;  // no profile came in time: ask with what we know
end;

procedure TReachSession.StartConsent;
var
  G: ISessionGuard;
begin
  if FIsViewer or FConsentStarted then
    Exit;
  FConsentStarted := True;
  FConsentTimer.Enabled := False;
  // Ask outside the network event that got us here
  G := FGuard;
  TThread.ForceQueue(nil,
    procedure
    begin
      if G.IsAlive then
        AskPermission;
    end);
end;

function TReachSession.HelperTitle: string;
begin
  // "Arnold Jonker, Jonker IT", or the name the server knows when no profile came
  Result := FTools.HelperName;
  if Result = '' then
    Result := FClient.PartnerName
  else if FTools.HelperCompany <> '' then
    Result := Result + ', ' + FTools.HelperCompany;
end;

function TReachSession.GetHelperName: string;
begin
  Result := FTools.HelperName;
end;

function TReachSession.GetHelperPicture: TBitmap;
begin
  Result := FTools.HelperPicture;
end;

{ Host }

procedure TReachSession.HostData(const AData: TIdBytes);
var
  Ms: Cardinal;
  Room: Boolean;
begin
  if not FAllowed then
    Exit;
  case AData[0] of
    PKT_FRAME_ACK:
      begin
        FTxLock.Enter;
        try
          if FFrameTx.HandleAck(AData, Ms) then
            Inc(FStatAcked);
          Room := FFrameTx.CanStart;
        finally
          FTxLock.Leave;
        end;
        // The helper has the whole frame: send the next one right away instead
        // of waiting for the next capture tick
        if Room then
          TryCapture(True);
      end;
    PKT_FRAME_NACK:
      begin
        FTxLock.Enter;
        try
          FFrameTx.HandleNack(AData);
        finally
          FTxLock.Leave;
        end;
      end;
    PKT_WANT_FULL:
      FWantFull := True;
    PKT_INPUT:
    begin
      Inc(FInputsRx);
      if CurrentMode = modeControl then
        Send(FInputRx.HandleInput(AData, HostReplay))
      else
        // View only or paused: acknowledge, so the helper stops resending,
        // but never apply
        Send(FInputRx.HandleInput(AData,
          procedure(const AEvent: TInputEvent)
          begin
          end));
    end;
  end;
end;

function WindowFromPhysicalPointReach(APoint: TPoint): HWND; stdcall;
  external user32 name 'WindowFromPhysicalPoint';

/// True when the screen point (real pixels) is on one of Reach's own windows.
function IsOwnWindowAt(AX, AY: Integer): Boolean;
var
  Wnd: HWND;
  Pid: DWORD;
  P: TPoint;
begin
  P.X := AX;
  P.Y := AY;
  Wnd := WindowFromPhysicalPointReach(P);
  Pid := 0;
  if Wnd <> 0 then
    GetWindowThreadProcessId(Wnd, @Pid);
  Result := (Wnd <> 0) and (Pid = GetCurrentProcessId);
end;

procedure TReachSession.HostReplay(const AEvent: TInputEvent);
var
  Vk: Integer;
  Down: Boolean;
begin
  // Ctrl+Alt+End from the helper means Ctrl+Alt+Del here (the helper's own
  // Windows keeps the real Ctrl+Alt+Del for itself). Gaming mode sends keys
  // by scan code, with the virtual key in X.
  if AEvent.Kind in [ikKeyDown, ikKeyUp, ikScanDown, ikScanUp] then
  begin
    if AEvent.Kind in [ikKeyDown, ikKeyUp] then
      Vk := AEvent.Data
    else
      Vk := AEvent.X;
    Down := AEvent.Kind in [ikKeyDown, ikScanDown];
    case Vk of
      VK_CONTROL, VK_LCONTROL, VK_RCONTROL:
        FCtrlDown := Down;
      VK_MENU, VK_LMENU, VK_RMENU:
        FAltDown := Down;
      VK_END:
        if FCtrlDown and FAltDown then
        begin
          if Down then
            SendCtrlAltDel;
          Exit;  // not passed on as End
        end;
    end;
  end;
  // A press on Reach's own window (its minimize, close or title bar) makes
  // Windows wait for the release inside Reach's own main thread. But that thread
  // is also the one that receives and replays the helper's input, so the release
  // never came: the session froze until Windows gave up (~30 s). So a press on
  // our own window is held back and replayed together with its release.
  case AEvent.Kind of
    ikMouseDown:
      if IsOwnWindowAt(AEvent.X + SharedOrigin.X, AEvent.Y + SharedOrigin.Y) then
      begin
        FHeldDown := AEvent;
        FHasHeldDown := True;
        Exit;
      end;
    ikMouseMove:
      if FHasHeldDown then
        Exit;  // dragging on our own window: wait for the release
    ikMouseUp:
      if FHasHeldDown then
      begin
        FHasHeldDown := False;
        ReplayInput(FHeldDown);  // press and release now arrive together
      end;
  end;
  ReplayInput(AEvent);
end;

procedure TReachSession.CapturePass;
var
  Secure: Boolean;
begin
  Inc(FModeTicks);
  if FModeTicks mod HeartbeatTicks = 0 then  // ~ every 2 s, to spot a freeze gap
    DiagLog(Format('host heartbeat tick=%d sent=%d inputs=%d inflight=%d fps=%d mode=%d [%s] (%s)',
      [FModeTicks, FFramesSent, FInputsRx, FFrameTx.Count, LevelFps(FLevel),
       CurrentMode, FCapturer.Diag, FRateWhy]));
  // The monitor may go off (or be switched off) during the session too
  if FModeTicks mod (HeartbeatTicks * 5) = 0 then  // ~ every 10 s
    CheckHeadlessScreen;
  CheckFrameRate;
  if FGaming then
    GamingCheck;
  Secure := not UserDesktopActive;
  // Just came back from a UAC prompt or the sign-in/lock screen: the whole screen
  // was redrawn, so take one clean full picture and drop any half-sent frame.
  if FWasSecure and not Secure then
  begin
    FWantFull := True;
    FTxLock.Enter;
    try
      if FFrameTx.InFlight then
        FFrameTx.Cancel;
    finally
      FTxLock.Leave;
    end;
  end;
  // Tell the viewer at once when the secure screen appears or goes away, so its
  // banner is timely; otherwise refresh the mode every 2 s
  if (FModeTicks mod ModeEveryTicks = 0) or (Secure <> FWasSecure) then
    SendMode;
  TryCapture(False);
end;

procedure TReachSession.TryCapture(AFromAck: Boolean);
var
  Blob: TBytes;
  DoCapture: Boolean;
  T0: Cardinal;
begin
  if CurrentMode = modePaused then
    Exit;
  // Also right after a confirmed frame: ~60 (or ~30) frames a second at most
  if timeGetTime - FLastCapture < FFrameGapMs then
    Exit;

  // Decide whether to grab a new picture: only when there is room (no frame
  // in flight, or with capPipeline fewer than MaxFramesInFlight), or when the
  // oldest one has been stuck too long (then abandon them all and resync).
  FTxLock.Enter;
  try
    if FFrameTx.InFlight and
       (TThread.GetTickCount64 - FFrameTx.OldestStarted > StuckFrameMs) then
    begin
      FFrameTx.Cancel;
      FWantFull := True;
      DoCapture := True;
    end
    else
      DoCapture := FFrameTx.CanStart;
  finally
    FTxLock.Leave;
  end;
  // For CheckFrameRate: a due capture that found no room means the link (or
  // the helper's PC) cannot keep up with this rate
  if not AFromAck then
  begin
    Inc(FStatWanted);
    if not DoCapture then
      Inc(FStatBlocked);
  end;
  if not DoCapture then
    Exit;

  T0 := timeGetTime;
  FLastCapture := T0;
  Blob := CaptureBlob;
  FWantFull := False;
  // Gaming mode: nothing new on screen yet. With graphics-card capture that
  // check is cheap, so look again at the next pacer tick (2 ms) instead of a
  // whole frame time later: the game's next frame goes out the moment it is
  // there. (GDI capture copies the whole screen each time: keep the gap.)
  if (Length(Blob) = 0) and FGaming and (FCapturer.Source = 'gpu') then
    FLastCapture := T0 - FFrameGapMs;
  if Length(Blob) > 0 then
  begin
    // Repeats of a still picture say nothing about whether this PC and the
    // link keep up with moving pictures: CheckFrameRate leaves them out
    if not FBlobStill then
    begin
      Inc(FStatCaptures);
      Inc(FStatEncodeMs, timeGetTime - T0);
    end;
    FTxLock.Enter;
    try
      FFrameTx.Start(Blob);
      FFrameStarted := TThread.GetTickCount64;
      Inc(FFramesSent);
    finally
      FTxLock.Leave;
    end;
    SendPass;
  end;
end;

procedure TReachSession.CheckFrameRate;
var
  Tick, Elapsed: UInt64;
  Blocked, Encode, Grab: Double;
  Why: string;
begin
  // Host, every FpsCheckMs: can the link and this PC keep up with 60 frames a
  // second? Only frames that were really due count, so a still screen (no
  // frames at all) never looks bad, and it may go back to 60 meanwhile.
  Tick := TThread.GetTickCount64;
  if FStatStart = 0 then
  begin
    FStatStart := Tick;
    Exit;
  end;
  Elapsed := Tick - FStatStart;
  if Elapsed < FpsCheckMs then
    Exit;
  if FStatWanted > 0 then
    Blocked := FStatBlocked / FStatWanted
  else
    Blocked := 0;
  if FStatCaptures > 0 then
  begin
    Encode := FStatEncodeMs / FStatCaptures;
    Grab := FStatGrabMs / FStatCaptures;
  end
  else
  begin
    Encode := 0;
    Grab := 0;
  end;
  Why := Format('%d frames confirmed in %d ms, %d%% of due captures found no room, ' +
    'capture + encode %.1f ms (screen grab %.1f ms)', [FStatAcked, Integer(Elapsed),
    Round(Blocked * 100), Encode, Grab]);
  FRateWhy := Why;
  if FStatCaptures < MinJudgeCaptures then
    // Too few frames to tell: keep the rate and the counts as they are
  else
  begin
    // Down a step: frames pile up (the link or the helper's PC cannot keep
    // up) or capture + encode takes too much of the frame time
    if (FLevel > 0) and ((Blocked > BlockedTooMuch) or (Encode > TooSlowMs)) then
      Inc(FBad)
    else
      FBad := 0;
    if FBad >= 2 then
    begin
      SetLevel(FLevel - 1, Why);
      // Try the higher rate again later, each time a little later
      FRetryUpAt := Tick + FRetryDelayMs;
      FRetryDelayMs := FRetryDelayMs * 2;
      if FRetryDelayMs > MaxRetry60Ms then
        FRetryDelayMs := MaxRetry60Ms;
    end
    else
    begin
      if (FLevel >= 1) and (Tick - FLevelSince > Steady60Ms) then
        FRetryDelayMs := FirstRetry60Ms;  // it holds: a later drop waits short again
      // Up a step: 30 -> 60 after two clean looks; 60 -> the top rate (gaming
      // mode only) after three, with room to spare in the frame time, because
      // a steady 60 beats a stuttering 120 (and costs less bandwidth)
      if (FLevel < MaxLevel) and (Blocked < BlockedClean) and
         (Encode < CleanMs) and (Tick >= FRetryUpAt) then
        Inc(FGood)
      else
        FGood := 0;
      if FGood >= 2 + FLevel then
        SetLevel(FLevel + 1, Why);
    end;
  end;
  FStatStart := Tick;
  FStatAcked := 0;
  FStatWanted := 0;
  FStatBlocked := 0;
  FStatCaptures := 0;
  FStatEncodeMs := 0;
  FStatGrabMs := 0;
end;

function TReachSession.MaxLevel: Integer;
begin
  // 60 at most, except in gaming mode on a screen faster than 60 Hz
  if FGaming and (FTopFps > 60) then
    Result := 2
  else
    Result := 1;
end;

function TReachSession.TooSlowMs: Double;
begin
  // Capture + encode that is too slow for the current rate
  case FLevel of
    0: Result := MaxInt;
    1: Result := EncodeTooSlowMs;
  else
    Result := 800 / FTopFps;  // 120 a second: 6.7 ms of the 8.3
  end;
end;

function TReachSession.CleanMs: Double;
begin
  // Capture + encode fast enough to go one rate up
  if FLevel = 0 then
    Result := EncodeCleanMs
  else
    Result := 600 / FTopFps;  // to 120 a second: under 5 ms
end;

function TReachSession.LevelFps(ALevel: Integer): Integer;
begin
  case ALevel of
    0: Result := 30;
    1: Result := 60;
  else
    Result := FTopFps;
  end;
end;

procedure TReachSession.SetLevel(ALevel: Integer; const AWhy: string);
begin
  if ALevel < 0 then
    ALevel := 0;
  if ALevel > MaxLevel then
    ALevel := MaxLevel;
  FBad := 0;
  FGood := 0;
  FLevelSince := TThread.GetTickCount64;
  if ALevel = FLevel then
    Exit;
  FLevel := ALevel;
  case ALevel of
    0: FFrameGapMs := Gap30Ms;
    1: FFrameGapMs := Gap60Ms;
  else
    FFrameGapMs := 1000 div Cardinal(FTopFps) - 1;  // 120 a second: 7 ms
  end;
  // The video encoder is made again for the new rate, starting with a key
  // frame (the frames still in flight are of the old one and come first)
  FreeAndNil(FEncoder);
  DiagLog(Format('frame rate now %d a second (%s)', [LevelFps(ALevel), AWhy]));
  if FGaming then
    SendGamingState(0);  // the helper's bar shows the rate it may reach
end;

{ Gaming mode, helped PC }

procedure TReachSession.SendGamingState(AExtra: Byte);
var
  Flags: Byte;
begin
  // [flags][top fps][screen Hz]: gfAvailable always (this PC has gaming mode)
  Flags := gfAvailable or AExtra;
  if FGaming then
  begin
    Flags := Flags or gfOn;
    if FPointerHidden then
      Flags := Flags or gfPointerHidden;
  end;
  FChannel.Post(mkGaming, TBytes.Create(Flags, Byte(Min(LevelFps(MaxLevel), 255)),
    Byte(Min(FScreenHz, 255))));
end;

procedure TReachSession.SetGaming(AOn: Boolean);
begin
  // Gaming mode needs the direct link: through the server (free: about
  // 2 Mbit/s; any server adds a hop and delay) it would only disappoint
  if AOn and FClient.ViaRelay then
  begin
    DiagLog('gaming mode refused: the link goes through the server');
    if FGaming then
      SetGaming(False);
    SendGamingState(gfRelay);
    Exit;
  end;
  if AOn = FGaming then
  begin
    SendGamingState(0);  // the helper asked again: tell it how things are
    Exit;
  end;
  FGaming := AOn;
  FTxLock.Enter;
  try
    if AOn then
      FFrameTx.MaxInFlight := GamingFramesInFlight
    else
      FFrameTx.MaxInFlight := MaxFramesInFlight;
  finally
    FTxLock.Leave;
  end;
  if AOn then
  begin
    // The top rate is what this screen shows (a game cannot run faster on it),
    // at most 120. It starts at the rate it has now (60, or 30 on a weak link)
    // and only goes up when that runs cleanly (CheckFrameRate)
    FScreenHz := SharedRefreshRate;
    FTopFps := EnsureRange(FScreenHz, 60, 120);
    FPointerHidden := PointerHidden;
    FRetryUpAt := 0;
    if FPacer = nil then
      FPacer := TGamePacer.Create(GamingTick);
  end
  else
  begin
    FreeAndNil(FPacer);
    FPointerHidden := False;
    if FLevel > MaxLevel then
      SetLevel(MaxLevel, 'gaming mode off');
  end;
  // A new encoder with gaming mode's speed setting, starting with a key frame
  FreeAndNil(FEncoder);
  DiagLog(Format('gaming mode %s (screen %d Hz, top rate %d a second, now %d)',
    [IfThen(AOn, 'on', 'off'), FScreenHz, LevelFps(MaxLevel), LevelFps(FLevel)]));
  SendGamingState(0);
end;

procedure TReachSession.GamingTick(Sender: TObject);
begin
  // Every 2 ms: a new frame when one is due and the screen has one, and the
  // chunks of the frames in flight
  if not FAllowed then
    Exit;
  TryCapture(False);
  SendPass;
end;

procedure TReachSession.GamingCheck;
var
  Hidden: Boolean;
begin
  if FModeTicks mod GamingCheckTicks <> 0 then
    Exit;
  // The link fell back to the server mid-session: gaming mode ends
  if FClient.ViaRelay then
  begin
    SetGaming(True);  // refuses, switches off and tells the helper why
    Exit;
  end;
  // A game took the mouse (hid the pointer): the helper's viewer locks its
  // mouse and sends movements instead of positions; and back when it shows
  Hidden := PointerHidden;
  if Hidden <> FPointerHidden then
  begin
    FPointerHidden := Hidden;
    SendGamingState(0);
  end;
end;

procedure TReachSession.SendPass;
var
  Pkts: TArray<TIdBytes>;
  P: TIdBytes;
begin
  FTxLock.Enter;
  try
    Pkts := FFrameTx.NextPackets(BurstChunks);
  finally
    FTxLock.Leave;
  end;
  for P in Pkts do
    Send(P);
end;

procedure TReachSession.CaptureTimer(Sender: TObject);
begin
  try
    CapturePass;
  except
    // a failed capture must not stop the timer loop
  end;
end;

procedure TReachSession.SendTimer(Sender: TObject);
begin
  try
    SendPass;
  except
  end;
end;

function TReachSession.CaptureBlob: TBytes;
const
  // Sharpening after movement: start once the screen was still this long
  // (a short pause mid-scroll does not count), send at most this many repeat
  // frames, and stop early when two in a row come out this small (fraction
  // of a normal frame): the encoder then has nothing left to improve
  RefineDelayMs = 80;
  RefineFrames = 10;
  RefineDoneDiv = 16;
  // A changed picture at least this fraction of a normal frame was probably
  // squeezed (scrolling, a window moving): sharpen once it stops. Smaller
  // ones (a blinking caret, a clock) were sent sharp already.
  RefineArmDiv = 4;
  // A still screen still sends this many frames a second (never 0)
  IdleFps = 5;
var
  Bits: PByte;
  Stride, W, H, Kbps: Integer;
  Key, Refine, Idle: Boolean;
  Frame: TBytes;
  T0: Cardinal;
  Hdr: array[0..4] of Byte;
  Sz: Word;
begin
  Result := nil;
  Key := False;
  Refine := False;
  Idle := False;
  FBlobStill := False;
  // H.264 video when the helper's PC can show it and this PC can encode it;
  // otherwise (or if anything about it fails) the picture tiles as before
  if FVideoWanted and not FVideoFailed then
  begin
    // Secure-desktop pictures (UAC, sign-in screen) are captured by ReachService
    // and come back as tiles: the normal Reach process cannot see them. Tiles
    // only while that screen is up; back on the normal desktop, video again,
    // starting with a key frame.
    if UserDesktopActive = FOnSecureDesktop then
    begin
      FOnSecureDesktop := not FOnSecureDesktop;
      FWantFull := True;  // a full tile picture, or a key frame, after the switch
      if FOnSecureDesktop then
        DiagLog('secure desktop: tiles through the support service')
      else
        DiagLog('normal desktop again: H.264 video');
    end;
  end;
  if FVideoWanted and not FVideoFailed and not FOnSecureDesktop then
  begin
    T0 := timeGetTime;
    if FCapturer.CaptureVideo(FWantFull, Bits, Stride, W, H) then
      FMotionAt := timeGetTime
    else
    begin
      // Nothing changed. After movement the last picture is still a little
      // blurred (the encoder had to squeeze every moving frame into the same
      // bitrate): encode it again a few times, with more bits, until it is
      // sharp. Not in gaming mode (games move all the time).
      // After that the still picture keeps going out at IdleFps (a few
      // hundred bytes each once sharp), so the picture never stops at 0
      // frames a second: the encoder keeps improving it a little with every
      // frame, also when it would not take the higher bitrate above.
      if FGaming or (FEncoder = nil) or
         (timeGetTime - FMotionAt < RefineDelayMs) or
         ((FRefineLeft <= 0) and (timeGetTime - FIdleAt < 1000 div IdleFps)) or
         not FCapturer.LastVideo(Bits, Stride, W, H) or
         (W <> FEncW) or (H <> FEncH) then
        Exit;  // nothing to send
      Refine := FRefineLeft > 0;
      Idle := not Refine;
      FIdleAt := timeGetTime;
      FBlobStill := True;
    end;
    if not (Refine or Idle) then
      Inc(FStatGrabMs, timeGetTime - T0);
    Key := FWantFull;
    if (FEncoder = nil) or (W <> FEncW) or (H <> FEncH) then
    begin
      FreeAndNil(FEncoder);
      // About 0.12 bit per pixel at 30 frames a second: 7.5 Mbit/s at 1080p;
      // at 60 0.08 (each frame differs less from the one before): 10 Mbit/s.
      // Made again when CheckFrameRate changes the rate.
      // Gaming mode's top rate (up to 120): 0.05 (frames differ even less),
      // so 120 costs about a quarter more than 60, not double.
      case FLevel of
        0: Kbps := Round(W * H * 30 * 0.12 / 1000);
        1: Kbps := Round(W * H * 60 * 0.08 / 1000);
      else
        Kbps := Round(W * H * FTopFps * 0.05 / 1000);
      end;
      if Kbps < 2000 then
        Kbps := 2000;
      if Kbps > 20000 then
        Kbps := 20000;
      try
        FEncoder := TH264Encoder.Create(W, H, LevelFps(FLevel), Kbps, FGaming);
        FEncW := W;
        FEncH := H;
        FEncBudget := Kbps * 125 div LevelFps(FLevel);
        FRefineLeft := 0;
        Key := True;
        DiagLog('H.264 encoder: ' + FEncoder.EncoderName);
      except
        on E: Exception do
        begin
          DiagLog('No H.264 encoder, using tiles: ' + E.Message);
          FVideoFailed := True;
          FWantFull := True;  // the tiles start with a full picture
        end;
      end;
    end;
  end;
  if FVideoWanted and not FVideoFailed and not FOnSecureDesktop then
  begin
    try
      // More bits a second only while sharpening a still picture
      FEncoder.SetBoost(Refine);
      Frame := FEncoder.Encode(Bits, Stride, Key);
      if Refine then
      begin
        Dec(FRefineLeft);
        // One small frame says little (the rate control sometimes skips one
        // and then goes on improving); two in a row: nothing left to improve
        if Length(Frame) < FEncBudget div RefineDoneDiv then
        begin
          Inc(FRefineSmall);
          if FRefineSmall >= 2 then
            FRefineLeft := 0;
        end
        else
          FRefineSmall := 0;
        if FRefineLeft <= 0 then
          FEncoder.SetBoost(False);
      end
      else if not Idle and (Length(Frame) >= FEncBudget div RefineArmDiv) then
      begin
        FRefineLeft := RefineFrames;  // a squeezed frame: sharpen when still
        FRefineSmall := 0;
      end;
    except
      on E: Exception do
      begin
        DiagLog('H.264 encode failed, using tiles: ' + E.Message);
        FreeAndNil(FEncoder);
        FVideoFailed := True;
        FWantFull := True;
        Frame := nil;
      end;
    end;
  end;
  if FVideoWanted and not FVideoFailed and not FOnSecureDesktop then
  begin
    if Length(Frame) = 0 then
      Exit;
    Hdr[0] := fmtH264;
    Sz := W;
    Move(Sz, Hdr[1], 2);
    Sz := H;
    Move(Sz, Hdr[3], 2);
    SetLength(Result, 5 + Length(Frame));
    Move(Hdr[0], Result[0], 5);
    Move(Frame[0], Result[5], Length(Frame));
    Exit;
  end;
  Frame := FCapturer.CaptureUpdate(FWantFull);
  if Length(Frame) = 0 then
    Exit;
  SetLength(Result, 1 + Length(Frame));
  Result[0] := fmtTiles;
  Move(Frame[0], Result[1], Length(Frame));
end;

procedure TReachSession.ShowVideo(const ABlob: TBytes);
var
  W, H: Word;
  Bits: PByte;
  Stride: Integer;
begin
  if Length(ABlob) < 6 then
    Exit;
  Move(ABlob[1], W, 2);
  Move(ABlob[3], H, 2);
  if (FDecoder = nil) or (W <> FDecW) or (H <> FDecH) then
  begin
    FreeAndNil(FDecoder);
    try
      FDecoder := TH264Decoder.Create(W, H);
      FDecW := W;
      FDecH := H;
      DiagLog('H.264 decoder: ' + FDecoder.DecoderName);
    except
      on E: Exception do
      begin
        DiagLog('No H.264 decoder: ' + E.Message);
        VideoUnavailable;
        Exit;
      end;
    end;
  end;
  FViewer.VideoTarget(W, H, Bits, Stride);
  try
    if FDecoder.Decode(Copy(ABlob, 5, Length(ABlob) - 5), Bits, Stride) then
      FViewer.VideoDone;
    if FDecoder.TakeRestarted then
    begin
      // Graphics-card decoding failed; the software decoder needs a key frame
      DiagLog('H.264 decoder: ' + FDecoder.DecoderName);
      Send(MakePacket(PKT_WANT_FULL));
    end;
  except
    on E: Exception do
    begin
      DiagLog('H.264 decode failed: ' + E.Message);
      VideoUnavailable;
    end;
  end;
end;

procedure TReachSession.SendAudio;
var
  Packet: TBytes;
  P: TIdBytes;
begin
  // Host: pass on what the speakers play, while the helper is listening
  if not FAudioOn or FAudioFailed then
    Exit;
  if FAudioCap = nil then
    try
      FAudioCap := TLoopbackCapture.Create;
      DiagLog('sound: recording the speakers');
    except
      on E: Exception do
      begin
        DiagLog('no sound to send: ' + E.Message);
        FAudioFailed := True;
        Exit;
      end;
    end;
  try
    for Packet in FAudioCap.Poll do
    begin
      Inc(FAudioSeq);
      SetLength(P, 5 + Length(Packet));
      P[0] := PKT_AUDIO;
      Move(FAudioSeq, P[1], 4);
      Move(Packet[0], P[5], Length(Packet));
      Send(P);
    end;
  except
    on E: Exception do
    begin
      // e.g. the playback device was unplugged: set it up again next time
      DiagLog('sound stopped: ' + E.Message);
      FreeAndNil(FAudioCap);
    end;
  end;
end;

procedure TReachSession.PlayAudio(const AData: TIdBytes);
begin
  // Viewer: play the other PC's sound unless muted
  if FMuted or FPlayerFailed or (Length(AData) <= 5) then
    Exit;
  if FPlayer = nil then
    try
      FPlayer := TAudioPlayer.Create;
    except
      on E: Exception do
      begin
        DiagLog('cannot play sound: ' + E.Message);
        FPlayerFailed := True;
        FChannel.Post(mkAudio, TBytes.Create(0));  // no use sending it
        Exit;
      end;
    end;
  FPlayer.Play(Copy(TBytes(AData), 5, Length(AData) - 5));
end;

procedure TReachSession.ViewerMute(Sender: TObject; AValue: Boolean);
begin
  FMuted := AValue;
  if FMuted and (FPlayer <> nil) then
    FPlayer.Clear;
  // Muted: the other PC stops sending, which also saves the bandwidth
  FChannel.Post(mkAudio, TBytes.Create(Byte(Ord(not FMuted))));
end;

procedure TReachSession.ViewerShowThumbs(Sender: TObject; AValue: Boolean);
begin
  FChannel.Post(mkThumbsOn, TBytes.Create(Byte(Ord(AValue))));
end;

procedure TReachSession.ViewerEdge(Sender: TObject; ADir: Integer; AFracY: Double);
var
  Mons: TArray<TRect>;
  Cur: TRect;
  I, Best, AbsY, Dist, BestDist: Integer;
begin
  // The helper pushes the mouse against the left or right edge of the picture:
  // go on to the other PC's screen on that side, as if the screens were one
  // desktop. Uses the real layout of the other PC's screens.
  if not GEdgeSwitch or (TThread.GetTickCount64 - FLastEdgeSwitch < EdgeCooldownMs) then
    Exit;
  Mons := FTools.Monitors;
  I := FViewer.CurrentScreen;
  if (Length(Mons) < 2) or (I < 0) or (I >= Length(Mons)) then
    Exit;
  Cur := Mons[I];
  AbsY := Cur.Top + Round(AFracY * (Cur.Height - 1));
  Best := -1;
  BestDist := MaxInt;
  for I := 0 to High(Mons) do
  begin
    if I = FViewer.CurrentScreen then
      Continue;
    // Must lie on that side (touching or close), nearest wins; a screen at the
    // same height as the mouse is preferred over one above or below it
    if ADir > 0 then
    begin
      if Mons[I].Left < Cur.Right - EdgeSlack then
        Continue;
      Dist := Mons[I].Left - Cur.Right;
    end
    else
    begin
      if Mons[I].Right > Cur.Left + EdgeSlack then
        Continue;
      Dist := Cur.Left - Mons[I].Right;
    end;
    if (AbsY < Mons[I].Top) or (AbsY >= Mons[I].Bottom) then
      Inc(Dist, 100000);
    if Dist < BestDist then
    begin
      BestDist := Dist;
      Best := I;
    end;
  end;
  if Best < 0 then
    Exit;  // no screen on that side
  FLastEdgeSwitch := TThread.GetTickCount64;
  FViewer.SelectScreen(Best);
  FTools.PickMonitor(Best);
  FViewer.WarpToEdge(ADir, AFracY);
end;

procedure TReachSession.ViewerElevate(Sender: TObject);
begin
  FTools.RequestElevate;
end;

procedure TReachSession.ViewerCancelSend(Sender: TObject);
begin
  FTools.CancelSend;
end;

procedure TReachSession.ToolsThumb(Sender: TObject; AIndex: Integer);
begin
  FViewer.ThumbChanged(AIndex);
end;

procedure TReachSession.ToolsSendProgress(Sender: TObject; const AName: string;
  ADone, ATotal: Int64; ALeft: Integer);
begin
  FViewer.SetTransfer(AName, ADone, ATotal, ALeft);
end;

procedure TReachSession.VideoUnavailable;
begin
  // Ask the helped PC to go back to picture tiles, starting with a full picture
  FreeAndNil(FDecoder);
  FChannel.Post(mkCaps, TBytes.Create(capPipeline));
  Send(MakePacket(PKT_WANT_FULL));
end;

{ Viewer }

procedure TReachSession.ShowFrame(const ABlob: TBytes);
begin
  if Length(ABlob) = 0 then
    Exit;
  try
    if ABlob[0] = fmtH264 then
      ShowVideo(ABlob)
    else
      FViewer.ShowUpdate(Copy(ABlob, 1, Length(ABlob) - 1));
    FGotFrame := True;
    FLastFrameTick := TThread.GetTickCount64;
  except
    // A broken update leaves the picture unreliable: start over
    FGotFrame := False;
    Send(MakePacket(PKT_WANT_FULL));
  end;
end;

procedure TReachSession.ViewerData(const AData: TIdBytes);
var
  Caption: string;
  Blob: TBytes;
  Reply: TIdBytes;
  Complete: Boolean;
begin
  case AData[0] of
    PKT_FRAME_CHUNK:
      begin
        Complete := FFrameRx.HandleChunk(AData, Blob, Reply);
        Send(Reply);
        if Complete then
          ShowFrame(Blob);
      end;
    PKT_FRAME_CHUNK2:
      begin
        // Several frames in flight: those now complete and in order (the ACK
        // goes out first, so the host can send on while we decode)
        for Blob in FFrameRx2.HandleChunk(AData, Reply) do
        begin
          if Reply <> nil then
          begin
            Send(Reply);
            Reply := nil;
          end;
          ShowFrame(Blob);
        end;
        if Reply <> nil then
          Send(Reply);
      end;
    PKT_INPUT_ACK:
      FInputTx.HandleAck(AData);
    PKT_AUDIO:
      PlayAudio(AData);
    PKT_MODE:
      if Length(AData) >= 2 then
      begin
        FViewerMode := AData[1];
        // Admin windows already available (elevated or the support service):
        // no Admin rights button, a quiet "Admin" on the info line instead.
        // An older host sends no such byte: keep the button.
        if Length(AData) >= 3 then
          FViewerAdmin := Ord(AData[2] = 1)
        else
          FViewerAdmin := -1;
        FViewer.SetAdminReady(FViewerAdmin);
        case FViewerMode of
          modeControl:
            Caption := ' - you have control';
          modeViewOnly:
            Caption := ' - view only';
        else
          Caption := ' - paused by the other person';
        end;
        ViewerInfo(Copy(Caption, 4, MaxInt));  // the bar's partner line
        if (Length(AData) >= 3) and (AData[2] = 1) then
          Caption := Caption + ' (admin windows available)'
        else if FViewerMode = modeControl then
          Caption := Caption + ' (admin windows not available: ask them to click ' +
            '"Allow admin tasks")';
        if FViewer.Caption <> FViewerCaption + Caption then
          FViewer.Caption := FViewerCaption + Caption;
        UpdateViewerGaming;  // gaming mode needs control
        // A Windows security prompt on the other PC: tell the helper, since the
        // screen is frozen until the person there answers it
        if (Length(AData) >= 4) and (AData[3] = 2) then
          FViewer.SetNotice('No picture: the other PC is used through Remote ' +
            'Desktop and that Remote Desktop window is closed. Windows draws ' +
            'its screen again when someone connects with Remote Desktop.')
        else if (Length(AData) >= 4) and (AData[3] = 1) then
          FViewer.SetNotice('The other PC is on a Windows security screen (a sign-in '
            + 'or lock screen, or a UAC prompt). Its screen can''t be shown until '
            + 'someone there signs in or answers the prompt.')
        else
          FViewer.SetNotice('');
      end;
  end;
end;

procedure TReachSession.ViewerTimer(Sender: TObject);
var
  Nack: TIdBytes;
begin
  Inc(FViewerTicks);
  if FViewerTicks mod 20 = 0 then  // ~ every 2 s
    DiagLog(Format('viewer heartbeat tick=%d, since last picture=%d ms',
      [FViewerTicks, Integer(TThread.GetTickCount64 - FLastFrameTick)]));
  // Until the first picture arrives, keep asking (the host may still be
  // waiting for its user to answer)
  if not FGotFrame and (FViewerTicks mod 10 = 0) then
    Send(MakePacket(PKT_WANT_FULL));
  // Keep asking for any chunks still missing in the current frame. Without this
  // the viewer only asks when it happens to get the last chunk, so if that one
  // was lost (likely on a big frame, e.g. minimizing a window) it waited and the
  // picture froze for many seconds.
  // Free version: the time left in a free session, once a second on the bar
  if (FViewerTicks mod 10 = 0) and (FClient.FreeSecondsLeft >= 0) then
    ViewerInfo(FInfoMode);
  // The route can change (direct -> through the server): gaming mode follows
  if FViewerTicks mod 10 = 0 then
    UpdateViewerGaming;
  if FFrameRx.PendingNack(Nack, NackQuietMs) then
    Send(Nack);
  for Nack in FFrameRx2.PendingNacks(NackQuietMs) do
    Send(Nack);
  // Resend input the host has not confirmed yet
  Send(FInputTx.Packet);
end;

procedure TReachSession.ViewerInfo(const AMode: string);
var
  Route: string;
  Left: Integer;
begin
  // Left on the session bar: the other PC's ID, and under it the check
  // number, whether the link is direct or through the server, and the mode
  FInfoMode := AMode;
  if FViewer = nil then
    Exit;
  if FClient.ViaRelay and (FClient.RelaySpeedLimit > 0) then
    // Relay 1.6: free version on both PCs: the relay passes the data on slowly
    Route := 'through the server, limited speed (full speed with Pro)'
  else if FClient.ViaRelay then
    Route := 'through the server'
  else
    Route := 'direct';
  // Free version: a free session shows the time it has left
  Left := FClient.FreeSecondsLeft;
  if Left >= 0 then
    Route := Route + '  ' + #$00B7 + '  ' + Format('free server, %d:%.2d left',
      [Left div 60, Left mod 60]);
  FViewer.SetSessionInfo(FormatReachID(FClient.PartnerID),
    'Check ' + FClient.CheckNumber + '  ' + #$00B7 + '  ' + Route + '  ' + #$00B7 +
    '  ' + AMode + IfThen(FViewerAdmin = 1, '  ' + #$00B7 + '  Admin', ''));
end;

procedure TReachSession.NackTimer(Sender: TObject);
var
  Nack: TIdBytes;
begin
  // No chunk for NackQuietMs while a frame is incomplete: ask now
  if (FFrameRx <> nil) and FFrameRx.PendingNack(Nack, NackQuietMs) then
    Send(Nack);
  if FFrameRx2 <> nil then
    for Nack in FFrameRx2.PendingNacks(NackQuietMs) do
      Send(Nack);
  // Gaming mode: the last mouse counts of a movement that stopped
  FlushRel;
end;

procedure TReachSession.ViewerInput(AKind: Byte; AX, AY: SmallInt; AData: Integer);
begin
  // Only send input when the other person allowed control
  if FViewerMode <> modeControl then
    Exit;
  // Gaming mode: a gaming mouse reports up to 1000 (or 8000) times a second.
  // Counts are gathered and sent every RelGatherMs: as smooth for the game,
  // far fewer packets, and nothing lost (each send is resent until confirmed)
  if AKind = ikMouseRel then
  begin
    Inc(FRelX, AX);
    Inc(FRelY, AY);
    if timeGetTime - FRelSent >= RelGatherMs then
      FlushRel;
    Exit;
  end;
  FlushRel;  // movement first, then the click or key: the order stays right
  FInputTx.Add(AKind, AX, AY, AData);
  Send(FInputTx.Packet);
end;

procedure TReachSession.FlushRel;
var
  DX, DY: Integer;
begin
  if (FRelX = 0) and (FRelY = 0) then
    Exit;
  while (FRelX <> 0) or (FRelY <> 0) do
  begin
    DX := EnsureRange(FRelX, -32000, 32000);
    DY := EnsureRange(FRelY, -32000, 32000);
    FInputTx.Add(ikMouseRel, DX, DY, 0);
    Dec(FRelX, DX);
    Dec(FRelY, DY);
  end;
  FRelSent := timeGetTime;
  Send(FInputTx.Packet);
end;

procedure TReachSession.ViewerGaming(Sender: TObject; AValue: Boolean);
begin
  // The helper pressed the Gaming button
  if AValue and FClient.ViaRelay then
  begin
    UpdateViewerGaming;  // the button explains it
    Exit;
  end;
  if AValue and (FViewerMode <> modeControl) then
    Exit;
  DiagLog('gaming mode asked: ' + BoolToStr(AValue, True));
  FChannel.Post(mkGaming, TBytes.Create(Ord(AValue)));
end;

procedure TReachSession.ViewerGamingMsg(const AData: TBytes);
begin
  // [flags][top fps][screen Hz] from the helped PC
  if Length(AData) < 1 then
    Exit;
  if (FHostGaming < 0) or ((FHostGaming and gfOn) <> (AData[0] and gfOn)) or
     ((AData[0] and gfRelay) <> 0) then
    DiagLog(Format('gaming mode from the other PC: flags %d, top %d, screen %d Hz',
      [AData[0], IfThen(Length(AData) >= 2, AData[Min(1, High(AData))], 0),
       IfThen(Length(AData) >= 3, AData[Min(2, High(AData))], 0)]));
  FHostGaming := AData[0];
  if Length(AData) >= 2 then
    FHostGamingTop := AData[1];
  UpdateViewerGaming;
end;

procedure TReachSession.UpdateViewerGaming;
var
  Flags: Integer;
begin
  if FViewer = nil then
    Exit;
  Flags := Max(FHostGaming, 0);
  FViewer.SetGamingState(FHostGaming >= 0,
    (Flags and gfOn) <> 0,
    (Flags and gfPointerHidden) <> 0,
    FClient.ViaRelay or (((Flags and gfRelay) <> 0) and ((Flags and gfOn) = 0)),
    FViewerMode = modeControl, FHostGamingTop);
end;

procedure TReachSession.ViewerClosed(Sender: TObject);
begin
  DisconnectLater;
end;

{ Tools: chat, clipboard, files, screens, restart }

procedure TReachSession.ChanTimer(Sender: TObject);
var
  P: TIdBytes;
begin
  try
    // Before the person allows the session the helped PC only acknowledges
    // (the helper's profile); nothing of this PC is shared yet
    if FIsViewer or FAllowed then
      FTools.Tick;
    // Free version on both PCs through the server: the server drops what goes
    // over its limit, so the messages (files) stay at 3/4 of it and leave room
    // for the screen
    if FClient.ViaRelay and (FClient.RelaySpeedLimit > 0) then
      FChannel.RateLimit := FClient.RelaySpeedLimit * 1000 div 8 * 3 div 4
    else
      FChannel.RateLimit := 0;
    for P in FChannel.Poll do
      Send(P);
    ChanStats;
    if not FIsViewer and FAllowed then
      SendAudio;
  except
    // a failed file read or send must not stop the timer
  end;
end;

procedure TReachSession.ShowTools;
begin
  FTools.ShowTools;
end;

function TReachSession.GetRestartAsked: Boolean;
begin
  Result := FTools.RestartAsked;
end;

procedure TReachSession.ViewerChat(Sender: TObject);
begin
  FTools.ShowTools;
end;

procedure TReachSession.ViewerSendFiles(Sender: TObject; const AFiles: TArray<string>);
begin
  // Sent right away; the progress (with Cancel) shows in the tool bar
  FTools.SendFiles(AFiles);
end;

procedure TReachSession.ViewerPickScreen(Sender: TObject; AIndex: Integer);
begin
  FTools.PickMonitor(AIndex);
end;

procedure TReachSession.ViewerRestart(Sender: TObject);
begin
  FTools.RequestRestart;
end;

{ Sign-in screen support (ReachLogon) }

procedure TReachSession.PrepareRestart(const AMsg: TChannelMsg);
begin
  if (FRestartTimer <> nil) and FRestartTimer.Enabled then
    Exit;  // already restarting
  FRestartMsg := AMsg;
  FRestartScript := nil;
  StartTicketWait;
end;

procedure TReachSession.StartTicketWait;
var
  Ini: TIniFile;
  Secret: string;
begin
  FRestartTicketDone := False;
  DiagLog(Format('restart asked: ID kept already %s, sign-in screen support %s',
    [BoolToStr(FClient.IDPinned, True), BoolToStr(Assigned(GSaveRestartTicket), True)]));
  // The helper must find this PC again after the restart, so its ID has to
  // stay the same: when "Keep this ID" is off, turn it on now (the same way
  // the switch does: a secret in Reach.ini; the main window saves the kept ID
  // when the server confirms it, and claims it again after the restart)
  if not FClient.IDPinned and Assigned(GSaveRestartTicket) and not GLogonMode then
    try
      Ini := TIniFile.Create(IncludeTrailingPathDelimiter(
        GetEnvironmentVariable('APPDATA')) + 'Reach\Reach.ini');
      try
        Secret := Ini.ReadString('ID', 'Secret', '');
        if Length(Secret) <> 64 then
        begin
          Secret := BytesToHex(RandomBytes(32));
          Ini.WriteString('ID', 'Secret', Secret);
        end;
      finally
        Ini.Free;
      end;
      FClient.PinID('', Secret);
      DiagLog('restart: keeping this ID so the helper finds it again');
    except
      on E: Exception do
        DiagLog('restart: could not keep the ID: ' + E.Message);
    end;
  // Wait for the server to confirm the kept ID (at most RestartPinWaitMs),
  // then make the ticket and restart once it is delivered
  FRestartAt := TThread.GetTickCount64 + RestartPinWaitMs;
  if FRestartTimer = nil then
    FRestartTimer := NewTimer(100, RestartTimer);
  FRestartTimer.Enabled := True;
end;

procedure TReachSession.MakeRestartTicket;
var
  Ticket: TBytes;
  Sent: Boolean;
begin
  // With a kept ID and the support service, the helper may reconnect at the
  // sign-in screen: a one-time ticket for this helper only, valid 15 minutes.
  // Without them the restart works as before.
  Sent := False;
  if not FClient.IDPinned then
    DiagLog('restart: no kept ID, so no sign-in screen access')
  else if Assigned(GSaveRestartTicket) then
    try
      if Assigned(GPrepareLogon) then
        GPrepareLogon(FClient);
      Ticket := RandomBytes(32);
      if GSaveRestartTicket(BytesToHex(Ticket)) then
      begin
        FChannel.Post(mkRestartTicket, Ticket);
        Sent := True;
        DiagLog('restart ticket made for the sign-in screen');
      end
      else
        DiagLog('no restart ticket: the support service did not take it');
    except
      on E: Exception do
        DiagLog('restart ticket failed: ' + E.Message);
    end;
  // No ticket: still tell the helper that the restart starts now (an empty
  // one), so it closes the session at once instead of showing a still picture
  if not Sent then
    FChannel.Post(mkRestartTicket, nil);
end;

procedure TReachSession.RestartTimer(Sender: TObject);
var
  Start: TProc;
begin
  if not FRestartTicketDone then
  begin
    // Waiting for the kept ID
    if not FClient.IDPinned and (TThread.GetTickCount64 < FRestartAt) then
      Exit;
    if not FClient.IDPinned then
      DiagLog('restart: the server did not confirm the kept ID in time');
    FRestartTicketDone := True;
    MakeRestartTicket;
    FRestartAt := TThread.GetTickCount64 + RestartGraceMs;
    Exit;
  end;
  // Restart once the ticket is delivered (at most RestartGraceMs)
  if (FChannel.Backlog > 0) and (TThread.GetTickCount64 < FRestartAt) then
    Exit;
  FRestartTimer.Enabled := False;
  if Assigned(FRestartScript) then
  begin
    // A script that drops the network: the ticket is out, start it now
    Start := FRestartScript;
    FRestartScript := nil;
    Start();
  end
  else
    FTools.HandleMessage(FRestartMsg);  // restarts Windows
end;

procedure TReachSession.RestartTicketMsg(const AMsg: TChannelMsg);
var
  Stored: TStoredTicket;
begin
  if FIsViewer then
  begin
    // Only after this helper asked for the restart (or a script that does it)
    if not FTools.RestartAsked then
      Exit;
    if Length(AMsg.Data) = 32 then
    begin
      // The other PC restarts: keep its ticket to show when we reconnect
      if GRestartTickets = nil then
        GRestartTickets := TDictionary<string, TStoredTicket>.Create;
      Stored.Ticket := Copy(AMsg.Data);
      Stored.Expires := TThread.GetTickCount64 + TicketKeepMs;
      GRestartTickets.AddOrSetValue(FClient.PartnerID, Stored);
      DiagLog('restart ticket kept for ' + FClient.PartnerID);
    end
    else if Length(AMsg.Data) <> 0 then
      Exit;
    // The restart starts now (an empty ticket says so without one): no still
    // picture of a PC that is shutting down. Say so, then close this session;
    // the main window waits for that PC and connects again by itself.
    if FViewer <> nil then
      FViewer.SetNotice('The other computer is restarting. Reach Out ' +
        'connects again by itself when it is back.');
    if FLeaveTimer = nil then
      FLeaveTimer := NewTimer(RestartLeaveMs, LeaveTimer);
    FLeaveTimer.Enabled := True;
  end
  else if Length(AMsg.Data) = 32 then
  begin
    FTicket := BytesToHex(AMsg.Data);
    if GLogonMode then
      StartConsent;  // decide now instead of waiting
  end;
end;

procedure TReachSession.LeaveTimer(Sender: TObject);
begin
  FLeaveTimer.Enabled := False;
  DiagLog('the other PC restarts: closing this session, waiting for it');
  DisconnectLater;
end;

procedure TReachSession.SendStoredTicket;
var
  Stored: TStoredTicket;
begin
  if (GRestartTickets = nil) or
    not GRestartTickets.TryGetValue(FClient.PartnerID, Stored) then
    Exit;
  if TThread.GetTickCount64 >= Stored.Expires then
  begin
    GRestartTickets.Remove(FClient.PartnerID);
    Exit;
  end;
  FChannel.Post(mkRestartTicket, Stored.Ticket);
  DiagLog('restart ticket shown to ' + FClient.PartnerID);
end;

procedure TReachSession.SendCtrlAltDel;
begin
  if Assigned(GSendSas) and GSendSas() then
    DiagLog('Ctrl+Alt+Del sent (Ctrl+Alt+End from the helper)')
  else
    DiagLog('Ctrl+Alt+Del not possible here (no support service, or ' +
      'Windows does not allow software Ctrl+Alt+Del)');
end;

procedure TReachSession.SendLogonHandover;
begin
  if not FIsViewer then
    FChannel.Post(mkLogonHandover, nil);
end;

function TReachSession.Backlog: Integer;
begin
  Result := FChannel.Backlog;
end;

procedure TReachSession.SendProbe(const ARequest: string);
begin
  if FIsViewer then
    FChannel.PostText(mkProbe, ARequest);
end;

function TReachSession.IsViewer: Boolean;
begin
  Result := FIsViewer;
end;

function TReachSession.PartnerLabel: string;
begin
  Result := FormatReachID(FClient.PartnerID);
end;

procedure TReachSession.ProbeMsg(const AMsg: TChannelMsg);
var
  Text, Id: string;
  CanAct: Boolean;
  G: ISessionGuard;
begin
  FProbeIn := FProbeIn + AMsg.Data;
  if AMsg.More then
    Exit;
  Text := TEncoding.UTF8.GetString(FProbeIn);
  FProbeIn := nil;
  if FIsViewer then
  begin
    if (AMsg.Kind = mkProbeResult) and Assigned(FOnProbeResult) then
      FOnProbeResult(Self, Text);
    Exit;
  end;
  if AMsg.Kind <> mkProbe then
    Exit;
  // Helped PC: gather in the background, answer on the main thread
  Id := Copy(Text, 1, Pos(#9, Text + #9) - 1);
  if GLogonMode then
  begin
    FChannel.PostText(mkProbeResult, Id + #9'error'#9'ERR'#9 +
      'IT checks are not available at the Windows sign-in screen.');
    Exit;
  end;
  if CurrentMode = modePaused then
  begin
    FChannel.PostText(mkProbeResult, Id + #9'error'#9'ERR'#9 +
      'The person paused the session.');
    Exit;
  end;
  if not Assigned(GProbeRun) then
  begin
    FChannel.PostText(mkProbeResult, Id + #9'error'#9'ERR'#9 +
      'IT checks are not part of this Reach Out (they come with Reach Out Pro).');
    Exit;
  end;
  CanAct := CurrentMode = modeControl;
  DiagLog('IT check: ' + StringReplace(Text, #9, ' ', [rfReplaceAll]));
  G := FGuard;
  TThread.CreateAnonymousThread(
    procedure
    var
      Answer: string;
    begin
      try
        Answer := GProbeRun(Text, CanAct);
      except
        on E: Exception do
          Answer := Id + #9'error'#9'ERR'#9 + E.Message;
      end;
      TThread.Queue(nil,
        procedure
        begin
          if G.IsAlive and (Answer <> '') then
            FChannel.PostText(mkProbeResult, Answer);
        end);
    end).Start;
end;

{ IT scripts (ReachScripts runs them on the helped PC) }

procedure TReachSession.SendScript(const AId: string; AAdmin, AReconnect: Boolean;
  const AName, AText: string);
const
  RunAs: array[Boolean] of string = ('user', 'admin');
begin
  if FIsViewer then
    FChannel.PostText(mkScript, AId + #9 + RunAs[AAdmin] + #9 +
      IntToStr(Ord(AReconnect)) + #9 + StringReplace(AName, #9, ' ',
      [rfReplaceAll]) + #10 + AText);
end;

procedure TReachSession.StopRemoteScript(const AId: string);
begin
  if FIsViewer then
    FChannel.PostText(mkScriptStop, AId);
end;

procedure TReachSession.ScriptMsg(const AMsg: TChannelMsg);
var
  Text, Head, Body, Id: string;
  Parts: TArray<string>;
  Admin, Reconnect: Boolean;
  P: Integer;
  G: ISessionGuard;
  Output: TScriptOutputProc;
  Start: TProc;
begin
  if AMsg.Kind = mkScriptStop then
  begin
    if not FIsViewer and Assigned(GScriptStop) then
      GScriptStop(TEncoding.UTF8.GetString(AMsg.Data));
    Exit;
  end;
  FScriptIn := FScriptIn + AMsg.Data;
  if AMsg.More then
    Exit;
  Text := TEncoding.UTF8.GetString(FScriptIn);
  FScriptIn := nil;
  if FIsViewer then
  begin
    if AMsg.Kind <> mkScriptOut then
      Exit;
    Parts := Text.Split([#9], 3);
    if Length(Parts) < 2 then
      Exit;
    if Parts[1] = 'reconnect' then
    begin
      // The helped PC loses the network now: connect again afterwards
      FScriptReconnect := True;
      FTools.MarkRestartAsked;
    end;
    if Assigned(FOnScriptOutput) then
      if Length(Parts) = 3 then
        FOnScriptOutput(Self, Parts[0], Parts[1], Parts[2])
      else
        FOnScriptOutput(Self, Parts[0], Parts[1], '');
    Exit;
  end;
  if AMsg.Kind <> mkScript then
    Exit;
  // Helped PC
  P := Pos(#10, Text);
  if P = 0 then
    Exit;
  Head := Copy(Text, 1, P - 1);
  Body := Copy(Text, P + 1, MaxInt);
  Parts := Head.Split([#9], 4);
  if Length(Parts) < 4 then
    Exit;
  Id := Parts[0];
  Admin := Parts[1] = 'admin';
  Reconnect := Parts[2] = '1';
  if GLogonMode then
  begin
    FChannel.PostText(mkScriptOut, Id + #9'err'#9 +
      'Scripts are not available at the Windows sign-in screen.');
    Exit;
  end;
  if not Assigned(GScriptStart) then
  begin
    FChannel.PostText(mkScriptOut, Id + #9'err'#9 +
      'Scripts are not part of this Reach Out (they come with Reach Out Pro).');
    Exit;
  end;
  if CurrentMode <> modeControl then
  begin
    FChannel.PostText(mkScriptOut, Id + #9'err'#9 +
      'A script needs full control. The person allowed view only, or paused the session.');
    Exit;
  end;
  DiagLog('script started by the helper: ' + Parts[3] + IfThen(Admin, ' (admin)', ''));
  G := FGuard;
  Output :=
    procedure(const AKind, AText: string)
    begin
      if G.IsAlive then
        FChannel.PostText(mkScriptOut, Id + #9 + AKind + #9 + AText);
    end;
  Start :=
    procedure
    begin
      if not G.IsAlive then
        Exit;
      if Reconnect then
        FChannel.PostText(mkScriptOut, Id + #9'reconnect'#9);
      GScriptStart(Id, Admin, Body, Output);
    end;
  FChannel.PostText(mkScriptOut, Id + #9'start'#9 + Parts[3]);
  if Reconnect then
  begin
    // The connection drops: like a restart, first keep this PC's ID and give
    // the helper a ticket so it gets back in without asking the person again
    if (FRestartTimer <> nil) and FRestartTimer.Enabled then
    begin
      FChannel.PostText(mkScriptOut, Id + #9'err'#9 +
        'Busy with a restart or another network script.');
      Exit;
    end;
    FRestartScript := Start;
    StartTicketWait;
  end
  else
    Start();
end;

procedure TReachSession.ToolsMonitors(Sender: TObject);
begin
  FViewer.SetScreens(Length(FTools.Monitors), FTools.PrimaryMonitor);
end;

procedure TReachSession.ToolsPickMonitor(Sender: TObject; const AArea: TRect);
begin
  // The helper picked another screen: share that one from now on
  FTxLock.Enter;
  try
    if FFrameTx.InFlight then
      FFrameTx.Cancel;
  finally
    FTxLock.Leave;
  end;
  FCapturer.SetArea(AArea);
  FWantFull := True;
end;

initialization

finalization
  GRestartTickets.Free;

end.

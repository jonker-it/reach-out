unit Unit2;

{ The main window of Reach Out: Get help (this PC's ID), Deliver help (the ID
  of the PC to help and Connect), the session in progress, and a tab for every
  PC being helped.

  Its content is built in code (BuildLook) from Reach's own controls
  (ReachUi), in the 2026 look: rounded cards with a soft shadow, pill buttons
  with icons, on/off switches, a status pill and a Sun | Auto | Moon switch in
  the header, the saved PCs dropdown (ReachRecent) and a slim status bar at
  the bottom with the license, the server and the build. All sizes are given
  at 96 DPI and scaled to the screen (Px). Unit2.dfm only holds the form. }

interface

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Variants, System.Classes,
  Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs, Vcl.StdCtrls, Vcl.ExtCtrls,
  System.IniFiles, System.Generics.Collections, System.Types, Vcl.ComCtrls, ReachNet,
  ReachSession, ReachViewer, ReachShell, ReachUi, ReachRecent, ReachServiceHost,
  ReachDiag, Vcl.Menus, ReachChrome;

type
  /// Work done just after a click has been handled (see TForm2.Defer)
  TDeferredAction = (daTheme, daSyncDialog);
  TDeferredActions = set of TDeferredAction;

  TForm2 = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure BtnConnectClick(Sender: TObject);
    procedure BtnSignInClick(Sender: TObject);
    procedure BtnAdminClick(Sender: TObject);
    procedure ChkKeepIDClick(Sender: TObject);
    procedure ChkUnattendedClick(Sender: TObject);
    procedure EdtPartnerIDKeyPress(Sender: TObject; var Key: Char);
    procedure LblIDNumberClick(Sender: TObject);
  private
    // The Windows 11 title bar (ReachChrome): the app's mark, the title or the
    // helped PCs' tabs, the Options and Help menus and the caption buttons
    FTitleBar: TChromeTitleBar;
    FChrome: TWindowChrome;
    // The menus in the title bar: Options, Help and IT (FItMenu, public).
    // Not the form's Menu (no classic menu bar): ReachChrome shows the top
    // items and opens their items under them.
    FMainMenu: TMainMenu;
    FMinimizedBySession: Boolean; // SessionAllowed minimized us: restore after
    // The window's content, made in BuildLook (the names are the ones the
    // form designer used before)
    FHostIcon: TLabel;            // the clock before LblHostState
    PnlHeader: TPanel;           // logo, name, status pill, day/night switch
    LblTitle: TLabel;
    LblSubtitle: TLabel;
    FLogoTile: TUiLogoTile;       // shown when there is no brand logo
    FStatusPill: TUiPill;         // the connection to the server
    FThemeSwitch: TUiSegmented;   // Sun | Auto | Moon
    FBubble: TUiBubble;           // a short note under the switch after a click
    FStatusBar: TUiStatusBar;     // license, server, build
    PnlGetHelp: TUiCard;
    LblGetHelpTitle: TLabel;
    BtnAdmin: TUiButton;
    LblGetHelpHint: TLabel;
    LblYourID: TLabel;
    LblIDNumber: TLabel;
    BtnCopyID: TUiButton;
    LblHostState: TLabel;
    ChkKeepID: TUiToggle;
    ChkUnattended: TUiToggle;
    PnlDeliverHelp: TUiCard;
    LblDeliverHlp: TLabel;
    BtnHistory: TUiButton;
    LblDeliverHint: TLabel;       // what to do, or a notice (ShowHelperNotice)
    LblPartnerCaption: TLabel;
    PnlPartnerEdit: TUiField;
    EdtPartnerID: TEdit;
    FRecentPicker: TRecentPicker; // the saved PCs (FRecent) and sync
    BtnConnect: TUiButton;
    BtnTools: TUiButton;          // "Chat & files" in the header, only during a session
    ImgHelper: TImage;            // the helper's profile picture, while being helped
    // The session as the status bar shows it (SetSession)
    FSessColor: TColor;
    FSessTitle, FSessDetail, FSessCheck: string;
    FStatusText: string;          // what the status pill says
    FServerText: string;          // host:port of the server
    FServerResult: string;        // the server's state in full (Settings > Network)
    FBuild: string;               // BuildNumber, read once
    FHintInk: TColor;             // day colour of LblDeliverHint
    FHintNotice: Boolean;         // LblDeliverHint shows a notice, not the hint
    FHintUntil: UInt64;           // ... until this tick
    FDeferTimer: TTimer;
    FDeferred: TDeferredActions;
    FSavedBookSecret: string;     // sync code and version last saved in Reach.ini
    FSavedBookStamp: Int64;
    FLastSyncText: string;        // what the saved PCs dropdown says about sync
    FLastPartnerID: string;   // partner of the current/last session
    FReconnectID: string;     // reconnect to this PC after it restarts ('' = no)
    FReconnectNext: UInt64;
    FTray: TTrayIcon;         // icon next to the clock when started with Windows
    FTrayMode: Boolean;       // started with /tray: closing hides instead of quits
    FReallyExit: Boolean;
    FRegRequest: string;      // license request waiting for approval ('' = none)
    FRegTicks: Integer;
    FRegSummary: string;      // what was ordered, in words
    FRegEmail: string;        // where the invoice and key go
    FPrices: string;          // "EUR p1 p2 p5 plife c1 c2 c5 clife" from the server
    // Branding: your own [Brand] in Reach.ini wins over the server's
    FLocalBrandName, FLocalBrandLogo: string;
    FBuiltInName, FBuiltInLogo: string;  // built into a customer's own Reach Out
    FBrandImg: TImage;        // logo in the header ('' = none)
    FLogoHash: string;        // server logo being downloaded
    FLogoParts: TArray<string>;
    FLogoAsked: UInt64;
    FLogoTries: Integer;
    // Day / night look: 0 = follow Windows (auto), 1 = day, 2 = night
    FThemeMode: Integer;
    FDark: Boolean;
    FBook: TObject;           // TBookSync (ReachBook), syncs FRecent between own PCs
    FApplyingBook: Boolean;   // FRecent is being replaced by a synced book
    FClient: TReachClient;
    FSession: TReachSession;
    FIsViewer: Boolean;  // True when this PC clicked Connect (the helper)
    // Helping several PCs at once (Pro): each extra session is its own link
    FRelayHost: string;
    FRelayPort: Integer;
    FRelayKeyHex: string;
    FLinks: TObjectList<TObject>;  // THelperLink, owned
    FTabbed: Boolean;              // show remote views as tabs in this window
    // Tabs: the first is Reach Out itself, then one per helped PC (ReachShell)
    FPages: TPageControl;
    FHome: TTabSheet;
    FHomeBody: TScrollBox;         // fills the Reach Out tab, below the header;
                                   // scrolls when the screen is too short
    FHomeFill: TPanel;             // the page inside it: its width, at least its height
    FHomeCards: TPanel;            // the cards, kept in the middle of FHomeFill
    FTabs: TSessionTabs;
    FGrown: Boolean;               // the window was made bigger for the tabs
    FHomeRect: TRect;              // its size and place before that
    FUpdater: TObject;             // TUpdater (ReachUpdate): silent updates
    FUpdateNoticeBuild: Integer;   // the newer build already reported (free license)
    FInstallAfterSettings: Boolean;  // Settings > Updates > Install now was clicked
    FUserIni: string;    // per-user settings: %APPDATA%\Reach\Reach.ini
    FLogFile: string;    // %APPDATA%\Reach\Reach.log
    FUiTimer: TTimer;
    FSettingKeepID: Boolean;  // changing ChkKeepID from code, not a click
    FUnattended: Boolean;     // this PC accepts sessions without the consent box
    FServiceReady: Boolean;   // LocalSystem desktop broker is available
    FServiceCheckAt: UInt64;
    FRecent: TStringList;     // saved PCs, newest first; each line "rawid=name"
    FSavedRecentText: string; // FRecent.Text as last written to Reach.ini
    procedure ClientID(Sender: TObject);
    procedure ClientConnected(Sender: TObject);
    procedure ClientDisconnected(Sender: TObject);
    procedure ClientFailed(Sender: TObject; const AText: string);
    procedure ClientMessage(Sender: TObject; const AText: string);
    procedure ClientLog(Sender: TObject; const AText: string);
    procedure ClientRelayKeyPinned(Sender: TObject; const AText: string);
    procedure ClientRelayStatus(Sender: TObject; const AText: string);
    procedure ClientLicense(Sender: TObject; AOK: Boolean; const AText: string);
    procedure ClientNotice(Sender: TObject; const AText: string);
    procedure ClientPin(Sender: TObject; AOK: Boolean; const AText: string);
    procedure SetKeepIDBox(AChecked: Boolean);
    /// A notice in red under Deliver help, also written to Reach.log.
    procedure ShowHelperNotice(const AText: string);
    /// A notice in AInk (day colour) under Deliver help, for a minute.
    procedure ShowNotice(const AText: string; AInk: TColor);
    procedure ShowCardHint(const AText: string; AInk: TColor; ANotice: Boolean);
    /// The usual line under Deliver help: what to do.
    procedure ShowDefaultHint;
    procedure LoadRecentIDs;
    procedure AddRecentID(const AID: string);
    procedure SaveRecentIDs;
    procedure RefreshRecent;
    procedure RecentPick(Sender: TObject; const ARawID: string);
    procedure RecentChanged(Sender: TObject);
    procedure RecentSync(Sender: TObject);
    procedure OpenSyncDialog;
    /// Saves the sync code and version in Reach.ini when they changed.
    procedure SaveBookState;
    procedure UpdateSyncText;
    procedure UiTick(Sender: TObject);
    procedure UpdateServiceReady;
    procedure SaveSetting(const AName, AValue: string);
    procedure SetStatus(AColor: TColor; const AText: string);
    procedure SetSession(AColor: TColor; const ATitle, ADetail, ACheck: string);
    procedure SetButton(AButton: TUiButton; AEnabled: Boolean);
    procedure PaintButton(AButton: TUiButton);
    procedure ShowLicenseState;
    function LicenseSummary: string;
    /// AValue (at 96 DPI) in pixels for this window's screen.
    function Px(AValue: Integer): Integer;
    procedure StyleFont(AFont: TFont; ASize: Integer; ASemibold: Boolean; AColor: TColor);
    function NewLabel(AParent: TWinControl; const ACaption: string; ASize: Integer;
      ASemibold: Boolean; AColor: TColor): TLabel;
    function NewButton(AParent: TWinControl; const ACaption, AGlyph: string;
      AKind: TUiButtonKind; AClick: TNotifyEvent): TUiButton;
    /// Places AControl on ACard; AX, AY from the card's visible corner, at 96 DPI.
    procedure PlaceIn(AControl: TControl; ACard: TUiCard; AX, AY, AW, AH: Integer);
    procedure BuildLook;
    procedure LayoutHome;
    procedure LayoutSession;
    procedure HeaderResize(Sender: TObject);
    /// Runs AAction once the current click or key has been handled.
    procedure Defer(AAction: TDeferredAction);
    procedure DeferTick(Sender: TObject);
    procedure ThemeSwitchChange(Sender: TObject);
    procedure ShowThemeBubble;
    procedure BtnToolsClick(Sender: TObject);
    procedure BtnHistoryClick(Sender: TObject);
    procedure MenuExitClick(Sender: TObject);
    function StopServiceElevated: Boolean;
    procedure StartServiceIfStopped;
    procedure MenuSettingsClick(Sender: TObject);
    procedure MenuLicenseClick(Sender: TObject);
    procedure MenuUpdatesClick(Sender: TObject);
    procedure MenuDiagClick(Sender: TObject);
    procedure MenuAboutClick(Sender: TObject);
    procedure MenuHelpAnotherClick(Sender: TObject);
    procedure MenuTabsClick(Sender: TObject);
    procedure MenuFeedbackClick(Sender: TObject);
    procedure MenuSyncClick(Sender: TObject);
    procedure HomeBodyResize(Sender: TObject);
    procedure HomeBodyMouseWheel(Sender: TObject; Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint; var Handled: Boolean);
    procedure HostViewer(AViewer: TViewerForm; const ACaption: string);
    procedure TabsCountChanged(Sender: TObject; ACount: Integer);
    /// The title bar's tabs follow the helped PCs (none while there are none).
    procedure RefreshTitleTabs;
    /// This PC is being helped (host side of a session): no menus in the
    /// title bar, and their shortcuts do nothing, until the session ends.
    procedure SetBeingHelped(AOn: Boolean);
    procedure TitleTabClick(Sender: TObject; AIndex: Integer);
    procedure TitleTabClose(Sender: TObject; AIndex: Integer);
    procedure TitleTabMenu(Sender: TObject; AIndex: Integer; const APos: TPoint);
    procedure SetCaptureExclusion(AOn: Boolean);
    function ViewerHasFocus: Boolean;
    function CheckPartnerID(const AText: string; out AID: string): Boolean;
    function IdleForUpdate: Boolean;
    procedure CheckUpdate;
    procedure InstallUpdateNow;
    function RestartParams: string;
    procedure StartLink(const AID: string);
    /// In a tab, Alt and F10 belong to the helped PC, not to the menu
    procedure WMSysCommand(var Message: TWMSysCommand); message WM_SYSCOMMAND;
    procedure LinkDone(Sender: TObject);
    procedure LinkFailed(Sender: TObject; const AText: string);
    procedure OpenSettings(const APage: string);
    procedure SessionHelperInfo(Sender: TObject);
    procedure SessionAllowed(Sender: TObject);
    procedure ApplyTheme;
    procedure StartRegistration;
    procedure ClientRegister(Sender: TObject; const AText: string);
    procedure Tell(const AMsg: string; AType: TMsgDlgType);
    procedure ApplyLicenseKey(const AKey: string);
    procedure SaveLicenseSetting(const AName, AValue: string);
    /// [License] Key or PreviousKey, decrypted (ReachKeyStore).
    function ReadLicense(const AName: string): string;
    procedure TrayOpen(Sender: TObject);
    procedure TrayExit(Sender: TObject);
    procedure FormCloseQueryTray(Sender: TObject; var CanClose: Boolean);
    procedure SetStartWithWindows(AOn: Boolean);
    function StartsWithWindows: Boolean;
    procedure ApplyBranding(const AName, ALogo: string);
    procedure RefreshBranding;
    procedure ClientBrand(Sender: TObject; const AText: string);
    procedure BookRefused(Sender: TObject);
    procedure BookArrived(Sender: TObject; ALines: TStrings; AStamp: Int64);
    procedure BookEmpty(Sender: TObject);
    procedure SaveBookSetting(const AName, AValue: string);
    /// Windows signs out or shuts down (or an installer's Restart Manager asks):
    /// really quit, also when only the tray icon is showing
    procedure WMQueryEndSession(var Message: TWMQueryEndSession);
      message WM_QUERYENDSESSION;
  protected
    /// Handles the "ReachOutQuit" message the setup broadcasts before it
    /// replaces Reach.exe
    procedure WndProc(var Message: TMessage); override;
    procedure CreateWnd; override;
    procedure CreateParams(var Params: TCreateParams); override;
  public
    /// The IT menu in the title bar: checks for the helped PC. BuildItMenu
    /// makes it with one disabled placeholder; add probe/health items here.
    FItMenu: TMenuItem;
    /// Builds the IT menu's items (now: the placeholder). Called once from
    /// FormCreate; may be called again to rebuild it (it clears FItMenu first).
    procedure BuildItMenu;
    /// The IT menu is about to open: its items are only on while helping a PC.
    procedure ItMenuClick(Sender: TObject);
    /// The IT menu is only in the title bar while this PC helps another one.
    procedure UpdateItVisible;
    /// While a helped PC's tab has the keyboard, Ctrl+N and the other menu
    /// shortcuts go to that PC instead
    function IsShortCut(var Message: TWMKey): Boolean; override;
  end;

var
  Form2: TForm2;

implementation

uses
  Winapi.ShellAPI, System.UITypes, System.StrUtils, Vcl.Clipbrd, Vcl.Imaging.pngimage,
  Vcl.Imaging.jpeg, System.Win.Registry, ReachConsent, ReachCrypto, ReachTools, ReachBook,
  ReachHistory, ReachSettings, ReachRegister, ReachTheme, System.NetEncoding,
  System.IOUtils, System.Math, ReachEmbed, ReachHelperLink, ReachUpdate, ReachKeyStore,
  ReachButtons, ReachFeedback, ReachSyncDialog, ReachCapture, ReachSessionReport,
  ReachDialog, ReachExtensions;

/// Tells Windows not to slow this program down when its window is minimized or
/// in the background. A minimized app is normally throttled (EcoQoS), which can
/// nearly stop Reach's screen-capture loop, so the helper's view freezes and then
/// catches up. No-op on Windows versions without this API.
procedure DisablePowerThrottling;
type
  TPowerState = record
    Version, ControlMask, StateMask: DWORD;
  end;
  TSetProcessInformation = function(AProcess: THandle; AClass: Integer;
    AInfo: Pointer; ASize: DWORD): BOOL; stdcall;
var
  Fn: TSetProcessInformation;
  St: TPowerState;
begin
  @Fn := GetProcAddress(GetModuleHandle('kernel32.dll'), 'SetProcessInformation');
  if not Assigned(Fn) then
    Exit;
  FillChar(St, SizeOf(St), 0);
  St.Version := 1;         // PROCESS_POWER_THROTTLING_CURRENT_VERSION
  // PROCESS_POWER_THROTTLING_EXECUTION_SPEED (1) and, Windows 11,
  // PROCESS_POWER_THROTTLING_IGNORE_TIMER_RESOLUTION (4): otherwise Windows 11
  // ignores the session's timeBeginPeriod(1) while Reach is minimized, and the
  // capture timer drops to the 15.6 ms clock tick. Two calls, because older
  // Windows refuses the whole call when it does not know flag 4.
  St.ControlMask := 1;
  St.StateMask := 0;       // 0 = do not throttle this process
  Fn(GetCurrentProcess, 4 { ProcessPowerThrottling }, @St, SizeOf(St));
  St.ControlMask := 4;
  Fn(GetCurrentProcess, 4 { ProcessPowerThrottling }, @St, SizeOf(St));
end;

/// The logo built into this Reach.exe (base64 PNG or JPEG), saved in ADir so
/// TPicture can load it; '' when it cannot be saved.
function SaveBuiltInLogo(const ABase64, ADir: string): string;
var
  Bytes: TBytes;
begin
  Result := '';
  try
    Bytes := TNetEncoding.Base64.DecodeStringToBytes(ABase64);
    if Length(Bytes) < 4 then
      Exit;
    if (Bytes[0] = $FF) and (Bytes[1] = $D8) then
      Result := ADir + 'BuiltInLogo.jpg'
    else
      Result := ADir + 'BuiltInLogo.png';
    TFile.WriteAllBytes(Result, Bytes);
  except
    Result := '';
  end;
end;

/// The build number from Reach.exe's version info (Project > Options >
/// Version Info, with "Auto increment build number" ticked). If it is still 0,
/// the exe's date and time are used, so every build still shows a different
/// number.
function BuildNumber: string;
var
  Size, Dummy, Len: DWORD;
  Buf: TBytes;
  Info: PVSFixedFileInfo;
  Build: Integer;
  Stamp: TDateTime;
begin
  Build := 0;
  Size := GetFileVersionInfoSize(PChar(Application.ExeName), Dummy);
  if Size > 0 then
  begin
    SetLength(Buf, Size);
    if GetFileVersionInfo(PChar(Application.ExeName), 0, Size, @Buf[0]) and
       VerQueryValue(@Buf[0], '\', Pointer(Info), Len) and (Len > 0) then
      Build := LongRec(Info.dwFileVersionLS).Lo;
  end;
  if Build > 0 then
    Result := IntToStr(Build)
  else if FileAge(Application.ExeName, Stamp) then
    Result := FormatDateTime('yyyymmdd.hhnn', Stamp)
  else
    Result := '?';
end;

/// Only the digits of S (an ID typed or shown with spaces or dashes).
function DigitsOf(const S: string): string;
var
  C: Char;
begin
  Result := '';
  for C in S do
    if CharInSet(C, ['0'..'9']) then
      Result := Result + C;
end;

/// The position of the day / auto / night switch for a saved [UI] Theme
/// (0 auto, 1 day, 2 night): Sun | Auto | Moon.
function ThemeIndex(AMode: Integer): Integer;
begin
  case AMode of
    1: Result := 0;
    2: Result := 2;
  else
    Result := 1;
  end;
end;

{$R *.dfm}

const
  LocalRelayHost = '127.0.0.1';  // the Reach Out server installed on this PC
  DefaultRelayPort = 47800;
  MaxLogSize = 2 * 1024 * 1024;  // Reach.log is renamed to Reach.log.1 beyond this
  // After the helper restarts the other PC: first try after 30 s, then every
  // 15 s until it comes back
  ReconnectFirstMs = 30000;
  ReconnectEveryMs = 15000;
  // A notice under Deliver help gives way to the usual hint after this
  NoticeMs = 60 * 1000;
  // Saved PCs: the list is the synced address book, so it is only trimmed far
  // beyond normal use (PCs without a name go first)
  MaxRecent = 200;

  // Layout of the Reach Out tab at 96 DPI (Px scales it to the screen). The
  // cards and the header keep to one column in the middle of the window.
  // (2026-12: the WinUI 3 / Fluent look of Docs\Mockups)
  LayTitleH = 44;      // the title bar (ReachChrome)
  LayColumnW = 860;    // the column
  LayHeaderH = 80;
  LayStatusH = 34;
  LayMargin = 28;      // around the cards
  LayGap = 16;         // between the cards
  LayTop = 0;          // above the cards
  LayCardW = 394;      // a card as you see it (its shadow lies outside this)
  LayCardH = 340;
  LayPad = 24;         // inside a card
  // (the session and its check number are in the status bar)
  LayCardsH = LayTop + LayCardH + 16;

  // Light palette (TColor is $00BBGGRR)
  clrText = $0037291F;           // #1F2937
  clrMuted = $0080726B;          // #6B7280
  clrAccent = $00EB6325;         // #2563EB
  clrAccentHover = $00D84E1D;    // #1D4ED8
  clrGreen = $004AA316;          // #16A34A
  clrAmber = $000677D9;          // #D97706
  clrRed = $002626DC;            // #DC2626
  clrGrey = $00AFA39C;           // #9CA3AF

var
  // The accent colour: the Connect button, the ID, the switches and the logo
  // tile. A Reach Out made for a customer's own server can carry the
  // customer's colour ([Brand] Accent in the built-in settings); otherwise the
  // standard blue.
  GAccent: TColor = clrAccent;
  GAccentHover: TColor = clrAccentHover;

/// A darker shade of AColor for the hover state (about 15% darker).
function Darker(AColor: TColor): TColor;
var
  R, G, B: Byte;
begin
  AColor := ColorToRGB(AColor);
  R := Byte(AColor);
  G := Byte(AColor shr 8);
  B := Byte(AColor shr 16);
  Result := RGB(R - R div 6, G - G div 6, B - B div 6);
end;

/// Sets the accent colour from "RRGGBB" or "#RRGGBB" (web order). Leaves the
/// default when the text is not a colour.
procedure SetAccentFromHex(const AHex: string);
var
  S: string;
  V: Integer;
begin
  S := Trim(AHex);
  if (S <> '') and (S[1] = '#') then
    Delete(S, 1, 1);
  if (Length(S) = 6) and TryStrToInt('$' + S, V) then
  begin
    // V is $RRGGBB; TColor is $00BBGGRR
    GAccent := RGB(V shr 16, Byte(V shr 8), Byte(V));
    GAccentHover := Darker(GAccent);
  end;
end;

function SetServiceModeElevated(AOn: Boolean): Boolean;
var
  Info: TShellExecuteInfo;
  Code: DWORD;
begin
  // "Reach.exe /servicemodeon" (or off) as administrator; True when it worked
  FillChar(Info, SizeOf(Info), 0);
  Info.cbSize := SizeOf(Info);
  Info.fMask := SEE_MASK_NOCLOSEPROCESS;
  Info.lpVerb := 'runas';
  Info.lpFile := PChar(ParamStr(0));
  if AOn then
    Info.lpParameters := '/servicemodeon'
  else
    Info.lpParameters := '/servicemodeoff';
  Info.nShow := SW_HIDE;
  Result := ShellExecuteEx(@Info) and (Info.hProcess <> 0);
  if not Result then
    Exit;
  try
    WaitForSingleObject(Info.hProcess, 15000);
    Code := 1;
    GetExitCodeProcess(Info.hProcess, Code);
    Result := (Code = 0) and (ServiceModeOn = AOn);
  finally
    CloseHandle(Info.hProcess);
  end;
end;

function LocalRelayInstalled: Boolean;
var
  Reg: TRegistry;
begin
  // The Reach Out Relay server service is installed on this PC (its setup, or
  // the setup with Reach Out and the server together)
  Reg := TRegistry.Create(KEY_READ);
  try
    Reg.RootKey := HKEY_LOCAL_MACHINE;
    Result := Reg.KeyExists('SYSTEM\CurrentControlSet\Services\ReachRelayService');
  finally
    Reg.Free;
  end;
end;

function AskServer: string;
begin
  // Reach Out needs a Reach Out server: the one on this PC when it is there,
  // else the user is asked for the address (from whoever runs the server)
  if LocalRelayInstalled then
    Exit(LocalRelayHost);
  Result := '';
  if not InputQuery('Reach Out server',
    'Reach Out works through a Reach Out server. Enter the address of yours ' +
    '(ask whoever gave you Reach Out), or install the free Reach Out server ' +
    'on a PC and enter that PC''s address.' + sLineBreak + sLineBreak +
    'Server address:', Result) then
    Result := '';
  Result := Trim(Result);
end;

procedure TForm2.FormCreate(Sender: TObject);
var
  Defaults, User: TIniFile;
  Host, Key, PinID, PinSecret, BrandName, BrandLogo, AccentHex, BookSecret,
    BookRaw: string;
  Port: Integer;
  BuiltIn: Boolean;
  TopItem, SubItem: TMenuItem;
  TrayMenu: TPopupMenu;
begin
  // Settings come from Reach.ini next to Reach.exe (written by the installer)
  //   [Relay]
  //   Host=<your Reach Out server>
  //   Port=47800
  //   Key=<the line from ReachRelay.pub.txt>
  // and can be overridden per user in %APPDATA%\Reach\Reach.ini, where Reach
  // also saves the server key it learns, the license key and a kept ID.
  // Without any Host: the server on this PC, or the user is asked (AskServer).
  FUserIni := IncludeTrailingPathDelimiter(GetEnvironmentVariable('APPDATA')) +
    'Reach\Reach.ini';
  FLogFile := ChangeFileExt(FUserIni, '.log');
  ForceDirectories(ExtractFilePath(FUserIni));
  Defaults := TIniFile.Create(ChangeFileExt(Application.ExeName, '.ini'));
  User := TIniFile.Create(FUserIni);
  try
    Host := Trim(User.ReadString('Relay', 'Host',
      Defaults.ReadString('Relay', 'Host', '')));
    BuiltIn := False;
    if Host = '' then
    begin
      // A Reach Out made for a customer's own server ("Make Reach Out for your
      // customers" in their Manager) has its server and key built in
      Host := Trim(EmbeddedConfig.ReadString('Relay', 'Host', ''));
      BuiltIn := Host <> '';
    end;
    // No server set: Reach Out has none built in (the vendor's relay is not a
    // public server). The server tool on this PC is used by itself; otherwise
    // the user is asked once (Settings > Network changes it later)
    if Host = '' then
    begin
      Host := AskServer;
      if Host <> '' then
        User.WriteString('Relay', 'Host', Host);
    end;
    if BuiltIn then
    begin
      Port := EmbeddedConfig.ReadInteger('Relay', 'Port', DefaultRelayPort);
      Key := EmbeddedConfig.ReadString('Relay', 'Key', '');
    end
    else
    begin
      Port := User.ReadInteger('Relay', 'Port',
        Defaults.ReadInteger('Relay', 'Port', DefaultRelayPort));
      Key := User.ReadString('Relay', 'Key', Defaults.ReadString('Relay', 'Key', ''));
    end;
    // TCP fallback ports for networks that block UDP ("8445,443,80", 0 = none).
    // The server tells its real ones (PORTS), which are then kept here (UiTick).
    GRelayTcpPorts := Trim(User.ReadString('Relay', 'TcpPort',
      Defaults.ReadString('Relay', 'TcpPort', EmbeddedConfig.ReadString('Relay',
      'TcpPort', DefaultRelayTcpPorts))));
    if GRelayTcpPorts = '' then
      GRelayTcpPorts := DefaultRelayTcpPorts;
    PinID := User.ReadString('ID', 'Pinned', '');
    PinSecret := User.ReadString('ID', 'Secret', '');
    // Reach Out runs as a service here (the setup's default): the PC must be
    // found under one ID, so keep the ID from the first start on. Once only:
    // whoever switches "Keep this ID" off afterwards keeps that choice.
    if (PinSecret = '') and ServiceModeOn and
       (User.ReadInteger('Session', 'AutoKeptID', 0) = 0) then
      try
        PinID := '';
        PinSecret := BytesToHex(RandomBytes(32));
        User.WriteString('ID', 'Secret', PinSecret);
        User.WriteInteger('Session', 'AutoKeptID', 1);
      except
        PinSecret := '';  // settings not writable: one-time IDs as before
      end;
    FUnattended := User.ReadInteger('Session', 'Unattended', 0) <> 0;
    GEdgeSwitch := User.ReadInteger('Session', 'EdgeSwitch', 1) <> 0;
    GHideWallpaper := User.ReadInteger('Session', 'HideWallpaper', 1) <> 0;
    GRecordFolder := User.ReadString('Session', 'RecordFolder', '');
    // The viewer's View choice (fit smooth by default); it saves changes itself
    GViewMode := User.ReadInteger('Viewer', 'Scale', vmFitSmooth);
    GViewIni := FUserIni;
    FThemeMode := User.ReadInteger('UI', 'Theme', 0);
    FTabbed := User.ReadInteger('UI', 'TabbedSessions', 1) <> 0;  // before the menu
    // Your own name and logo instead of "Reach Out" (see ApplyBranding)
    BrandName := Trim(User.ReadString('Brand', 'Name',
      Defaults.ReadString('Brand', 'Name', '')));
    BrandLogo := Trim(User.ReadString('Brand', 'Logo',
      Defaults.ReadString('Brand', 'Logo', '')));
    AccentHex := Trim(User.ReadString('Brand', 'Accent',
      Defaults.ReadString('Brand', 'Accent', '')));
  finally
    User.Free;
    Defaults.Free;
  end;
  if (FThemeMode < 0) or (FThemeMode > 2) then
    FThemeMode := 0;  // an unknown value: follow Windows
  FLocalBrandName := BrandName;
  FLocalBrandLogo := BrandLogo;
  // The company name and logo built into a Reach Out made for a customer's
  // own server: shown until that server sends its current ones
  FBuiltInName := Trim(EmbeddedConfig.ReadString('Brand', 'Name', ''));
  if EmbeddedConfig.ReadString('Brand', 'LogoData', '') <> '' then
    FBuiltInLogo := SaveBuiltInLogo(EmbeddedConfig.ReadString('Brand', 'LogoData', ''),
      ExtractFilePath(FUserIni));
  if BrandName = '' then
    BrandName := FBuiltInName;
  if BrandName = '' then
    BrandName := 'Reach Out';
  // The customer's own accent colour, when built into this Reach Out (or set
  // per user); recolours the Connect button, the ID, the switches and the logo
  if AccentHex = '' then
    AccentHex := EmbeddedConfig.ReadString('Brand', 'Accent', '');
  SetAccentFromHex(AccentHex);
  UiAccent := GAccent;  // Reach's own controls (ReachUi) and the About box
  FBuild := BuildNumber;
  Caption := BrandName + ' - Remote assistance - build ' + FBuild;
  ClientLog(nil, '--- Reach Out started (build ' + FBuild + ') ---');
  DisablePowerThrottling;  // keep the capture loop full speed when minimized

  FUiTimer := TTimer.Create(Self);
  FUiTimer.Interval := 1000;
  FUiTimer.OnTimer := UiTick;
  FDeferTimer := TTimer.Create(Self);
  FDeferTimer.Enabled := False;
  FDeferTimer.Interval := 15;
  FDeferTimer.OnTimer := DeferTick;

  FRecent := TStringList.Create;

  // The Options and Help menus, opened from the title bar (ReachChrome); the
  // same items, shortcuts and handlers as the menu bar they replace
  // (No Sessions menu any more: session history has its own button and
  // helping another PC is on the main window.) File > Exit really quits, also
  // in the tray, and can stop the support service too (MenuExitClick).
  FMainMenu := TMainMenu.Create(Self);
  // TCustomForm.Notification makes a TMainMenu that the form owns its Menu
  // as soon as it is created (outside loading). That gave the window a real,
  // classic menu bar under the custom title bar, which Windows painted now
  // and then (a clipped second "Options  Help" line). The title bar shows
  // these menus; the form must have none.
  Menu := nil;
  TopItem := TMenuItem.Create(FMainMenu);
  TopItem.Caption := '&File';
  FMainMenu.Items.Add(TopItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := 'E&xit Reach Out';
  SubItem.Hint := 'Quit Reach Out completely (not just to the tray)';
  SubItem.OnClick := MenuExitClick;
  TopItem.Add(SubItem);
  TopItem := TMenuItem.Create(FMainMenu);
  TopItem.Caption := '&Options';
  FMainMenu.Items.Add(TopItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := '&Settings...';
  SubItem.ShortCut := TextToShortCut('Ctrl+,');
  SubItem.OnClick := MenuSettingsClick;
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := 'Show helped PCs as &tabs';
  SubItem.AutoCheck := True;
  SubItem.Checked := FTabbed;
  SubItem.OnClick := MenuTabsClick;
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := '-';
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := 'S&ync saved PCs with my other PCs...';
  SubItem.OnClick := MenuSyncClick;
  TopItem.Add(SubItem);
  TopItem := TMenuItem.Create(FMainMenu);
  TopItem.Caption := '&Help';
  FMainMenu.Items.Add(TopItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := '&License...';
  SubItem.OnClick := MenuLicenseClick;
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := 'Check for &updates...';
  SubItem.OnClick := MenuUpdatesClick;
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := '&Test the connection...';
  SubItem.OnClick := MenuDiagClick;
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := '-';
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := 'Request a &feature...';
  SubItem.OnClick := MenuFeedbackClick;
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := '-';
  TopItem.Add(SubItem);
  SubItem := TMenuItem.Create(FMainMenu);
  SubItem.Caption := '&About...';
  SubItem.OnClick := MenuAboutClick;
  TopItem.Add(SubItem);
  // IT: checks for the helped PC (filled in by BuildItMenu). Enabled; its
  // items only make sense while helping a PC.
  FItMenu := TMenuItem.Create(FMainMenu);
  FItMenu.Caption := '&IT';
  FItMenu.OnClick := ItMenuClick;
  FItMenu.Visible := False;  // shown once a connection to a helped PC is up
  FMainMenu.Items.Add(FItMenu);
  BuildItMenu;

  BuildLook;  // the header, the cards, the tabs and the status bar

  LblIDNumber.Caption := '--- --- ---';
  SetButton(BtnConnect, False);
  SetKeepIDBox(PinSecret <> '');
  ChkKeepID.Enabled := False;  // until the server has given us an ID
  ChkUnattended.Checked := FUnattended;
  LoadRecentIDs;
  if IsProcessElevated then
  begin
    // Already administrator: the button is lit, nothing to switch on
    BtnAdmin.Caption := 'Admin mode on';
    BtnAdmin.Glyph := icoCheck;
    BtnAdmin.Kind := ubSuccess;
    BtnAdmin.OnClick := nil;
    BtnAdmin.Cursor := crDefault;
    BtnAdmin.Hint := 'Reach Out runs as administrator, so your helper can also ' +
      'work in admin windows';
    LblGetHelpHint.Caption := 'Your helper can also work in admin windows';
    Caption := Caption + ' (administrator)';
  end;
  // Show the Local System broker state before the first UI timer tick.
  UpdateServiceReady;
  // File > Exit may have stopped the support service: opening Reach Out
  // starts it again
  StartServiceIfStopped;
  LayoutHome;  // the admin button's width follows its caption
  SetSession(clrGrey, 'No active session',
    'Sessions are encrypted end to end with AES-256', '--- ---');

  // Started with Windows (/tray): no window, just an icon next to the clock
  FTray := TTrayIcon.Create(Self);
  FTray.Icon.Assign(Application.Icon);
  FTray.Hint := 'Reach Out';
  FTray.OnClick := TrayOpen;
  TrayMenu := TPopupMenu.Create(Self);
  SubItem := TMenuItem.Create(TrayMenu);
  SubItem.Caption := '&Open Reach Out';
  SubItem.Default := True;
  SubItem.OnClick := TrayOpen;
  TrayMenu.Items.Add(SubItem);
  SubItem := TMenuItem.Create(TrayMenu);
  SubItem.Caption := 'E&xit';
  SubItem.OnClick := TrayExit;
  TrayMenu.Items.Add(SubItem);
  FTray.PopupMenu := TrayMenu;
  FTrayMode := FindCmdLineSwitch('tray', True);
  FTray.Visible := FTrayMode;
  // (/show: restarted by an update while the window was open)
  if FTrayMode and not FindCmdLineSwitch('show', True) then
    Application.ShowMainForm := False;
  if FindCmdLineSwitch('min', True) then
    WindowState := wsMinimized;  // restarted by an update while minimized
  OnCloseQuery := FormCloseQueryTray;
  SetButton(BtnTools, False);  // only during a session
  RefreshBranding;  // your own [Brand], or the server's last known name and logo
  // Day / night: the switch shows the saved choice
  FThemeSwitch.ItemIndex := ThemeIndex(FThemeMode);
  ApplyTheme;
  // The server is shown in Settings > Network, not in the status bar
  FServerText := Format('%s:%d', [Host, Port]);
  SetStatus(clrAmber, 'Connecting to server...');
  ClientLog(nil, 'Server ' + FServerText + '; log file ' + FLogFile);

  // Kept so a Pro helper can open further simultaneous sessions (FLinks)
  FRelayHost := Host;
  FRelayPort := Port;
  FRelayKeyHex := Key;
  FLinks := TObjectList<TObject>.Create(True);
  // Show the helped PCs as tabs in this window (FTabbed read above, before the
  // menu; the Options toggle flips it, else each session is its own window)
  if FTabbed then
    GViewerHost := HostViewer;
  FClient := TReachClient.Create(Host, Port, Key);
  FClient.OnID := ClientID;
  FClient.OnConnected := ClientConnected;
  FClient.OnDisconnected := ClientDisconnected;
  FClient.OnFailed := ClientFailed;
  FClient.OnMessage := ClientMessage;
  FClient.OnLog := ClientLog;
  FClient.OnRelayKeyPinned := ClientRelayKeyPinned;
  FClient.OnRelayStatus := ClientRelayStatus;
  FClient.OnLicense := ClientLicense;
  FClient.OnNotice := ClientNotice;
  FClient.OnPin := ClientPin;
  FClient.OnRegister := ClientRegister;
  FClient.OnBrand := ClientBrand;
  FClient.Unattended := FUnattended;  // the relay keeps unattended to paid PCs
  User := TIniFile.Create(FUserIni);
  try
    FRegRequest := User.ReadString('License', 'Request', '');
    FRegSummary := User.ReadString('License', 'RequestSummary', '');
  finally
    User.Free;
  end;
  // Address book sync with this helper's other PCs (off until a code is set)
  FBook := TBookSync.Create(FClient);
  TBookSync(FBook).IniFile := FUserIni;  // where it keeps [Book] Secret and Stamp
  TBookSync(FBook).OnBook := BookArrived;
  TBookSync(FBook).OnEmpty := BookEmpty;
  TBookSync(FBook).OnRefused := BookRefused;
  // A book that arrives from another PC is merged with this PC's own list
  // (given before the sync code, so a new code takes this list over)
  TBookSync(FBook).SetLocal(FRecent);
  User := TIniFile.Create(FUserIni);
  try
    // The sync code is kept encrypted for this Windows user (ReachBook); an
    // older Reach Out kept it readable
    BookRaw := Trim(User.ReadString('Book', 'Secret', ''));
    BookSecret := UnprotectBookSecret(BookRaw);
    FSavedBookStamp := StrToInt64Def(User.ReadString('Book', 'Stamp', '0'), 0);
  finally
    User.Free;
  end;
  TBookSync(FBook).SetSecret(BookSecret, FSavedBookStamp);
  // Session reports (Corporate server): the form after a helper's session, and
  // reports waiting to be sent. The PC's name comes from the address book, the
  // helper's from the profile.
  InitSessionReports(Self, FClient, FUserIni,
    procedure(const AText: string)
    begin
      ClientLog(nil, AText);
    end,
    function(const ARawID: string): string
    begin
      Result := '';
      if FRecentPicker <> nil then
        Result := FRecentPicker.NameOf(ARawID);
    end,
    function: string
    var
      Ini: TIniFile;
    begin
      Ini := TIniFile.Create(FUserIni);
      try
        Result := Ini.ReadString('Profile', 'Name', GetEnvironmentVariable('USERNAME'));
      finally
        Ini.Free;
      end;
    end);
  FSavedBookSecret := TBookSync(FBook).Secret;
  FSavedBookStamp := TBookSync(FBook).Stamp;
  // A code an older Reach Out saved as readable text: encrypt it now
  if (FSavedBookSecret <> '') and not BookRaw.StartsWith('dpapi:', True) then
    SaveBookSetting('Secret', ProtectBookSecret(LowerCase(FSavedBookSecret)));
  UpdateSyncText;
  // A kept ID from an earlier run: ask the server for it again
  if PinSecret <> '' then
    FClient.PinID(PinID, PinSecret);
  ShowLicenseState;
  try
    FClient.Start;
  except
    on E: Exception do
    begin
      SetStatus(clrRed, 'Could not start');
      ClientLog(nil, 'Could not start: ' + E.Message);
    end;
  end;
  FUiTimer.Enabled := True;

  // A paid license key, if the user saved one; otherwise the free license
  // the client already uses by default.
  User := TIniFile.Create(FUserIni);
  try
    Key := ReadLicenseValue(User, 'Key');
    // A key an older Reach Out saved as readable text: encrypt it now
    if (Key <> '') and not User.ReadString('License', 'Key', '').StartsWith('dpapi:', True) and
      not SameText(Key, ReachFreeLicenseKey) then
      WriteLicenseValue(User, 'Key', Key);
    if (ReadLicenseValue(User, 'PreviousKey') <> '') and
      not User.ReadString('License', 'PreviousKey', '').StartsWith('dpapi:', True) then
      WriteLicenseValue(User, 'PreviousKey', ReadLicenseValue(User, 'PreviousKey'));
  finally
    User.Free;
  end;
  if (Trim(Key) <> '') and not SameText(Trim(Key), ReachFreeLicenseKey) then
    FClient.SetLicense(Key);

  // Silent updates (ReachUpdate): [Update] Url= / Enabled= in Reach.ini, next
  // to Reach.exe or per user; on by default
  RemoveOldExe;
  Defaults := TIniFile.Create(ChangeFileExt(Application.ExeName, '.ini'));
  User := TIniFile.Create(FUserIni);
  try
    FUpdater := TUpdater.Create(
      User.ReadString('Update', 'Url', Defaults.ReadString('Update', 'Url', '')),
      User.ReadInteger('Update', 'Enabled', Defaults.ReadInteger('Update', 'Enabled', 1)) <> 0,
      procedure(const AText: string)
      begin
        ClientLog(nil, AText);
      end);
    // Remote Desktop windows on this PC keep the remote screen going when
    // minimized: on by default, once. Unticking it in Settings > Network stays.
    if User.ReadInteger('RemoteDesktop', 'DefaultSet', 0) = 0 then
    begin
      if not RdpKeepsDrawing then
      begin
        SetRdpKeepsDrawing(True);
        ClientLog(nil, 'Remote Desktop on this PC now keeps drawing when minimized ' +
          '(Settings > Network)');
      end;
      User.WriteInteger('RemoteDesktop', 'DefaultSet', 1);
    end;
  finally
    User.Free;
    Defaults.Free;
  end;
  // Typing an ID is the first thing a helper does
  if EdtPartnerID.CanFocus then
    ActiveControl := EdtPartnerID;
end;

{ The window's content }

function TForm2.Px(AValue: Integer): Integer;
begin
  Result := MulDiv(AValue, CurrentPPI, 96);
end;

procedure TForm2.StyleFont(AFont: TFont; ASize: Integer; ASemibold: Boolean;
  AColor: TColor);
begin
  if ASemibold then
    AFont.Name := 'Segoe UI Semibold'
  else
    AFont.Name := 'Segoe UI';
  AFont.Style := [];
  AFont.Height := -Px(ASize);
  AFont.Color := AColor;
end;

function TForm2.NewLabel(AParent: TWinControl; const ACaption: string; ASize: Integer;
  ASemibold: Boolean; AColor: TColor): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := AParent;
  Result.AutoSize := False;
  Result.Transparent := True;
  Result.ShowAccelChar := False;  // an & in a name or message is shown as it is
  StyleFont(Result.Font, ASize, ASemibold, AColor);
  Result.Caption := ACaption;
end;

function TForm2.NewButton(AParent: TWinControl; const ACaption, AGlyph: string;
  AKind: TUiButtonKind; AClick: TNotifyEvent): TUiButton;
begin
  Result := TUiButton.Create(Self);
  Result.Parent := AParent;
  Result.Caption := ACaption;
  Result.Glyph := AGlyph;
  Result.Kind := AKind;
  Result.OnClick := AClick;
  Result.Height := Px(34);
end;

procedure TForm2.PlaceIn(AControl: TControl; ACard: TUiCard; AX, AY, AW, AH: Integer);
begin
  AControl.SetBounds(ACard.Inset + Px(AX), ACard.Inset + Px(AY), Px(AW), Px(AH));
end;

procedure TForm2.BuildLook;
var
  DW, DH: Integer;
begin
  // The title bar at the very top (ReachChrome): no classic caption bar and
  // no menu bar; the frame stays sizeable (snap, resize, shadow)
  FTitleBar := TChromeTitleBar.Create(Self);
  FTitleBar.Parent := Self;
  FTitleBar.Align := alTop;
  FTitleBar.Height := Px(LayTitleH);
  FTitleBar.Title := 'Reach Out';
  FTitleBar.MainMenu := FMainMenu;  // Options, Help, IT
  FTitleBar.OnTabClick := TitleTabClick;
  FTitleBar.OnTabClose := TitleTabClose;
  FTitleBar.OnTabMenu := TitleTabMenu;
  FChrome := TWindowChrome.CreateFor(Self, FTitleBar);

  // Tabs: the first is Reach Out itself, then one per helped PC (ReachShell).
  // The page control shows no tabs of its own: they are in the title bar.
  FPages := TPageControl.Create(Self);
  FPages.Parent := Self;
  FPages.Align := alClient;
  FPages.Style := tsFlatButtons;  // no 3D page border
  // its sheet frame (a line and 3 px, black by night) falls just outside the
  // window: the pages fill it edge to edge, as the WinUI mockup has them
  FPages.AlignWithMargins := True;
  FPages.Margins.SetBounds(-4, -6, -4, -4);
  if FTitleBar <> nil then
    FTitleBar.BringToFront;  // the pages slide 6 px under it, not over it
  FHome := TTabSheet.Create(Self);
  FHome.PageControl := FPages;
  FHome.Caption := '  Reach Out  ';

  // Header: logo, name, the server status and the day / auto / night switch
  PnlHeader := TPanel.Create(Self);
  PnlHeader.Parent := FHome;
  PnlHeader.Align := alTop;
  PnlHeader.Height := Px(LayHeaderH);
  PnlHeader.BevelOuter := bvNone;
  PnlHeader.ParentBackground := False;
  PnlHeader.Color := PageDay;  // ThemeForm gives it the night grey
  PnlHeader.Caption := '';
  PnlHeader.DoubleBuffered := True;
  FLogoTile := TUiLogoTile.Create(Self);
  FLogoTile.Parent := PnlHeader;
  FLogoTile.Glyph := icoMonitor;
  FLogoTile.Letter := 'R';
  LblTitle := NewLabel(PnlHeader, 'Reach Out', 26, True, TextDay);
  LblTitle.EllipsisPosition := epEndEllipsis;
  LblSubtitle := NewLabel(PnlHeader, 'Remote assistance, encrypted end to end', 13,
    False, MutedDay);
  LblSubtitle.EllipsisPosition := epEndEllipsis;
  FStatusPill := TUiPill.Create(Self);
  FStatusPill.Parent := PnlHeader;
  FStatusPill.DotColor := clrAmber;
  FStatusPill.Caption := 'Connecting to server...';
  FThemeSwitch := TUiSegmented.Create(Self);
  FThemeSwitch.Parent := PnlHeader;
  FThemeSwitch.AddItem(icoSun, #$2600, 'Day', 'Day: always the light look', $000B9EF5);
  FThemeSwitch.ShowText := True;  // Day | Auto | Night with their icons
  FThemeSwitch.AddItem(#$E793, #$25D0, 'Auto', 'Auto: follows Windows, light or dark ' +
    '(Windows Settings > Personalisation > Colours)', clNone);
  FThemeSwitch.AddItem(icoMoon, #$263E, 'Night', 'Night: always the dark look',
    $00F16663);
  FThemeSwitch.OnChange := ThemeSwitchChange;
  FBubble := TUiBubble.Create(Self);
  FBubble.Parent := PnlHeader;
  PnlHeader.OnResize := HeaderResize;

  // Status bar at the bottom: license (click: Help > License), server, build
  FStatusBar := TUiStatusBar.Create(Self);
  FStatusBar.Parent := FHome;
  FStatusBar.Align := alBottom;
  FStatusBar.Height := Px(LayStatusH);
  FStatusBar.OnLeftClick := BtnSignInClick;
  FStatusBar.SetLeft('License: waiting for the server', 'Help > License', clrGrey);
  // The right side stays empty until an update is out (the build number is
  // under Help > About)
  FStatusBar.SetRight('', '', clNone);

  // The cards, kept in the middle of the tab. On a screen too short for them
  // (a laptop at 125%, a full HD screen at 175%) the tab scrolls instead of
  // cutting off the bottom: FHomeBody scrolls, FHomeFill is the page in it
  // (as wide as what is visible, at least as tall), which carries the page
  // colour and the cards.
  FHomeBody := TScrollBox.Create(Self);
  FHomeBody.Parent := FHome;
  FHomeBody.Align := alClient;
  FHomeBody.BorderStyle := bsNone;
  // Across, the window keeps the column's width (its minimum size): only the
  // height can fall short
  FHomeBody.HorzScrollBar.Visible := False;
  FHomeBody.VertScrollBar.Tracking := True;
  FHomeBody.VertScrollBar.Increment := Px(24);
  FHomeBody.Color := PageDay;
  FHomeBody.OnMouseWheel := HomeBodyMouseWheel;
  FHomeFill := TPanel.Create(Self);
  FHomeFill.Parent := FHomeBody;
  FHomeFill.BevelOuter := bvNone;
  FHomeFill.ParentBackground := False;
  FHomeFill.Color := PageDay;  // ThemeForm gives it the night grey
  FHomeFill.Caption := '';
  FHomeFill.DoubleBuffered := True;
  FHomeFill.SetBounds(0, 0, Px(LayColumnW), Px(LayCardsH));
  FHomeCards := TPanel.Create(Self);
  FHomeCards.Parent := FHomeFill;
  FHomeCards.BevelOuter := bvNone;
  FHomeCards.ParentBackground := False;
  FHomeCards.Color := PageDay;
  FHomeCards.Caption := '';
  FHomeCards.DoubleBuffered := True;
  FHomeBody.OnResize := HomeBodyResize;

  // Get help: this PC's ID
  PnlGetHelp := TUiCard.Create(Self);
  PnlGetHelp.Parent := FHomeCards;
  LblGetHelpTitle := NewLabel(PnlGetHelp, 'Get help', 20, True, TextDay);
  BtnAdmin := NewButton(PnlGetHelp, 'Allow admin tasks', icoShield, ubSecondary,
    BtnAdminClick);
  BtnAdmin.Height := Px(32);
  BtnAdmin.Hint := 'Restart Reach with administrator rights, so your helper can ' +
    'work in admin windows';
  LblGetHelpHint := NewLabel(PnlGetHelp, 'Give this ID to the person who helps you',
    13, False, MutedDay);
  LblGetHelpHint.WordWrap := True;
  LblYourID := NewLabel(PnlGetHelp, 'YOUR ID', 11, True, MutedDay);
  LblIDNumber := NewLabel(PnlGetHelp, '--- --- ---', 40, True, GAccent);
  LblIDNumber.Cursor := crHandPoint;
  LblIDNumber.Hint := 'Click to copy';
  LblIDNumber.OnClick := LblIDNumberClick;
  BtnCopyID := NewButton(PnlGetHelp, 'Copy', icoCopy, ubGhost, LblIDNumberClick);
  BtnCopyID.IconOnly := True;
  BtnCopyID.Hint := 'Copy the ID to the clipboard';
  FHostIcon := NewLabel(PnlGetHelp, icoHistory, 14, False, MutedDay);
  FHostIcon.Font.Name := IconFontName;
  FHostIcon.Visible := IconFontName <> '';
  LblHostState := NewLabel(PnlGetHelp, 'Waiting for the server...', 13, False, MutedDay);
  LblHostState.WordWrap := True;
  ChkKeepID := TUiToggle.Create(Self);
  ChkKeepID.Parent := PnlGetHelp;
  ChkKeepID.Caption := 'Keep this ID (does not expire)';
  ChkKeepID.Hint := 'Keep this ID for this PC, so it stays valid until you switch ' +
    'this off (instead of a new one-time ID every 10 minutes)';
  ChkKeepID.OnClick := ChkKeepIDClick;
  ChkUnattended := TUiToggle.Create(Self);
  ChkUnattended.Parent := PnlGetHelp;
  ChkUnattended.Caption := 'Unattended (no confirmation needed)';
  ChkUnattended.Hint := 'Let a helper connect without anyone here clicking Allow. ' +
    'A red bar still shows the whole time and you can press Stop.';
  ChkUnattended.OnClick := ChkUnattendedClick;

  // Deliver help: the ID of the PC to help, the saved PCs and Connect
  PnlDeliverHelp := TUiCard.Create(Self);
  PnlDeliverHelp.Parent := FHomeCards;
  LblDeliverHlp := NewLabel(PnlDeliverHelp, 'Deliver help', 20, True, TextDay);
  BtnHistory := NewButton(PnlDeliverHelp, 'History', icoHistory, ubGhost,
    BtnHistoryClick);
  BtnHistory.IconOnly := True;
  BtnHistory.Hint := 'Session history: who was helped, when and how long (Ctrl+H)';
  LblDeliverHint := NewLabel(PnlDeliverHelp, '', 13, False, MutedDay);
  LblDeliverHint.WordWrap := True;
  FHintInk := clrMuted;
  LblPartnerCaption := NewLabel(PnlDeliverHelp, 'PARTNER ID', 11, True, MutedDay);
  PnlPartnerEdit := TUiField.Create(Self);
  PnlPartnerEdit.Parent := PnlDeliverHelp;
  EdtPartnerID := TEdit.Create(Self);
  EdtPartnerID.Parent := PnlPartnerEdit;
  EdtPartnerID.BorderStyle := bsNone;
  EdtPartnerID.Color := FieldDay;  // ThemeForm gives it the night colour
  StyleFont(EdtPartnerID.Font, 24, False, TextDay);
  EdtPartnerID.MaxLength := 11;
  EdtPartnerID.TextHint := '123 456 789';
  EdtPartnerID.OnKeyPress := EdtPartnerIDKeyPress;
  FRecentPicker := TRecentPicker.Create(Self);
  FRecentPicker.Parent := PnlDeliverHelp;
  FRecentPicker.AccentColor := GAccent;
  FRecentPicker.Items := FRecent;
  FRecentPicker.OnPick := RecentPick;
  FRecentPicker.OnChanged := RecentChanged;
  FRecentPicker.OnSync := RecentSync;
  FRecentPicker.Hint := 'PCs you helped before: pick one to fill in its ID. ' +
    'Rename or forget a PC here.';
  BtnConnect := NewButton(PnlDeliverHelp, 'Connect', icoConnect, ubPrimary,
    BtnConnectClick);

  // The session itself (its state and check number) is in the status bar.
  // During a session: Chat & files in the header, and on the PC being helped
  // the helper's picture next to the session line of the Get help card.
  BtnTools := NewButton(PnlHeader, 'Chat && files', icoChat, ubSecondary, BtnToolsClick);
  BtnTools.Height := Px(32);
  BtnTools.Visible := False;  // only shown during a session
  ImgHelper := TImage.Create(Self);
  ImgHelper.Parent := PnlGetHelp;
  ImgHelper.Proportional := True;
  ImgHelper.Stretch := True;
  ImgHelper.Center := True;
  ImgHelper.Visible := False;

  // While no PC is helped there is only this tab: no tab strip at all
  FHome.TabVisible := False;
  FPages.ActivePage := FHome;
  FTabs := TSessionTabs.CreateTabs(Self, FPages, FHome);
  FTabs.OnCountChanged := TabsCountChanged;

  LayoutHome;
  // The window: the header, the cards and the status bar, plus the page
  // control's edge (measured; 8 pixels when it cannot be). It can be made
  // bigger (the column stays in the middle), not smaller - except on a screen
  // too small for it.
  FPages.HandleNeeded;
  FPages.Realign;
  DW := FPages.Width - FHome.Width;
  DH := FPages.Height - FHome.Height;
  if (DW < 0) or (DW > Px(40)) then
    DW := Px(8);
  if (DH < 0) or (DH > Px(40)) then
    DH := Px(8);
  ClientWidth := Px(LayColumnW) + DW;
  ClientHeight := Px(LayTitleH + LayHeaderH + LayCardsH + LayStatusH) + DH;
  if Width > Screen.WorkAreaWidth then
    Width := Screen.WorkAreaWidth;
  if Height > Screen.WorkAreaHeight then
    Height := Screen.WorkAreaHeight;
  Constraints.MinWidth := Width;
  Constraints.MinHeight := Height;
end;

procedure TForm2.LayoutHome;
var
  Ins, W, CardOuterW, CardOuterH, ContentW: Integer;
begin
  if PnlGetHelp = nil then
    Exit;
  // The cards in the column (their shadow lies Ins outside what you see)
  Ins := PnlGetHelp.Inset;
  CardOuterW := Px(LayCardW) + 2 * Ins;
  CardOuterH := Px(LayCardH) + 2 * Ins;
  ContentW := LayCardW - 2 * LayPad;
  FHomeCards.SetBounds(FHomeCards.Left, FHomeCards.Top, Px(LayColumnW), Px(LayCardsH));
  PnlGetHelp.SetBounds(Px(LayMargin) - Ins, Px(LayTop) - Ins, CardOuterW, CardOuterH);
  PnlDeliverHelp.SetBounds(Px(LayMargin + LayCardW + LayGap) - Ins, Px(LayTop) - Ins,
    CardOuterW, CardOuterH);

  // Get help
  PlaceIn(LblGetHelpTitle, PnlGetHelp, LayPad, 20, 180, 32);
  W := BtnAdmin.IdealWidth;
  BtnAdmin.SetBounds(PnlGetHelp.Inset + Px(LayCardW - LayPad) - W,
    PnlGetHelp.Inset + Px(20), W, Px(32));
  PlaceIn(LblGetHelpHint, PnlGetHelp, LayPad, 60, ContentW, 22);
  PlaceIn(LblYourID, PnlGetHelp, LayPad, 92, 200, 16);
  PlaceIn(LblIDNumber, PnlGetHelp, LayPad, 106, ContentW - 44, 54);
  PlaceIn(BtnCopyID, PnlGetHelp, LayCardW - LayPad - 36, 115, 36, 36);
  // (LayoutSession places LblHostState: the helper's picture may sit beside it)
  // A line across the card, then the two switches (text left, switch right)
  PnlGetHelp.SeparatorY := 216;
  PlaceIn(ChkKeepID, PnlGetHelp, LayPad, 226, ContentW, 44);
  PlaceIn(ChkUnattended, PnlGetHelp, LayPad, 274, ContentW, 44);

  // Deliver help
  PlaceIn(LblDeliverHlp, PnlDeliverHelp, LayPad, 20, 200, 32);
  PlaceIn(BtnHistory, PnlDeliverHelp, LayCardW - LayPad - 34, 19, 34, 34);
  // (room for three lines: a notice can be long; its hint shows it in full)
  PlaceIn(LblDeliverHint, PnlDeliverHelp, LayPad, 60, ContentW, 54);
  PlaceIn(LblPartnerCaption, PnlDeliverHelp, LayPad, 116, 200, 16);
  PlaceIn(PnlPartnerEdit, PnlDeliverHelp, LayPad, 134, ContentW, 52);
  // tall enough for the 24 px digits (AutoSize measured the old font)
  EdtPartnerID.AutoSize := False;
  EdtPartnerID.SetBounds(Px(16), Max(0, (PnlPartnerEdit.Height - Px(34)) div 2 - Px(1)),
    Max(Px(40), PnlPartnerEdit.Width - Px(32)), Px(34));
  PlaceIn(FRecentPicker, PnlDeliverHelp, LayPad, 196, ContentW, 36);
  PlaceIn(BtnConnect, PnlDeliverHelp, LayPad, LayCardH - LayPad - 44, ContentW, 44);

  LayoutSession;
  HomeBodyResize(nil);
  HeaderResize(nil);
end;

procedure TForm2.LayoutSession;
var
  ContentW, TextX: Integer;
begin
  if (PnlGetHelp = nil) or (LblHostState = nil) or (ImgHelper = nil) then
    Exit;
  // Get help: the session line after its clock icon, with the helper's
  // picture to its right
  ContentW := LayCardW - 2 * LayPad;
  TextX := LayPad;
  if (FHostIcon <> nil) and FHostIcon.Visible then
  begin
    PlaceIn(FHostIcon, PnlGetHelp, LayPad, 168, 20, 20);
    TextX := LayPad + 26;
  end;
  if ImgHelper.Visible then
  begin
    PlaceIn(ImgHelper, PnlGetHelp, LayCardW - LayPad - 36, 166, 36, 36);
    PlaceIn(LblHostState, PnlGetHelp, TextX, 166, ContentW - 44 - (TextX - LayPad), 40);
  end
  else
    PlaceIn(LblHostState, PnlGetHelp, TextX, 166, ContentW - (TextX - LayPad), 40);
  // Chat & files sits in the header, before the status pill
  HeaderResize(nil);
end;

procedure TForm2.HeaderResize(Sender: TObject);
var
  Col, Left0, Right0, TitleX, W: Integer;
begin
  if (PnlHeader = nil) or (FThemeSwitch = nil) or (FStatusPill = nil) or
    (LblTitle = nil) then
    Exit;
  // The header keeps to the same column as the cards
  Col := Max(0, (PnlHeader.ClientWidth - Px(LayColumnW)) div 2);
  Left0 := Col + Px(LayMargin);
  Right0 := Col + Px(LayColumnW - LayMargin);
  FLogoTile.SetBounds(Left0, Px(8), Px(48), Px(48));
  if FBrandImg <> nil then
    FBrandImg.SetBounds(Left0, Px(8), Px(48), Px(48));
  TitleX := Left0 + Px(62);
  FThemeSwitch.SetBounds(Right0 - Px(222), Px(15), Px(222), Px(34));
  W := Min(FStatusPill.IdealWidth, Px(300));
  FStatusPill.SetBounds(FThemeSwitch.Left - Px(12) - W, Px(17), W, Px(30));
  Right0 := FStatusPill.Left;
  // During a session: Chat & files before the status pill
  if (BtnTools <> nil) and BtnTools.Visible then
  begin
    W := BtnTools.IdealWidth;
    BtnTools.SetBounds(FStatusPill.Left - Px(12) - W, Px(16), W, Px(32));
    Right0 := BtnTools.Left;
  end;
  W := Max(Px(80), Right0 - Px(16) - TitleX);
  LblTitle.SetBounds(TitleX, Px(4), W, Px(36));
  LblSubtitle.SetBounds(TitleX, Px(40), W, Px(20));
end;

procedure TForm2.Defer(AAction: TDeferredAction);
begin
  Include(FDeferred, AAction);
  FDeferTimer.Enabled := False;
  FDeferTimer.Enabled := True;
end;

procedure TForm2.DeferTick(Sender: TObject);
var
  Todo: TDeferredActions;
begin
  FDeferTimer.Enabled := False;
  Todo := FDeferred;
  FDeferred := [];
  if daTheme in Todo then
  begin
    ApplyTheme;
    ShowThemeBubble;
  end;
  if daSyncDialog in Todo then
    OpenSyncDialog;
end;

procedure TForm2.FormDestroy(Sender: TObject);
begin
  // No more timer events into a window that is going away
  if FUiTimer <> nil then
    FUiTimer.Enabled := False;
  if FDeferTimer <> nil then
    FDeferTimer.Enabled := False;
  GViewerHost := nil;  // no new viewers into tabs while we tear down
  if FTabs <> nil then
    FTabs.OnCountChanged := nil;  // no resizing a window that is going away
  // Reports still waiting stay in PendingReports.txt for the next start
  DoneSessionReports;
  FreeAndNil(FUpdater);
  FreeAndNil(FLinks);  // extra help sessions: each frees its own client/viewer
  FreeAndNil(FSession);
  FreeAndNil(FBook);  // before FRecent and FClient, which it uses
  FreeAndNil(FRecentPicker);  // it shows FRecent: it goes first
  FreeAndNil(FRecent);
  if FClient <> nil then
  begin
    // The form is going away: no more events into it
    FClient.OnID := nil;
    FClient.OnConnected := nil;
    FClient.OnDisconnected := nil;
    FClient.OnFailed := nil;
    FClient.OnMessage := nil;
    FClient.OnLog := nil;
    FClient.OnRelayKeyPinned := nil;
    FClient.OnRelayStatus := nil;
    FClient.OnLicense := nil;
    FClient.OnNotice := nil;
    FClient.OnPin := nil;
    FClient.OnRegister := nil;
    FClient.OnBrand := nil;
    FreeAndNil(FClient);
  end;
end;

function TForm2.IdleForUpdate: Boolean;
begin
  // Only when nobody would notice: no session (helping or being helped), no
  // dialog open, and the window not in front of the person
  Result := (FClient <> nil) and not (FClient.State in [rsPunching, rsConnected]) and
    (FSession = nil) and ((FLinks = nil) or (FLinks.Count = 0)) and
    (FReconnectID = '') and (Application.ModalLevel = 0) and
    (not Visible or (WindowState = wsMinimized) or not Application.Active);
end;

procedure TForm2.CheckUpdate;
var
  Params: string;
begin
  if FUpdater = nil then
    Exit;
  // Installing updates by itself is part of Pro and Corporate; with the free
  // license a new version is only reported
  TUpdater(FUpdater).InstallAllowed := (FClient <> nil) and FClient.Licensed and
    (FClient.LicenseLevel > 0);
  TUpdater(FUpdater).Tick;
  if (TUpdater(FUpdater).AvailableBuild > 0) and
    (TUpdater(FUpdater).AvailableBuild <> FUpdateNoticeBuild) then
  begin
    FUpdateNoticeBuild := TUpdater(FUpdater).AvailableBuild;
    ShowNotice(Format('Reach Out build %d is out: download it at ' +
      'arnoldit.nl/software. Pro and Corporate install it by themselves.',
      [FUpdateNoticeBuild]), clrAmber);
    // The status bar keeps saying so
    FStatusBar.SetRight(Format('Update available (build %d)', [FUpdateNoticeBuild]),
      'Download the new version at arnoldit.nl/software (Help > Check for updates)',
      clrAmber);
  end;
  if not TUpdater(FUpdater).Ready then
    Exit;
  // The support service has put the new build in place already (Program
  // Files): restart as soon as no session runs, also with the window in front,
  // as the person was told it would ("restarts by itself in a moment")
  if TUpdater(FUpdater).HandedToService then
  begin
    if (FClient = nil) or (FClient.State in [rsPunching, rsConnected]) or
      (FSession <> nil) or ((FLinks <> nil) and (FLinks.Count > 0)) or
      (FReconnectID <> '') or (Application.ModalLevel > 0) then
      Exit;
  end
  else if not IdleForUpdate then
    Exit;
  Params := RestartParams;
  if TUpdater(FUpdater).Install(Params) then
  begin
    FReallyExit := True;
    Close;
  end;
end;

function TForm2.RestartParams: string;
begin
  // The new Reach Out starts the way this one is now
  Result := '';
  if FTrayMode then
    Result := '/tray';
  if FTrayMode and Visible then
    Result := Result + ' /show';
  if Visible and (WindowState = wsMinimized) then
    Result := Result + ' /min';
end;

procedure TForm2.InstallUpdateNow;
begin
  // Settings > Updates > Install now: close, install and start again right
  // away, unless a session is running
  ClientLog(nil, 'Update: Install now clicked');
  if FUpdater = nil then
    Exit;
  if not TUpdater(FUpdater).Ready and (TUpdater(FUpdater).ReadyBuild = 0) then
  begin
    ClientLog(nil, 'Update: nothing ready to install: ' + TUpdater(FUpdater).StatusText);
    ReachMessageDlg('There is no checked new version to install yet.' + sLineBreak +
      sLineBreak + TUpdater(FUpdater).StatusText, mtInformation, [mbOK], 0);
    Exit;
  end;
  if ((FClient <> nil) and (FClient.State in [rsPunching, rsConnected])) or
    (FSession <> nil) or ((FLinks <> nil) and (FLinks.Count > 0)) then
  begin
    ReachMessageDlg('End the help session first; then click Install now again (or let ' +
      'Reach Out install it by itself afterwards).', mtInformation, [mbOK], 0);
    Exit;
  end;
  // In Program Files the support service puts it in place (no Windows
  // prompt); administrator rights only without it
  case TUpdater(FUpdater).InstallNow(RestartParams) of
    inRestart:
      begin
        FReallyExit := True;
        Close;
      end;
    inService:
      // UpdateTick restarts on the new build once the service has put it in
      // place, as with the automatic route
      ReachMessageDlg(Format('The Reach Out service is installing build %d now. ' +
        'Reach Out closes and starts again on the new version by itself in a ' +
        'minute.', [TUpdater(FUpdater).ReadyBuild]), mtInformation, [mbOK], 0);
  else
    ReachMessageDlg('The new version could not be installed:' + sLineBreak +
      sLineBreak + TUpdater(FUpdater).LastError + sLineBreak + sLineBreak +
      'Reach.log has the details.', mtWarning, [mbOK], 0);
  end;
end;

procedure TForm2.SaveSetting(const AName, AValue: string);
var
  Ini: TIniFile;
begin
  try
    Ini := TIniFile.Create(FUserIni);
    try
      Ini.WriteString('Relay', AName, AValue);
    finally
      Ini.Free;
    end;
  except
    on E: Exception do
      ClientLog(nil, 'Could not save ' + AName + ' in ' + FUserIni + ': ' + E.Message);
  end;
end;

{ Look }

procedure TForm2.SetStatus(AColor: TColor; const AText: string);
begin
  FStatusText := AText;
  FStatusPill.DotColor := AColor;
  FStatusPill.Caption := AText;
  FStatusPill.Hint := AText;
  HeaderResize(nil);  // the pill fits its text
end;

procedure TForm2.SetSession(AColor: TColor; const ATitle, ADetail, ACheck: string);
var
  Text, Hint: string;
begin
  FSessColor := AColor;
  FSessTitle := ATitle;
  FSessDetail := ADetail;
  FSessCheck := ACheck;
  // The status bar's middle: the session and, while connected, the check
  // number; the detail in full in its hint
  Text := ATitle;
  Hint := ADetail;
  if (ACheck <> '') and (ACheck <> '--- ---') then
  begin
    Text := Text + '  |  Check number ' + ACheck;
    Hint := Hint + ' Both PCs must show the same check number.';
  end;
  FStatusBar.SetMiddle(Text, Trim(Hint), AColor);
  LayoutSession;
end;

procedure TForm2.PaintButton(AButton: TUiButton);
begin
  // Connect turns red while it ends a session
  if AButton = BtnConnect then
  begin
    if BtnConnect.Caption = 'Disconnect' then
    begin
      BtnConnect.Kind := ubDanger;
      BtnConnect.Glyph := icoClose;
    end
    else
    begin
      BtnConnect.Kind := ubPrimary;
      BtnConnect.Glyph := icoConnect;
    end;
  end;
  AButton.Invalidate;
end;

procedure TForm2.SetButton(AButton: TUiButton; AEnabled: Boolean);
begin
  AButton.Enabled := AEnabled;
  PaintButton(AButton);
end;

procedure TForm2.BtnToolsClick(Sender: TObject);
begin
  if FSession <> nil then
    FSession.ShowTools;
end;

procedure TForm2.BtnHistoryClick(Sender: TObject);
begin
  // Who was helped, when, how long, files and chats (Sessions.csv)
  ShowSessionHistory(FUserIni);
end;

procedure TForm2.SessionHelperInfo(Sender: TObject);
begin
  // Being helped: the helper's name and picture from their profile
  if FSession = nil then
    Exit;
  if FSession.HelperName <> '' then
  begin
    LblHostState.Caption := FSession.HelperName + ' is helping this PC.';
    SetSession(FSessColor, FSessTitle, FSession.HelperName + ' is helping this PC. ' +
      'Direct link, AES-256 encrypted.', FSessCheck);
  end;
  if FSession.HelperPicture <> nil then
  begin
    ImgHelper.Picture.Assign(FSession.HelperPicture);
    ImgHelper.Visible := True;
    LayoutSession;
  end;
end;

procedure TForm2.MenuExitClick(Sender: TObject);
var
  Busy, StopService: Boolean;
  Msg, Away: string;
  Answer: Integer;
begin
  // File > Exit (and Exit in the tray icon's menu): really quit, not hide to
  // the tray. In service mode the support service starts Reach Out again
  // within 15 s, so then the service is stopped too (Windows asks for
  // administrator rights). Opening Reach Out starts it again
  // (StartServiceIfStopped); so does a Windows restart.
  Busy := ((FClient <> nil) and (FClient.State in [rsPunching, rsConnected])) or
    (FSession <> nil) or ((FLinks <> nil) and (FLinks.Count > 0));
  Away := '';
  if ServiceModeOn or FUnattended then
    Away := sLineBreak + sLineBreak + 'This PC is set up to stay reachable ' +
      IfThen(ServiceModeOn, '(service mode)', '(unattended access)') +
      '. After this, helpers cannot reach it until Reach Out is opened again.';
  if Busy then
    Away := Away + sLineBreak + sLineBreak + 'The help session that runs now ends.';
  StopService := False;
  if ReachServiceRunning then
  begin
    if ServiceModeOn then
    begin
      Msg := 'Quit Reach Out?' + sLineBreak + sLineBreak + 'The Reach Support ' +
        'Agent service keeps Reach Out running here, so it is stopped too. ' +
        'Windows asks for administrator rights.' + Away;
      if ReachMessageDlg(Msg, mtConfirmation, [mbYes, mbCancel], 0, mbCancel) <> mrYes then
        Exit;
      StopService := True;
    end
    else
    begin
      Msg := 'Quit Reach Out?' + sLineBreak + sLineBreak + 'Also stop the ' +
        'Reach Support Agent service (Windows asks for administrator rights)?' +
        sLineBreak + sLineBreak + 'Yes: quit and stop the service' + sLineBreak +
        'No: only quit Reach Out' + Away;
      Answer := ReachMessageDlg(Msg, mtConfirmation, [mbYes, mbNo, mbCancel], 0,
        mbNo);
      if Answer = mrCancel then
        Exit;
      StopService := Answer = mrYes;
    end;
  end
  else if Busy or (Away <> '') then
  begin
    if ReachMessageDlg('Quit Reach Out?' + Away, mtConfirmation, [mbYes, mbCancel],
      0, mbCancel) <> mrYes then
      Exit;
  end;
  if StopService then
  begin
    ClientLog(nil, 'File > Exit: stopping the support service');
    if not StopServiceElevated then
    begin
      ClientLog(nil, 'File > Exit: the support service was not stopped');
      if ServiceModeOn then
      begin
        ReachMessageDlg('The Reach Support Agent service was not stopped, so it ' +
          'would start Reach Out again in a moment. Reach Out keeps running.',
          mtWarning, [mbOK], 0);
        Exit;
      end;
      if ReachMessageDlg('The Reach Support Agent service was not stopped. Quit ' +
        'Reach Out anyway?', mtWarning, [mbYes, mbNo], 0) <> mrYes then
        Exit;
    end;
  end;
  ClientLog(nil, 'File > Exit: quitting');
  FReallyExit := True;
  Close;
end;

function TForm2.StopServiceElevated: Boolean;
var
  Info: TShellExecuteInfo;
  Code: DWORD;
begin
  // "Reach.exe /servicestop" as administrator (ReachServiceHost); True when
  // the service has stopped. Cancelled UAC prompt: False.
  FillChar(Info, SizeOf(Info), 0);
  Info.cbSize := SizeOf(Info);
  Info.fMask := SEE_MASK_NOCLOSEPROCESS;
  Info.Wnd := Handle;
  Info.lpVerb := 'runas';
  Info.lpFile := PChar(ParamStr(0));
  Info.lpParameters := '/servicestop';
  Info.nShow := SW_HIDE;
  Result := ShellExecuteEx(@Info) and (Info.hProcess <> 0);
  if not Result then
    Exit;
  Screen.Cursor := crHourGlass;
  try
    WaitForSingleObject(Info.hProcess, 20000);
    Code := 1;
    GetExitCodeProcess(Info.hProcess, Code);
    Result := (Code = 0) and not ReachServiceRunning;
  finally
    Screen.Cursor := crDefault;
    CloseHandle(Info.hProcess);
  end;
end;

procedure TForm2.StartServiceIfStopped;
var
  Denied: Boolean;
begin
  // Opening Reach Out starts the support service again when it is installed,
  // set to start with Windows and stopped (File > Exit). Not for the copy the
  // service itself starts (service mode): the service runs then.
  if FindCmdLineSwitch('servicemode', True) or not ReachServiceStoppedButWanted then
    Exit;
  if StartReachServiceAsUser(Denied) then
  begin
    ClientLog(nil, 'Support service was stopped; started it again');
    Exit;
  end;
  // An older install does not let users start the service yet: ask Windows
  // once for administrator rights (also fixes those rights). Not at the
  // Windows sign-in (/tray): Windows starts the service by itself there.
  if Denied and not FindCmdLineSwitch('tray', True) then
  begin
    ClientLog(nil, 'Support service was stopped; starting it as administrator');
    ShellExecute(0, 'runas', PChar(ParamStr(0)), '/servicestart', nil, SW_HIDE);
  end
  else
    ClientLog(nil, 'Support service was stopped and could not be started: ' +
      SysErrorMessage(GetLastError));
end;

procedure TForm2.SaveLicenseSetting(const AName, AValue: string);
var
  Ini: TIniFile;
begin
  Ini := TIniFile.Create(FUserIni);
  try
    // The key itself is stored encrypted, never as readable text
    if SameText(AName, 'Key') or SameText(AName, 'PreviousKey') then
      WriteLicenseValue(Ini, AName, AValue)
    else
      Ini.WriteString('License', AName, AValue);
  finally
    Ini.Free;
  end;
end;

function TForm2.ReadLicense(const AName: string): string;
var
  Ini: TIniFile;
begin
  Ini := TIniFile.Create(FUserIni);
  try
    Result := ReadLicenseValue(Ini, AName);
  finally
    Ini.Free;
  end;
end;

procedure TForm2.ApplyLicenseKey(const AKey: string);
var
  Old: string;
begin
  // A new key from the server (registration): keep the accepted key it
  // replaces, so ClientLicense can put it back if the new one is refused
  Old := ReadLicense('Key');
  if (Old <> '') and not SameText(Old, ReachFreeLicenseKey) and
    not SameText(Old, AKey) and (FClient <> nil) and FClient.Licensed and
    SameText(FClient.LicenseKey, Old) then
    SaveLicenseSetting('PreviousKey', Old)
  else
    SaveLicenseSetting('PreviousKey', '');
  SaveLicenseSetting('Key', AKey);
  FStatusBar.SetLeft('Applying license...', 'The server is checking the license key',
    clrAmber);
  FClient.SetLicense(AKey);
end;

procedure TForm2.StartRegistration;
var
  R: TRegistration;
  Ini: TIniFile;
begin
  // Fill in what Settings > Profile already knows
  Ini := TIniFile.Create(FUserIni);
  try
    R := Default(TRegistration);
    R.Seats := 1;
    R.Term := 1;
    R.Prices := FPrices;
    R.Name := Ini.ReadString('Profile', 'Name', '');
    R.CompanyName := Ini.ReadString('Profile', 'Company', '');
    R.Email := Ini.ReadString('Profile', 'Email', '');
    R.Phone := Ini.ReadString('Profile', 'Phone', '');
  finally
    Ini.Free;
  end;
  if not AskRegistration(R) then
    Exit;
  FRegSummary := OrderSummary(R);
  FRegEmail := R.Email;
  if (FClient = nil) or not FClient.SendBookCommand(RegisterCommand(R,
    MachineFingerprint)) then
    ReachMessageDlg('Reach Out is not connected to the server right now. Try again ' +
      'in a moment.', mtWarning, [mbOK], 0);
end;

procedure TForm2.Tell(const AMsg: string; AType: TMsgDlgType);
var
  Msg: string;
  Kind: TMsgDlgType;
begin
  // Not from inside a network event: show the box once that has finished
  Msg := AMsg;
  Kind := AType;
  TThread.ForceQueue(nil,
    procedure
    begin
      ReachMessageDlg(Msg, Kind, [mbOK], 0);
    end);
end;

procedure TForm2.ClientRegister(Sender: TObject; const AText: string);
var
  P: TArray<string>;
  Text: string;
begin
  // Answers to Help > Request a feature are handled by ReachFeedback
  if HandleFeedbackReply(AText) then
    Exit;
  // Session reports (Corporate): the server asks, or answers a report
  if HandleSessionReportMessage(AText) then
    Exit;
  P := AText.Split([' ']);
  if Length(P) < 2 then
    Exit;
  if P[0] = 'PRICES' then
  begin
    FPrices := Trim(Copy(AText, 8, MaxInt));  // currency and 8 prices
    Exit;
  end;
  if (P[0] = 'REGISTER') and (P[1] = 'KEY') and (Length(P) >= 3) then
  begin
    ApplyLicenseKey(P[2]);
    ClientLog(nil, 'Free license registered');
    Tell('Thank you for registering. Your free license is active now.',
      mtInformation);
  end
  else if (P[0] = 'REGISTER') and (P[1] = 'PENDING') and (Length(P) >= 3) then
  begin
    FRegRequest := P[2];
    FRegTicks := 0;
    SaveLicenseSetting('Request', FRegRequest);
    SaveLicenseSetting('RequestSummary', FRegSummary);
    ClientLog(nil, 'License ordered: ' + FRegSummary);
    ShowLicenseState;  // the status bar mentions the order
    if FRegSummary.Contains('Reach Out Relay server') then  // a Corporate server order
      Tell('Thank you, your order has been sent:' + sLineBreak + sLineBreak +
        FRegSummary + sLineBreak + sLineBreak + 'What happens next:' + sLineBreak +
        '1. You receive an invoice by e-mail at ' + FRegEmail + '.' + sLineBreak +
        '2. Once it is paid, you get your server license by e-mail, with how to ' +
        'install and set up your server.' + sLineBreak + '3. Enter the license in ' +
        'the Manager of your server (Settings tab).', mtInformation)
    else
      Tell('Thank you, your order has been sent:' + sLineBreak + sLineBreak +
        FRegSummary + sLineBreak + sLineBreak + 'What happens next:' + sLineBreak +
        '1. You receive an invoice by e-mail at ' + FRegEmail + '.' + sLineBreak +
        '2. Once it is paid, your license is approved.' + sLineBreak +
        '3. You get the license key by e-mail, and Reach Out switches to it by ' +
        'itself.' + sLineBreak + sLineBreak + 'Until then you keep using the free ' +
        'license. Help > License shows the state of your order.',
        mtInformation);
  end
  else if (P[0] = 'REGSTATUS') and (P[1] = 'SERVER') then
  begin
    // A server order was approved: the server license went out by e-mail; it
    // is entered on the server, not here
    FRegRequest := '';
    SaveLicenseSetting('Request', '');
    SaveLicenseSetting('RequestSummary', '');
    ClientLog(nil, 'Server order approved; the server license was e-mailed');
    ShowNotice('Your server order was approved. The server license is in your ' +
      'e-mail: enter it in the Manager of your Reach Out Relay server.', clrGreen);
    ShowLicenseState;
  end
  else if (P[0] = 'REGSTATUS') and (P[1] = 'KEY') and (Length(P) >= 3) then
  begin
    FRegRequest := '';
    SaveLicenseSetting('Request', '');
    SaveLicenseSetting('RequestSummary', '');
    ApplyLicenseKey(P[2]);
    ClientLog(nil, 'License request approved');
    ShowNotice('Your license was approved and is active now.', clrGreen);
  end
  else if (P[0] = 'REGSTATUS') and ((P[1] = 'DENIED') or (P[1] = 'UNKNOWN')) then
  begin
    FRegRequest := '';
    SaveLicenseSetting('Request', '');
    if P[1] = 'DENIED' then
      ShowHelperNotice('Your license request was not approved.');
    ShowLicenseState;
  end
  else if (P[0] = 'LICENSE') and (P[1] = 'RENEW') and (Length(P) >= 3) then
  begin
    // The server replaced our key (renewal, more PCs, an upgrade): use the new one
    ApplyLicenseKey(P[2]);
    ClientLog(nil, 'License renewed or changed by the server');
    ShowNotice('Your license was renewed or changed; Reach Out now uses the ' +
      'new key.', clrGreen);
  end
  else if (P[0] = 'PUSHKEY') and (Length(P) >= 2) then
  begin
    // The server owner pushed a license to this PC: apply it straight away
    if SameText(P[1], ReachFreeLicenseKey) then
    begin
      SaveLicenseSetting('Key', '');
      SaveLicenseSetting('PreviousKey', '');
      FClient.SetLicense('');
      ClientLog(nil, 'Server set this PC to the free license');
      Tell('This PC was set to the free license by the server.', mtInformation);
    end
    else
    begin
      ApplyLicenseKey(P[1]);
      ClientLog(nil, 'Server pushed a license to this PC');
      Tell('A license was activated on this PC by the server. Options and features ' +
        'update right away.', mtInformation);
    end;
  end
  else if P[0] = 'ERR' then
  begin
    if P[1] = 'REGISTER_RATE' then
      Tell('Too many requests; please try again in a minute.', mtWarning)
    else if P[1] = 'REGISTER_HOME_MAIL' then
      Tell('A home license needs your personal e-mail address (Gmail, Outlook.com, ' +
        'Hotmail, Live, Yahoo, iCloud or your internet provider). For your work ' +
        'address, register again and choose Business.', mtWarning)
    else if P[1] = 'REGISTER_BUSINESS_MAIL' then
      Tell('A business license needs your company e-mail address ' +
        '(name@yourcompany.com), not a personal one like Gmail or Hotmail.', mtWarning)
    else if P[1] = 'REGISTER_PERSON_EXISTS' then
    begin
      if Length(P) >= 3 then
        Text := ' (' + P[2] + ')'
      else
        Text := '';
      Tell('There is already a home license for this e-mail address or this PC' +
        Text + '. Each person has one home license.' + sLineBreak + sLineBreak +
        'We have e-mailed that license key again to the address it was registered ' +
        'with. Paste it under Help > License (Change license).', mtInformation);
    end
    else if P[1] = 'REGISTER_PENDING_EXISTS' then
      Tell('You already have an order that is waiting. Your license comes by itself ' +
        'as soon as it is approved.', mtInformation)
    else if P[1] = 'REGISTER_DOMAIN_EXISTS' then
    begin
      if Length(P) >= 3 then
        Text := P[2]
      else
        Text := 'your company';
      Tell('Your company (' + Text + ') already has a business license; there is ' +
        'one per company.' + sLineBreak + sLineBreak + 'Ask the colleague who ' +
        'ordered it for the key, and paste it under Help > License. For more PCs ' +
        'or a renewal, contact the supplier of Reach Out.', mtInformation);
    end
    else if P[1] = 'REGISTER_NO_PAID' then
      Tell('This Reach Out server only offers the free license.', mtInformation)
    else if P[1] = 'REGISTER_NO_SERVER' then
      Tell('Your own server can only be ordered from the supplier of Reach Out, not ' +
        'through this Reach Out server.', mtInformation)
    else if P[1] = 'REGISTER_FIELDS' then
      Tell('Please fill in your name and a valid e-mail address (and the company ' +
        'name for a business license).', mtWarning)
    else
      Tell('The server could not take the registration (' + P[1] + ').', mtWarning);
  end;
end;

{ Day / night }

procedure TForm2.ThemeSwitchChange(Sender: TObject);
var
  Ini: TIniFile;
begin
  // Sun: day, Auto: follow Windows, Moon: night; saved as [UI] Theme 1, 0, 2
  case FThemeSwitch.ItemIndex of
    0: FThemeMode := 1;
    2: FThemeMode := 2;
  else
    FThemeMode := 0;
  end;
  try
    Ini := TIniFile.Create(FUserIni);
    try
      Ini.WriteInteger('UI', 'Theme', FThemeMode);
    finally
      Ini.Free;
    end;
  except
    on E: Exception do
      ClientLog(nil, 'Could not save the day / night choice: ' + E.Message);
  end;
  // A new style rebuilds every window: not while this click is being handled
  Defer(daTheme);
end;

procedure TForm2.ShowThemeBubble;
var
  R: TRect;
  Text: string;
begin
  // A short note under the switch, so "Auto" is clear
  if (FBubble = nil) or (FThemeSwitch = nil) or (FThemeSwitch.ItemIndex < 0) then
    Exit;
  case FThemeMode of
    1: Text := 'Day: always the light look';
    2: Text := 'Night: always the dark look';
  else
    if FDark then
      Text := 'Auto: follows Windows (dark now)'
    else
      Text := 'Auto: follows Windows (light now)';
  end;
  R := FThemeSwitch.SegmentRect(FThemeSwitch.ItemIndex);
  R.Offset(FThemeSwitch.Left, FThemeSwitch.Top);
  FBubble.Popup(Text, R, 3500);
end;

procedure TForm2.ApplyTheme;
begin
  FDark := WantDark(FThemeMode);
  // Windows10 or Windows10 Dark style, and every window's own colours,
  // this one's too (ReachTheme)
  SetDarkStyle(FDark);
  // The frame follows: Mica and a dark or light title bar (ReachChrome)
  if FChrome <> nil then
    FChrome.Apply;
  if FThemeSwitch <> nil then
    FThemeSwitch.ItemIndex := ThemeIndex(FThemeMode);
  // Colours ThemeForm does not know about: the ID in the accent colour, and
  // the line under Deliver help (a notice keeps its own colour)
  if LblIDNumber <> nil then
    LblIDNumber.Font.Color := UiAccentInk;
  if LblDeliverHint <> nil then
    LblDeliverHint.Font.Color := ThemeInk(FHintInk);
  ShowLicenseState;
  // Reach's own controls pick their colours while painting: repaint them all
  UiRefresh(Self);
  if HandleAllocated then
    RedrawWindow(Handle, nil, 0, RDW_INVALIDATE or RDW_ERASE or RDW_ALLCHILDREN or
      RDW_FRAME);
end;

procedure TForm2.SessionAllowed(Sender: TObject);
begin
  // Being helped and allowed: minimize, so the helper sees the real desktop
  // (when started in the tray the window is hidden already). Remembered, so
  // the window comes back when the session ends, unless someone restored it.
  if Visible and not (HandleAllocated and IsIconic(Handle)) then
  begin
    Application.Minimize;
    FMinimizedBySession := True;
  end;
end;

procedure TForm2.TrayOpen(Sender: TObject);
begin
  Show;
  if WindowState = wsMinimized then
    WindowState := wsNormal;
  Application.Restore;
  Application.BringToFront;
end;

procedure TForm2.TrayExit(Sender: TObject);
begin
  // Same as File > Exit (asks about the service and service mode first)
  if not Visible then
    TrayOpen(nil);
  MenuExitClick(Sender);
end;

procedure TForm2.FormCloseQueryTray(Sender: TObject; var CanClose: Boolean);
begin
  // Started with Windows: closing the window keeps Reach Out running in the
  // tray, so the helper can still connect. Exit in the menus really quits.
  if FTrayMode and not FReallyExit then
  begin
    CanClose := False;
    Hide;
  end;
end;

const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  RunValue = 'ReachOut';

function TForm2.StartsWithWindows: Boolean;
var
  Reg: TRegistry;
begin
  Reg := TRegistry.Create(KEY_READ);
  try
    Reg.RootKey := HKEY_CURRENT_USER;
    Result := Reg.OpenKeyReadOnly(RunKey) and Reg.ValueExists(RunValue);
  finally
    Reg.Free;
  end;
end;

procedure TForm2.SetStartWithWindows(AOn: Boolean);
var
  Reg: TRegistry;
begin
  Reg := TRegistry.Create;
  try
    Reg.RootKey := HKEY_CURRENT_USER;
    if Reg.OpenKey(RunKey, True) then
      if AOn then
        Reg.WriteString(RunValue, '"' + ParamStr(0) + '" /tray')
      else if Reg.ValueExists(RunValue) then
        Reg.DeleteValue(RunValue);
  finally
    Reg.Free;
  end;
end;

procedure TForm2.MenuSettingsClick(Sender: TObject);
begin
  OpenSettings('');
end;

procedure TForm2.MenuLicenseClick(Sender: TObject);
begin
  OpenSettings('License');
end;

procedure TForm2.MenuDiagClick(Sender: TObject);
var
  S: TDiagSetup;
  Ini: TIniFile;
begin
  // Help > Test the connection: where does a connection stop? (ReachDiag)
  S := Default(TDiagSetup);
  S.Host := FRelayHost;
  S.UdpPort := FRelayPort;
  S.TcpPorts := ParsePortList(GRelayTcpPorts);
  S.KeyHex := FRelayKeyHex;
  S.Build := FBuild;
  S.UpdateUrl := 'https://arnoldit.nl/downloads/reach/update.txt';
  try
    Ini := TIniFile.Create(FUserIni);
    try
      S.UpdateUrl := Ini.ReadString('Update', 'Url', S.UpdateUrl);
      // The pinned key may have been saved after the start (first use)
      S.KeyHex := Ini.ReadString('Relay', 'Key', S.KeyHex);
    finally
      Ini.Free;
    end;
  except
    // the defaults then
  end;
  if FClient = nil then
    S.State := 'Not connected to the server.'
  else
  begin
    if FClient.RelaySecure then
      S.State := Format('Connected to the server %s (%s) over %s; this PC''s ID %s; ' +
        '%s license.', [FRelayHost, FClient.RelayIP, FClient.Transport,
        FormatReachID(FClient.MyID), FClient.LicenseTier])
    else if FClient.RelayBlocked then
      S.State := 'NOT connected: the server showed another key than the trusted one.'
    else
      S.State := Format('NOT connected to the server %s yet (trying %s).',
        [FRelayHost, FClient.Transport]);
    if FClient.State = rsConnected then
    begin
      if FClient.ViaRelay then
        S.State := S.State + ' In a session, through the server.'
      else
        S.State := S.State + ' In a session, directly with ' + FClient.PeerAddress + '.';
    end;
  end;
  ShowConnectionTest(Self, S);
end;

procedure TForm2.MenuUpdatesClick(Sender: TObject);
begin
  // Settings > Updates, and look for a new version straight away
  if FUpdater <> nil then
  begin
    TUpdater(FUpdater).InstallAllowed := (FClient <> nil) and FClient.Licensed and
      (FClient.LicenseLevel > 0);
    TUpdater(FUpdater).CheckNow;
  end;
  OpenSettings('Updates');
end;

procedure TForm2.MenuAboutClick(Sender: TObject);
var
  Server, ID: string;
begin
  if (FClient <> nil) and FClient.RelaySecure then
    Server := FRelayHost + ' (connected)'
  else
    Server := FRelayHost + ' (not connected)';
  if (FClient <> nil) and (FClient.MyID <> '') then
    ID := FormatReachID(FClient.MyID)
  else
    ID := 'none yet';
  ShowAbout(LblTitle.Caption, FBuild, ['This PC''s ID', ID, 'License',
    LicenseSummary, 'Server', Server]);
end;

procedure TForm2.MenuFeedbackClick(Sender: TObject);
begin
  // Help > Request a feature: an anonymous idea, problem or compliment, sent
  // through the server's e-mail to the supplier (ReachFeedback)
  AskFeedback(Self, FClient, FBuild);
end;

procedure TForm2.MenuSyncClick(Sender: TObject);
begin
  OpenSyncDialog;
end;

procedure TForm2.OpenSettings(const APage: string);
var
  S: TReachSettings;
  Ini, Defaults: TIniFile;
  OldHost, OldKey, OldPicture, Dest: string;
  OldPort: Integer;
  WasActive, Saved: Boolean;
  Buf: array[0..MAX_COMPUTERNAME_LENGTH] of Char;
  Size: DWORD;
begin
  // Fill the Settings window from Reach.ini and the live connection
  Ini := TIniFile.Create(FUserIni);
  Defaults := TIniFile.Create(ChangeFileExt(Application.ExeName, '.ini'));
  try
    S.EdgeSwitch := GEdgeSwitch;
    S.HideWallpaper := GHideWallpaper;
    S.StartWithWindows := StartsWithWindows;
    S.ServiceMode := ServiceModeOn;
    S.ServiceInstalled := ReachServiceRunning;
    S.RecordFolder := GRecordFolder;
    if S.RecordFolder = '' then
      S.RecordFolder := IncludeTrailingPathDelimiter(
        GetEnvironmentVariable('USERPROFILE')) + 'Videos\Reach Out';
    S.Unattended := FUnattended;
    S.AutoElevate := Ini.ReadInteger('Admin', 'AutoElevate',
      Defaults.ReadInteger('Admin', 'AutoElevate', 0)) <> 0;
    S.RelayHost := Trim(Ini.ReadString('Relay', 'Host',
      Defaults.ReadString('Relay', 'Host', '')));
    if (S.RelayHost = '') and (Trim(EmbeddedConfig.ReadString('Relay', 'Host', '')) <> '') then
    begin
      // Made for a customer's own server: its built-in server
      S.RelayHost := Trim(EmbeddedConfig.ReadString('Relay', 'Host', ''));
      S.RelayPort := EmbeddedConfig.ReadInteger('Relay', 'Port', DefaultRelayPort);
    end
    else
    begin
      if (S.RelayHost = '') and LocalRelayInstalled then
        S.RelayHost := LocalRelayHost;
      S.RelayPort := Ini.ReadInteger('Relay', 'Port',
        Defaults.ReadInteger('Relay', 'Port', DefaultRelayPort));
    end;
    // The server Reach Out gets its ID from, and how the link to it is
    S.RelayStatus := FServerText + ' - ' + FServerResult;
    if FServerResult = '' then
      S.RelayStatus := FServerText + ' - ' + FStatusText;
    S.RdpKeepDrawing := RdpKeepsDrawing;
    if (FClient <> nil) and FClient.RelaySecure then
      S.RelayStatus := S.RelayStatus + '. Server key ' + FClient.RelayFingerprint;
    S.StartPage := APage;
    S.LicenseKey := ReadLicenseValue(Ini, 'Key');
    // Is it a key of its own, and what did the server say about it?
    S.LicenseTier := '';
    if (Trim(S.LicenseKey) = '') or SameText(Trim(S.LicenseKey), ReachFreeLicenseKey) then
      S.LicenseState := licFree
    else if (FClient = nil) or not FClient.Licensed then
      S.LicenseState := licUnchecked
    else if SameText(FClient.LicenseKey, Trim(S.LicenseKey)) then
    begin
      S.LicenseState := licActive;
      S.LicenseTier := FClient.LicenseTier;
    end
    else
      S.LicenseState := licRefused;  // the client fell back to the free license
    S.OnRegister := StartRegistration;
    S.LicenseInfo := LicenseSummary + '.';
    if FRegRequest <> '' then
      S.LicenseInfo := S.LicenseInfo + ' Ordered, waiting for payment: ' +
        FRegSummary + '. The key comes by itself once it is paid.';
    S.ProfileName := Ini.ReadString('Profile', 'Name',
      GetEnvironmentVariable('USERNAME'));
    S.Company := Ini.ReadString('Profile', 'Company', '');
    S.Email := Ini.ReadString('Profile', 'Email', '');
    S.Phone := Ini.ReadString('Profile', 'Phone', '');
    S.PicturePath := Ini.ReadString('Profile', 'Picture', '');
  finally
    Defaults.Free;
    Ini.Free;
  end;
  Size := Length(Buf);
  if GetComputerName(@Buf[0], Size) then
    S.ComputerName := Buf;
  S.WindowsUser := GetEnvironmentVariable('USERNAME');
  if FClient <> nil then
    S.ReachID := FormatReachID(FClient.MyID);
  OldHost := S.RelayHost;
  OldPort := S.RelayPort;
  OldKey := S.LicenseKey;
  WasActive := S.LicenseState = licActive;
  OldPicture := S.PicturePath;
  // Settings > Updates: the update state, check now, install now
  S.UpdateStatus :=
    function: string
    begin
      if FUpdater <> nil then
        Result := TUpdater(FUpdater).StatusText
      else
        Result := 'Updates are not available.';
    end;
  S.UpdateReady :=
    function: Boolean
    begin
      Result := (FUpdater <> nil) and TUpdater(FUpdater).Ready;
    end;
  S.OnCheckUpdate :=
    procedure
    begin
      if FUpdater = nil then
        Exit;
      TUpdater(FUpdater).InstallAllowed := (FClient <> nil) and FClient.Licensed and
        (FClient.LicenseLevel > 0);
      TUpdater(FUpdater).CheckNow;
    end;
  S.OnInstallUpdate :=
    procedure
    begin
      FInstallAfterSettings := True;
    end;

  Saved := EditSettings(S);
  if FInstallAfterSettings then
  begin
    // "Install now" in Settings > Updates
    FInstallAfterSettings := False;
    InstallUpdateNow;
    Exit;
  end;
  if not Saved then
    Exit;

  // General
  GEdgeSwitch := S.EdgeSwitch;
  GHideWallpaper := S.HideWallpaper;
  // Network: Remote Desktop on this PC (a Windows setting, not Reach.ini)
  if S.RdpKeepDrawing <> RdpKeepsDrawing then
    SetRdpKeepsDrawing(S.RdpKeepDrawing);
  GRecordFolder := S.RecordFolder;
  // Start with Windows needs a fixed ID and no Allow question (nobody may be
  // at the PC)
  if S.StartWithWindows and not ChkKeepID.Checked then
    ChkKeepID.Checked := True;  // its click handler asks the server to keep it
  SetStartWithWindows(S.StartWithWindows);
  // Service mode: a machine setting, changed by an elevated copy of Reach.exe
  // (Windows asks for permission); it needs a fixed ID, like Start with Windows
  if S.ServiceMode <> ServiceModeOn then
  begin
    if SetServiceModeElevated(S.ServiceMode) then
    begin
      if S.ServiceMode and not ChkKeepID.Checked then
        ChkKeepID.Checked := True;
      ShowNotice(IfThen(S.ServiceMode, 'Reach Out now runs as a service: it ' +
        'starts by itself for whoever signs in to this PC.', 'Reach Out no longer ' +
        'runs as a service.'), clrGreen);
    end
    else
      Tell('Service mode was not changed (Windows did not give administrator ' +
        'permission).', mtWarning);
  end;
  if ChkUnattended.Checked <> S.Unattended then
    ChkUnattended.Checked := S.Unattended;  // its click handler saves it
  // Profile picture: keep our own copy, so moving the original does not lose it
  if (S.PicturePath <> OldPicture) and (S.PicturePath <> '') then
  begin
    Dest := ExtractFilePath(FUserIni) + 'profile' +
      LowerCase(ExtractFileExt(S.PicturePath));
    if not SameText(ExpandFileName(S.PicturePath), ExpandFileName(Dest)) then
      CopyFile(PChar(S.PicturePath), PChar(Dest), False);
    S.PicturePath := Dest;
  end;
  Ini := TIniFile.Create(FUserIni);
  try
    Ini.WriteInteger('Session', 'EdgeSwitch', Ord(S.EdgeSwitch));
    Ini.WriteInteger('Session', 'HideWallpaper', Ord(S.HideWallpaper));
    Ini.WriteString('Session', 'RecordFolder', S.RecordFolder);
    Ini.WriteInteger('Admin', 'AutoElevate', Ord(S.AutoElevate));
    Ini.WriteString('Profile', 'Name', S.ProfileName);
    Ini.WriteString('Profile', 'Company', S.Company);
    Ini.WriteString('Profile', 'Email', S.Email);
    Ini.WriteString('Profile', 'Phone', S.Phone);
    Ini.WriteString('Profile', 'Picture', S.PicturePath);
    if S.LicenseKey <> OldKey then
    begin
      WriteLicenseValue(Ini, 'Key', S.LicenseKey);  // encrypted
      // Keep an accepted key of its own: if the server refuses the new key,
      // ClientLicense puts this one back
      if WasActive then
        WriteLicenseValue(Ini, 'PreviousKey', OldKey)
      else
        WriteLicenseValue(Ini, 'PreviousKey', '');
    end;
    if (S.RelayHost <> OldHost) or (S.RelayPort <> OldPort) then
    begin
      Ini.WriteString('Relay', 'Host', S.RelayHost);
      Ini.WriteInteger('Relay', 'Port', S.RelayPort);
      // Another server has another key: learn it on the first connection (an
      // empty entry here also overrides a key from the installer's Reach.ini)
      if not SameText(S.RelayHost, OldHost) then
        Ini.WriteString('Relay', 'Key', '');
    end;
  finally
    Ini.Free;
  end;
  // License: the server checks it now
  if (S.LicenseKey <> OldKey) and (FClient <> nil) then
  begin
    FStatusBar.SetLeft('Applying license...', 'The server is checking the license key',
      clrAmber);
    FClient.SetLicense(S.LicenseKey);
  end;
  // Network: only takes effect with a fresh start
  if (S.RelayHost <> OldHost) or (S.RelayPort <> OldPort) then
    if ReachMessageDlg('Reach Out connects to the new server after a restart. ' +
      'Restart now?', mtConfirmation, [mbYes, mbNo], 0) = mrYes then
    begin
      ShellExecute(0, 'open', PChar(Application.ExeName), nil, nil, SW_SHOWNORMAL);
      Close;
    end;
end;

{ Saved PCs and sync }

procedure TForm2.SaveBookSetting(const AName, AValue: string);
var
  Ini: TIniFile;
begin
  try
    Ini := TIniFile.Create(FUserIni);
    try
      Ini.WriteString('Book', AName, AValue);
    finally
      Ini.Free;
    end;
  except
    on E: Exception do
      ClientLog(nil, 'Could not save the sync setting ' + AName + ': ' + E.Message);
  end;
end;

procedure TForm2.SaveBookState;
var
  Book: TBookSync;
begin
  // Whoever changed it (the sync window, a pairing that finished later, a
  // merge that was uploaded): keep the code and version in Reach.ini, so the
  // next start goes on from here
  if FBook = nil then
    Exit;
  Book := TBookSync(FBook);
  // Remembered first, so a disk that cannot be written is not retried (and
  // logged) every second. The code is written encrypted for this Windows
  // user, and only when it changed (the version changes with every upload).
  if Book.Secret <> FSavedBookSecret then
  begin
    FSavedBookSecret := Book.Secret;
    SaveBookSetting('Secret', ProtectBookSecret(LowerCase(FSavedBookSecret)));
  end;
  if Book.Stamp <> FSavedBookStamp then
  begin
    FSavedBookStamp := Book.Stamp;
    SaveBookSetting('Stamp', IntToStr(FSavedBookStamp));
  end;
end;

procedure TForm2.UpdateSyncText;
var
  S: string;
begin
  // The footer of the saved PCs dropdown says whether sync is on
  if (FBook = nil) or (FRecentPicker = nil) then
    Exit;
  S := TBookSync(FBook).StatusText;
  if S <> FLastSyncText then
  begin
    FLastSyncText := S;
    FRecentPicker.SyncText := S;
  end;
end;

procedure TForm2.OpenSyncDialog;
begin
  // Sync on or off, add another PC with a pairing code, or join with one
  if FBook = nil then
    Exit;
  ShowSyncDialog(Self, TBookSync(FBook));
  SaveBookState;
  UpdateSyncText;
end;

procedure TForm2.RecentPick(Sender: TObject; const ARawID: string);
begin
  // A saved PC was chosen (the list has closed by now): its ID goes into the
  // partner box, ready for Enter or Connect
  EdtPartnerID.Text := FormatReachID(DigitsOf(ARawID));
  if EdtPartnerID.CanFocus then
    EdtPartnerID.SetFocus;
end;

procedure TForm2.RecentChanged(Sender: TObject);
begin
  // A PC was renamed or forgotten in the dropdown (it changed FRecent itself)
  SaveRecentIDs;
end;

procedure TForm2.RecentSync(Sender: TObject);
begin
  // "Sync with my other PCs..." in the dropdown: once the dropdown has closed
  Defer(daSyncDialog);
end;

procedure TForm2.BookArrived(Sender: TObject; ALines: TStrings; AStamp: Int64);
var
  I: Integer;
  Raw: string;
  C: Char;
  Valid: Boolean;
  NewList: TStringList;
begin
  // A newer address book from another PC of this helper, already merged with
  // this PC's list by TBookSync: take it over. Forgotten PCs ("~rawid=")
  // and anything that is not an ID are skipped.
  NewList := TStringList.Create;
  try
    for I := 0 to ALines.Count - 1 do
    begin
      Raw := Trim(ALines.Names[I]);
      Valid := Length(Raw) = 9;
      for C in Raw do
        if not CharInSet(C, ['0'..'9']) then
          Valid := False;
      if Valid and (NewList.IndexOfName(Raw) < 0) then
        NewList.Add(Raw + '=' + ALines.ValueFromIndex[I]);
    end;
    // Often the merge is just what this PC has (its own change came back):
    // then there is nothing to save or redraw
    if NewList.Text <> FRecent.Text then
    begin
      FApplyingBook := True;
      try
        FRecent.Assign(NewList);
        SaveRecentIDs;
        RefreshRecent;
      finally
        FApplyingBook := False;
      end;
    end;
  finally
    NewList.Free;
  end;
  SaveBookState;
  UpdateSyncText;
end;

procedure TForm2.BookEmpty(Sender: TObject);
begin
  // Nothing stored for this code yet: this PC's list starts the shared book
  if FRecent.Count > 0 then
    TBookSync(FBook).Upload(FRecent);
  SaveBookState;
  UpdateSyncText;
end;

procedure TForm2.BookRefused(Sender: TObject);
begin
  ShowHelperNotice('Syncing saved PCs between your PCs is part of the paid (Pro) ' +
    'license on this server. Help > License shows how to get one.');
  UpdateSyncText;
end;

procedure TForm2.RefreshRecent;
begin
  if FRecentPicker <> nil then
    FRecentPicker.Refresh;
end;

procedure TForm2.LoadRecentIDs;
var
  Ini: TIniFile;
  I, Count: Integer;
  Raw, Nm: string;
begin
  FRecent.Clear;
  Ini := TIniFile.Create(FUserIni);
  try
    Count := Ini.ReadInteger('Recent', 'Count', 0);
    for I := 0 to Count - 1 do
    begin
      Raw := DigitsOf(Ini.ReadString('Recent', 'Id' + IntToStr(I), ''));
      Nm := Ini.ReadString('Recent', 'Name' + IntToStr(I), '');
      if (Length(Raw) = 9) and (FRecent.IndexOfName(Raw) < 0) then
        FRecent.Add(Raw + '=' + Nm);
    end;
  finally
    Ini.Free;
  end;
  FSavedRecentText := FRecent.Text;  // what Reach.ini holds now
  RefreshRecent;
end;

procedure TForm2.SaveRecentIDs;
const
  // WritePrivateProfileSection takes at most 64 KB; 200 PCs with long names
  // need about half of that
  MaxSectionChars = 30000;
var
  Ini: TIniFile;
  I, J: Integer;
  Buf, Nm: string;
  Saved: Boolean;
  Err: DWORD;
begin
  // Nothing changed since the last save (e.g. Connect to the PC that is at
  // the top already): no disk write and no upload
  if FRecent.Text = FSavedRecentText then
    Exit;
  // The whole [Recent] section in one write: Windows replaces the section as
  // a whole, so Reach.ini is rewritten once instead of once per line (with
  // 200 saved PCs that froze the window for over a second), and a crash can
  // never leave half a list behind
  Buf := 'Count=' + IntToStr(FRecent.Count) + #0;
  for I := 0 to FRecent.Count - 1 do
  begin
    Nm := FRecent.ValueFromIndex[I];
    for J := 1 to Length(Nm) do
      if Nm[J] < ' ' then
        Nm[J] := ' ';  // a control character would end the line (or the section)
    Buf := Buf + 'Id' + IntToStr(I) + '=' + FRecent.Names[I] + #0 +
      'Name' + IntToStr(I) + '=' + Nm + #0;
  end;
  Buf := Buf + #0;  // the list ends with an empty line
  Saved := False;
  try
    if Length(Buf) <= MaxSectionChars then
    begin
      Saved := WritePrivateProfileSection('Recent', PChar(Buf), PChar(FUserIni));
      if not Saved then
      begin
        Err := GetLastError;
        ClientLog(nil, 'Could not save the saved PCs in ' + FUserIni + ': ' +
          SysErrorMessage(Err));
      end;
    end
    else
    begin
      // Far beyond normal use: line by line (slow, but it fits)
      Ini := TIniFile.Create(FUserIni);
      try
        Ini.EraseSection('Recent');
        Ini.WriteInteger('Recent', 'Count', FRecent.Count);
        for I := 0 to FRecent.Count - 1 do
        begin
          Ini.WriteString('Recent', 'Id' + IntToStr(I), FRecent.Names[I]);
          Ini.WriteString('Recent', 'Name' + IntToStr(I), FRecent.ValueFromIndex[I]);
        end;
      finally
        Ini.Free;
      end;
      Saved := True;
    end;
  except
    on E: Exception do
      ClientLog(nil, 'Could not save the saved PCs: ' + E.Message);
  end;
  // (not saved: the next save writes the list again, changed or not)
  if Saved then
    FSavedRecentText := FRecent.Text;
  // Share the change with this helper's other PCs
  if (FBook <> nil) and not FApplyingBook and (TBookSync(FBook).Secret <> '') then
    TBookSync(FBook).Upload(FRecent);
  SaveBookState;
end;

procedure TForm2.AddRecentID(const AID: string);
var
  I, Found: Integer;
  Nm: string;
begin
  // Remember an ID this PC helped, newest first, no duplicates. Keep any name
  // already given to it.
  if Length(AID) <> 9 then
    Exit;
  Found := FRecent.IndexOfName(AID);
  if Found >= 0 then
  begin
    Nm := FRecent.ValueFromIndex[Found];
    FRecent.Delete(Found);
  end
  else
    Nm := '';
  FRecent.Insert(0, AID + '=' + Nm);
  while FRecent.Count > MaxRecent do
  begin
    // Far too many: drop the oldest PC without a name (else the oldest)
    Found := FRecent.Count - 1;
    for I := FRecent.Count - 1 downto 1 do
      if FRecent.ValueFromIndex[I] = '' then
      begin
        Found := I;
        Break;
      end;
    FRecent.Delete(Found);
  end;
  SaveRecentIDs;
  RefreshRecent;
end;

{ License }

function TForm2.LicenseSummary: string;
var
  Key: string;
begin
  // e.g. "Pro license for 5 PCs, valid until 2027-10-03 (key ...7KQ2)"
  if (FClient = nil) or not FClient.Licensed then
    Exit('Not checked by the server yet');
  Key := FClient.LicenseKey;
  if (Key = '') or SameText(Key, ReachFreeLicenseKey) then
    Exit('Free license (built in; register under Help > License ' +
      'for your own key)');
  Result := FClient.LicenseTier + ' license';
  if SameText(FClient.LicenseTier, 'Free') then
    Result := 'Free personal license';
  if FClient.LicenseSeats = 1 then
    Result := Result + ' for 1 PC'
  else if FClient.LicenseSeats > 1 then
    Result := Result + Format(' for %d PCs', [FClient.LicenseSeats]);
  if (FClient.LicenseExpiry = '') or SameText(FClient.LicenseExpiry, 'never') then
    Result := Result + ', never expires'
  else
    Result := Result + ', valid until ' + FClient.LicenseExpiry;
  Result := Result + ' (key ...' + Copy(Key, Length(Key) - 4, 5) + ')';
end;

procedure TForm2.ShowLicenseState;
var
  Text: string;
begin
  // The license is in the status bar at the bottom (click: Help > License)
  if FStatusBar = nil then
    Exit;
  if (FClient <> nil) and FClient.Licensed then
  begin
    Text := LicenseSummary;
    if FRegRequest <> '' then
      Text := Text + '. Order waiting for payment; the new key comes by itself';
    FStatusBar.SetLeft(Text, Text + '. Click to see or change the license.', clrGreen);
  end
  else
    FStatusBar.SetLeft('License: waiting for the server',
      'Reach Out checks the license as soon as it is online.', clrGrey);
  // The line in the card says what to do, unless it shows a notice
  if not FHintNotice then
    ShowDefaultHint;
end;

procedure TForm2.ShowDefaultHint;
begin
  if (FClient <> nil) and FClient.Licensed then
    ShowCardHint('Type the ID of the PC you want to help, or pick a saved PC.',
      clrMuted, False)
  else
    ShowCardHint('Connecting to the server; you can help as soon as it is online.',
      clrMuted, False);
end;

procedure TForm2.ShowCardHint(const AText: string; AInk: TColor; ANotice: Boolean);
begin
  FHintInk := AInk;
  FHintNotice := ANotice;
  if ANotice then
    FHintUntil := TThread.GetTickCount64 + NoticeMs;
  if LblDeliverHint = nil then
    Exit;
  LblDeliverHint.Font.Color := ThemeInk(AInk);
  LblDeliverHint.Caption := AText;
  LblDeliverHint.Hint := AText;  // a long notice can be read in full here
end;

procedure TForm2.ShowNotice(const AText: string; AInk: TColor);
begin
  ShowCardHint(AText, AInk, True);
end;

procedure TForm2.UiTick(Sender: TObject);
var
  Secs: Integer;
begin
  // Restored by hand during the session: not ours to restore afterwards
  if FMinimizedBySession and Visible and HandleAllocated and not IsIconic(Handle) then
    FMinimizedBySession := False;
  if TThread.GetTickCount64 >= FServiceCheckAt then
  begin
    if FServiceReady then
      FServiceCheckAt := TThread.GetTickCount64 + 5000
    else
      FServiceCheckAt := TThread.GetTickCount64 + 1000;
    UpdateServiceReady;
  end;
  // A license request waiting for approval: ask the server once a minute
  if (FRegRequest <> '') and (FClient <> nil) and FClient.Licensed then
  begin
    Inc(FRegTicks);
    if FRegTicks mod 60 = 1 then
      FClient.SendBookCommand('REGSTATUS ' + FRegRequest);
  end;
  if FBook <> nil then
    TBookSync(FBook).Tick;
  // The server told us its TCP fallback port (PORTS): keep it for next time,
  // when UDP may be blocked from the start
  if GRelayTcpPortChanged then
  begin
    GRelayTcpPortChanged := False;
    try
      with TIniFile.Create(FUserIni) do
      try
        WriteString('Relay', 'TcpPort', GRelayTcpPorts);
      finally
        Free;
      end;
    except
      // kept in memory for this run
    end;
  end;
  // Sync: keep the code and version saved, and the dropdown's footer current
  SaveBookState;
  UpdateSyncText;
  // A notice under Deliver help gives way to the usual hint after a minute
  if FHintNotice and (TThread.GetTickCount64 > FHintUntil) then
  begin
    FHintNotice := False;
    ShowDefaultHint;
  end;
  // Server logo: ask again for lost parts, a few times
  if (Length(FLogoParts) > 0) and (FClient <> nil) and
     (TThread.GetTickCount64 - FLogoAsked > 5000) then
  begin
    if FLogoTries < 3 then
    begin
      Inc(FLogoTries);
      FLogoAsked := TThread.GetTickCount64;
      FClient.SendBookCommand('LOGOGET');
    end
    else
      FLogoParts := nil;  // the next sign-in tries again
  end;
  // Auto: follow Windows when it switches between light and dark
  if (FThemeMode = 0) and (FDark <> WindowsUsesDark) then
    ApplyTheme;
  // A newer Reach Out: download in the background, install when not in use
  CheckUpdate;
  if FReallyExit then
    Exit;  // closing for the update
  // Waiting for a restarted PC: try to connect to it every so often
  if (FReconnectID <> '') and (FClient <> nil) then
  begin
    if (FSession = nil) and (FClient.State = rsRegistered) and
      FClient.Licensed and (TThread.GetTickCount64 >= FReconnectNext) then
    begin
      FReconnectNext := TThread.GetTickCount64 + ReconnectEveryMs;
      FIsViewer := True;
      FClient.ConnectTo(FReconnectID);
    end;
  end;
  // Count down the one-time ID
  if (FClient = nil) or (FClient.MyID = '0') or (FClient.State = rsConnected) then
    Exit;
  if FClient.IDPinned then
  begin
    LblHostState.Caption := 'This ID is kept for this PC and does not expire. ' +
      'Switch it off for one-time IDs again.';
    Exit;
  end;
  if ChkKeepID.Checked then
  begin
    LblHostState.Caption := 'Asking the server to keep this ID...';
    Exit;
  end;
  Secs := FClient.IDSecondsLeft;
  if Secs > 0 then
    LblHostState.Caption := Format('Valid for %d:%.2d. Give it to your helper; ' +
      'it works once.', [Secs div 60, Secs mod 60])
  else
    LblHostState.Caption := 'Getting a new ID...';
end;

procedure TForm2.UpdateServiceReady;
var
  Ready: Boolean;
begin
  Ready := PrivilegedDesktopAgentAvailable;
  if Ready = FServiceReady then
    Exit;
  FServiceReady := Ready;
  if Ready then
  begin
    BtnAdmin.Caption := 'Admin support ready';
    BtnAdmin.Glyph := icoCheck;
    BtnAdmin.Kind := ubSuccess;
    BtnAdmin.OnClick := nil;
    BtnAdmin.Hint := 'Reach Support Agent is ready. After you allow a session, ' +
      'your helper can work with administrator prompts.';
    LblGetHelpHint.Caption := 'Admin support is on automatically. Allow the ' +
      'session when Reach asks';
  end
  else
  begin
    BtnAdmin.Caption := 'Allow admin tasks';
    BtnAdmin.Glyph := icoShield;
    BtnAdmin.Kind := ubSecondary;
    BtnAdmin.OnClick := BtnAdminClick;
    BtnAdmin.Hint := 'Restart Reach with administrator rights, so your helper can ' +
      'work in admin windows';
    LblGetHelpHint.Caption := 'Give this ID to the person who helps you';
  end;
  LayoutHome;
end;

{ User actions }

procedure TForm2.BtnSignInClick(Sender: TObject);
begin
  // The license in the status bar: the License tab of Settings. It shows only
  // the start and end of a saved key and asks before it is changed, so the
  // key cannot be read off the screen and taken elsewhere.
  if FClient <> nil then
    OpenSettings('License');
end;

procedure TForm2.BtnAdminClick(Sender: TObject);
begin
  UpdateServiceReady;
  if FServiceReady then
  begin
    ShowNotice('Admin support is ready. Give your Reach ID to your helper and ' +
      'allow the session when Reach asks.', clrGreen);
    Exit;
  end;
  // Windows does not let a normal program send mouse and keyboard input to
  // admin windows (installers, Device Manager, settings that show a shield).
  // Running Reach as administrator lifts that.
  if (FClient <> nil) and (FClient.State in [rsPunching, rsConnected]) then
  begin
    LblHostState.Caption := 'End the session first, then allow admin tasks.';
    ClientLog(nil, LblHostState.Caption);
    Exit;
  end;
  if ReachMessageDlg('Reach Out will restart with administrator rights, so your helper ' +
    'can also work in admin windows. Windows asks you for permission first.' +
    sLineBreak + sLineBreak + 'You will get a new ID, unless you keep this one. ' +
    'Continue?',
    mtConfirmation, [mbYes, mbNo], 0, mbYes) <> mrYes then
    Exit;
  if ShellExecute(Handle, 'runas', PChar(ParamStr(0)), nil, nil,
    SW_SHOWNORMAL) > 32 then
    Close  // the new, elevated Reach takes over
  else
  begin
    LblHostState.Caption := 'Reach was not restarted as administrator.';
    ClientLog(nil, LblHostState.Caption);
  end;
end;

procedure TForm2.SetKeepIDBox(AChecked: Boolean);
begin
  // Setting Checked fires OnClick; this is not the user clicking
  FSettingKeepID := True;
  try
    ChkKeepID.Checked := AChecked;
  finally
    FSettingKeepID := False;
  end;
end;

procedure TForm2.ChkKeepIDClick(Sender: TObject);
var
  Ini: TIniFile;
  Secret: string;
begin
  if FSettingKeepID or (FClient = nil) then
    Exit;
  Ini := TIniFile.Create(FUserIni);
  try
    if ChkKeepID.Checked then
    begin
      // A random secret, made once and kept, proves to the server that the
      // kept ID belongs to this PC (also after a restart)
      Secret := Ini.ReadString('ID', 'Secret', '');
      if Length(Secret) <> 64 then
      begin
        Secret := BytesToHex(RandomBytes(32));
        Ini.WriteString('ID', 'Secret', Secret);
      end;
      Ini.DeleteKey('ID', 'Pinned');  // saved once the server confirms
      ClientLog(nil, 'Asking the server to keep ID ' + FormatReachID(FClient.MyID));
      FClient.PinID('', Secret);
    end
    else
    begin
      Ini.EraseSection('ID');
      ClientLog(nil, 'Back to one-time IDs');
      FClient.UnpinID;
    end;
  finally
    Ini.Free;
  end;
  UiTick(nil);
end;

procedure TForm2.ChkUnattendedClick(Sender: TObject);
var
  Ini: TIniFile;
begin
  FUnattended := ChkUnattended.Checked;
  if FClient <> nil then
    FClient.Unattended := FUnattended;  // the relay learns it on the next HELLO
  try
    Ini := TIniFile.Create(FUserIni);
    try
      Ini.WriteInteger('Session', 'Unattended', Ord(FUnattended));
    finally
      Ini.Free;
    end;
  except
    on E: Exception do
      ClientLog(nil, 'Could not save the unattended setting: ' + E.Message);
  end;
  if FUnattended then
    ClientLog(nil, 'Unattended access turned on')
  else
    ClientLog(nil, 'Unattended access turned off');
end;

procedure TForm2.ClientPin(Sender: TObject; AOK: Boolean; const AText: string);
var
  Ini: TIniFile;
begin
  Ini := TIniFile.Create(FUserIni);
  try
    if AOK then
      Ini.WriteString('ID', 'Pinned', AText)  // AText is the kept ID
    else
      Ini.EraseSection('ID');
  finally
    Ini.Free;
  end;
  if AOK then
    UiTick(nil)
  else
  begin
    SetKeepIDBox(False);
    LblHostState.Caption := AText;
  end;
end;

procedure TForm2.BtnConnectClick(Sender: TObject);
var
  ID: string;
  C: Char;
begin
  if FClient = nil then
    Exit;
  FReconnectID := '';  // the helper takes over: stop waiting for a restart
  if FClient.State = rsConnected then
  begin
    // Pro with tabs: Connect stays Connect while helping, and opens one more
    // tab for the ID typed here; each tab has its own Disconnect
    if FIsViewer and SameText(BtnConnect.Caption, 'Connect') then
    begin
      if CheckPartnerID(EdtPartnerID.Text, ID) then
        StartLink(ID);
      Exit;
    end;
    FClient.Disconnect;
    Exit;
  end;
  if FClient.State = rsPunching then
    Exit;
  if not FClient.Licensed then
  begin
    // The free license is presented automatically once the server is online;
    // this only shows in the brief window before that.
    ShowHelperNotice('Still connecting to the server. Try again in a moment.');
    Exit;
  end;

  ID := '';
  for C in EdtPartnerID.Text do
    if CharInSet(C, ['0'..'9']) then
      ID := ID + C;
  if Length(ID) <> 9 then
  begin
    ShowHelperNotice('Enter the 9-digit ID of the other PC.');
    if EdtPartnerID.CanFocus then
      EdtPartnerID.SetFocus;
    Exit;
  end;
  if ID = FClient.MyID then
  begin
    ShowHelperNotice('That is your own ID.');
    Exit;
  end;
  FIsViewer := True;
  AddRecentID(ID);  // remember the ID we are helping
  SetSession(clrAmber, 'Connecting to ' + FormatReachID(ID) + '...',
    'Setting up the encrypted direct link', '--- ---');
  FClient.ConnectTo(ID);
end;

procedure TForm2.EdtPartnerIDKeyPress(Sender: TObject; var Key: Char);
begin
  if Key = #13 then
  begin
    Key := #0;
    if BtnConnect.Enabled then
      BtnConnectClick(BtnConnect);
  end;
end;

function TForm2.CheckPartnerID(const AText: string; out AID: string): Boolean;
var
  C: Char;
begin
  // The 9 digits of an ID typed with or without spaces or dashes; says why not
  AID := '';
  Result := False;
  for C in AText do
    if CharInSet(C, ['0'..'9']) then
      AID := AID + C
    else if not CharInSet(C, [' ', '-']) then
    begin
      ShowHelperNotice('Enter the 9-digit ID of the other PC.');
      Exit;
    end;
  if Length(AID) <> 9 then
    ShowHelperNotice('Enter the 9-digit ID of the other PC.')
  else if (FClient <> nil) and (AID = FClient.MyID) then
    ShowHelperNotice('That is your own ID.')
  else
    Result := True;
end;

procedure TForm2.MenuHelpAnotherClick(Sender: TObject);
var
  Typed, ID: string;
begin
  Typed := '';
  if (FClient <> nil) and FClient.Licensed and (FClient.LicenseLevel > 0) and
    not InputQuery('Help another PC', 'ID of the other PC to help as well ' +
    '(9 digits):', Typed) then
    Exit;
  // Free license or not online yet: StartLink('') says so
  ID := '';
  if (Trim(Typed) = '') or CheckPartnerID(Typed, ID) then
    StartLink(ID);
end;

procedure TForm2.StartLink(const AID: string);
var
  ID, LicenseKey: string;
  Ini: TIniFile;
  I: Integer;
  Link: THelperLink;
begin
  // Assisting several PCs at once is a Pro feature; the first
  // session uses the main connection, each further one gets its own (a link),
  // and all of them show up as tabs in this window.
  ID := AID;
  if (FClient = nil) or not FClient.Licensed then
  begin
    ShowHelperNotice('Still connecting to the server. Try again in a moment.');
    Exit;
  end;
  if FClient.LicenseLevel = 0 then
  begin
    Tell('Helping more than one PC at the same time is part of the paid (Pro) ' +
      'license. With the free license you can help one PC at a time with the ' +
      'Connect button. Help > License shows how to get Pro.', mtInformation);
    Exit;
  end;
  if ID = '' then
    Exit;
  // Already helping that PC (main session or another link)?
  if (FClient.State = rsConnected) and (FClient.PartnerID = ID) then
  begin
    ShowHelperNotice('You are already helping that PC.');
    Exit;
  end;
  for I := 0 to FLinks.Count - 1 do
    if THelperLink(FLinks[I]).Target = ID then
    begin
      ShowHelperNotice('You are already helping that PC.');
      Exit;
    end;
  Ini := TIniFile.Create(FUserIni);
  try
    LicenseKey := ReadLicenseValue(Ini, 'Key');
  finally
    Ini.Free;
  end;
  AddRecentID(ID);
  Link := THelperLink.Create(FRelayHost, FRelayPort, FRelayKeyHex, LicenseKey, ID);
  Link.OnDone := LinkDone;
  Link.OnFailed := LinkFailed;
  Link.OnLog := ClientLog;
  FLinks.Add(Link);
  Link.Go;  // start connecting now that its events are hooked
  ClientLog(nil, 'Opening a second session to ' + FormatReachID(ID));
end;

procedure TForm2.LinkDone(Sender: TObject);
begin
  // The extra session ended: drop it (the list owns it, so this frees it)
  if FLinks <> nil then
    FLinks.Remove(Sender);
end;

procedure TForm2.LinkFailed(Sender: TObject; const AText: string);
begin
  Tell('Could not help ' + FormatReachID(THelperLink(Sender).Target) + ': ' + AText,
    mtWarning);
end;

procedure TForm2.MenuTabsClick(Sender: TObject);
var
  Ini: TIniFile;
begin
  // AutoCheck has already flipped the tick; apply it to new sessions
  FTabbed := (Sender as TMenuItem).Checked;
  if FTabbed then
    GViewerHost := HostViewer
  else
    GViewerHost := nil;
  try
    Ini := TIniFile.Create(FUserIni);
    try
      Ini.WriteInteger('UI', 'TabbedSessions', Ord(FTabbed));
    finally
      Ini.Free;
    end;
  except
    on E: Exception do
      ClientLog(nil, 'Could not save the tabs setting: ' + E.Message);
  end;
  LblHostState.Caption := 'This applies to the next PC you help.';
end;

{ Tabs: Reach Out itself, then one per helped PC }

procedure TForm2.HomeBodyResize(Sender: TObject);
var
  W, H, X, Y: Integer;
begin
  if (FHomeBody = nil) or (FHomeFill = nil) or (FHomeCards = nil) then
    Exit;
  // The page is as wide as what is visible and at least as tall; taller when
  // the cards need more room than the window has, and then the scroll bar
  // shows (it keeps its place: the page's top moves with the scroll position)
  W := FHomeBody.ClientWidth;
  H := FHomeBody.ClientHeight;
  FHomeFill.SetBounds(0, -FHomeBody.VertScrollBar.Position, W, Max(H, FHomeCards.Height));
  // The cards in the middle across (a window narrower than the column loses
  // a little of the margin on both sides); near the header when the window is
  // much taller, at the top when it is too short
  X := (W - FHomeCards.Width) div 2;
  if H > FHomeCards.Height then
    Y := Min((H - FHomeCards.Height) div 2, Px(56))
  else
    Y := 0;
  FHomeCards.SetBounds(X, Y, FHomeCards.Width, FHomeCards.Height);
end;

procedure TForm2.HomeBodyMouseWheel(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
begin
  // The wheel scrolls the cards, but only when they do not fit (a wheel
  // turned over an edit box or a card comes here through its parents)
  if (FHomeBody = nil) or not FHomeBody.HandleAllocated or
     not FHomeBody.VertScrollBar.IsScrollBarVisible then
    Exit;
  FHomeBody.VertScrollBar.Position := FHomeBody.VertScrollBar.Position -
    MulDiv(WheelDelta, Px(60), WHEEL_DELTA);
  Handled := True;
end;

procedure TForm2.HostViewer(AViewer: TViewerForm; const ACaption: string);
var
  I: Integer;
  Nm: string;
begin
  // A new helped PC: its own tab here, named as in the saved PCs when it has a
  // name. Restore a minimized window first, so it is made big enough for it.
  if WindowState = wsMinimized then
    WindowState := wsNormal;
  Nm := '';
  I := FRecent.IndexOfName(DigitsOf(ACaption));
  if I >= 0 then
    Nm := FRecent.ValueFromIndex[I];
  if Nm <> '' then
    FTabs.AddViewer(AViewer, Nm + ' (' + ACaption + ')')
  else
    FTabs.AddViewer(AViewer, ACaption);
  RefreshTitleTabs;  // the new tab is the chosen one
  BringToFront;
end;

procedure TForm2.TabsCountChanged(Sender: TObject; ACount: Integer);
var
  Area: TRect;
  W, H: Integer;
begin
  if ACount > 0 then
  begin
    // Make room for the remote screens the first time (back to this size and
    // place once the last PC's tab closes)
    if not FGrown and (WindowState = wsNormal) then
    begin
      FGrown := True;
      FHomeRect := BoundsRect;
      Area := Screen.MonitorFromWindow(Handle).WorkareaRect;
      W := Min(1400, Area.Width - 40);
      H := Min(920, Area.Height - 40);
      if (Width < W) or (Height < H) then
        SetBounds(Area.Left + (Area.Width - W) div 2, Area.Top + (Area.Height - H) div 2,
          Max(W, Width), Max(H, Height));
    end;
    SetCaptureExclusion(True);
  end
  else
  begin
    // Only Reach Out itself again: no tabs, the window as it was
    FPages.ActivePage := FHome;
    if FGrown then
    begin
      FGrown := False;
      if WindowState = wsMaximized then
        WindowState := wsNormal;
      BoundsRect := FHomeRect;
    end;
    SetCaptureExclusion(False);
  end;
  RefreshTitleTabs;
end;

procedure TForm2.RefreshTitleTabs;
var
  Tabs: TArray<TChromeTab>;
  I: Integer;
begin
  // The tabs are in the title bar (the page control shows none): Reach Out
  // itself first, then one per helped PC with a green dot and an x
  if (FTitleBar = nil) or (FTabs = nil) then
    Exit;
  if FTabs.Count = 0 then
  begin
    FTitleBar.SetTabs(nil);
    Exit;
  end;
  SetLength(Tabs, FTabs.PageCount);
  for I := 0 to High(Tabs) do
  begin
    Tabs[I].Caption := FTabs.PageCaption(I);
    Tabs[I].Closable := FTabs.IsViewerPage(I);
    if Tabs[I].Closable then
    begin
      Tabs[I].Dot := clrGreen;
      Tabs[I].Glyph := '';
    end
    else
    begin
      Tabs[I].Dot := clNone;
      Tabs[I].Glyph := icoMonitor;
    end;
  end;
  FTitleBar.SetTabs(Tabs);
  FTitleBar.ActiveTab := FTabs.ActiveIndex;
  // The chosen tab flows into what is below it: the header of Reach Out, or
  // the session bar of a helped PC
  FTitleBar.ActiveTabColor := UiPageColor;
end;

procedure TForm2.BuildItMenu;
begin
  // The checks of the helped PC (ReachItMenu, a Pro unit, sets GItMenuFill;
  // ReachProbe runs them there). Without it the IT menu stays hidden.
  if (FItMenu = nil) or not Assigned(GItMenuFill) then
    Exit;
  GItMenuFill(FItMenu,
    function: TReachSession
    begin
      if (FSession <> nil) and FSession.IsViewer then
        Result := FSession
      else
        Result := nil;
    end);
  if FTitleBar <> nil then
    FTitleBar.RefreshMenus;
end;

procedure TForm2.ItMenuClick(Sender: TObject);
begin
  if Assigned(GItMenuUpdate) then
    GItMenuUpdate(FItMenu);
end;

procedure TForm2.UpdateItVisible;
var
  On: Boolean;
begin
  if FItMenu = nil then
    Exit;
  On := (FSession <> nil) and FSession.IsViewer and Assigned(GItMenuFill);
  if FItMenu.Visible = On then
    Exit;
  FItMenu.Visible := On;
  if FTitleBar <> nil then
    FTitleBar.RefreshMenus;
end;

procedure TForm2.SetBeingHelped(AOn: Boolean);
begin
  // The person being helped gets no Options, Help or IT: the menus leave the
  // title bar while the session lasts and come back when it ends
  if FTitleBar <> nil then
    FTitleBar.MenusVisible := not AOn;
end;

procedure TForm2.TitleTabClick(Sender: TObject; AIndex: Integer);
begin
  FTabs.Activate(AIndex);
  RefreshTitleTabs;
end;

procedure TForm2.TitleTabClose(Sender: TObject; AIndex: Integer);
begin
  // Ending the session frees its viewer; its tab then goes (TabsCountChanged)
  FTabs.ClosePage(AIndex);
end;

procedure TForm2.TitleTabMenu(Sender: TObject; AIndex: Integer; const APos: TPoint);
begin
  FTabs.ShowMenu(AIndex, APos);
  RefreshTitleTabs;
end;

const
  // Windows 10 2004+: screen captures skip this window as if it were not there
  WDA_NONE = 0;
  WDA_EXCLUDEFROMCAPTURE = $11;

function SetWindowDisplayAffinityMain(hWnd: HWND; dwAffinity: DWORD): BOOL;
  stdcall; external user32 name 'SetWindowDisplayAffinity';

procedure TForm2.SetCaptureExclusion(AOn: Boolean);
begin
  // While remote screens are shown here, keep this window out of screen
  // captures: with both Reach Outs on one PC (testing) the other side would
  // otherwise capture its own picture again and again. Older Windows ignores it.
  if not HandleAllocated then
    Exit;
  if AOn then
    SetWindowDisplayAffinityMain(Handle, WDA_EXCLUDEFROMCAPTURE)
  else
    SetWindowDisplayAffinityMain(Handle, WDA_NONE);
end;

procedure TForm2.CreateWnd;
begin
  inherited;
  // A new look (day / night) makes a new window: keep it out of captures again
  if (FTabs <> nil) and (FTabs.Count > 0) then
    SetCaptureExclusion(True);
  // ... and give it its title bar, Mica and rounded corners again
  if FChrome <> nil then
    FChrome.Apply;
end;

procedure TForm2.CreateParams(var Params: TCreateParams);
begin
  inherited;
  // The title bar paints with alpha over Mica: the form must not paint under it
  Params.Style := Params.Style or WS_CLIPCHILDREN;
end;

function TForm2.ViewerHasFocus: Boolean;
var
  C: TWinControl;
begin
  // Is the keyboard with a helped PC's picture (in one of the tabs)?
  Result := False;
  C := FindControl(Winapi.Windows.GetFocus);
  while C <> nil do
  begin
    if C is TViewerForm then
      Exit(True);
    C := C.Parent;
  end;
end;

function TForm2.IsShortCut(var Message: TWMKey): Boolean;
begin
  if ViewerHasFocus then
    Result := False  // the key goes to the helped PC
  else
  begin
    Result := inherited IsShortCut(Message);
    // The menus are in the title bar now (no menu bar): their shortcuts
    // (Ctrl+, for Settings) still work, except while this PC is being helped
    if not Result and (FMainMenu <> nil) and (FTitleBar <> nil) and
      FTitleBar.MenusVisible then
      Result := FMainMenu.IsShortCut(Message);
  end;
end;

procedure TForm2.WMSysCommand(var Message: TWMSysCommand);
begin
  // Alt or F10 pressed in a helped PC's tab: not the menu, the key is for that PC
  if ((Message.CmdType and $FFF0) = SC_KEYMENU) and ViewerHasFocus then
  begin
    Message.Result := 0;
    Exit;
  end;
  // Alt+O, Alt+H, Alt+I: the title bar's menus (none while being helped);
  // Alt+Space: the window menu
  if ((Message.CmdType and $FFF0) = SC_KEYMENU) and (FTitleBar <> nil) and
    FTitleBar.Visible then
  begin
    if Message.Key = Ord(' ') then
    begin
      FChrome.ShowSystemMenu(Point(-1, -1));
      Message.Result := 0;
      Exit;
    end;
    if (Message.Key > 32) and (FTitleBar.MenuIndexOfKey(Char(Message.Key)) >= 0) then
    begin
      FTitleBar.OpenMenu(FTitleBar.MenuIndexOfKey(Char(Message.Key)));
      Message.Result := 0;
      Exit;
    end;
  end;
  inherited;
end;

procedure TForm2.ShowHelperNotice(const AText: string);
begin
  // What used to go to the on-screen log: shown where the helper is looking,
  // and kept in Reach.log
  ShowNotice(AText, clrRed);
  ClientLog(nil, AText);
end;

procedure TForm2.LblIDNumberClick(Sender: TObject);
begin
  // The ID (or the copy button next to it): copy it for the helper
  if (FClient <> nil) and (FClient.MyID <> '0') and (FClient.MyID <> '') then
  begin
    try
      Clipboard.AsText := FClient.MyID;
      LblHostState.Caption := 'ID copied to the clipboard.';
    except
      LblHostState.Caption := 'The clipboard is busy; try again in a moment.';
    end;
  end;
end;

{ Client events }

procedure TForm2.ClientID(Sender: TObject);
begin
  LblIDNumber.Caption := FormatReachID(FClient.MyID);
  SetButton(BtnConnect, True);
  SetStatus(clrGreen, 'Online, secure connection');
  ChkKeepID.Enabled := True;
  FTray.Hint := 'Reach Out - ID ' + FormatReachID(FClient.MyID);
  UiTick(nil);
end;

procedure TForm2.ClientNotice(Sender: TObject; const AText: string);
begin
  // Free version: the time a free session has (on the card only; the session
  // bar counts down), and its end or a full server (also in a box, since the
  // main window is minimized during a session)
  if AText.StartsWith('Free version of the server:') then
    ShowNotice(AText, clrAmber)
  else
  begin
    ShowNotice(AText, clrRed);
    Tell(AText, mtInformation);
  end;
end;

procedure TForm2.ClientLicense(Sender: TObject; AOK: Boolean; const AText: string);
var
  Ini: TIniFile;
  Key, Prev: string;
begin
  Ini := TIniFile.Create(FUserIni);
  try
    Key := ReadLicenseValue(Ini, 'Key');
    Prev := ReadLicenseValue(Ini, 'PreviousKey');
  finally
    Ini.Free;
  end;
  ShowLicenseState;
  // Session recording in the viewer needs a paid license
  GProLicense := AOK and (FClient <> nil) and (FClient.LicenseLevel > 0);
  if not AOK then
  begin
    // A paid key was refused; the client falls back to the free license, so
    // help still works. Show why the paid key did not take.
    ShowNotice(AText + ' (using the free license)', clrRed);
    // It replaced a key that worked: put that one back (once; it is cleared
    // first, so a refused old key cannot start a loop)
    if (Prev <> '') and not SameText(Prev, Key) and (FClient <> nil) then
    begin
      SaveLicenseSetting('PreviousKey', '');
      SaveLicenseSetting('Key', Prev);
      ClientLog(nil, 'New license key refused (' + AText + '); previous key restored');
      ShowNotice(AText + '. Your previous license is back in use.', clrRed);
      FClient.SetLicense(Prev);
      Tell('The new license key was not accepted: ' + AText + '.' + sLineBreak +
        sLineBreak + 'Your previous license has been put back, so nothing is lost.',
        mtWarning);
    end;
  end
  else if (FClient <> nil) and (SameText(FClient.LicenseKey, Key) or
    ((Key = '') and SameText(FClient.LicenseKey, ReachFreeLicenseKey))) and
    (Prev <> '') then
    SaveLicenseSetting('PreviousKey', '');  // the saved key works: nothing to undo
  // Online: get the synced address book, if this PC has a sync code, and the
  // current prices for the registration window
  if FBook <> nil then
    TBookSync(FBook).Fetch;
  if (FClient <> nil) and AOK then
    FClient.SendBookCommand('PRICES');
end;

procedure TForm2.ClientRelayStatus(Sender: TObject; const AText: string);
begin
  if FClient.RelayBlocked then
    SetStatus(clrRed, AText)
  else if FClient.RelaySecure and (FClient.MyID <> '0') then
    SetStatus(clrGreen, 'Online, secure connection')
  else if FClient.RelaySecure then
    SetStatus(clrGreen, AText)
  else
    SetStatus(clrAmber, AText);
  // The server's full state, for Settings > Network
  if FClient.RelaySecure then
    FServerResult := AText + ', AES-256 encrypted'
  else
    FServerResult := AText;
  if FClient.RelayBlocked then
    FServerResult := FServerResult + ' (blocked)';
  ShowLicenseState;
end;

procedure TForm2.ClientRelayKeyPinned(Sender: TObject; const AText: string);
begin
  // Remember the server's key, so a fake server is refused from now on
  SaveSetting('Key', AText);
end;

procedure TForm2.ClientConnected(Sender: TObject);
var
  Detail: string;
begin
  // Helping with Pro and tabs: the button stays Connect, to help one more PC
  // (in another tab); otherwise it ends this session
  if FIsViewer and FTabbed and (FClient.LicenseLevel > 0) then
    BtnConnect.Caption := 'Connect'
  else
    BtnConnect.Caption := 'Disconnect';
  PaintButton(BtnConnect);
  BtnTools.Visible := True;  // before SetSession, so the detail line leaves room
  if FIsViewer then
    Detail := 'You are helping this PC'
  else if FClient.PartnerName <> '' then
    Detail := FClient.PartnerName + ' wants to help this PC'
  else
    Detail := 'This PC is being helped';
  SetSession(clrGreen, 'Connected to ' + FormatReachID(FClient.PartnerID),
    Detail + '. Direct link, AES-256 encrypted.', FClient.CheckNumber);
  if FClient.IDPinned then
    LblHostState.Caption := 'In a session. Your kept ID stays the same.'
  else
    LblHostState.Caption := 'In a session. You get a new ID afterwards.';
  // Test message so both sides can see the direct link works
  FClient.SendText('Hello from ' + FormatReachID(FClient.MyID));
  FLastPartnerID := FClient.PartnerID;
  FReconnectID := '';  // connected (again): no more waiting
  SetButton(BtnTools, True);
  FreeAndNil(FSession);
  // Unattended only applies when this PC is the one being helped
  FSession := TReachSession.Create(FClient, FIsViewer, FUnattended and not FIsViewer);
  if not FIsViewer then
  begin
    FSession.OnHelperInfo := SessionHelperInfo;  // show who is helping
    FSession.OnAllowed := SessionAllowed;        // then get out of the way
    SetBeingHelped(True);  // no Options, Help or IT for the person helped
  end;
  UpdateItVisible;  // helper: the IT menu appears now
end;

procedure TForm2.ClientDisconnected(Sender: TObject);
var
  Restarting, NetScript, Handover: Boolean;
begin
  // The helper restarted the other PC: connect again once it is back
  Restarting := FIsViewer and (FSession <> nil) and FSession.RestartAsked and
    (FLastPartnerID <> '');
  NetScript := Restarting and FSession.ScriptReconnect;
  // Someone signed in at the sign-in screen: their Reach Out is back soon
  Handover := Restarting and FSession.HandedOver;
  FreeAndNil(FSession);
  FIsViewer := False;
  SetBeingHelped(False);  // the menus are back
  UpdateItVisible;  // no session: no IT menu
  // Minimized by SessionAllowed and still minimized: show the window again
  if FMinimizedBySession then
  begin
    FMinimizedBySession := False;
    if Visible and HandleAllocated and IsIconic(Handle) then
      Application.Restore;
  end;
  SetButton(BtnTools, False);
  BtnTools.Visible := False;  // free the room so a message is not cut off
  ImgHelper.Visible := False;
  BtnConnect.Caption := 'Connect';
  PaintButton(BtnConnect);
  if Restarting then
  begin
    FReconnectID := FLastPartnerID;
    if NetScript then
    begin
      // A network script on that PC: it is back online within seconds
      FReconnectNext := TThread.GetTickCount64 + 8000;
      SetSession(clrAmber, 'Waiting for ' + FormatReachID(FReconnectID) +
        ' to come back online', 'The script resets the network of that PC. ' +
        'Reach Out connects again by itself once it is back online. Close Reach ' +
        'to stop waiting.', '--- ---');
    end
    else
    begin
      if Handover then
        FReconnectNext := TThread.GetTickCount64 + 6000
      else
        FReconnectNext := TThread.GetTickCount64 + ReconnectFirstMs;
      SetSession(clrAmber, 'Waiting for ' + FormatReachID(FReconnectID) + ' to restart',
        'Reach Out connects again by itself once that PC is back and signed in ' +
        'and Reach Out is running. It keeps trying until it reconnects. Close Reach ' +
        'to stop waiting.', '--- ---');
    end;
  end
  else
    SetSession(clrGrey, 'No active session', 'The last session has ended', '--- ---');
end;

procedure TForm2.ClientFailed(Sender: TObject; const AText: string);
begin
  FIsViewer := False;
  SetBeingHelped(False);
  UpdateItVisible;
  BtnConnect.Caption := 'Connect';
  PaintButton(BtnConnect);
  if FReconnectID <> '' then
    SetSession(clrAmber, 'Waiting for ' + FormatReachID(FReconnectID) + ' to restart',
      'Not back yet (' + AText + '). Trying again shortly.', '--- ---')
  else
    SetSession(clrRed, 'Could not connect', AText, '--- ---');
end;

procedure TForm2.ClientMessage(Sender: TObject; const AText: string);
begin
  ClientLog(nil, 'Partner says: ' + AText);
end;

procedure TForm2.ClientLog(Sender: TObject; const AText: string);
var
  Line: UTF8String;
  F: TFileStream;
begin
  // The log is kept in %APPDATA%\Reach\Reach.log only, not on screen
  if FLogFile = '' then
    Exit;
  Line := UTF8String(FormatDateTime('yyyy-mm-dd hh:nn:ss  ', Now) + AText + sLineBreak);
  try
    if FileExists(FLogFile) then
    begin
      F := TFileStream.Create(FLogFile, fmOpenReadWrite or fmShareDenyWrite);
      if F.Size > MaxLogSize then
      begin
        // Start over, keeping the previous log as Reach.log.1
        F.Free;
        DeleteFile(FLogFile + '.1');
        RenameFile(FLogFile, FLogFile + '.1');
        F := TFileStream.Create(FLogFile, fmCreate);
      end;
    end
    else
      F := TFileStream.Create(FLogFile, fmCreate);
    try
      F.Seek(0, soEnd);
      F.WriteBuffer(PAnsiChar(Line)^, Length(Line));
    finally
      F.Free;
    end;
  except
    // Logging must never get in the way
  end;
end;

{ Branding }

procedure TForm2.ApplyBranding(const AName, ALogo: string);
var
  Path: string;
  Shown: Boolean;
begin
  // A name and logo on the main window: your own ([Brand] Name= and Logo= in
  // Reach.ini, next to Reach.exe or per user) or the server's. Can be called
  // again when the server's brand arrives or changes. Without a logo the
  // accent-coloured tile shows.
  LblTitle.Caption := AName;
  if FTitleBar <> nil then
    FTitleBar.Title := AName;
  if FHome <> nil then
    FHome.Caption := '  ' + AName + '  ';  // the first tab
  if Trim(AName) <> '' then
    FLogoTile.Letter := UpperCase(Copy(Trim(AName), 1, 1));
  Shown := False;
  Path := ALogo;
  if (Path <> '') and (ExtractFilePath(Path) = '') then
    Path := ExtractFilePath(Application.ExeName) + Path;
  if (Path <> '') and FileExists(Path) then
  begin
    if FBrandImg = nil then
    begin
      FBrandImg := TImage.Create(Self);
      FBrandImg.Parent := PnlHeader;
      FBrandImg.Proportional := True;
      FBrandImg.Stretch := True;
      FBrandImg.Center := True;
    end;
    try
      FBrandImg.Picture.LoadFromFile(Path);
      Shown := True;
    except
      FBrandImg.Picture := nil;  // not a picture we can read: keep the tile
    end;
  end;
  if FBrandImg <> nil then
    FBrandImg.Visible := Shown;
  FLogoTile.Visible := not Shown;
  HeaderResize(nil);
end;

procedure TForm2.RefreshBranding;
var
  Ini: TIniFile;
  ServerName, ServerLogo, Name, Logo: string;
begin
  // The server's company name and logo (last seen, cached in Reach.ini); your
  // own [Brand] settings win over them
  Ini := TIniFile.Create(FUserIni);
  try
    ServerName := Ini.ReadString('ServerBrand', 'Name', '');
    ServerLogo := Ini.ReadString('ServerBrand', 'LogoFile', '');
  finally
    Ini.Free;
  end;
  if (ServerLogo <> '') and not FileExists(ServerLogo) then
    ServerLogo := '';
  Name := FLocalBrandName;
  if Name = '' then
    Name := ServerName;
  if Name = '' then
    Name := FBuiltInName;
  Logo := FLocalBrandLogo;
  if Logo = '' then
    Logo := ServerLogo;
  if Logo = '' then
    Logo := FBuiltInLogo;
  // The person being helped sees the same in the Allow question
  GBrandName := Name;
  GBrandLogo := Logo;
  if (GBrandLogo <> '') and (ExtractFilePath(GBrandLogo) = '') then
    GBrandLogo := ExtractFilePath(Application.ExeName) + GBrandLogo;
  if Name = '' then
    Name := 'Reach Out';
  ApplyBranding(Name, Logo);
end;

procedure TForm2.ClientBrand(Sender: TObject; const AText: string);
var
  P: TArray<string>;
  Ini: TIniFile;
  Name, OldHash, OldFile, Text, FileName: string;
  Total, Part, I: Integer;
  Bytes: TBytes;
begin
  P := AText.Split([' ']);
  if Length(P) = 0 then
    Exit;
  if (P[0] = 'BRAND') and (Length(P) >= 4) then
  begin
    // BRAND <logo hash or -> <parts> <name in base64 or ->
    Name := '';
    if P[3] <> '-' then
      try
        Name := Trim(TEncoding.UTF8.GetString(TNetEncoding.Base64.DecodeStringToBytes(P[3])));
      except
        Name := '';
      end;
    Ini := TIniFile.Create(FUserIni);
    try
      Ini.WriteString('ServerBrand', 'Name', Name);
      OldHash := Ini.ReadString('ServerBrand', 'LogoHash', '');
      OldFile := Ini.ReadString('ServerBrand', 'LogoFile', '');
      if P[1] = '-' then
      begin
        // No logo (any more): forget the one we had
        Ini.WriteString('ServerBrand', 'LogoHash', '');
        Ini.WriteString('ServerBrand', 'LogoFile', '');
        if (OldFile <> '') and FileExists(OldFile) then
          DeleteFile(OldFile);
      end;
    finally
      Ini.Free;
    end;
    Total := StrToIntDef(P[2], 0);
    if (P[1] <> '-') and not (SameText(OldHash, P[1]) and FileExists(OldFile)) and
       (Total > 0) and (Total <= 64) then
    begin
      // A new logo: fetch it (LOGO parts follow)
      FLogoHash := P[1];
      FLogoParts := nil;
      SetLength(FLogoParts, Total);
      FLogoTries := 1;
      FLogoAsked := TThread.GetTickCount64;
      FClient.SendBookCommand('LOGOGET');
    end;
    RefreshBranding;
  end
  else if (P[0] = 'LOGO') and (Length(P) >= 5) then
  begin
    // LOGO <hash> <part> <total> <base64>
    if not SameText(P[1], FLogoHash) or (Length(FLogoParts) = 0) then
      Exit;
    Part := StrToIntDef(P[2], -1);
    Total := StrToIntDef(P[3], 0);
    if (Total <> Length(FLogoParts)) or (Part < 0) or (Part >= Total) then
      Exit;
    FLogoParts[Part] := P[4];
    for I := 0 to Total - 1 do
      if FLogoParts[I] = '' then
        Exit;  // more parts to come
    Text := string.Join('', FLogoParts);
    FLogoParts := nil;
    try
      Bytes := TNetEncoding.Base64.DecodeStringToBytes(Text);
    except
      Exit;
    end;
    if not SameText(Copy(BytesToHex(Sha256(Bytes)), 1, 16), FLogoHash) then
      Exit;  // damaged on the way: the next sign-in tries again
    // Keep it next to Reach.ini, with the right extension for TPicture
    if (Length(Bytes) > 1) and (Bytes[0] = $FF) and (Bytes[1] = $D8) then
      FileName := ExtractFilePath(FUserIni) + 'ServerLogo.jpg'
    else
      FileName := ExtractFilePath(FUserIni) + 'ServerLogo.png';
    try
      TFile.WriteAllBytes(FileName, Bytes);
    except
      on E: Exception do
      begin
        ClientLog(nil, 'Could not save the server logo: ' + E.Message);
        Exit;
      end;
    end;
    Ini := TIniFile.Create(FUserIni);
    try
      Ini.WriteString('ServerBrand', 'LogoHash', FLogoHash);
      Ini.WriteString('ServerBrand', 'LogoFile', FileName);
    finally
      Ini.Free;
    end;
    ClientLog(nil, 'Server logo received');
    RefreshBranding;
  end;
end;

{ Quitting for the setup and for Windows }

var
  WM_ReachQuit: Cardinal;  // registered "ReachOutQuit" message

/// Lets a program with lower rights (the per-user setup) send WM_ReachQuit to
/// an elevated Reach Out; plain window messages from below are blocked.
function ChangeWindowMessageFilterReach(AMessage: UINT; AFlag: DWORD): BOOL;
  stdcall; external user32 name 'ChangeWindowMessageFilter';

procedure TForm2.WndProc(var Message: TMessage);
begin
  if (WM_ReachQuit <> 0) and (Message.Msg = WM_ReachQuit) then
  begin
    // The setup wants to replace Reach.exe: quit properly, tray or not
    ClientLog(nil, 'Closed by the setup (update)');
    FReallyExit := True;
    Close;
    Message.Result := 0;
    Exit;
  end;
  inherited;
end;

procedure TForm2.WMQueryEndSession(var Message: TWMQueryEndSession);
begin
  // Otherwise the tray icon's "closing only hides" would hold up sign-out,
  // shutdown and the setup's request to close the program
  FReallyExit := True;
  inherited;
end;

initialization
  WM_ReachQuit := RegisterWindowMessage('ReachOutQuit');
  if WM_ReachQuit <> 0 then
    ChangeWindowMessageFilterReach(WM_ReachQuit, 1 { MSGFLT_ADD });

end.

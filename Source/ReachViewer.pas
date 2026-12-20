unit ReachViewer;

{ The helper's window onto the other PC. It shows the remote screen scaled
  to fit and turns mouse and keyboard use inside it into input events.
  The form is built in code, so it has no .dfm. }

interface

uses
  Winapi.Windows, Winapi.Messages, Winapi.ShellAPI, System.SysUtils,
  System.Classes, System.Types, System.Math, System.UITypes, Vcl.Graphics,
  Vcl.Controls, Vcl.Forms, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.Dialogs, Vcl.ComCtrls,
  Vcl.Menus, ReachFrames, ReachButtons, ReachD2D;

const
  // How the other PC's screen is drawn (View button; Reach.ini [Viewer] Scale)
  vmFitSmooth = 0;  // fit the window, high-quality smoothing (default)
  vmFitSharp = 1;   // fit the window, plain pixels (crisper, more jagged)
  vmOriginal = 2;   // 1:1, scroll by moving the mouse against an edge
  // The session bar
  BarHeightPx = 76;  // the command row and the info line under it
  CmdRowH = 44;      // the command row (WinUI command bar)
  FpsBadgeW = 78;   // the frames-per-second badge left of Disconnect
  BarButtonTop = 7;
  PictureBackColor = $00201C1A;  // around the picture: dark, not pure black

type
  TViewerInputEvent = procedure(AKind: Byte; AX, AY: SmallInt;
    AData: Integer) of object;
  TViewerFilesEvent = procedure(Sender: TObject; const AFiles: TArray<string>) of object;
  TViewerIndexEvent = procedure(Sender: TObject; AIndex: Integer) of object;
  TViewerBoolEvent = procedure(Sender: TObject; AValue: Boolean) of object;
  TViewerThumbFunc = function(AIndex: Integer): TBitmap of object;
  /// ADir 1 = right edge, -1 = left edge; AFracY = height on the picture (0..1).
  TViewerEdgeEvent = procedure(Sender: TObject; ADir: Integer; AFracY: Double) of object;

var
  /// Folder for session recordings (Settings > General); '' = Videos\Reach Out.
  GRecordFolder: string;
  /// True while this helper uses a paid license; session recording needs one.
  GProLicense: Boolean;
  /// The helper's last choice of vmFitSmooth / vmFitSharp / vmOriginal.
  GViewMode: Integer = vmFitSmooth;
  /// Reach.ini of this user, where a new view choice is saved ('' = not saved).
  GViewIni: string;

type
  TViewerForm = class(TForm)
  private
    FBar: TPanel;        // tool bar above the picture
    FBarPaint: TPaintBox;  // its background, the partner and the button trays
    FInfoTitle: string;    // "123 456 789"
    FInfoSub: string;      // "Check 123 456 · direct · you have control"
    FInfoW: Integer;       // room the partner takes on the left (0 = hidden)
    FTrays: TArray<TRect>; // the dividers between groups of buttons
    FSessionStart: UInt64; // GetTickCount64 of the first picture (0 = none yet)
    // Frames per second, shown as a badge on the right of the bar
    FFrameCount: Integer;
    FFps: Integer;         // -1 = no picture yet
    FFpsTimer: TTimer;
    FScreenBox: TComboBox;
    FOnChat: TNotifyEvent;
    FOnSendFiles: TViewerFilesEvent;
    FOnPickScreen: TViewerIndexEvent;
    FOnRestart: TNotifyEvent;
    // Sound
    FMuteBtn: TBarButton;
    FMuted: Boolean;
    FOnMute: TViewerBoolEvent;
    FCloseBtn: TBarButton;   // Disconnect, right on the bar
    FBarItems: TArray<TControl>;  // the bar's buttons, list and dividers, in order
    // Little pictures of the other PC's screens, under the tool bar
    FThumbBtn: TBarButton;
    FStrip: TPanel;
    FThumbBoxes: TArray<TPaintBox>;
    FStripOpen: Boolean;     // the helper wants the strip (it folds into the bar)
    FCurrentScreen: Integer;
    FOnShowThumbs: TViewerBoolEvent;
    FOnGetThumb: TViewerThumbFunc;
    // File sending progress, right in the tool bar
    FXfer: TPanel;
    FXferLabel: TLabel;
    FXferBar: TProgressBar;
    FOnCancelSend: TNotifyEvent;
    FOnEdge: TViewerEdgeEvent;
    FOnElevate: TNotifyEvent;
    FElevateBtn: TBarButton; // Admin rights: only while the other PC lacks them
    // Recording the session to an MP4 file (REC / STOP)
    FRecBtn: TBarButton;
    FRec: TObject;           // TMP4Recorder (ReachMF), nil when not recording
    FRecTimer: TTimer;
    FRecFrame: TBitmap;
    FRecFile: string;
    FScreen: TBitmap;
    FBack: TBitmap;      // the whole window is drawn here first, then copied once
    FSurface: TD2DSurface;  // scaled picture on the graphics card (ReachD2D), nil = not yet
    FDest: TRect;
    FLastMoveX, FLastMoveY: Integer;  // last remote position sent, -1 = none
    FNotice: string;     // a banner over the picture (e.g. a UAC prompt is open)
    FOnInput: TViewerInputEvent;
    FOnUserClose: TNotifyEvent;
    FInDialog: Boolean;  // Send files or Restart dialog open (see FreeSafely)
    FFreeAfterDialog: Boolean;
    // View: fit smooth / fit sharp / original size with scrolling
    FViewBtn: TBarButton;
    FViewMenu: TPopupMenu;
    FViewMode: Integer;
    FScroll: TPoint;         // vmOriginal: top-left of the part shown
    FPanTimer: TTimer;
    // Full screen (button, F11); a small bar at the top leads back
    FFullBtn: TBarButton;
    FFull: Boolean;
    FHomeParent: TWinControl;  // the tab it came from (nil = own window)
    FHomeBounds: TRect;
    FHomeBorder: TFormBorderStyle;
    FHomeState: TWindowState;
    FFsBar: TPanel;
    FFsBarBtn: TBarButton;
    FFsFps: TPaintBox;       // live frames per second on the full screen bar
    FFsTimer: TTimer;
    FFsSeen: UInt64;         // last time the mouse was at the top or on the bar
    // Gaming mode (Gaming button): raw mouse and keyboard, pointer lock
    FGameBtn: TBarButton;
    FOnGaming: TViewerBoolEvent;
    FGameAvail: Boolean;     // the other PC has gaming mode (it said so)
    FGameOn: Boolean;        // gaming mode is on there now
    FGameRelay: Boolean;     // not possible: the link goes through the server
    FGameControl: Boolean;   // the helper has control (gaming needs it)
    FGameTop: Integer;       // highest frame rate the other PC may reach
    FPointerHidden: Boolean; // a game on the other PC hid the mouse pointer
    FLockForce: Integer;     // Ctrl+Alt+G: -1 automatic, 0 kept free, 1 kept locked
    FLocked: Boolean;        // our mouse is held in the picture, moves go as counts
    FRawOn: Boolean;         // raw mouse + keyboard registered for this window
    FGameTimer: TTimer;
    FGameTip: TPanel;        // "The game has the mouse ..." for a few seconds
    FGameTipUntil: UInt64;
    procedure ViewClick(Sender: TObject);
    procedure ViewItemClick(Sender: TObject);
    procedure SetViewMode(AMode: Integer);
    procedure PanTick(Sender: TObject);
    procedure FullClick(Sender: TObject);
    procedure FsBarToggleClick(Sender: TObject);
    procedure FsTick(Sender: TObject);
    procedure PlaceFsBar;
    procedure UpdateDest;
    function ToRemote(X, Y: Integer; out RX, RY: SmallInt): Boolean;
    procedure Emit(AKind: Byte; X, Y: Integer; AData: Integer);
    procedure DrawNotice;
    procedure HandlePaint(Sender: TObject);
    procedure HandleMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure HandleMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure HandleMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure HandleWheel(Sender: TObject; Shift: TShiftState;
      WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
    procedure HandleKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure HandleKeyUp(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure HandleKeyPress(Sender: TObject; var Key: Char);
    procedure HandleClose(Sender: TObject; var Action: TCloseAction);
    /// Windows would clear the window to black before every paint: the flicker
    procedure WMEraseBkgnd(var Message: TWMEraseBkgnd); message WM_ERASEBKGND;
    procedure WMDropFiles(var Msg: TWMDropFiles); message WM_DROPFILES;
    /// Full screen on / off, posted: switching moves the window out of (or
    /// back into) its tab, which must not happen inside its own key or click
    procedure WMToggleFull(var Message: TMessage); message WM_USER + $321;
    /// In a tab of the main window: Tab, arrows, Enter and Esc are keys for the
    /// other PC, not for moving between controls
    procedure CMWantSpecialKey(var Message: TCMWantSpecialKey); message CM_WANTSPECIALKEY;
    procedure WMGetDlgCode(var Message: TWMGetDlgCode); message WM_GETDLGCODE;
    procedure ChatClick(Sender: TObject);
    procedure FilesClick(Sender: TObject);
    procedure RestartClick(Sender: TObject);
    procedure CadClick(Sender: TObject);
    procedure ScreenChange(Sender: TObject);
    procedure MuteClick(Sender: TObject);
    procedure DisconnectClick(Sender: TObject);
    procedure ElevateClick(Sender: TObject);
    procedure RecClick(Sender: TObject);
    procedure RecTick(Sender: TObject);
    procedure StopRecording(AShowWhere: Boolean);
    procedure ThumbToggleClick(Sender: TObject);
    procedure ThumbPaint(Sender: TObject);
    procedure ThumbClick(Sender: TObject);
    procedure CancelSendClick(Sender: TObject);
    procedure UpdateStrip;
    procedure StripMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure KeepStripInside;
    procedure FormResized(Sender: TObject);
    procedure LayoutBar;
    procedure BarPaint(Sender: TObject);
    procedure FpsTick(Sender: TObject);
    function FpsRect: TRect;
    procedure FpsLook(out AText: string; out AInk, ABack: TColor);
    procedure FsFpsPaint(Sender: TObject);
    function BarLayerColor: TColor;
    function BarHeight: Integer;
    function AfterDialog: Boolean;
  protected
    procedure CreateWnd; override;
    procedure CreateParams(var Params: TCreateParams); override;
    /// In a tab: Alt and F10 must not open the main window's menu
    procedure WndProc(var Message: TMessage); override;
    procedure GameClick(Sender: TObject);
    procedure GameTick(Sender: TObject);
    procedure UpdateGaming;
    procedure UpdateLock;
    procedure SetRaw(AOn: Boolean);
    procedure HandleRawInput(AInput: LPARAM);
    procedure ShowGameTip(const AText: string);
    function PictureHasKeys: Boolean;
  public
    constructor CreateViewer(const ACaption: string);
    /// Gives the keyboard to the picture (the tab was chosen, or clicked).
    procedure FocusPicture;
    destructor Destroy; override;
    /// Frees the window. While its Send files or Restart dialog is open it only
    /// drops all events and frees itself once that dialog closes: freeing it
    /// under the open dialog would crash the button click that opened it.
    procedure FreeSafely;
    /// Applies a screen update from the host and repaints.
    procedure ShowUpdate(const ABlob: TBytes);
    /// H.264: sizes the picture to AW x AH and gives its first row and the
    /// distance between rows, for the decoder to write into; then VideoDone.
    procedure VideoTarget(AW, AH: Integer; out ABits: PByte; out AStride: Integer);
    procedure VideoDone;
    /// Shows a banner over the picture, or hides it when AText is empty.
    procedure SetNotice(const AText: string);
    /// Fills the screen picker: ACount screens on the other PC, AMain the main one.
    procedure SetScreens(ACount, AMain: Integer);
    property OnInput: TViewerInputEvent read FOnInput write FOnInput;
    /// Fires when the helper closes the window.
    property OnUserClose: TNotifyEvent read FOnUserClose write FOnUserClose;
    /// Tool bar: open chat and files, send files, pick a screen, restart.
    property OnChat: TNotifyEvent read FOnChat write FOnChat;
    property OnSendFiles: TViewerFilesEvent read FOnSendFiles write FOnSendFiles;
    property OnPickScreen: TViewerIndexEvent read FOnPickScreen write FOnPickScreen;
    property OnRestart: TNotifyEvent read FOnRestart write FOnRestart;
    /// Mute button: AValue True = muted.
    property OnMute: TViewerBoolEvent read FOnMute write FOnMute;
    /// The screens strip was opened (True) or folded away (False).
    property OnShowThumbs: TViewerBoolEvent read FOnShowThumbs write FOnShowThumbs;
    /// Where the strip gets each screen's little picture (nil = none yet).
    property OnGetThumb: TViewerThumbFunc read FOnGetThumb write FOnGetThumb;
    property OnCancelSend: TNotifyEvent read FOnCancelSend write FOnCancelSend;
    /// The mouse pushes against the left or right edge of the picture.
    property OnEdge: TViewerEdgeEvent read FOnEdge write FOnEdge;
    /// Ask for admin rights: the other PC restarts Reach as administrator.
    property OnElevate: TNotifyEvent read FOnElevate write FOnElevate;
    /// Marks screen AIndex as the one shown (list and frames), without asking
    /// the other PC: the caller does that.
    procedure SelectScreen(AIndex: Integer);
    /// Puts the mouse just inside the opposite edge after an edge switch.
    procedure WarpToEdge(ADir: Integer; AFracY: Double);
    property CurrentScreen: Integer read FCurrentScreen;
    /// A new little picture of screen AIndex arrived: redraw it.
    procedure ThumbChanged(AIndex: Integer);
    /// Shows file sending progress in the tool bar; ATotal = 0 hides it.
    procedure SetTransfer(const AName: string; ADone, ATotal: Int64; ALeft: Integer);
    /// Ends this session from outside the window (e.g. a tab's close button):
    /// same as the person closing it.
    procedure RequestClose;
    /// Full screen on the monitor the window is on, or back to the window
    /// (or tab) it came from.
    procedure SetFullScreen(AOn: Boolean);
    /// Who this session is with, shown on the left of the bar: ATitle the
    /// other PC's ID, ASub the check number, the route and the mode.
    procedure SetSessionInfo(const ATitle, ASub: string);
    /// What the other PC said about admin windows: 1 = available (the Admin
    /// rights button goes away), 0 = not available (it shows), -1 = unknown
    /// (an older Reach Out: it shows, as before).
    procedure SetAdminReady(AState: Integer);
    property FullScreen: Boolean read FFull;
    /// Gaming mode as the other PC reports it (mkGaming), plus what this side
    /// knows: ARelay = the link goes through the server, AControl = the helper
    /// has control.
    procedure SetGamingState(AAvailable, AOn, APointerHidden, ARelay,
      AControl: Boolean; ATopFps: Integer);
    /// Gaming button: AValue True = please turn gaming mode on.
    property OnGaming: TViewerBoolEvent read FOnGaming write FOnGaming;
  end;

implementation

uses
  System.IniFiles, ReachCapture, ReachMF, ReachTheme, ReachUi, ReachDialog;

{ Raw input (gaming mode). Not in Delphi's Winapi.Windows, so declared here. }
const
  WM_INPUT_RAW = $00FF;
  RID_INPUT = $10000003;
  RIM_TYPEMOUSE = 0;
  RIM_TYPEKEYBOARD = 1;
  RIDEV_REMOVE = $00000001;
  MOUSE_MOVE_ABSOLUTE = $01;
  RI_KEY_BREAK = $01;
  RI_KEY_E0 = $02;
  RI_KEY_E1 = $04;
  // usButtonFlags
  RI_LEFT_DOWN = $0001;   RI_LEFT_UP = $0002;
  RI_RIGHT_DOWN = $0004;  RI_RIGHT_UP = $0008;
  RI_MIDDLE_DOWN = $0010; RI_MIDDLE_UP = $0020;
  RI_X1_DOWN = $0040;     RI_X1_UP = $0080;
  RI_X2_DOWN = $0100;     RI_X2_UP = $0200;
  RI_WHEEL = $0400;
  RI_HWHEEL = $0800;

type
  TRawInputDeviceRec = record
    usUsagePage: Word;
    usUsage: Word;
    dwFlags: DWORD;
    hwndTarget: HWND;
  end;
  TRawInputHeaderRec = record
    dwType: DWORD;
    dwSize: DWORD;
    hDevice: THandle;
    wParam: WPARAM;
  end;
  TRawMouseRec = record
    usFlags: Word;
    usPad: Word;            // the C union that follows is 4-byte aligned
    usButtonFlags: Word;
    usButtonData: Word;
    ulRawButtons: Cardinal;
    lLastX: Integer;
    lLastY: Integer;
    ulExtraInformation: Cardinal;
  end;
  TRawKeyboardRec = record
    MakeCode: Word;
    Flags: Word;
    Reserved: Word;
    VKey: Word;
    Msg: UINT;
    ExtraInformation: Cardinal;
  end;
  TRawInputRec = record
    Header: TRawInputHeaderRec;
    case Integer of
      0: (Mouse: TRawMouseRec);
      1: (Keyboard: TRawKeyboardRec);
  end;

function RegisterRawInputDevicesReach(pRawInputDevices: Pointer; uiNumDevices: UINT;
  cbSize: UINT): BOOL; stdcall; external user32 name 'RegisterRawInputDevices';
function GetRawInputDataReach(hRawInput: THandle; uiCommand: UINT; pData: Pointer;
  var pcbSize: UINT; cbSizeHeader: UINT): UINT; stdcall;
  external user32 name 'GetRawInputData';

const
  RecordFps = 15;

function DefaultRecordFolder: string;
begin
  Result := IncludeTrailingPathDelimiter(GetEnvironmentVariable('USERPROFILE')) +
    'Videos\Reach Out';
end;

const
  // Windows 10 2004+: screen captures skip this window as if it were not there
  WDA_EXCLUDEFROMCAPTURE = $11;

function SetWindowDisplayAffinityReach(hWnd: HWND; dwAffinity: DWORD): BOOL;
  stdcall; external user32 name 'SetWindowDisplayAffinity';

{ TViewerForm }

constructor TViewerForm.CreateViewer(const ACaption: string);

  // Flat buttons with a small icon, left to right (LayoutBar places them);
  // they never take the keyboard focus, so keys keep going to the other PC
  function AddButton(const AGlyph, AText, AHint: string; AClick: TNotifyEvent): TBarButton;
  begin
    Result := TBarButton.Create(Self);
    Result.Parent := FBar;
    Result.Glyph := AGlyph;
    Result.Caption := AText;
    Result.Hint := AHint;  // also names the button when it shows only its icon
    Result.ShowHint := True;
    Result.OnClick := AClick;
    Result.SetBounds(0, BarButtonTop, 100, 30);
    FBarItems := FBarItems + [TControl(Result)];
  end;

  procedure AddGap;
  var
    B: TBevel;
  begin
    // Ends a group of buttons: each group sits on its own rounded tray
    // (LayoutBar measures them, BarPaint draws them)
    B := TBevel.Create(Self);
    B.Parent := FBar;
    B.Shape := bsSpacer;
    B.SetBounds(0, 10, 2, 20);
    FBarItems := FBarItems + [TControl(B)];
  end;

var
  I: Integer;
  Item: TMenuItem;
begin
  inherited CreateNew(nil);
  Caption := ACaption;
  Width := 1280;
  Height := 760;
  Position := poScreenCenter;
  Color := PictureBackColor;
  KeyPreview := True;  // every key goes to the other PC, even with a button focused

  // The session bar, in the main window's look: a card-coloured header with
  // who you are helping on the left, the tools on rounded trays, and a red
  // Disconnect pill on the right
  FBar := TPanel.Create(Self);
  FBar.Parent := Self;
  FBar.Align := alTop;
  FBar.Height := BarHeightPx;
  FBar.BevelOuter := bvNone;
  FBar.ParentBackground := False;
  FBar.StyleElements := [];  // our own colours, day and night (UiCardColor)
  FBar.Color := UiPageColor;
  // Drawn first, so the buttons paint over it: background, partner, trays
  FBarPaint := TPaintBox.Create(Self);
  FBarPaint.Parent := FBar;
  FBarPaint.Align := alClient;
  FBarPaint.OnPaint := BarPaint;
  FInfoTitle := 'Connecting...';
  FFps := -1;
  FFpsTimer := TTimer.Create(Self);
  FFpsTimer.Interval := 1000;
  FFpsTimer.OnTimer := FpsTick;
  AddButton(icoChat, 'Chat && files', 'Chat, clipboard and files with the other PC',
    ChatClick);
  AddButton(icoSend, 'Send files', 'Send files to the other PC (or drop them on ' +
    'the picture)', FilesClick);
  AddGap;
  FScreenBox := TComboBox.Create(Self);
  FScreenBox.Parent := FBar;
  FScreenBox.Style := csDropDownList;
  FScreenBox.SetBounds(0, BarButtonTop + 4, 130, 23);
  FScreenBox.TabStop := False;
  FScreenBox.Items.Add('Main screen');
  FScreenBox.ItemIndex := 0;
  FScreenBox.Enabled := False;  // until the other PC lists its screens
  FScreenBox.OnChange := ScreenChange;
  FBarItems := FBarItems + [TControl(FScreenBox)];
  FViewBtn := AddButton(icoZoom, 'View', 'Fit the picture to the window (smooth or ' +
    'sharp), or show it at its original size', ViewClick);
  FFullBtn := AddButton(icoFullScreen, 'Full screen', 'Use the whole screen for the ' +
    'other PC (F11); F11 again, or the bar at the top, goes back', FullClick);
  FFullBtn.FitText := 'Full screen';
  // Gaming mode: more frames a second when the screen and the link allow it,
  // and mouse and keyboard as a game wants them (free, direct link only)
  FGameBtn := AddButton(#$E7FC, 'Gaming', 'Gaming mode: as little delay as ' +
    'possible, up to 120 frames a second when the other screen and the link ' +
    'allow it, and the mouse held in the picture while a game uses it ' +
    '(Ctrl+Alt+G frees it). Needs the direct link.', GameClick);
  FGameBtn.FitText := 'Gaming on';
  FLockForce := -1;
  FGameTimer := TTimer.Create(Self);
  FGameTimer.Enabled := False;
  FGameTimer.Interval := 50;
  FGameTimer.OnTimer := GameTick;
  AddGap;
  FMuteBtn := AddButton(icoSound, 'Mute', 'Hear the other PC''s sound, or mute it',
    MuteClick);
  FMuteBtn.FitText := 'Sound on';  // its other caption
  // Admin rights: hidden by SetAdminReady once the other PC says it already
  // has admin windows (elevated, or the support service); old versions that
  // do not say keep it
  FElevateBtn := AddButton(icoShield, 'Admin rights', 'Admin windows (installers, ' +
    'settings, UAC prompts) on the other PC are not available yet. Click to ask ' +
    'the other PC to restart Reach Out as administrator: the person there ' +
    'answers a Windows prompt, then Reach Out connects again by itself.',
    ElevateClick);
  // Ctrl+Alt+Del for the other PC (sign-in screen, lock screen); the keys
  // Ctrl+Alt+End do the same
  AddButton(#$E72E, 'Ctrl+Alt+Del', 'Send Ctrl+Alt+Del to the other PC, e.g. to ' +
    'sign in or unlock (Ctrl+Alt+End on the keyboard does the same)', CadClick);
  AddButton(icoRestart, 'Restart PC', 'Restart the other PC; Reach Out connects ' +
    'again when it is back', RestartClick);
  FRecBtn := AddButton(icoRecord, 'Record', 'Record this session to a video file ' +
    '(Pro)', RecClick);
  FRecBtn.FitText := 'Record';  // also while it says Stop
  FRecBtn.GlyphColor := $00481DE1;  // a red dot (#E11D48)
  // Last, so that hiding it leaves no gap: only with more than one screen
  FThumbBtn := AddButton(icoScreens, 'Show screens', 'Little pictures of the other ' +
    'PC''s screens', ThumbToggleClick);  // caption set by UpdateStrip
  FThumbBtn.FitText := 'Hide screens';
  FThumbBtn.Visible := False;
  // Disconnect, on the far right of the bar
  FCloseBtn := TBarButton.Create(Self);
  FCloseBtn.Parent := FBar;
  FCloseBtn.Glyph := icoClose;
  FCloseBtn.Caption := 'Disconnect';
  FCloseBtn.Hint := 'End the session with this PC';
  FCloseBtn.ShowHint := True;
  FCloseBtn.Danger := True;
  FCloseBtn.Filled := True;
  FCloseBtn.OnClick := DisconnectClick;
  FCloseBtn.FitWidth;
  FCloseBtn.Height := 30;
  FCloseBtn.Align := alRight;
  FCloseBtn.AlignWithMargins := True;
  FCloseBtn.Margins.SetBounds(4, BarButtonTop, 12, BarHeightPx - BarButtonTop - 30);
  FRecTimer := TTimer.Create(Self);
  FRecTimer.Enabled := False;
  FRecTimer.Interval := 1000 div RecordFps;
  FRecTimer.OnTimer := RecTick;

  // Sending progress: name, bar and Cancel, shown only while sending
  FXfer := TPanel.Create(Self);
  FXfer.Parent := FBar;
  FXfer.Align := alRight;
  FXfer.AlignWithMargins := True;  // in the command row only
  FXfer.Margins.SetBounds(0, 1, 0, BarHeightPx - CmdRowH + 1);
  FXfer.Width := 360;
  FXfer.BevelOuter := bvNone;
  FXfer.ParentBackground := False;
  FXfer.StyleElements := [];
  FXfer.Color := FBar.Color;
  FXfer.Visible := False;
  FXferLabel := TLabel.Create(Self);
  FXferLabel.Parent := FXfer;
  FXferLabel.AutoSize := False;
  FXferLabel.SetBounds(0, BarButtonTop - 4, 270, 15);
  FXferLabel.EllipsisPosition := epEndEllipsis;
  FXferBar := TProgressBar.Create(Self);
  FXferBar.Parent := FXfer;
  FXferBar.SetBounds(0, BarButtonTop + 13, 270, 12);
  FXferBar.Max := 1000;
  with TBarButton.Create(Self) do
  begin
    Parent := FXfer;
    Glyph := icoClose;
    Caption := 'Cancel';
    OnClick := CancelSendClick;
    FitWidth;
    SetBounds(278, BarButtonTop, Width, 30);
  end;

  // Strip with the other PC's screens; filled by SetScreens
  // Floats over the picture; drag it by its title line to put it elsewhere
  FStrip := TPanel.Create(Self);
  FStrip.Parent := Self;
  FStrip.Align := alNone;
  FStrip.SetBounds(16, FBar.Height + 16, 360, 118);
  FStrip.BevelOuter := bvNone;
  FStrip.ParentBackground := False;
  FStrip.Color := $00302820;
  FStrip.Font.Color := clWhite;
  FStrip.Font.Name := 'Segoe UI';
  FStrip.Font.Height := -11;
  FStrip.Caption := '';
  FStrip.Cursor := crSizeAll;
  FStrip.OnMouseDown := StripMouseDown;
  with TLabel.Create(Self) do
  begin
    Parent := FStrip;
    SetBounds(8, 2, 300, 14);
    Caption := 'Screens of the other PC  (drag here to move)';
    Font.Color := clSilver;
    Cursor := crSizeAll;
    OnMouseDown := StripMouseDown;
  end;
  FStrip.Visible := False;
  FStripOpen := True;

  // View menu
  FViewMenu := TPopupMenu.Create(Self);
  for I := vmFitSmooth to vmOriginal do
  begin
    Item := TMenuItem.Create(FViewMenu);
    case I of
      vmFitSmooth: Item.Caption := 'Fit to window, smooth (best for text)';
      vmFitSharp: Item.Caption := 'Fit to window, sharp pixels';
      vmOriginal: Item.Caption := 'Original size (1:1), move the mouse to an edge to scroll';
    end;
    Item.Tag := I;
    Item.RadioItem := True;
    Item.GroupIndex := 1;
    Item.OnClick := ViewItemClick;
    FViewMenu.Items.Add(Item);
  end;
  FPanTimer := TTimer.Create(Self);
  FPanTimer.Enabled := False;
  FPanTimer.Interval := 25;
  FPanTimer.OnTimer := PanTick;

  // Full screen: a slim bar at the top centre with the way back to the window
  // and the live frames per second. It stays on show; only in gaming mode it
  // hides and comes back while the mouse is at the top edge of the screen
  FFsBar := TPanel.Create(Self);
  FFsBar.Parent := Self;
  FFsBar.Align := alNone;
  FFsBar.BevelOuter := bvNone;
  FFsBar.ParentBackground := False;
  FFsBar.StyleElements := [];
  FFsBar.Color := FBar.Color;
  FFsBar.Caption := '';
  FFsBar.Visible := False;
  FFsBarBtn := TBarButton.Create(Self);
  FFsBarBtn.Parent := FFsBar;
  FFsBarBtn.Glyph := icoToolbar;
  FFsBarBtn.Caption := 'Tool bar';
  FFsBarBtn.Hint := 'Show or hide the full tool bar';
  FFsBarBtn.ShowHint := True;
  FFsBarBtn.OnClick := FsBarToggleClick;
  FFsBarBtn.FitWidth;
  FFsBarBtn.SetBounds(4, 2, FFsBarBtn.Width, 24);
  with TBarButton.Create(Self) do
  begin
    Parent := FFsBar;
    Glyph := icoBackToWindow;
    Caption := 'Back to window';
    Hint := 'Leave full screen (F11)';
    ShowHint := True;
    OnClick := FullClick;
    FitWidth;
    SetBounds(FFsBarBtn.Left + FFsBarBtn.Width + 2, 2, Width, 24);
    FFsFps := TPaintBox.Create(Self);
    FFsFps.Parent := FFsBar;
    FFsFps.SetBounds(Left + Width + 4, 2, 64, 24);
    FFsFps.OnPaint := FsFpsPaint;
    FFsBar.SetBounds(0, 0, FFsFps.Left + FFsFps.Width + 6, 28);
  end;
  FFsTimer := TTimer.Create(Self);
  FFsTimer.Enabled := False;
  FFsTimer.Interval := 200;
  FFsTimer.OnTimer := FsTick;

  FScreen := TBitmap.Create;
  FScreen.PixelFormat := pf32bit;
  FBack := TBitmap.Create;
  FBack.PixelFormat := pf32bit;
  FLastMoveX := -1;
  FLastMoveY := -1;
  OnPaint := HandlePaint;
  OnMouseMove := HandleMouseMove;
  OnMouseDown := HandleMouseDown;
  OnMouseUp := HandleMouseUp;
  OnMouseWheel := HandleWheel;
  OnKeyDown := HandleKeyDown;
  OnKeyUp := HandleKeyUp;
  OnKeyPress := HandleKeyPress;
  OnClose := HandleClose;
  OnResize := FormResized;
  SetViewMode(GViewMode);
  LayoutBar;
  ThemeForm(Self);
end;

procedure TViewerForm.LayoutBar;
const
  SepRoom = 13;  // a divider between groups: 6 px, the line, 6 px
var
  Pass: Integer;
  Compact: Boolean;
  X, Room: Integer;
  C: TControl;
  Started: Boolean;
begin
  // WinUI command bar: the buttons left to right in one row, groups split by
  // a thin divider, Disconnect on the right. The partner, the check number,
  // the frames per second and the session time are on the line under it.
  // When the window is too narrow the buttons show only their icons (their
  // hints still say what they do), so nothing ends up under Disconnect or
  // the sending progress on the right.
  if (FBar = nil) or (FCloseBtn = nil) then
    Exit;
  FBar.Color := UiPageColor;  // follows day / night
  if FXfer <> nil then
    FXfer.Color := BarLayerColor;
  if FFsBar <> nil then
    FFsBar.Color := UiCardColor;
  FInfoW := 0;
  for Pass := 0 to 1 do
  begin
    Compact := Pass = 1;
    FTrays := nil;
    X := 12;
    Started := False;
    for C in FBarItems do
    begin
      if C is TBarButton then
      begin
        TBarButton(C).Compact := Compact;
        TBarButton(C).FitWidth;
      end;
      if not C.Visible then
        Continue;
      if C is TBevel then
      begin
        // a divider only between two groups that both show
        if Started then
        begin
          FTrays := FTrays + [Rect(X + 4, (CmdRowH - 20) div 2, X + 5, (CmdRowH + 20) div 2)];
          Inc(X, SepRoom);
          Started := False;
        end;
      end
      else
      begin
        Started := True;
        if C = FScreenBox then
        begin
          C.SetBounds(X + 2, C.Top, C.Width, C.Height);
          Inc(X, C.Width + 6);
        end
        else
        begin
          C.SetBounds(X, C.Top, C.Width, C.Height);
          Inc(X, C.Width + 2);
        end;
      end;
    end;
    // a divider left over at the end (the last group hidden) is not drawn
    if (not Started) and (Length(FTrays) > 0) then
      SetLength(FTrays, Length(FTrays) - 1);
    FCloseBtn.Compact := Compact;
    FCloseBtn.FitWidth;
    Room := FBar.ClientWidth - FCloseBtn.Width - 24;
    if (FXfer <> nil) and FXfer.Visible then
      Dec(Room, FXfer.Width);
    if X <= Room then
      Break;
  end;
  if FBarPaint <> nil then
    FBarPaint.Invalidate;
end;

function TViewerForm.BarLayerColor: TColor;
begin
  // The command row: a layer a little lighter than the page (by night a
  // little lighter than the dark page)
  if GDark then
    Result := $002C2C2C
  else
    Result := $00FAF8F7;
end;

procedure TViewerForm.BarPaint(Sender: TObject);
var
  Cv: TCanvas;
  R, T: TRect;
  Tray: TRect;
  X, W: Integer;
  S: string;
  Back, Ink: TColor;
  Secs: UInt64;
begin
  Cv := FBarPaint.Canvas;
  R := FBarPaint.ClientRect;
  Cv.Brush.Style := bsSolid;
  Cv.Brush.Color := UiPageColor;
  Cv.FillRect(R);
  // The command row, with a hairline above and under it
  Cv.Brush.Color := BarLayerColor;
  Cv.FillRect(Rect(0, 0, R.Right, CmdRowH));
  Cv.Pen.Style := psSolid;
  Cv.Pen.Width := 1;
  Cv.Pen.Color := UiBorderColor;
  Cv.MoveTo(0, 0);
  Cv.LineTo(R.Right, 0);
  Cv.MoveTo(0, CmdRowH - 1);
  Cv.LineTo(R.Right, CmdRowH - 1);
  // Dividers between the groups of buttons
  Cv.Brush.Color := UiBorderColor;
  for Tray in FTrays do
    Cv.FillRect(Tray);
  // The info line: who, how (check number, route, mode), the frames per
  // second, the picture's size, and on the right how long the session runs
  X := 16;
  T := Rect(X, CmdRowH, R.Right - 16, R.Bottom);
  Cv.Brush.Style := bsClear;
  Cv.Font.Name := 'Segoe UI Semibold';
  Cv.Font.Height := -12;
  Cv.Font.Style := [];
  Cv.Font.Color := UiTextColor;
  S := FInfoTitle;
  W := Cv.TextWidth(S);
  T.Left := X;
  DrawText(Cv.Handle, PChar(S), -1, T, DT_LEFT or DT_VCENTER or DT_SINGLELINE or
    DT_END_ELLIPSIS or DT_NOPREFIX);
  Inc(X, W);
  Cv.Font.Name := 'Segoe UI';
  Cv.Font.Color := UiMutedColor;
  if FInfoSub <> '' then
  begin
    S := '  ' + #$00B7 + '  ' + FInfoSub;
    W := Cv.TextWidth(S);
    T.Left := X;
    DrawText(Cv.Handle, PChar(S), -1, T, DT_LEFT or DT_VCENTER or DT_SINGLELINE or
      DT_END_ELLIPSIS or DT_NOPREFIX);
    Inc(X, W);
  end;
  // Frames per second: a small tinted badge (green smooth, amber slow, red
  // very slow, grey until the first picture)
  Inc(X, 14);
  FpsLook(S, Ink, Back);
  Cv.Font.Name := 'Segoe UI Semibold';
  Cv.Font.Height := -11;
  W := Cv.TextWidth(S) + 14;
  if X + W < R.Right - 140 then
  begin
    Cv.Brush.Style := bsSolid;
    Cv.Brush.Color := Back;
    Cv.Pen.Color := Back;
    Tray := Rect(X, CmdRowH + (R.Bottom - CmdRowH - 20) div 2, X + W,
      CmdRowH + (R.Bottom - CmdRowH - 20) div 2 + 20);
    Cv.RoundRect(Tray.Left, Tray.Top, Tray.Right, Tray.Bottom, 8, 8);
    Cv.Brush.Style := bsClear;
    Cv.Font.Color := Ink;
    DrawText(Cv.Handle, PChar(S), -1, Tray, DT_CENTER or DT_VCENTER or DT_SINGLELINE or
      DT_NOPREFIX);
    Inc(X, W + 14);
    // The other PC's screen size
    if (FScreen <> nil) and (FScreen.Width > 0) and (FScreen.Height > 0) then
    begin
      Cv.Font.Name := 'Segoe UI';
      Cv.Font.Height := -12;
      Cv.Font.Color := UiMutedColor;
      S := IntToStr(FScreen.Width) + ' ' + #$00D7 + ' ' + IntToStr(FScreen.Height);
      T.Left := X;
      if X + Cv.TextWidth(S) < R.Right - 140 then
        DrawText(Cv.Handle, PChar(S), -1, T, DT_LEFT or DT_VCENTER or DT_SINGLELINE or
          DT_NOPREFIX);
    end;
  end;
  // How long the session runs, on the right
  if FSessionStart <> 0 then
  begin
    Secs := (GetTickCount64 - FSessionStart) div 1000;
    S := Format('Session %.2d:%.2d:%.2d', [Secs div 3600, (Secs div 60) mod 60, Secs mod 60]);
    Cv.Font.Name := 'Segoe UI';
    Cv.Font.Height := -12;
    Cv.Font.Color := UiMutedColor;
    T := Rect(R.Right - 16 - Cv.TextWidth(S), CmdRowH, R.Right - 16, R.Bottom);
    if T.Left > X then
      DrawText(Cv.Handle, PChar(S), -1, T, DT_RIGHT or DT_VCENTER or DT_SINGLELINE or
        DT_NOPREFIX);
  end;
  Cv.Brush.Style := bsSolid;
end;

procedure TViewerForm.FpsLook(out AText: string; out AInk, ABack: TColor);
begin
  // The frames per second badge: green smooth, amber slow, red very slow,
  // grey until the first picture
  if FFps < 0 then
    AText := '- FPS'
  else
    AText := IntToStr(FFps) + ' FPS';
  if FFps < 0 then
  begin
    AInk := UiMutedColor;
    if GDark then
      ABack := $00383838
    else
      ABack := $00E6E3E0;
  end
  else if FFps >= 20 then
  begin
    if GDark then
    begin
      AInk := $005FCB6C;
      ABack := $00283A28;
    end
    else
    begin
      AInk := $000F7B0F;
      ABack := $00DDF6DF;
    end;
  end
  else if FFps >= 8 then
  begin
    if GDark then
    begin
      AInk := $0040C8F5;
      ABack := $00203540;
    end
    else
    begin
      AInk := $00005D9D;
      ABack := $00CEF4FF;
    end;
  end
  else
  begin
    if GDark then
    begin
      AInk := $00A499FF;
      ABack := $00302830;
    end
    else
    begin
      AInk := $001C2BC4;
      ABack := $00E9E4FD;
    end;
  end;
end;

procedure TViewerForm.FsFpsPaint(Sender: TObject);
var
  Cv: TCanvas;
  R: TRect;
  S: string;
  Ink, Back: TColor;
begin
  // The badge on the full screen bar, the same as on the session bar
  Cv := FFsFps.Canvas;
  R := FFsFps.ClientRect;
  Cv.Brush.Style := bsSolid;
  Cv.Brush.Color := FFsBar.Color;
  Cv.FillRect(R);
  FpsLook(S, Ink, Back);
  R.Inflate(0, -2);
  Cv.Brush.Color := Back;
  Cv.Pen.Style := psSolid;
  Cv.Pen.Width := 1;
  Cv.Pen.Color := Back;
  Cv.RoundRect(R.Left, R.Top, R.Right, R.Bottom, 8, 8);
  Cv.Brush.Style := bsClear;
  Cv.Font.Name := 'Segoe UI Semibold';
  Cv.Font.Height := -11;
  Cv.Font.Style := [];
  Cv.Font.Color := Ink;
  DrawText(Cv.Handle, PChar(S), -1, R, DT_CENTER or DT_VCENTER or DT_SINGLELINE or
    DT_NOPREFIX);
  Cv.Brush.Style := bsSolid;
end;

function TViewerForm.FpsRect: TRect;
begin
  // The whole info line (the badge, the size and the session time change)
  Result := Rect(0, CmdRowH, FBar.ClientWidth, FBar.ClientHeight);
end;

procedure TViewerForm.FpsTick(Sender: TObject);
var
  R: TRect;
begin
  // Pictures shown in the last second
  if (FFps >= 0) or (FFrameCount > 0) then
  begin
    FFps := FFrameCount;
    if FSessionStart = 0 then
      FSessionStart := GetTickCount64;  // the session time runs from the first picture
  end;
  FFrameCount := 0;
  if (FBarPaint <> nil) and FBar.Visible and FBar.HandleAllocated then
  begin
    R := FpsRect;
    InvalidateRect(FBar.Handle, @R, False);
  end;
  if (FFsFps <> nil) and FFsBar.Visible then
    FFsFps.Invalidate;
end;

procedure TViewerForm.SetSessionInfo(const ATitle, ASub: string);
begin
  if (ATitle = FInfoTitle) and (ASub = FInfoSub) then
    Exit;
  FInfoTitle := ATitle;
  FInfoSub := ASub;
  if FBarPaint <> nil then
    FBarPaint.Invalidate;
end;

destructor TViewerForm.Destroy;
begin
  if FLocked then
    ClipCursor(nil);  // never leave the helper's mouse held
  if FRawOn then
    SetRaw(False);
  StopRecording(False);  // a recording in progress is closed properly
  FRecFrame.Free;
  FScreen.Free;
  FBack.Free;
  inherited;
end;

procedure TViewerForm.FreeSafely;
begin
  if not FInDialog then
  begin
    Free;
    Exit;
  end;
  // The session is gone: no more events into it
  FOnInput := nil;
  FOnUserClose := nil;
  FOnChat := nil;
  FOnSendFiles := nil;
  FOnPickScreen := nil;
  FOnRestart := nil;
  FOnMute := nil;
  FOnShowThumbs := nil;
  FOnGetThumb := nil;
  FOnCancelSend := nil;
  FOnEdge := nil;
  FOnElevate := nil;
  FFreeAfterDialog := True;
end;

function TViewerForm.AfterDialog: Boolean;
begin
  // True when the session ended while our dialog was open: the window then
  // frees itself as soon as the click that opened the dialog has returned
  Result := FFreeAfterDialog;
  if Result then
    Release;
end;

procedure TViewerForm.FocusPicture;
begin
  // Keys belong to the other PC, so no tool bar control may keep the focus:
  // Enter would click that button again (Restart!) and arrow keys would move
  // between the controls. A plain SetFocus on the form is not enough, as the
  // VCL hands the focus straight back to the form's ActiveControl.
  ActiveControl := nil;
  // In a tab of the main window this form is a child window, which Windows
  // does not focus by itself: give it the keyboard directly
  if (Parent <> nil) and HandleAllocated and IsWindowVisible(Handle) and
    (Winapi.Windows.GetFocus <> Handle) then
    Winapi.Windows.SetFocus(Handle);
end;

procedure TViewerForm.CMWantSpecialKey(var Message: TCMWantSpecialKey);
begin
  Message.Result := 1;
end;

procedure TViewerForm.WMGetDlgCode(var Message: TWMGetDlgCode);
begin
  Message.Result := DLGC_WANTALLKEYS or DLGC_WANTARROWS or DLGC_WANTTAB or
    DLGC_WANTCHARS;
end;

procedure TViewerForm.WndProc(var Message: TMessage);
begin
  // Gaming mode: raw mouse and keyboard (DefWindowProc still has to see it)
  if Message.Msg = WM_INPUT_RAW then
  begin
    try
      HandleRawInput(Message.LParam);
    except
    end;
    inherited;
    Exit;
  end;
  // Mouse held in the picture: no pointer of our own over it
  if FLocked and (Message.Msg = WM_SETCURSOR) and
     (LoWord(Message.LParam) = HTCLIENT) then
  begin
    Winapi.Windows.SetCursor(0);
    Message.Result := 1;
    Exit;
  end;
  // In a tab: Alt+letter, a lone Alt and F10 would open the main window's
  // menu. The key itself already went to the other PC (HandleKeyDown).
  if (Parent <> nil) and ((Message.Msg = WM_SYSCHAR) or
    ((Message.Msg = WM_SYSCOMMAND) and ((Message.WParam and $FFF0) = SC_KEYMENU))) then
  begin
    Message.Result := 0;
    Exit;
  end;
  inherited;
end;

procedure TViewerForm.DisconnectClick(Sender: TObject);
begin
  RequestClose;
end;

procedure TViewerForm.CreateWnd;
begin
  inherited;
  // Keep this window out of every screen capture. When both Reach windows run
  // on the same PC (testing, or an admin Reach next to a normal one), the
  // other side would otherwise capture this viewer showing itself, again and
  // again: a picture that flashes and jumps up and down. Older Windows simply
  // ignores the request.
  SetWindowDisplayAffinityReach(Handle, WDA_EXCLUDEFROMCAPTURE);
  DragAcceptFiles(Handle, True);  // drop files on the picture to send them
  // Full screen moves this form out of its tab, which makes a new window:
  // raw input must follow it
  if FRawOn then
  begin
    FRawOn := False;
    SetRaw(True);
  end;
end;

function TViewerForm.BarHeight: Integer;
begin
  if (FBar <> nil) and FBar.Visible then
    Result := FBar.Height
  else
    Result := 0;
end;

procedure TViewerForm.SetScreens(ACount, AMain: Integer);
var
  I: Integer;
  S: string;
begin
  FScreenBox.Items.Clear;
  for I := 0 to ACount - 1 do
  begin
    S := 'Screen ' + IntToStr(I + 1);
    if I = AMain then
      S := S + ' (main)';
    FScreenBox.Items.Add(S);
  end;
  if (AMain >= 0) and (AMain < ACount) then
    FScreenBox.ItemIndex := AMain;
  FScreenBox.Enabled := ACount > 1;
  FCurrentScreen := AMain;
  // One little picture per screen, to click on
  for I := 0 to High(FThumbBoxes) do
    FThumbBoxes[I].Free;
  SetLength(FThumbBoxes, 0);
  if ACount > 1 then
  begin
    SetLength(FThumbBoxes, ACount);
    for I := 0 to ACount - 1 do
    begin
      FThumbBoxes[I] := TPaintBox.Create(Self);
      FThumbBoxes[I].Parent := FStrip;
      FThumbBoxes[I].SetBounds(8 + I * 176, 20, 168, 90);
      FThumbBoxes[I].Tag := I;
      FThumbBoxes[I].Cursor := crHandPoint;
      FThumbBoxes[I].OnPaint := ThumbPaint;
      FThumbBoxes[I].OnClick := ThumbClick;
    end;
  end;
  FThumbBtn.Visible := ACount > 1;
  LayoutBar;
  if ACount > 1 then
    FStrip.Width := 8 + ACount * 176;
  UpdateStrip;
end;

procedure TViewerForm.UpdateStrip;
var
  Show: Boolean;
begin
  Show := FStripOpen and (Length(FThumbBoxes) > 1);
  if FStrip.Visible <> Show then
  begin
    FStrip.Visible := Show;
    if Show then
    begin
      KeepStripInside;
      FStrip.BringToFront;
    end
    else if HandleAllocated then
      InvalidateRect(Handle, nil, False);  // paint the picture where it was
  end;
  if FStripOpen then
    FThumbBtn.Caption := 'Hide screens'
  else
    FThumbBtn.Caption := 'Show screens';
  // Only ask the other PC for the little pictures while they are on show
  if Assigned(FOnShowThumbs) then
    FOnShowThumbs(Self, Show);
end;

procedure TViewerForm.CreateParams(var Params: TCreateParams);
begin
  inherited;
  // The picture is painted with one copy over the whole window; leave out the
  // floating screens box, or it would flicker
  Params.Style := Params.Style or WS_CLIPCHILDREN;
end;

procedure TViewerForm.StripMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  // Drag the screens box anywhere over the picture
  if Button <> mbLeft then
    Exit;
  ReleaseCapture;
  SendMessage(FStrip.Handle, WM_SYSCOMMAND, $F012, 0);  // SC_MOVE by mouse
  KeepStripInside;
  FocusPicture;
end;

procedure TViewerForm.KeepStripInside;
var
  L, T: Integer;
begin
  // Never lose the box off the window or under the tool bar
  L := EnsureRange(FStrip.Left, 0, Max(ClientWidth - FStrip.Width, 0));
  T := EnsureRange(FStrip.Top, BarHeight, Max(ClientHeight - FStrip.Height,
    BarHeight));
  if (L <> FStrip.Left) or (T <> FStrip.Top) then
    FStrip.SetBounds(L, T, FStrip.Width, FStrip.Height);
end;

procedure TViewerForm.FormResized(Sender: TObject);
begin
  LayoutBar;
  if (FStrip <> nil) and FStrip.Visible then
    KeepStripInside;
  PlaceFsBar;
end;

procedure TViewerForm.ViewClick(Sender: TObject);
var
  P: TPoint;
  I: Integer;
begin
  FocusPicture;
  for I := 0 to FViewMenu.Items.Count - 1 do
    FViewMenu.Items[I].Checked := FViewMenu.Items[I].Tag = FViewMode;
  P := FViewBtn.ClientToScreen(Point(0, FViewBtn.Height));
  FViewMenu.Popup(P.X, P.Y);
end;

procedure TViewerForm.ViewItemClick(Sender: TObject);
var
  Ini: TIniFile;
begin
  SetViewMode((Sender as TMenuItem).Tag);
  GViewMode := FViewMode;  // the next session starts the same way
  if GViewIni <> '' then
    try
      Ini := TIniFile.Create(GViewIni);
      try
        Ini.WriteInteger('Viewer', 'Scale', FViewMode);
      finally
        Ini.Free;
      end;
    except
      // not saved; it still applies to this session
    end;
  FocusPicture;
end;

procedure TViewerForm.SetViewMode(AMode: Integer);
begin
  if (AMode < vmFitSmooth) or (AMode > vmOriginal) then
    AMode := vmFitSmooth;
  FViewMode := AMode;
  case AMode of
    vmFitSharp: FViewBtn.Caption := 'View: sharp';
    vmOriginal: FViewBtn.Caption := 'View: 1:1';
  else
    FViewBtn.Caption := 'View: fit';
  end;
  FViewBtn.FitText := 'View: sharp';
  FScroll := Point(0, 0);
  FPanTimer.Enabled := AMode = vmOriginal;
  LayoutBar;
  if HandleAllocated then
    InvalidateRect(Handle, nil, False);
end;

procedure TViewerForm.PanTick(Sender: TObject);
const
  Edge = 28;  // pixels from the edge where scrolling starts
var
  P: TPoint;
  DX, DY, Top: Integer;
  Old: TPoint;
  Root: HWND;
begin
  // Original size: the picture scrolls while the mouse rests against an edge
  // of the window, faster the closer it is
  if not HandleAllocated or not IsWindowVisible(Handle) or (FScreen.Width = 0) then
    Exit;
  Root := GetAncestor(Handle, GA_ROOT);
  if GetForegroundWindow <> Root then
    Exit;
  P := ScreenToClient(Mouse.CursorPos);
  Top := BarHeight;
  if (P.X < 0) or (P.Y < Top) or (P.X >= ClientWidth) or (P.Y >= ClientHeight) then
    Exit;
  if FFsBar.Visible and PtInRect(FFsBar.BoundsRect, P) then
    Exit;
  DX := 0;
  DY := 0;
  if P.X < Edge then
    DX := -(Edge - P.X)
  else if P.X >= ClientWidth - Edge then
    DX := Edge - (ClientWidth - 1 - P.X);
  if P.Y < Top + Edge then
    DY := -(Edge - (P.Y - Top))
  else if P.Y >= ClientHeight - Edge then
    DY := Edge - (ClientHeight - 1 - P.Y);
  if (DX = 0) and (DY = 0) then
    Exit;
  Old := FScroll;
  Inc(FScroll.X, DX div 2 + Sign(DX) * 2);
  Inc(FScroll.Y, DY div 2 + Sign(DY) * 2);
  UpdateDest;  // keeps FScroll inside the picture
  if (FScroll.X <> Old.X) or (FScroll.Y <> Old.Y) then
  begin
    InvalidateRect(Handle, nil, False);
    // The same window point is now over another spot of the other PC
    HandleMouseMove(Self, [], P.X, P.Y);
  end;
end;

procedure TViewerForm.FullClick(Sender: TObject);
begin
  if HandleAllocated then
    PostMessage(Handle, WM_USER + $321, 0, 0);
end;

procedure TViewerForm.WMToggleFull(var Message: TMessage);
begin
  SetFullScreen(not FFull);
end;

procedure TViewerForm.FsBarToggleClick(Sender: TObject);
begin
  FBar.Visible := not FBar.Visible;
  if FBar.Visible then
    FBar.Top := 0;
  LayoutBar;
  PlaceFsBar;
  InvalidateRect(Handle, nil, False);
  FocusPicture;
end;

procedure TViewerForm.PlaceFsBar;
begin
  if (FFsBar = nil) or not FFull then
    Exit;
  FFsBar.SetBounds((ClientWidth - FFsBar.Width) div 2, BarHeight, FFsBar.Width,
    FFsBar.Height);
end;

procedure TViewerForm.FsTick(Sender: TObject);
var
  P: TPoint;
  Near: Boolean;
  R: TRect;
begin
  if not FFull or not HandleAllocated then
    Exit;
  P := ScreenToClient(Mouse.CursorPos);
  R := FFsBar.BoundsRect;
  R.Inflate(12, 12);
  // Outside gaming mode the bar always shows; in gaming mode only while the
  // mouse is at the top edge or on the bar (it would cover the game)
  Near := (not FGameOn) or
    ((P.Y >= 0) and (P.Y <= BarHeight + 3) and (P.X >= 0) and (P.X < ClientWidth)) or
    (FFsBar.Visible and PtInRect(R, P));
  if Near then
  begin
    FFsSeen := GetTickCount64;
    if not FFsBar.Visible then
    begin
      PlaceFsBar;
      FFsBar.Visible := True;
      FFsBar.BringToFront;
    end;
  end
  else if FFsBar.Visible and (GetTickCount64 > FFsSeen + 2000) then
  begin
    FFsBar.Visible := False;
    InvalidateRect(Handle, nil, False);  // the picture where the bar was
  end;
end;

procedure TViewerForm.SetFullScreen(AOn: Boolean);
var
  Mon: TMonitor;
begin
  if AOn = FFull then
    Exit;
  if AOn then
  begin
    Mon := Screen.MonitorFromWindow(Handle);
    FHomeParent := Parent;
    FHomeBorder := BorderStyle;
    FHomeState := WindowState;
    if FHomeParent = nil then
    begin
      if WindowState <> wsNormal then
        WindowState := wsNormal;
      FHomeBounds := BoundsRect;
    end;
    FFull := True;
    if FHomeParent <> nil then
    begin
      // Out of the main window's tab, as a window of its own for now
      Align := alNone;
      Parent := nil;
    end;
    Position := poDesigned;
    BorderStyle := bsNone;
    BoundsRect := Mon.BoundsRect;
    FBar.Visible := False;
    FFullBtn.Caption := 'Window';
    FFullBtn.Glyph := icoBackToWindow;
    Visible := True;
    BringToFront;
    SetForegroundWindow(Handle);
    // Show the way back for a moment, then only at the top edge
    FFsSeen := GetTickCount64 + 1500;
    PlaceFsBar;
    FFsBar.Visible := True;
    FFsBar.BringToFront;
    FFsTimer.Enabled := True;
  end
  else
  begin
    FFull := False;
    FFsTimer.Enabled := False;
    FFsBar.Visible := False;
    FBar.Visible := True;
    FBar.Top := 0;
    FFullBtn.Caption := 'Full screen';
    FFullBtn.Glyph := icoFullScreen;
    if FHomeParent <> nil then
    begin
      BorderStyle := bsNone;
      Parent := FHomeParent;
      Align := alClient;
      Visible := True;
    end
    else
    begin
      BorderStyle := FHomeBorder;
      BoundsRect := FHomeBounds;
      if FHomeState = wsMaximized then
        WindowState := wsMaximized;
    end;
    FHomeParent := nil;
  end;
  LayoutBar;
  if (FStrip <> nil) and FStrip.Visible then
    KeepStripInside;
  if HandleAllocated then
    InvalidateRect(Handle, nil, False);
  FocusPicture;
end;

procedure TViewerForm.ThumbToggleClick(Sender: TObject);
begin
  FocusPicture;
  FStripOpen := not FStripOpen;
  UpdateStrip;
end;

procedure TViewerForm.ThumbChanged(AIndex: Integer);
begin
  if (AIndex >= 0) and (AIndex < Length(FThumbBoxes)) then
    FThumbBoxes[AIndex].Invalidate;
end;

procedure TViewerForm.ThumbPaint(Sender: TObject);
var
  Box: TPaintBox;
  Bmp: TBitmap;
  R, Pic: TRect;
  Scale: Double;
  W, H: Integer;
begin
  Box := Sender as TPaintBox;
  R := Box.ClientRect;
  Box.Canvas.Brush.Color := clBlack;
  Box.Canvas.FillRect(R);
  Bmp := nil;
  if Assigned(FOnGetThumb) then
    Bmp := FOnGetThumb(Box.Tag);
  if (Bmp <> nil) and (Bmp.Width > 0) and (Bmp.Height > 0) then
  begin
    Scale := Min((R.Width - 4) / Bmp.Width, (R.Height - 4) / Bmp.Height);
    W := Round(Bmp.Width * Scale);
    H := Round(Bmp.Height * Scale);
    Pic := Bounds((R.Width - W) div 2, (R.Height - H) div 2, W, H);
    SetStretchBltMode(Box.Canvas.Handle, HALFTONE);
    SetBrushOrgEx(Box.Canvas.Handle, 0, 0, nil);
    Box.Canvas.StretchDraw(Pic, Bmp);
  end;
  // Label, and a blue frame around the screen being shown
  Box.Canvas.Brush.Style := bsClear;
  Box.Canvas.Font.Color := clWhite;
  Box.Canvas.Font.Name := 'Segoe UI';
  Box.Canvas.Font.Height := -11;
  if Box.Tag = FCurrentScreen then
    Box.Canvas.TextOut(6, R.Height - 18, Format('Screen %d (shown)', [Box.Tag + 1]))
  else
    Box.Canvas.TextOut(6, R.Height - 18, Format('Screen %d', [Box.Tag + 1]));
  // White frame; a thicker one around the screen being shown
  Box.Canvas.Pen.Color := clWhite;
  if Box.Tag = FCurrentScreen then
    Box.Canvas.Pen.Width := 4
  else
    Box.Canvas.Pen.Width := 2;
  Box.Canvas.Brush.Style := bsClear;
  Box.Canvas.Rectangle(1, 1, R.Width - 1, R.Height - 1);
  Box.Canvas.Brush.Style := bsSolid;
  Box.Canvas.Pen.Width := 1;
end;

procedure TViewerForm.ThumbClick(Sender: TObject);
var
  I: Integer;
begin
  I := (Sender as TPaintBox).Tag;
  if I < FScreenBox.Items.Count then
  begin
    FScreenBox.ItemIndex := I;
    ScreenChange(Sender);
  end;
end;

procedure TViewerForm.RecClick(Sender: TObject);
var
  W, H: Integer;
  Folder: string;
begin
  FocusPicture;
  if FRec <> nil then
  begin
    StopRecording(True);
    Exit;
  end;
  if not GProLicense then
  begin
    FInDialog := True;
    try
      ReachMessageDlg('Recording sessions is part of the paid (Pro) license. Help > ' +
        'License in the main window shows how to get one.', mtInformation, [mbOK], 0);
    finally
      FInDialog := False;
    end;
    AfterDialog;  // frees the window if the session ended meanwhile
    Exit;
  end;
  if (FScreen.Width < 16) or (FScreen.Height < 16) then
  begin
    ReachMessageDlg('There is no picture to record yet.', mtInformation, [mbOK], 0);
    Exit;
  end;
  // The size of the other screen, at most 1920 wide
  W := FScreen.Width;
  H := FScreen.Height;
  if W > 1920 then
  begin
    H := Round(H * 1920 / W);
    W := 1920;
  end;
  Folder := GRecordFolder;
  if Folder = '' then
    Folder := DefaultRecordFolder;
  ForceDirectories(Folder);
  FRecFile := IncludeTrailingPathDelimiter(Folder) + 'Reach Out ' +
    FormatDateTime('yyyy-mm-dd hh.nn.ss', Now) + '.mp4';
  try
    FRec := TMP4Recorder.Create(FRecFile, W, H, RecordFps);
  except
    on E: Exception do
    begin
      FRec := nil;
      ReachMessageDlg('Recording could not start: ' + E.Message, mtError, [mbOK], 0);
      Exit;
    end;
  end;
  if FRecFrame = nil then
  begin
    FRecFrame := TBitmap.Create;
    FRecFrame.PixelFormat := pf32bit;
  end;
  FRecFrame.SetSize(TMP4Recorder(FRec).Width, TMP4Recorder(FRec).Height);
  FRecBtn.Caption := 'Stop';
  FRecBtn.Glyph := icoStop;  // a red square while recording
  FRecTimer.Enabled := True;
  RecTick(nil);
end;

procedure TViewerForm.RecTick(Sender: TObject);
var
  Row0: PByte;
begin
  if FRec = nil then
    Exit;
  // The current picture, scaled to the recording's size (the other PC may
  // switch screens or resolution while recording)
  SetStretchBltMode(FRecFrame.Canvas.Handle, HALFTONE);
  SetBrushOrgEx(FRecFrame.Canvas.Handle, 0, 0, nil);
  if (FScreen.Width > 0) and (FScreen.Height > 0) then
    StretchBlt(FRecFrame.Canvas.Handle, 0, 0, FRecFrame.Width, FRecFrame.Height,
      FScreen.Canvas.Handle, 0, 0, FScreen.Width, FScreen.Height, SRCCOPY);
  try
    Row0 := FRecFrame.ScanLine[0];
    TMP4Recorder(FRec).AddFrame(Row0,
      NativeInt(FRecFrame.ScanLine[1]) - NativeInt(Row0));
  except
    on E: Exception do
    begin
      StopRecording(False);
      ReachMessageDlg('Recording stopped: ' + E.Message, mtError, [mbOK], 0);
    end;
  end;
end;

procedure TViewerForm.StopRecording(AShowWhere: Boolean);
begin
  if FRec = nil then
    Exit;
  FRecTimer.Enabled := False;
  try
    TMP4Recorder(FRec).Finish;
  except
    // still free it below
  end;
  FreeAndNil(FRec);
  if FRecBtn <> nil then
  begin
    FRecBtn.Caption := 'Record';
    FRecBtn.Glyph := icoRecord;
  end;
  if AShowWhere then
    ReachMessageDlg('Recording saved:' + sLineBreak + FRecFile, mtInformation, [mbOK], 0);
end;

procedure TViewerForm.SetAdminReady(AState: Integer);
begin
  if (FElevateBtn = nil) or (FElevateBtn.Visible = (AState <> 1)) then
    Exit;
  FElevateBtn.Visible := AState <> 1;
  LayoutBar;
end;

procedure TViewerForm.ElevateClick(Sender: TObject);
begin
  FocusPicture;
  if Assigned(FOnElevate) then
    FOnElevate(Self);
end;

procedure TViewerForm.MuteClick(Sender: TObject);
begin
  FocusPicture;
  FMuted := not FMuted;
  if FMuted then
  begin
    FMuteBtn.Caption := 'Sound on';
    FMuteBtn.Glyph := icoMute;
  end
  else
  begin
    FMuteBtn.Caption := 'Mute';
    FMuteBtn.Glyph := icoSound;
  end;
  if Assigned(FOnMute) then
    FOnMute(Self, FMuted);
end;

procedure TViewerForm.CancelSendClick(Sender: TObject);
begin
  FocusPicture;
  if Assigned(FOnCancelSend) then
    FOnCancelSend(Self);
end;

procedure TViewerForm.SetTransfer(const AName: string; ADone, ATotal: Int64;
  ALeft: Integer);
var
  S: string;
begin
  if ATotal <= 0 then
  begin
    if FXfer.Visible then
    begin
      FXfer.Visible := False;
      LayoutBar;  // the captions may come back
    end;
    Exit;
  end;
  if AName.StartsWith('Receiving ') then
    S := AName  // files coming from the other PC
  else
    S := 'Sending ' + AName;
  if ALeft > 0 then
    S := S + Format(' (+%d more)', [ALeft]);
  FXferLabel.Caption := S;
  FXferBar.Position := Round(ADone / ATotal * 1000);
  if not FXfer.Visible then
  begin
    FXfer.Visible := True;
    LayoutBar;  // room for the progress on the right
  end;
end;

procedure TViewerForm.ScreenChange(Sender: TObject);
var
  I: Integer;
begin
  if Assigned(FOnPickScreen) and (FScreenBox.ItemIndex >= 0) then
    FOnPickScreen(Self, FScreenBox.ItemIndex);
  FCurrentScreen := FScreenBox.ItemIndex;
  for I := 0 to High(FThumbBoxes) do
    FThumbBoxes[I].Invalidate;  // move the frame to the new screen
  FocusPicture;  // keys go to the other PC again
end;

procedure TViewerForm.ChatClick(Sender: TObject);
begin
  FocusPicture;
  if Assigned(FOnChat) then
    FOnChat(Self);
end;

procedure TViewerForm.FilesClick(Sender: TObject);
var
  Dlg: TOpenDialog;
  I: Integer;
  Files: TArray<string>;
begin
  FocusPicture;
  Dlg := TOpenDialog.Create(nil);
  FInDialog := True;
  try
    Dlg.Title := 'Send files to the other PC';
    Dlg.Options := Dlg.Options + [ofAllowMultiSelect, ofFileMustExist];
    if Dlg.Execute then
    begin
      SetLength(Files, Dlg.Files.Count);
      for I := 0 to Dlg.Files.Count - 1 do
        Files[I] := Dlg.Files[I];
    end;
  finally
    FInDialog := False;
    Dlg.Free;
  end;
  if AfterDialog then
    Exit;  // the session ended meanwhile
  if (Length(Files) > 0) and Assigned(FOnSendFiles) then
    FOnSendFiles(Self, Files);
end;

procedure TViewerForm.CadClick(Sender: TObject);
begin
  FocusPicture;
  if not Assigned(FOnInput) then
    Exit;
  // The other PC turns Ctrl+Alt+End into Ctrl+Alt+Del (its support service
  // sends it); as keys, so every version understands it
  FOnInput(ikKeyDown, 0, 0, VK_CONTROL);
  FOnInput(ikKeyDown, 0, 0, VK_MENU);
  FOnInput(ikKeyDown, 0, 0, VK_END);
  FOnInput(ikKeyUp, 0, 0, VK_END);
  FOnInput(ikKeyUp, 0, 0, VK_MENU);
  FOnInput(ikKeyUp, 0, 0, VK_CONTROL);
end;

procedure TViewerForm.RestartClick(Sender: TObject);
var
  Answer: Integer;
begin
  FocusPicture;
  FInDialog := True;
  try
    Answer := ReachMessageDlg('Restart the other PC now? Unsaved work there is lost. ' +
      'Reach Out connects again once someone signs in on that PC (it works best ' +
      'when that PC keeps its ID and has unattended access on).', mtConfirmation,
      [mbYes, mbNo], 0);
  finally
    FInDialog := False;
  end;
  if AfterDialog or (Answer <> mrYes) then
    Exit;
  if Assigned(FOnRestart) then
    FOnRestart(Self);
end;

procedure TViewerForm.WMDropFiles(var Msg: TWMDropFiles);
var
  N, I, Len: Integer;
  Files: TArray<string>;
  FileName: string;
begin
  try
    N := DragQueryFile(Msg.Drop, $FFFFFFFF, nil, 0);
    for I := 0 to N - 1 do
    begin
      Len := DragQueryFile(Msg.Drop, I, nil, 0);
      SetLength(FileName, Len);
      DragQueryFile(Msg.Drop, I, PChar(FileName), Len + 1);
      if FileExists(FileName) or DirectoryExists(FileName) then  // folders too
        Files := Files + [FileName];
    end;
  finally
    DragFinish(Msg.Drop);
  end;
  Msg.Result := 0;
  if (Length(Files) > 0) and Assigned(FOnSendFiles) then
    FOnSendFiles(Self, Files);
end;

procedure TViewerForm.ShowUpdate(const ABlob: TBytes);
begin
  ApplyUpdate(FScreen, ABlob);
  Inc(FFrameCount);
  // Repaint without erasing first
  if HandleAllocated then
    InvalidateRect(Handle, nil, False);
end;

procedure TViewerForm.VideoTarget(AW, AH: Integer; out ABits: PByte;
  out AStride: Integer);
begin
  if (FScreen.Width <> AW) or (FScreen.Height <> AH) or
     (FScreen.PixelFormat <> pf32bit) then
  begin
    FScreen.PixelFormat := pf32bit;
    FScreen.SetSize(AW, AH);
  end;
  ABits := FScreen.ScanLine[0];
  if AH > 1 then
    AStride := NativeInt(FScreen.ScanLine[1]) - NativeInt(ABits)
  else
    AStride := AW * 4;
end;

procedure TViewerForm.VideoDone;
begin
  FScreen.Modified := True;
  Inc(FFrameCount);
  if HandleAllocated then
    InvalidateRect(Handle, nil, False);
end;

procedure TViewerForm.SetNotice(const AText: string);
begin
  if FNotice = AText then
    Exit;
  FNotice := AText;
  if HandleAllocated then
    InvalidateRect(Handle, nil, False);
end;

procedure TViewerForm.UpdateDest;
var
  Scale: Double;
  W, H, AreaH, L, T: Integer;
begin
  AreaH := ClientHeight - BarHeight;
  if (FScreen.Width = 0) or (FScreen.Height = 0) or (AreaH <= 0) then
  begin
    FDest := Rect(0, 0, 0, 0);
    Exit;
  end;
  if FViewMode = vmOriginal then
  begin
    // 1:1, every pixel of the other PC on one pixel here; a picture larger
    // than the window shows the part at FScroll (PanTick moves it)
    W := FScreen.Width;
    H := FScreen.Height;
    FScroll.X := EnsureRange(FScroll.X, 0, Max(W - ClientWidth, 0));
    FScroll.Y := EnsureRange(FScroll.Y, 0, Max(H - AreaH, 0));
    if W <= ClientWidth then
      L := (ClientWidth - W) div 2
    else
      L := -FScroll.X;
    if H <= AreaH then
      T := (AreaH - H) div 2
    else
      T := -FScroll.Y;
    FDest := Bounds(L, BarHeight + T, W, H);
    Exit;
  end;
  // Fit the remote screen into the window below the tool bar, keeping its
  // proportions. FDest is in window coordinates (the tool bar included).
  Scale := Min(ClientWidth / FScreen.Width, AreaH / FScreen.Height);
  W := Round(FScreen.Width * Scale);
  H := Round(FScreen.Height * Scale);
  FDest := Bounds((ClientWidth - W) div 2, BarHeight + (AreaH - H) div 2, W, H);
end;

function TViewerForm.ToRemote(X, Y: Integer; out RX, RY: SmallInt): Boolean;
begin
  UpdateDest;
  Result := (FDest.Width > 0) and (FDest.Height > 0);
  if not Result then
    Exit;
  RX := EnsureRange((X - FDest.Left) * FScreen.Width div FDest.Width,
    0, FScreen.Width - 1);
  RY := EnsureRange((Y - FDest.Top) * FScreen.Height div FDest.Height,
    0, FScreen.Height - 1);
end;

procedure TViewerForm.Emit(AKind: Byte; X, Y: Integer; AData: Integer);
var
  RX, RY: SmallInt;
begin
  if Assigned(FOnInput) and ToRemote(X, Y, RX, RY) then
    FOnInput(AKind, RX, RY, AData);
end;

procedure TViewerForm.WMEraseBkgnd(var Message: TWMEraseBkgnd);
begin
  Message.Result := 1;  // HandlePaint covers every pixel itself
end;

procedure TViewerForm.DrawNotice;
var
  R: TRect;
  H: Integer;
begin
  // A plain banner across the top, over the held picture
  if FNotice = '' then
    Exit;
  H := 44;
  R := Rect(0, 0, FBack.Width, H);
  FBack.Canvas.Brush.Color := $002090F0;  // amber
  FBack.Canvas.FillRect(R);
  FBack.Canvas.Font.Color := clWhite;
  FBack.Canvas.Font.Name := 'Segoe UI';
  FBack.Canvas.Font.Height := -16;
  FBack.Canvas.Brush.Style := bsClear;
  R.Inflate(-16, 0);
  DrawText(FBack.Canvas.Handle, PChar(FNotice), -1, R,
    DT_SINGLELINE or DT_VCENTER or DT_END_ELLIPSIS);
  FBack.Canvas.Brush.Style := bsSolid;
end;

procedure TViewerForm.HandlePaint(Sender: TObject);
var
  DC: HDC;
  Bar, AreaH: Integer;
  WaitRect: TRect;
  OnSurface: Boolean;
begin
  OnSurface := False;
  // Build the picture area off screen and show it with one copy, so the helper
  // never sees a half-drawn or blacked-out window. FBack covers the window
  // below the tool bar.
  Bar := BarHeight;
  AreaH := Max(ClientHeight - Bar, 1);
  if (FBack.Width <> ClientWidth) or (FBack.Height <> AreaH) then
    FBack.SetSize(Max(ClientWidth, 1), AreaH);
  FBack.Canvas.Brush.Color := PictureBackColor;
  FBack.Canvas.FillRect(Rect(0, 0, FBack.Width, FBack.Height));
  UpdateDest;
  if FDest.Width = 0 then
  begin
    // No picture (yet), whatever the reason: say so clearly, in the middle
    FBack.Canvas.Brush.Style := bsClear;
    FBack.Canvas.Font.Name := 'Segoe UI';
    FBack.Canvas.Font.Color := clWhite;
    FBack.Canvas.Font.Height := -26;
    WaitRect := Rect(24, FBack.Height div 2 - 60, FBack.Width - 24,
      FBack.Height div 2 - 10);
    DrawText(FBack.Canvas.Handle, 'Waiting for an image...', -1, WaitRect,
      DT_CENTER or DT_SINGLELINE or DT_VCENTER or DT_NOPREFIX);
    FBack.Canvas.Font.Color := clSilver;
    FBack.Canvas.Font.Height := -15;
    WaitRect := Rect(24, FBack.Height div 2, FBack.Width - 24,
      FBack.Height div 2 + 70);
    DrawText(FBack.Canvas.Handle, 'The other computer has not sent a picture ' +
      'yet. It appears here by itself as soon as there is one.', -1, WaitRect,
      DT_CENTER or DT_WORDBREAK or DT_NOPREFIX);
    FBack.Canvas.Brush.Style := bsSolid;
  end
  else
  begin
    DC := FBack.Canvas.Handle;
    if (FDest.Width = FScreen.Width) and (FDest.Height = FScreen.Height) then
      // 1:1 (or a window exactly the right size): a plain copy, pin sharp
    begin
      BitBlt(DC, FDest.Left, FDest.Top - Bar, FDest.Width, FDest.Height,
        FScreen.Canvas.Handle, 0, 0, SRCCOPY);
      DC := 0;
    end
    else
    begin
      // Scaled: on the graphics card with Direct2D (cubic filtering for the
      // smooth view), in a child window laid over the picture, which takes
      // about 1 ms where GDI's HALFTONE needs 6 ms or more for a 1080p
      // picture. GDI stays as the fallback, and draws while a notice banner
      // lies over the picture.
      if (FNotice = '') and ((FSurface = nil) or not FSurface.Disabled) then
      begin
        if FSurface = nil then
        begin
          FSurface := TD2DSurface.Create(Self);
          FSurface.Parent := Self;
        end;
        if (FSurface.Left <> FDest.Left) or (FSurface.Top <> FDest.Top) or
           (FSurface.Width <> FDest.Width) or (FSurface.Height <> FDest.Height) then
          FSurface.SetBounds(FDest.Left, FDest.Top, FDest.Width, FDest.Height);
        if not FSurface.Visible then
        begin
          FSurface.Visible := True;
          FSurface.SendToBack;  // tool bar, screen strip etc. stay on top
        end;
        FSurface.HandleNeeded;
        OnSurface := FSurface.Render(FScreen, FViewMode = vmFitSharp);
        if OnSurface then
          DC := 0;
      end;
    end;
    if DC <> 0 then
    begin
      // HALFTONE gives the smooth, high-quality scaling (the default); the
      // sharp choice copies plain pixels, crisper but more jagged
      if FViewMode = vmFitSharp then
        SetStretchBltMode(DC, COLORONCOLOR)
      else
        SetStretchBltMode(DC, HALFTONE);
      SetBrushOrgEx(DC, 0, 0, nil);
      StretchBlt(DC, FDest.Left, FDest.Top - Bar, FDest.Width, FDest.Height,
        FScreen.Canvas.Handle, 0, 0, FScreen.Width, FScreen.Height, SRCCOPY);
    end;
  end;
  if (FSurface <> nil) and FSurface.Visible and not OnSurface then
    FSurface.Visible := False;
  DrawNotice;
  // The surface shows the picture itself; leave its part of the window alone
  if OnSurface then
    ExcludeClipRect(Canvas.Handle, FDest.Left, FDest.Top, FDest.Right, FDest.Bottom);
  BitBlt(Canvas.Handle, 0, Bar, FBack.Width, FBack.Height, FBack.Canvas.Handle, 0, 0,
    SRCCOPY);
end;

procedure TViewerForm.HandleMouseMove(Sender: TObject; Shift: TShiftState;
  X, Y: Integer);
var
  RX, RY: SmallInt;
begin
  // Windows also sends mouse-move messages when the mouse did not move (after
  // a repaint, focus change, or when the other side moves the real cursor).
  // Only pass on real movement, so the remote cursor is not nudged back and
  // forth, which made the picture jump.
  if FLocked then
    Exit;  // gaming mode: raw mouse counts go instead (HandleRawInput)
  if not Assigned(FOnInput) or not ToRemote(X, Y, RX, RY) then
    Exit;
  // Pushing against the left or right edge of the picture: the session may
  // move on to the other PC's next screen on that side
  if Assigned(FOnEdge) and (FDest.Height > 0) and not (ssLeft in Shift) then
    if X >= FDest.Right - 2 then
      FOnEdge(Self, 1, EnsureRange((Y - FDest.Top) / FDest.Height, 0, 1))
    else if X <= FDest.Left + 1 then
      FOnEdge(Self, -1, EnsureRange((Y - FDest.Top) / FDest.Height, 0, 1));
  if (RX = FLastMoveX) and (RY = FLastMoveY) then
    Exit;
  FLastMoveX := RX;
  FLastMoveY := RY;
  FOnInput(ikMouseMove, RX, RY, 0);
end;

procedure TViewerForm.SelectScreen(AIndex: Integer);
var
  I: Integer;
begin
  // Shown screen changed from code (edge switch): update the list and frames
  if (AIndex >= 0) and (AIndex < FScreenBox.Items.Count) then
    FScreenBox.ItemIndex := AIndex;
  FCurrentScreen := AIndex;
  for I := 0 to High(FThumbBoxes) do
    FThumbBoxes[I].Invalidate;
end;

procedure TViewerForm.WarpToEdge(ADir: Integer; AFracY: Double);
var
  P: TPoint;
begin
  // After switching right, the mouse continues from the left edge of the new
  // screen (and the other way round), a little inside so it does not bounce
  // straight back
  if FDest.Width <= 0 then
    Exit;
  if ADir > 0 then
    P.X := FDest.Left + 12
  else
    P.X := FDest.Right - 13;
  P.Y := FDest.Top + Round(AFracY * (FDest.Height - 1));
  P := ClientToScreen(P);
  SetCursorPos(P.X, P.Y);
end;

function ButtonCode(AButton: TMouseButton): Integer;
begin
  case AButton of
    mbRight: Result := 1;
    mbMiddle: Result := 2;
  else
    Result := 0;
  end;
end;

procedure TViewerForm.HandleMouseDown(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  // In a tab, clicking the picture gives it the keyboard (a child window does
  // not get the focus by itself)
  if (Parent <> nil) and HandleAllocated and (Winapi.Windows.GetFocus <> Handle) then
    FocusPicture;
  if FLocked then
    Exit;  // gaming mode: the raw buttons go instead
  Emit(ikMouseDown, X, Y, ButtonCode(Button));
  // Gaming mode: a click into a game is often what makes it take the mouse
  if FGameOn then
    UpdateLock;
end;

procedure TViewerForm.HandleMouseUp(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if FLocked then
    Exit;
  Emit(ikMouseUp, X, Y, ButtonCode(Button));
end;

procedure TViewerForm.HandleWheel(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
var
  P: TPoint;
begin
  Handled := True;
  if FLocked then
    Exit;
  P := ScreenToClient(MousePos);
  Emit(ikWheel, P.X, P.Y, WheelDelta);
end;

procedure TViewerForm.HandleKeyDown(Sender: TObject; var Key: Word;
  Shift: TShiftState);
var
  P: TPoint;
begin
  // F11 is ours: full screen and back (not passed to the other PC)
  if Key = VK_F11 then
  begin
    Key := 0;
    FullClick(Self);
    Exit;
  end;
  // Gaming mode: the keys go by scan code from raw input (HandleRawInput)
  if FRawOn then
  begin
    Key := 0;
    Exit;
  end;
  P := ScreenToClient(Mouse.CursorPos);
  Emit(ikKeyDown, P.X, P.Y, Key);
  Key := 0;  // keep Tab, arrows and Alt from acting on this window
end;

procedure TViewerForm.HandleKeyUp(Sender: TObject; var Key: Word;
  Shift: TShiftState);
var
  P: TPoint;
begin
  if (Key = VK_F11) or FRawOn then
  begin
    Key := 0;
    Exit;
  end;
  P := ScreenToClient(Mouse.CursorPos);
  Emit(ikKeyUp, P.X, P.Y, Key);
  Key := 0;
end;

procedure TViewerForm.HandleKeyPress(Sender: TObject; var Key: Char);
begin
  // The key already went to the other PC (HandleKeyDown). Stop the typed
  // character too: when the screen list still has the focus, a letter would
  // otherwise pick another screen.
  Key := #0;
end;

{ Gaming mode }

procedure TViewerForm.SetGamingState(AAvailable, AOn, APointerHidden, ARelay,
  AControl: Boolean; ATopFps: Integer);
begin
  FGameAvail := AAvailable;
  FGameRelay := ARelay;
  FGameControl := AControl;
  if ATopFps > 0 then
    FGameTop := ATopFps;
  if AOn and not FGameOn then
    FLockForce := -1;  // a fresh start: the lock follows the game again
  FGameOn := AOn and AControl;
  FPointerHidden := APointerHidden;
  UpdateGaming;
end;

procedure TViewerForm.GameClick(Sender: TObject);
var
  Why: string;
begin
  FocusPicture;
  if FGameOn then
  begin
    if Assigned(FOnGaming) then
      FOnGaming(Self, False);
    Exit;
  end;
  if FGameRelay then
    Why := 'Gaming mode needs the direct link between the two PCs. This session ' +
      'goes through the Reach Out server, which adds delay and (free) passes on ' +
      'only about 2 Mbit/s, so gaming mode is not available now. It works when ' +
      'the two PCs can reach each other directly (the bar then says "direct").'
  else if not FGameAvail then
    Why := 'The other PC has an older Reach Out without gaming mode. It is ' +
      'available once Reach Out is updated there.'
  else if not FGameControl then
    Why := 'Gaming mode needs control of the other PC (not view only, not paused).'
  else
    Why := '';
  if Why <> '' then
  begin
    FInDialog := True;
    try
      ReachMessageDlg(Why, mtInformation, [mbOK], 0);
    finally
      FInDialog := False;
    end;
    AfterDialog;
    Exit;
  end;
  if Assigned(FOnGaming) then
    FOnGaming(Self, True);
end;

procedure TViewerForm.UpdateGaming;
var
  Cap: string;
begin
  if FGameOn then
  begin
    Cap := 'Gaming on';
    FGameBtn.GlyphColor := $0050C878;  // green
    FGameBtn.Hint := Format('Gaming mode is on: starts at 60 frames a second and ' +
      'goes up to %d only while the link and the other PC keep up easily. A game ' +
      'that hides the mouse gets it held in the picture; Ctrl+Alt+G frees it or ' +
      'holds it. Click to turn gaming mode off.', [Max(FGameTop, 60)]);
  end
  else
  begin
    Cap := 'Gaming';
    FGameBtn.GlyphColor := clNone;
    if FGameRelay then
      FGameBtn.Hint := 'Gaming mode is not available: this session goes through ' +
        'the server. It needs the direct link.'
    else
      FGameBtn.Hint := 'Gaming mode: as little delay as possible, up to 120 frames ' +
        'a second when the other screen and the link allow it, and the mouse held ' +
        'in the picture while a game uses it (Ctrl+Alt+G frees it). Needs the ' +
        'direct link.';
  end;
  if FGameBtn.Caption <> Cap then
  begin
    FGameBtn.Caption := Cap;
    LayoutBar;
  end;
  FGameBtn.Invalidate;
  SetRaw(FGameOn);
  FGameTimer.Enabled := FGameOn or FLocked or ((FGameTip <> nil) and FGameTip.Visible);
  UpdateLock;
end;

procedure TViewerForm.SetRaw(AOn: Boolean);
var
  Dev: array[0..1] of TRawInputDeviceRec;
  I: Integer;
begin
  if not HandleAllocated or (AOn = FRawOn) then
    Exit;
  // Mouse (1, 2) and keyboard (1, 6), to this window, only while Reach Out is
  // in front. No RIDEV_NOLEGACY: chat and the other windows keep their keys.
  FillChar(Dev, SizeOf(Dev), 0);
  for I := 0 to 1 do
  begin
    Dev[I].usUsagePage := 1;
    if AOn then
      Dev[I].hwndTarget := Handle
    else
    begin
      Dev[I].dwFlags := RIDEV_REMOVE;
      Dev[I].hwndTarget := 0;
    end;
  end;
  Dev[0].usUsage := 2;
  Dev[1].usUsage := 6;
  if RegisterRawInputDevicesReach(@Dev[0], 2, SizeOf(TRawInputDeviceRec)) then
    FRawOn := AOn
  else if not AOn then
    FRawOn := False;
end;

function TViewerForm.PictureHasKeys: Boolean;
begin
  // This viewer is the window in front and has the keyboard (not the chat
  // window, not another program)
  Result := HandleAllocated and ((Winapi.Windows.GetFocus = Handle) or
    IsChild(Handle, Winapi.Windows.GetFocus)) and
    (GetForegroundWindow = GetAncestor(Handle, GA_ROOT));
end;

procedure TViewerForm.UpdateLock;
var
  Want: Boolean;
  C: TPoint;
  R, Cur: TRect;
begin
  UpdateDest;
  Want := FGameOn and PictureHasKeys and (FDest.Width > 0) and not FInDialog and
    ((FLockForce = 1) or ((FLockForce = -1) and FPointerHidden));
  if Want then
  begin
    // Held in a tiny box in the middle of the picture: raw input still gets
    // every movement, and a click can never land outside the picture
    C := ClientToScreen(Point(FDest.Left + FDest.Width div 2,
      FDest.Top + FDest.Height div 2));
    R := Rect(C.X, C.Y, C.X + 1, C.Y + 1);
    if not FLocked then
    begin
      FLocked := True;
      SetCursorPos(C.X, C.Y);
      Winapi.Windows.SetCursor(0);
      ShowGameTip('The game has the mouse.  Ctrl+Alt+G gives it back to you.');
    end;
    // Windows drops the hold when another window takes it: put it back
    if not GetClipCursor(Cur) or (Cur <> R) then
      ClipCursor(@R);
  end
  else if FLocked then
  begin
    FLocked := False;
    ClipCursor(nil);
    Winapi.Windows.SetCursor(LoadCursor(0, IDC_ARROW));
  end;
  FGameTimer.Enabled := FGameOn or FLocked or ((FGameTip <> nil) and FGameTip.Visible);
end;

procedure TViewerForm.ShowGameTip(const AText: string);
var
  L: TLabel;
begin
  if FGameTip = nil then
  begin
    FGameTip := TPanel.Create(Self);
    FGameTip.Parent := Self;
    FGameTip.Align := alNone;
    FGameTip.BevelOuter := bvNone;
    FGameTip.ParentBackground := False;
    FGameTip.StyleElements := [];
    FGameTip.Color := $00302820;
    FGameTip.Caption := '';
    L := TLabel.Create(FGameTip);
    L.Parent := FGameTip;
    L.Align := alClient;
    L.Alignment := taCenter;
    L.Layout := tlCenter;
    L.Font.Name := 'Segoe UI';
    L.Font.Height := -15;
    L.Font.Color := clWhite;
    L.Transparent := True;
    L.Tag := 1;
  end;
  if (FGameTip.ControlCount > 0) and (FGameTip.Controls[0] is TLabel) then
    TLabel(FGameTip.Controls[0]).Caption := AText;
  FGameTip.SetBounds((ClientWidth - 520) div 2, BarHeight + 16, 520, 40);
  FGameTip.Visible := True;
  FGameTip.BringToFront;
  FGameTipUntil := GetTickCount64 + 3000;
  FGameTimer.Enabled := True;
end;

procedure TViewerForm.GameTick(Sender: TObject);
begin
  // Keeps the hold right: lost focus (Alt+Tab, the chat window) frees the
  // mouse at once, coming back holds it again while the game still has it
  UpdateLock;
  if (FGameTip <> nil) and FGameTip.Visible and (GetTickCount64 >= FGameTipUntil) then
  begin
    FGameTip.Visible := False;
    if HandleAllocated then
      InvalidateRect(Handle, nil, False);
  end;
  FGameTimer.Enabled := FGameOn or FLocked or ((FGameTip <> nil) and FGameTip.Visible);
end;

procedure TViewerForm.HandleRawInput(AInput: LPARAM);
const
  // Left, right, middle, X1, X2 (the codes ikMouseButton uses)
  DownFlag: array[0..4] of Word = (RI_LEFT_DOWN, RI_RIGHT_DOWN, RI_MIDDLE_DOWN,
    RI_X1_DOWN, RI_X2_DOWN);
  UpFlag: array[0..4] of Word = (RI_LEFT_UP, RI_RIGHT_UP, RI_MIDDLE_UP,
    RI_X1_UP, RI_X2_UP);
var
  Raw: TRawInputRec;
  Size: UINT;
  I: Integer;
  Down, Ctrl, Alt: Boolean;
  Data: Integer;
begin
  Size := SizeOf(Raw);
  FillChar(Raw, SizeOf(Raw), 0);
  if GetRawInputDataReach(THandle(AInput), RID_INPUT, @Raw, Size,
    SizeOf(TRawInputHeaderRec)) = UINT(-1) then
    Exit;
  if not FGameOn or not Assigned(FOnInput) or not PictureHasKeys then
    Exit;
  case Raw.Header.dwType of
    RIM_TYPEMOUSE:
      begin
        if not FLocked then
          Exit;  // free mouse: positions, as always (HandleMouseMove)
        // Movement as counts (a pen or remote desktop gives absolute ones:
        // those stay with the normal path)
        if ((Raw.Mouse.usFlags and MOUSE_MOVE_ABSOLUTE) = 0) and
           ((Raw.Mouse.lLastX <> 0) or (Raw.Mouse.lLastY <> 0)) then
          FOnInput(ikMouseRel, SmallInt(EnsureRange(Raw.Mouse.lLastX, -32000, 32000)),
            SmallInt(EnsureRange(Raw.Mouse.lLastY, -32000, 32000)), 0);
        for I := 0 to 4 do
        begin
          if (Raw.Mouse.usButtonFlags and DownFlag[I]) <> 0 then
            FOnInput(ikMouseButton, 0, 0, I);
          if (Raw.Mouse.usButtonFlags and UpFlag[I]) <> 0 then
            FOnInput(ikMouseButton, 0, 0, I or gbUp);
        end;
        if (Raw.Mouse.usButtonFlags and RI_WHEEL) <> 0 then
          FOnInput(ikMouseWheelHere, 0, 0, SmallInt(Raw.Mouse.usButtonData));
        if (Raw.Mouse.usButtonFlags and RI_HWHEEL) <> 0 then
          FOnInput(ikMouseWheelHere, 1, 0, SmallInt(Raw.Mouse.usButtonData));
      end;
    RIM_TYPEKEYBOARD:
      begin
        if Raw.Keyboard.VKey = $FF then
          Exit;  // a made-up key Windows adds around some others (NumLock games)
        Down := (Raw.Keyboard.Flags and RI_KEY_BREAK) = 0;
        // Ours, not the other PC's: F11 (full screen, handled in HandleKeyDown)
        // and Ctrl+Alt+G (free / hold the mouse)
        if Raw.Keyboard.VKey = VK_F11 then
          Exit;
        Ctrl := GetKeyState(VK_CONTROL) < 0;
        Alt := GetKeyState(VK_MENU) < 0;
        if (Raw.Keyboard.VKey = Ord('G')) and Ctrl and Alt then
        begin
          if Down then
          begin
            if FLocked then
            begin
              FLockForce := 0;
              ShowGameTip('Mouse free.  Ctrl+Alt+G holds it in the picture again.');
            end
            else
              FLockForce := 1;
            UpdateLock;
          end;
          Exit;
        end;
        // By scan code (the key's place, which games use); Pause and keys
        // without a scan code by virtual key, as before
        if ((Raw.Keyboard.Flags and RI_KEY_E1) <> 0) or (Raw.Keyboard.MakeCode = 0) or
           (Raw.Keyboard.MakeCode > $FF) then
        begin
          if Down then
            FOnInput(ikKeyDown, 0, 0, Raw.Keyboard.VKey)
          else
            FOnInput(ikKeyUp, 0, 0, Raw.Keyboard.VKey);
          Exit;
        end;
        Data := Raw.Keyboard.MakeCode;
        if (Raw.Keyboard.Flags and RI_KEY_E0) <> 0 then
          Data := Data or gsExtended;
        if Down then
          FOnInput(ikScanDown, SmallInt(Raw.Keyboard.VKey), 0, Data)
        else
          FOnInput(ikScanUp, SmallInt(Raw.Keyboard.VKey), 0, Data);
      end;
  end;
end;

procedure TViewerForm.HandleClose(Sender: TObject; var Action: TCloseAction);
begin
  Action := caHide;
  if Assigned(FOnUserClose) then
    FOnUserClose(Self);
end;

procedure TViewerForm.RequestClose;
begin
  if Assigned(FOnUserClose) then
    FOnUserClose(Self);
end;

end.

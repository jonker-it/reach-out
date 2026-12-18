unit ReachTools;

{ The extras of a session, on both PCs: chat, a shared clipboard (text,
  pictures and copied files), file transfer both ways (folders too), the
  list of the other PC's screens, a remote restart and a session report. Everything travels as reliable messages (TMsgChannel in
  ReachFrames); TReachSession feeds received messages in and calls Tick often.
  The chat and files window is built in code, so it has no .dfm. }

interface

uses
  Winapi.Windows, Winapi.Messages, Winapi.ShellAPI, System.SysUtils,
  System.Classes, System.Types, System.Generics.Collections, System.IOUtils,
  System.ZLib, System.IniFiles, System.Math, Vcl.Graphics, Vcl.Forms, Vcl.Controls, Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.Dialogs, Vcl.Clipbrd, Vcl.Imaging.pngimage,
  ReachFrames, ReachNet, ReachConsent, ReachTheme, ReachCapture;

type
  TToolsFilesEvent = procedure(Sender: TObject; const AFiles: TArray<string>) of object;
  TToolsTextEvent = procedure(Sender: TObject; const AText: string) of object;

  /// The chat and files window.
  TToolsForm = class(TForm)
  private
    FLog: TMemo;
    FInput: TEdit;
    FProgress: TLabel;
    FShareClip: TCheckBox;
    FOnSendText: TToolsTextEvent;
    FOnSendFiles: TToolsFilesEvent;
    FInDialog: Boolean;  // the Send files dialog is open (see FreeSafely)
    FFreeAfterDialog: Boolean;
    procedure SendClick(Sender: TObject);
    procedure FilesClick(Sender: TObject);
    procedure FolderClick(Sender: TObject);
    procedure InputKeyPress(Sender: TObject; var Key: Char);
    procedure WMDropFiles(var Msg: TWMDropFiles); message WM_DROPFILES;
  protected
    procedure CreateWnd; override;
  public
    constructor CreateTools(const ACaption: string);
    /// Frees the window. While its Send files dialog is open it only drops its
    /// events and frees itself once that dialog closes: freeing it under the
    /// open dialog would crash the button click that opened it.
    procedure FreeSafely;
    procedure AddLine(const AText: string);
    procedure SetProgress(const AText: string);
    function ShareClipboard: Boolean;
    property OnSendText: TToolsTextEvent read FOnSendText write FOnSendText;
    property OnSendFiles: TToolsFilesEvent read FOnSendFiles write FOnSendFiles;
  end;

  TPickMonitorEvent = procedure(Sender: TObject; const AArea: TRect) of object;
  /// Sending files: AName is being sent, ADone of ATotal bytes, ALeft more files
  /// queued after it. ATotal = 0: nothing is being sent (hide the progress).
  TSendProgressEvent = procedure(Sender: TObject; const AName: string;
    ADone, ATotal: Int64; ALeft: Integer) of object;
  TThumbEvent = procedure(Sender: TObject; AIndex: Integer) of object;

  TRxFile = class
    Stream: TFileStream;
    Path: string;
    Size, Done: Int64;
    Batch: Cardinal;   // 0 = an ordinary file, else a clipboard batch
  end;

  /// One file to send. Path = '' marks the end of a clipboard batch.
  TTxItem = record
    Path: string;      // full path on this PC
    Rel: string;       // name for the other PC: "a.txt" or "Folder/sub/a.txt"
    Size: Int64;
    Batch: Cardinal;   // 0 = ordinary transfer, else a clipboard batch
  end;

  TSessionTools = class
  private
    FChannel: TMsgChannel;     // not owned
    FIsViewer: Boolean;
    FPartnerID: string;
    FPartnerName: string;
    FForm: TToolsForm;
    FParts: TDictionary<Byte, TBytes>;  // message parts being put back together
    // Clipboard
    FClipWnd: HWND;
    FClipListening: Boolean;
    FLastClip: string;         // text we put on the clipboard ourselves (no echo)
    FClipSeq: DWORD;           // clipboard number right after we filled it (no echo)
    FImgOut: TBytes;           // clipboard picture (PNG) being sent, paced like files
    FImgPos: Integer;
    FImgIn: TMemoryStream;     // clipboard picture coming in
    FImgInBusy: Boolean;       // its first part has come
    FImgInOk: Boolean;         // not too large so far
    // Copied files: offered (sender) and fetched (receiver)
    FNextClipBatch: Cardinal;
    FClipOfferBatch: Cardinal;
    FClipOffer: TArray<TTxItem>;
    FClipWantBatch: Cardinal;
    FClipRoots: TArray<string>;
    FClipDir: string;          // this session's folder for copied files
    // Sending files
    FSendQueue: TList<TTxItem>;
    FTx: TFileStream;
    FTxID: Cardinal;
    FTxName: string;
    FTxRel: string;
    FTxBatch: Cardinal;
    FTxSize, FTxDone: Int64;
    FNextFileID: Cardinal;
    // Receiving files
    FRx: TObjectDictionary<Cardinal, TRxFile>;
    FLastProgress: UInt64;
    // Screens (viewer: the other PC's; host: ours)
    FMonitors: TArray<TRect>;
    FPrimary: Integer;
    FOnMonitors: TNotifyEvent;
    // Little pictures of the screens (host sends, viewer shows)
    FThumbsOn: Boolean;
    FLastThumbs: UInt64;
    FThumbs: TArray<TBitmap>;
    FOnThumb: TThumbEvent;
    // The helper's profile (name, picture), shown to the person being helped
    FHelperName: string;
    FHelperCompany: string;
    FHelperPic: TBitmap;
    FProfileDone: Boolean;
    FOnProfile: TNotifyEvent;
    // Send progress, for the helper's tool bar
    FOnSendProgress: TSendProgressEvent;
    FProgressShown: Boolean;
    FLastSendProgress: UInt64;
    FOnPickMonitor: TPickMonitorEvent;
    FRestartAsked: Boolean;
    FElevateAsked: Boolean;  // viewer: asked the other PC to restart as admin
    // Report
    FStart: TDateTime;
    FFilesSent, FFilesReceived, FChats: Integer;
    FRemoteInfo: string;
    procedure EnsureForm;
    procedure Note(const AText: string; AShow: Boolean = True);
    procedure FormSendText(Sender: TObject; const AText: string);
    procedure FormSendFiles(Sender: TObject; const AFiles: TArray<string>);
    procedure ClipWndProc(var Msg: TMessage);
    procedure ClipboardChanged;
    procedure MarkClipSet;
    function ShareOn: Boolean;
    procedure SendClipImage;
    procedure GotClipImage(const AMsg: TChannelMsg);
    procedure SendClipFiles(const AFiles: TArray<string>);
    procedure GotClipFiles(const AData: TBytes);
    procedure GotClipFetch(const AData: TBytes);
    procedure GotClipDone(const AData: TBytes);
    procedure GotFileRefuse(const AData: TBytes);
    procedure StartReceive(AID: Cardinal; ASize: Int64; ABatch: Cardinal;
      const ARel: string);
    function ClipFolder: string;
    procedure Whole(const AMsg: TChannelMsg; out AText: string; out ADone: Boolean);
    procedure GotFileOffer(const AData: TBytes);
    procedure GotFileData(const AData: TBytes);
    procedure GotFileEnd(const AData: TBytes; ACancelled: Boolean);
    procedure GotMonitors(const AData: TBytes);
    procedure WholeBytes(const AMsg: TChannelMsg; out AData: TBytes; out ADone: Boolean);
    procedure SendThumbs;
    procedure GotThumb(const AData: TBytes);
    procedure ReportProgress;
    procedure GotProfilePic(const AData: TBytes);
    procedure DoRestart;
    procedure DoElevate;
    procedure PumpFiles;
    procedure PumpImage;
    procedure WriteReport;
    function ReceiveFolder: string;
    function GetRestartAsked: Boolean;
  public
    constructor Create(AChannel: TMsgChannel; AIsViewer: Boolean;
      const APartnerID, APartnerName: string);
    destructor Destroy; override;
    /// Host: tells the helper about this PC (name, screens). Call once at start.
    procedure Announce;
    procedure HandleMessage(const AMsg: TChannelMsg);
    /// Call every few milliseconds: keeps file transfers flowing.
    procedure Tick;
    procedure ShowTools;
    procedure SendFiles(const AFiles: TArray<string>);
    /// Viewer: asks the other PC to show screen AIndex.
    procedure PickMonitor(AIndex: Integer);
    /// Viewer: asks the other PC to restart; Reach reconnects afterwards.
    procedure RequestRestart;
    /// Viewer: the other PC goes away and comes back by itself (the sign-in
    /// screen copy handed over to the person's Reach Out): reconnect after.
    procedure MarkRestartAsked;
    property Monitors: TArray<TRect> read FMonitors;
    property PrimaryMonitor: Integer read FPrimary;
    /// Viewer: the other PC sent its list of screens.
    property OnMonitors: TNotifyEvent read FOnMonitors write FOnMonitors;
    /// Host: the helper picked a screen (in physical desktop coordinates).
    property OnPickMonitor: TPickMonitorEvent read FOnPickMonitor write FOnPickMonitor;
    /// Viewer: the helper asked the other PC to restart (reconnect after).
    property RestartAsked: Boolean read GetRestartAsked;
    /// Viewer: asks the other PC to restart Reach as administrator (the person
    /// there answers the Windows prompt); Reach reconnects afterwards.
    procedure RequestElevate;
    /// Stops the file being sent and drops the ones still queued.
    procedure CancelSend;
    /// Viewer: the little picture of screen AIndex, or nil.
    function Thumb(AIndex: Integer): TBitmap;
    property OnThumb: TThumbEvent read FOnThumb write FOnThumb;
    property OnSendProgress: TSendProgressEvent read FOnSendProgress write FOnSendProgress;
    /// Helper: sends my profile (Settings > Profile) to the PC being helped.
    procedure SendProfile;
    /// Helped PC: the helper's name, company and picture (nil when none).
    property HelperName: string read FHelperName;
    property HelperCompany: string read FHelperCompany;
    property HelperPicture: TBitmap read FHelperPic;
    /// True once the helper's profile (and picture, if any) has arrived.
    property ProfileDone: Boolean read FProfileDone;
    property OnProfile: TNotifyEvent read FOnProfile write FOnProfile;
  end;

/// The session report file (one line per session), %APPDATA%\Reach\Sessions.csv.
function SessionReportFile: string;

implementation

uses
  ReachAgentLaunch;

function InitiateSystemShutdownEx(lpMachineName, lpMessage: PWideChar;
  dwTimeout: DWORD; bForceAppsClosed, bRebootAfterShutdown: BOOL;
  dwReason: DWORD): BOOL; stdcall;
  external 'advapi32.dll' name 'InitiateSystemShutdownExW';

const
  MaxClipText = 1024 * 1024;   // larger clipboard texts are not shared
  MaxClipImage = 16 * 1024 * 1024;     // PNG bytes; larger pictures are not shared
  MaxClipPixels = 40 * 1000 * 1000;    // nor pictures with more pixels than this
  MaxClipFiles = 2000;                 // copied files shared through the clipboard:
  MaxClipBytes = Int64(200) * 1024 * 1024;  // at most this many and this much
  FileBacklogExtra = 32;       // file messages queued beyond the channel's window
  FileChunk = MsgPayload - 4;  // [id:4] + data
  ThumbWidth = 192;            // little screen pictures for the helper
  ThumbEveryMs = 1500;
  ShutdownReasonPlanned = $80000000;  // SHTDN_REASON_FLAG_PLANNED, major reason other

function SessionReportFile: string;
begin
  Result := IncludeTrailingPathDelimiter(GetEnvironmentVariable('APPDATA')) +
    'Reach\Sessions.csv';
end;

function SizeText(ABytes: Int64): string;
begin
  if ABytes >= 1024 * 1024 then
    Result := Format('%.1f MB', [ABytes / (1024 * 1024)])
  else if ABytes >= 1024 then
    Result := Format('%.0f KB', [ABytes / 1024])
  else
    Result := Format('%d bytes', [ABytes]);
end;

type
  /// The DROPFILES header of CF_HDROP (the file names follow it).
  TDropFilesHdr = packed record
    pFiles: DWORD;
    pt: TPoint;
    fNC: BOOL;
    fWide: BOOL;
  end;

/// A relative path from the other PC made safe: no drive, no "..", no empty
/// or dot parts, no characters Windows does not allow; '\' between parts.
/// '' when nothing is left.
function SafeRelPath(const ARel: string): string;
var
  Part, Clean: string;
  C: Char;
begin
  Result := '';
  for Part in StringReplace(ARel, '\', '/', [rfReplaceAll]).Split(['/']) do
  begin
    Clean := '';
    for C in Part do
      if (Ord(C) >= 32) and not CharInSet(C, ['<', '>', ':', '"', '|', '?', '*']) then
        Clean := Clean + C;
    Clean := Trim(Clean);
    while (Clean <> '') and (Clean[Length(Clean)] = '.') do
      Delete(Clean, Length(Clean), 1);  // Windows drops trailing dots
    if (Clean = '') or (Clean = '.') or (Clean = '..') then
      Continue;
    if Result <> '' then
      Result := Result + '\';
    Result := Result + Clean;
  end;
end;

/// The files to send for AFiles: files as they are, folders with everything
/// in them (as "Folder/sub/file"). With limits (> 0) it stops and returns False
/// as soon as there are more files or bytes than that.
function ExpandFiles(const AFiles: TArray<string>; ABatch: Cardinal;
  AMaxCount: Integer; AMaxBytes: Int64; out AItems: TArray<TTxItem>;
  out ATotal: Int64): Boolean;
var
  List: TList<TTxItem>;
  Over: Boolean;

  procedure AddFile(const APath, ARel: string; ASize: Int64);
  var
    It: TTxItem;
  begin
    It.Path := APath;
    It.Rel := ARel;
    It.Size := ASize;
    It.Batch := ABatch;
    List.Add(It);
    Inc(ATotal, ASize);
    if ((AMaxCount > 0) and (List.Count > AMaxCount)) or
       ((AMaxBytes > 0) and (ATotal > AMaxBytes)) then
      Over := True;
  end;

  procedure AddDir(const ADir, ARel: string);
  var
    SR: TSearchRec;
  begin
    if FindFirst(IncludeTrailingPathDelimiter(ADir) + '*', faAnyFile, SR) <> 0 then
      Exit;
    try
      repeat
        if Over then
          Exit;
        if (SR.Name = '.') or (SR.Name = '..') then
          Continue;
        if (SR.Attr and faDirectory) <> 0 then
        begin
          // Not into links to other folders (they can loop)
          if (SR.Attr and FILE_ATTRIBUTE_REPARSE_POINT) = 0 then
            AddDir(IncludeTrailingPathDelimiter(ADir) + SR.Name, ARel + '/' + SR.Name);
        end
        else
          AddFile(IncludeTrailingPathDelimiter(ADir) + SR.Name, ARel + '/' + SR.Name,
            SR.Size);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

var
  F: string;
  SR: TSearchRec;
begin
  ATotal := 0;
  Over := False;
  List := TList<TTxItem>.Create;
  try
    for F in AFiles do
    begin
      if Over then
        Break;
      if DirectoryExists(F) then
        AddDir(ExcludeTrailingPathDelimiter(F),
          ExtractFileName(ExcludeTrailingPathDelimiter(F)))
      else if FindFirst(F, faAnyFile, SR) = 0 then
      begin
        FindClose(SR);
        AddFile(F, ExtractFileName(F), SR.Size);
      end;
    end;
    AItems := List.ToArray;
  finally
    List.Free;
  end;
  Result := not Over;
end;

{ TToolsForm }

constructor TToolsForm.CreateTools(const ACaption: string);
var
  Bar, Bottom: TPanel;
  B: TButton;
begin
  inherited CreateNew(nil);
  Caption := ACaption;
  Width := 520;
  Height := 380;
  Position := poDefaultPosOnly;

  Bar := TPanel.Create(Self);
  Bar.Parent := Self;
  Bar.Align := alTop;
  Bar.Height := 40;
  Bar.BevelOuter := bvNone;

  B := TButton.Create(Self);
  B.Parent := Bar;
  B.SetBounds(8, 8, 110, 25);
  B.Caption := 'Send files...';
  B.OnClick := FilesClick;

  B := TButton.Create(Self);
  B.Parent := Bar;
  B.SetBounds(124, 8, 140, 25);
  B.Caption := 'Open received files';
  B.OnClick := FolderClick;

  FShareClip := TCheckBox.Create(Self);
  FShareClip.Parent := Bar;
  FShareClip.SetBounds(276, 12, 120, 17);
  FShareClip.Caption := 'Share clipboard';
  FShareClip.Checked := True;

  FProgress := TLabel.Create(Self);
  FProgress.Parent := Bar;
  FProgress.SetBounds(400, 12, 110, 17);
  FProgress.Caption := '';

  Bottom := TPanel.Create(Self);
  Bottom.Parent := Self;
  Bottom.Align := alBottom;
  Bottom.Height := 36;
  Bottom.BevelOuter := bvNone;

  B := TButton.Create(Self);
  B.Parent := Bottom;
  B.Align := alRight;
  B.Width := 80;
  B.Caption := 'Send';
  B.OnClick := SendClick;

  FInput := TEdit.Create(Self);
  FInput.Parent := Bottom;
  FInput.Align := alClient;
  FInput.OnKeyPress := InputKeyPress;

  FLog := TMemo.Create(Self);
  FLog.Parent := Self;
  FLog.Align := alClient;
  FLog.ReadOnly := True;
  FLog.ScrollBars := ssVertical;
  FLog.WordWrap := True;
  ThemeForm(Self);
end;

procedure TToolsForm.CreateWnd;
begin
  inherited;
  DragAcceptFiles(Handle, True);  // drop files on the window to send them
end;

procedure TToolsForm.AddLine(const AText: string);
begin
  FLog.Lines.Add(FormatDateTime('hh:nn', Now) + '  ' + AText);
end;

procedure TToolsForm.SetProgress(const AText: string);
begin
  FProgress.Caption := AText;
end;

function TToolsForm.ShareClipboard: Boolean;
begin
  Result := FShareClip.Checked;
end;

procedure TToolsForm.SendClick(Sender: TObject);
var
  S: string;
begin
  S := Trim(FInput.Text);
  if S = '' then
    Exit;
  FInput.Text := '';
  if Assigned(FOnSendText) then
    FOnSendText(Self, S);
end;

procedure TToolsForm.InputKeyPress(Sender: TObject; var Key: Char);
begin
  if Key = #13 then
  begin
    Key := #0;
    SendClick(Sender);
  end;
end;

procedure TToolsForm.FreeSafely;
begin
  if not FInDialog then
  begin
    Free;
    Exit;
  end;
  // The session is gone: no more events into it
  FOnSendText := nil;
  FOnSendFiles := nil;
  FFreeAfterDialog := True;
end;

procedure TToolsForm.FilesClick(Sender: TObject);
var
  Dlg: TOpenDialog;
  I: Integer;
  Files: TArray<string>;
begin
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
  if FFreeAfterDialog then
  begin
    Release;  // the session ended while the dialog was open
    Exit;
  end;
  if (Length(Files) > 0) and Assigned(FOnSendFiles) then
    FOnSendFiles(Self, Files);
end;

procedure TToolsForm.FolderClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := IncludeTrailingPathDelimiter(TPath.GetDownloadsPath) + 'Reach Out';
  ForceDirectories(Dir);
  ShellExecute(0, 'open', PChar(Dir), nil, nil, SW_SHOWNORMAL);
end;

procedure TToolsForm.WMDropFiles(var Msg: TWMDropFiles);
var
  N, I, Len: Integer;
  Files: TArray<string>;
  Name: string;
begin
  try
    N := DragQueryFile(Msg.Drop, $FFFFFFFF, nil, 0);
    for I := 0 to N - 1 do
    begin
      Len := DragQueryFile(Msg.Drop, I, nil, 0);
      SetLength(Name, Len);
      DragQueryFile(Msg.Drop, I, PChar(Name), Len + 1);
      if FileExists(Name) or DirectoryExists(Name) then
        Files := Files + [Name];
    end;
  finally
    DragFinish(Msg.Drop);
  end;
  Msg.Result := 0;
  if (Length(Files) > 0) and Assigned(FOnSendFiles) then
    FOnSendFiles(Self, Files);
end;

{ TSessionTools }

constructor TSessionTools.Create(AChannel: TMsgChannel; AIsViewer: Boolean;
  const APartnerID, APartnerName: string);
begin
  inherited Create;
  FChannel := AChannel;
  FIsViewer := AIsViewer;
  FPartnerID := APartnerID;
  FPartnerName := APartnerName;
  FParts := TDictionary<Byte, TBytes>.Create;
  FSendQueue := TList<TTxItem>.Create;
  FImgIn := TMemoryStream.Create;
  FNextClipBatch := 1;
  FRx := TObjectDictionary<Cardinal, TRxFile>.Create([doOwnsValues]);
  FNextFileID := 1;
  FPrimary := 0;
  FStart := Now;
  // Clipboard: Windows tells this hidden window whenever the clipboard changes
  FClipWnd := AllocateHWnd(ClipWndProc);
  try
    FClipListening := AddClipboardFormatListener(FClipWnd);
  except
    FClipListening := False;  // very old Windows: no clipboard sharing
  end;
end;

destructor TSessionTools.Destroy;
var
  F: TRxFile;
  I: Integer;
begin
  WriteReport;
  if FClipListening then
    RemoveClipboardFormatListener(FClipWnd);
  DeallocateHWnd(FClipWnd);
  FTx.Free;
  // Unfinished incoming files are incomplete: remove them
  for F in FRx.Values do
  begin
    FreeAndNil(F.Stream);
    System.SysUtils.DeleteFile(F.Path);
  end;
  FRx.Free;
  for I := 0 to High(FThumbs) do
    FThumbs[I].Free;
  FHelperPic.Free;
  FImgIn.Free;
  FSendQueue.Free;
  FParts.Free;
  if FForm <> nil then
    FForm.FreeSafely;  // not under its open Send files dialog
  inherited;
end;

procedure TSessionTools.EnsureForm;
var
  Who: string;
begin
  if FForm <> nil then
    Exit;
  if FPartnerName <> '' then
    Who := FPartnerName + ' (' + FormatReachID(FPartnerID) + ')'
  else
    Who := FormatReachID(FPartnerID);
  FForm := TToolsForm.CreateTools('Reach Out - chat and files with ' + Who);
  FForm.OnSendText := FormSendText;
  FForm.OnSendFiles := FormSendFiles;
end;

procedure TSessionTools.ShowTools;
begin
  EnsureForm;
  FForm.Show;
  FForm.BringToFront;
end;

procedure TSessionTools.Note(const AText: string; AShow: Boolean);
begin
  EnsureForm;
  FForm.AddLine(AText);
  if AShow and not FForm.Visible then
    FForm.Show;  // a new message or file: let the person see it
end;

procedure TSessionTools.FormSendText(Sender: TObject; const AText: string);
begin
  FChannel.PostText(mkChat, AText);
  Inc(FChats);
  FForm.AddLine('You: ' + AText);
end;

procedure TSessionTools.FormSendFiles(Sender: TObject; const AFiles: TArray<string>);
begin
  SendFiles(AFiles);
end;

procedure TSessionTools.SendFiles(const AFiles: TArray<string>);
var
  Items: TArray<TTxItem>;
  It: TTxItem;
  Total: Int64;
  F: string;
begin
  // Folders go with everything in them; the other PC makes the same folders
  ExpandFiles(AFiles, 0, 0, 0, Items, Total);
  for It in Items do
    FSendQueue.Add(It);
  for F in AFiles do
    if DirectoryExists(F) then
      Note('Queued to send: folder ' + ExtractFileName(ExcludeTrailingPathDelimiter(F)),
        False)
    else if FileExists(F) then
      Note('Queued to send: ' + ExtractFileName(F), False);
end;

procedure TSessionTools.Announce;
var
  Buf: array[0..MAX_COMPUTERNAME_LENGTH] of Char;
  Size: DWORD;
  Computer, User, Info: string;
  Data: TBytes;
  I, N: Integer;
  R: TRect;
  V: Integer;
begin
  Size := Length(Buf);
  if GetComputerName(@Buf[0], Size) then
    Computer := Buf
  else
    Computer := '?';
  User := GetEnvironmentVariable('USERNAME');
  Info := Computer + '|' + User + '|' + TOSVersion.ToString;
  FChannel.PostText(mkInfo, Info);

  // This PC's screens, in physical desktop coordinates
  N := Screen.MonitorCount;
  if N > 16 then
    N := 16;
  SetLength(FMonitors, N);
  SetLength(Data, 1 + N * 17);
  Data[0] := N;
  for I := 0 to N - 1 do
  begin
    R := Screen.Monitors[I].BoundsRect;
    FMonitors[I] := R;
    V := R.Left;
    Move(V, Data[1 + I * 17], 4);
    V := R.Top;
    Move(V, Data[5 + I * 17], 4);
    V := R.Width;
    Move(V, Data[9 + I * 17], 4);
    V := R.Height;
    Move(V, Data[13 + I * 17], 4);
    Data[17 + I * 17] := Ord(Screen.Monitors[I].Primary);
    if Screen.Monitors[I].Primary then
      FPrimary := I;
  end;
  FChannel.Post(mkMonitors, Data);
end;

procedure TSessionTools.Whole(const AMsg: TChannelMsg; out AText: string;
  out ADone: Boolean);
var
  Buf: TBytes;
begin
  WholeBytes(AMsg, Buf, ADone);
  if ADone then
    AText := TEncoding.UTF8.GetString(Buf);
end;

procedure TSessionTools.WholeBytes(const AMsg: TChannelMsg; out AData: TBytes;
  out ADone: Boolean);
var
  Buf: TBytes;
begin
  // Long messages come in parts: collect them until the last one
  if not FParts.TryGetValue(AMsg.Kind, Buf) then
    Buf := nil;
  if Length(Buf) + Length(AMsg.Data) <= MaxClipText + MsgPayload then
    Buf := Buf + AMsg.Data;
  ADone := not AMsg.More;
  if ADone then
  begin
    FParts.Remove(AMsg.Kind);
    AData := Buf;
  end
  else
  begin
    FParts.AddOrSetValue(AMsg.Kind, Buf);
    AData := nil;
  end;
end;

procedure TSessionTools.HandleMessage(const AMsg: TChannelMsg);
var
  Bytes: TBytes;
  Text: string;
  Done: Boolean;
  Parts: TArray<string>;
begin
  case AMsg.Kind of
    mkChat:
      begin
        Whole(AMsg, Text, Done);
        if Done then
        begin
          Inc(FChats);
          if FIsViewer then
            Note('Other PC: ' + Text)
          else if FPartnerName <> '' then
            Note(FPartnerName + ': ' + Text)
          else
            Note('Helper: ' + Text);
        end;
      end;
    mkClipboard:
      begin
        Whole(AMsg, Text, Done);
        if Done and ShareOn then
          try
            FLastClip := Text;
            Clipboard.AsText := Text;
            MarkClipSet;
          except
            // the clipboard is busy in another program: skip this one
          end;
      end;
    mkClipImage:
      GotClipImage(AMsg);
    mkClipFiles:
      GotClipFiles(AMsg.Data);
    mkClipFetch:
      GotClipFetch(AMsg.Data);
    mkClipFilesDone:
      GotClipDone(AMsg.Data);
    mkFileRefuse:
      GotFileRefuse(AMsg.Data);
    mkFileOffer:
      GotFileOffer(AMsg.Data);
    mkClipFileOffer:
      if Length(AMsg.Data) >= 16 then
        StartReceive(PCardinal(@AMsg.Data[0])^, PInt64(@AMsg.Data[4])^,
          PCardinal(@AMsg.Data[12])^,
          TEncoding.UTF8.GetString(AMsg.Data, 16, Length(AMsg.Data) - 16));
    mkFileData:
      GotFileData(AMsg.Data);
    mkFileEnd:
      GotFileEnd(AMsg.Data, False);
    mkFileCancel:
      GotFileEnd(AMsg.Data, True);
    mkMonitors:
      GotMonitors(AMsg.Data);
    mkPickMonitor:
      if not FIsViewer and (Length(AMsg.Data) >= 1) and
         (AMsg.Data[0] < Length(FMonitors)) and Assigned(FOnPickMonitor) then
        FOnPickMonitor(Self, FMonitors[AMsg.Data[0]]);
    mkRestart:
      if not FIsViewer then
        DoRestart;
    mkElevate:
      if not FIsViewer then
        DoElevate;
    mkElevateNo:
      if FIsViewer then
      begin
        FElevateAsked := False;  // nothing restarts: no reconnect needed
        if (Length(AMsg.Data) >= 1) and (AMsg.Data[0] = 1) then
          Note('Admin support is already available on the other PC.')
        else
          Note('Admin rights were not given on the other PC (the Windows ' +
            'prompt was declined).');
      end;
    mkProfile:
      if not FIsViewer then
      begin
        Whole(AMsg, Text, Done);
        if Done then
        begin
          // name|company|email|phone|has picture
          Parts := Text.Split(['|']);
          if (Length(Parts) >= 1) and (Trim(Parts[0]) <> '') then
          begin
            FHelperName := Trim(Parts[0]);
            FPartnerName := FHelperName;  // chat lines show the helper's name
          end;
          if Length(Parts) >= 2 then
            FHelperCompany := Trim(Parts[1]);
          // Without a picture the profile is complete now
          if (Length(Parts) < 5) or (Parts[4] <> '1') then
          begin
            FProfileDone := True;
            if Assigned(FOnProfile) then
              FOnProfile(Self);
          end;
        end;
      end;
    mkProfilePic:
      if not FIsViewer then
      begin
        WholeBytes(AMsg, Bytes, Done);
        if Done then
          GotProfilePic(Bytes);
      end;
    mkThumbsOn:
      if not FIsViewer and (Length(AMsg.Data) >= 1) then
      begin
        FThumbsOn := AMsg.Data[0] <> 0;
        FLastThumbs := 0;  // send a first set right away
      end;
    mkThumb:
      if FIsViewer then
      begin
        WholeBytes(AMsg, Bytes, Done);
        if Done then
          GotThumb(Bytes);
      end;
    mkInfo:
      begin
        Whole(AMsg, Text, Done);
        if Done then
        begin
          Parts := Text.Split(['|']);
          FRemoteInfo := Text;
          if Length(Parts) >= 3 then
            Note(Format('Connected to %s (user %s), %s', [Parts[0], Parts[1], Parts[2]]),
              False);
        end;
      end;
  end;
end;

{ Clipboard }

procedure TSessionTools.ClipWndProc(var Msg: TMessage);
begin
  if Msg.Msg = WM_CLIPBOARDUPDATE then
  begin
    ClipboardChanged;
    Msg.Result := 0;
  end
  else
    Msg.Result := DefWindowProc(FClipWnd, Msg.Msg, Msg.WParam, Msg.LParam);
end;

function TSessionTools.ShareOn: Boolean;
begin
  Result := (FForm = nil) or FForm.ShareClipboard;
end;

procedure TSessionTools.MarkClipSet;
begin
  // The change we just made comes back as WM_CLIPBOARDUPDATE: not shared back
  FClipSeq := GetClipboardSequenceNumber;
end;

procedure TSessionTools.ClipboardChanged;
var
  Text: string;
  Files: TArray<string>;
  H: THandle;
  N, I, Len: Integer;
  Name: string;
  HasFiles, HasText, HasPic: Boolean;
begin
  if not ShareOn then
    Exit;
  if (FClipSeq <> 0) and (GetClipboardSequenceNumber = FClipSeq) then
    Exit;  // what the other PC just sent us (no ping-pong)
  try
    HasFiles := Clipboard.HasFormat(CF_HDROP);
    HasText := Clipboard.HasFormat(CF_UNICODETEXT);
    HasPic := Clipboard.HasFormat(CF_BITMAP);
    // Files copied in Explorer: their names, the files follow on request
    if HasFiles then
    begin
      Clipboard.Open;
      try
        H := Clipboard.GetAsHandle(CF_HDROP);
        if H <> 0 then
        begin
          N := DragQueryFile(HDROP(H), $FFFFFFFF, nil, 0);
          for I := 0 to N - 1 do
          begin
            Len := DragQueryFile(HDROP(H), I, nil, 0);
            SetLength(Name, Len);
            DragQueryFile(HDROP(H), I, PChar(Name), Len + 1);
            if FileExists(Name) or DirectoryExists(Name) then
              Files := Files + [Name];
          end;
        end;
      finally
        Clipboard.Close;
      end;
      if Length(Files) > 0 then
      begin
        SendClipFiles(Files);
        Exit;
      end;
    end;
    // Text before a picture: programs such as Excel put both on the clipboard
    if not HasText then
    begin
      if HasPic then
        SendClipImage;
      Exit;
    end;
    Text := Clipboard.AsText;
  except
    Exit;  // busy; the next change will be shared
  end;
  if (Text = '') or (Text = FLastClip) or (Length(Text) > MaxClipText) then
    Exit;  // nothing, or what the other PC just sent us (no ping-pong)
  FLastClip := Text;
  FChannel.PostText(mkClipboard, Text);
end;

procedure TSessionTools.SendClipImage;
var
  Bmp: TBitmap;
  Png: TPngImage;
  Stream: TBytesStream;
begin
  Bmp := TBitmap.Create;
  Png := TPngImage.Create;
  Stream := TBytesStream.Create;
  try
    try
      Bmp.Assign(Clipboard);
      if (Bmp.Width <= 0) or (Bmp.Height <= 0) or
         (Int64(Bmp.Width) * Bmp.Height > MaxClipPixels) then
        Exit;
      Bmp.PixelFormat := pf24bit;  // the alpha of clipboard pictures is unreliable
      Png.Assign(Bmp);
      Png.SaveToStream(Stream);
    except
      Exit;  // not a picture we can read, or the clipboard is busy
    end;
    if (Stream.Size = 0) or (Stream.Size > MaxClipImage) then
      Exit;
    // A newer picture replaces one still being sent: end the old one early
    // (the other PC cannot read a cut-short picture and skips it)
    if (FImgPos > 0) and (FImgPos < Length(FImgOut)) then
      FChannel.Post(mkClipImage, nil, False);
    FImgOut := Copy(Stream.Bytes, 0, Stream.Size);
    FImgPos := 0;
    Note(Format('Copied picture shared (%s)', [SizeText(Length(FImgOut))]), False);
  finally
    Stream.Free;
    Png.Free;
    Bmp.Free;
  end;
end;

procedure TSessionTools.GotClipImage(const AMsg: TChannelMsg);
var
  Png: TPngImage;
  Bmp: TBitmap;
begin
  if not FImgInBusy then
  begin
    FImgInBusy := True;
    FImgInOk := True;
    FImgIn.Clear;
  end;
  if FImgInOk then
    if FImgIn.Size + Length(AMsg.Data) > MaxClipImage then
    begin
      FImgInOk := False;  // too large: skip the rest of it
      FImgIn.Clear;
    end
    else if Length(AMsg.Data) > 0 then
      FImgIn.WriteBuffer(AMsg.Data[0], Length(AMsg.Data));
  if AMsg.More then
    Exit;
  FImgInBusy := False;
  try
    if FImgInOk and ShareOn and (FImgIn.Size > 0) then
    begin
      Png := TPngImage.Create;
      Bmp := TBitmap.Create;
      try
        try
          FImgIn.Position := 0;
          Png.LoadFromStream(FImgIn);
          Bmp.Assign(Png);
          Clipboard.Assign(Bmp);
          MarkClipSet;
        except
          // cut short (a newer one came), damaged, or the clipboard is busy
        end;
      finally
        Bmp.Free;
        Png.Free;
      end;
    end;
  finally
    FImgIn.Clear;
  end;
end;

procedure TSessionTools.SendClipFiles(const AFiles: TArray<string>);
var
  Items: TArray<TTxItem>;
  Total: Int64;
  Names: string;
  F: string;
  Data, NameBytes: TBytes;
  Count: Cardinal;
begin
  if not ExpandFiles(AFiles, FNextClipBatch, MaxClipFiles, MaxClipBytes, Items,
    Total) then
  begin
    FClipOffer := nil;
    Note(Format('The copied files are too many or too large to share through the ' +
      'clipboard (at most %d files, %s). Drag them onto the session window instead.',
      [MaxClipFiles, SizeText(MaxClipBytes)]), False);
    Exit;
  end;
  if Length(Items) = 0 then
    Exit;  // only empty folders
  FClipOfferBatch := FNextClipBatch;
  Inc(FNextClipBatch);
  FClipOffer := Items;
  Names := '';
  for F in AFiles do
  begin
    if Names <> '' then
      Names := Names + #10;
    Names := Names + ExtractFileName(ExcludeTrailingPathDelimiter(F));
  end;
  NameBytes := TEncoding.UTF8.GetBytes(Names);
  Count := Length(Items);
  SetLength(Data, 16 + Length(NameBytes));
  Move(FClipOfferBatch, Data[0], 4);
  Move(Total, Data[4], 8);
  Move(Count, Data[12], 4);
  if Length(NameBytes) > 0 then
    Move(NameBytes[0], Data[16], Length(NameBytes));
  FChannel.PostBytes(mkClipFiles, Data);
end;

function TSessionTools.ClipFolder: string;
var
  Base: string;
  Dir: string;
begin
  if FClipDir = '' then
  begin
    Base := TPath.Combine(TPath.GetTempPath, 'Reach Out\Clipboard');
    // Copied files of earlier sessions are pasted by now: clear those over a day old
    try
      if DirectoryExists(Base) then
        for Dir in TDirectory.GetDirectories(Base) do
          if Now - TDirectory.GetLastWriteTime(Dir) > 1 then
            TDirectory.Delete(Dir, True);
    except
      // in use or gone: they are cleared another time
    end;
    FClipDir := TPath.Combine(Base, FormatDateTime('yyyymmdd-hhnnss-zzz', Now) +
      '-' + IntToStr(Random(100000)));
  end;
  Result := FClipDir;
end;

procedure TSessionTools.GotClipFiles(const AData: TBytes);
var
  Batch, Count: Cardinal;
  Total: Int64;
  Part, Root: string;
begin
  if (Length(AData) < 16) or not ShareOn then
    Exit;
  Move(AData[0], Batch, 4);
  Move(AData[4], Total, 8);
  Move(AData[12], Count, 4);
  if (Count > MaxClipFiles) or (Total > MaxClipBytes) then
    Exit;  // more than we take this way
  FClipRoots := nil;
  for Part in TEncoding.UTF8.GetString(AData, 16, Length(AData) - 16).Split([#10]) do
  begin
    Root := SafeRelPath(Part);
    if (Root <> '') and (Pos('\', Root) = 0) then
      FClipRoots := FClipRoots + [Root];
  end;
  if Length(FClipRoots) = 0 then
    Exit;
  FClipWantBatch := Batch;
  try
    ForceDirectories(TPath.Combine(ClipFolder, IntToStr(Batch)));
  except
    Exit;
  end;
  FChannel.Post(mkClipFetch, TBytes.Create(Byte(Batch), Byte(Batch shr 8),
    Byte(Batch shr 16), Byte(Batch shr 24)));
  Note(Format('Getting %d copied file(s) from the other PC (%s)...',
    [Count, SizeText(Total)]), False);
end;

procedure TSessionTools.GotClipFetch(const AData: TBytes);
var
  Batch: Cardinal;
  It: TTxItem;
begin
  if Length(AData) < 4 then
    Exit;
  Move(AData[0], Batch, 4);
  if (Batch <> FClipOfferBatch) or (Length(FClipOffer) = 0) then
    Exit;  // copied over meanwhile: the newer batch is offered instead
  for It in FClipOffer do
    FSendQueue.Add(It);
  // The end marker: tells the other PC to put the files on its clipboard
  It.Path := '';
  It.Rel := '';
  It.Size := 0;
  It.Batch := Batch;
  FSendQueue.Add(It);
  FClipOffer := nil;
end;

procedure TSessionTools.GotClipDone(const AData: TBytes);
var
  Batch: Cardinal;
  Dir, Root, P: string;
  Paths: TArray<string>;
  Size, Ofs: Integer;
  H: HGLOBAL;
  Ptr: PByte;
  Hdr: TDropFilesHdr;
begin
  if Length(AData) < 4 then
    Exit;
  Move(AData[0], Batch, 4);
  if (Batch <> FClipWantBatch) or not ShareOn then
    Exit;  // something newer was copied meanwhile
  Dir := TPath.Combine(ClipFolder, IntToStr(Batch));
  for Root in FClipRoots do
  begin
    P := TPath.Combine(Dir, Root);
    if FileExists(P) or DirectoryExists(P) then
      Paths := Paths + [P];
  end;
  if Length(Paths) = 0 then
    Exit;
  // CF_HDROP: the header, then the names (UTF-16, each ends with #0), then #0
  Size := SizeOf(Hdr);
  for P in Paths do
    Inc(Size, (Length(P) + 1) * SizeOf(Char));
  Inc(Size, SizeOf(Char));
  H := GlobalAlloc(GMEM_MOVEABLE or GMEM_ZEROINIT, Size);
  if H = 0 then
    Exit;
  Ptr := GlobalLock(H);
  if Ptr = nil then
  begin
    GlobalFree(H);
    Exit;
  end;
  try
    FillChar(Hdr, SizeOf(Hdr), 0);
    Hdr.pFiles := SizeOf(Hdr);
    Hdr.fWide := True;
    Move(Hdr, Ptr^, SizeOf(Hdr));
    Ofs := SizeOf(Hdr);
    for P in Paths do
    begin
      Move(PChar(P)^, (Ptr + Ofs)^, Length(P) * SizeOf(Char));
      Inc(Ofs, (Length(P) + 1) * SizeOf(Char));  // GMEM_ZEROINIT wrote the #0
    end;
  finally
    GlobalUnlock(H);
  end;
  try
    Clipboard.SetAsHandle(CF_HDROP, H);  // the clipboard owns H now
    MarkClipSet;
    Note('Copied files from the other PC are ready: paste them with Ctrl+V.', False);
  except
    GlobalFree(H);  // the clipboard is busy: skip this one
  end;
end;

{ Files }

function TSessionTools.ReceiveFolder: string;
begin
  Result := IncludeTrailingPathDelimiter(TPath.GetDownloadsPath) + 'Reach Out';
  ForceDirectories(Result);
end;

procedure TSessionTools.PumpFiles;
var
  Data: TBytes;
  Name: TBytes;
  N: Integer;
  It: TTxItem;
begin
  while FTx = nil do
  begin
    if FSendQueue.Count = 0 then
      Exit;
    It := FSendQueue[0];
    FSendQueue.Delete(0);
    if It.Path = '' then
    begin
      // End of a clipboard batch (in order, so after its last file)
      SetLength(Data, 4);
      Move(It.Batch, Data[0], 4);
      FChannel.Post(mkClipFilesDone, Data);
      Continue;
    end;
    FTxName := It.Path;
    FTxRel := It.Rel;
    FTxBatch := It.Batch;
    try
      FTx := TFileStream.Create(FTxName, fmOpenRead or fmShareDenyWrite);
    except
      try
        // a file another program has open for writing: read it anyway
        FTx := TFileStream.Create(FTxName, fmOpenRead or fmShareDenyNone);
      except
        on E: Exception do
        begin
          Note('Could not open ' + ExtractFileName(FTxName) + ': ' + E.Message);
          Continue;
        end;
      end;
    end;
    FTxID := FNextFileID;
    Inc(FNextFileID);
    FTxSize := FTx.Size;
    FTxDone := 0;
    Name := TEncoding.UTF8.GetBytes(FTxRel);
    if FTxBatch = 0 then
    begin
      SetLength(Data, 12 + Length(Name));
      Move(FTxID, Data[0], 4);
      Move(FTxSize, Data[4], 8);
      if Length(Name) > 0 then
        Move(Name[0], Data[12], Length(Name));
      FChannel.Post(mkFileOffer, Data);
      Note(Format('Sending %s (%s)...', [FTxRel, SizeText(FTxSize)]), False);
    end
    else
    begin
      SetLength(Data, 16 + Length(Name));
      Move(FTxID, Data[0], 4);
      Move(FTxSize, Data[4], 8);
      Move(FTxBatch, Data[12], 4);
      if Length(Name) > 0 then
        Move(Name[0], Data[16], Length(Name));
      FChannel.Post(mkClipFileOffer, Data);
    end;
  end;
  // Keep the channel's window full (it grows with the link) and a little
  // more queued, so the pieces keep moving between two ticks
  while (FTx <> nil) and (FChannel.Backlog < FChannel.Window + FileBacklogExtra) do
  begin
    SetLength(Data, 4 + FileChunk);
    Move(FTxID, Data[0], 4);
    N := FTx.Read(Data[4], FileChunk);
    if N > 0 then
    begin
      SetLength(Data, 4 + N);
      FChannel.Post(mkFileData, Data);
      Inc(FTxDone, N);
    end;
    if (N < FileChunk) or (FTxDone >= FTxSize) then
    begin
      SetLength(Data, 4);
      Move(FTxID, Data[0], 4);
      FChannel.Post(mkFileEnd, Data);
      FreeAndNil(FTx);
      Inc(FFilesSent);
      if FTxBatch = 0 then
        Note('Sent ' + FTxRel, False);
      if FForm <> nil then
        FForm.SetProgress('');
    end;
  end;
end;

procedure TSessionTools.PumpImage;
var
  Len: Integer;
begin
  // The clipboard picture, a few parts at a time, so chat and files keep moving
  while (FImgPos < Length(FImgOut)) and
    (FChannel.Backlog < FChannel.Window + FileBacklogExtra) do
  begin
    Len := Min(MsgPayload, Length(FImgOut) - FImgPos);
    FChannel.Post(mkClipImage, Copy(FImgOut, FImgPos, Len),
      FImgPos + Len < Length(FImgOut));
    Inc(FImgPos, Len);
  end;
  if (FImgOut <> nil) and (FImgPos >= Length(FImgOut)) then
  begin
    FImgOut := nil;
    FImgPos := 0;
  end;
end;

procedure TSessionTools.GotFileOffer(const AData: TBytes);
var
  ID: Cardinal;
  Size: Int64;
begin
  if Length(AData) < 12 then
    Exit;
  Move(AData[0], ID, 4);
  Move(AData[4], Size, 8);
  StartReceive(ID, Size, 0, TEncoding.UTF8.GetString(AData, 12, Length(AData) - 12));
end;

procedure TSessionTools.StartReceive(AID: Cardinal; ASize: Int64; ABatch: Cardinal;
  const ARel: string);
var
  Rel, Name, Dir, Path, Base, Ext: string;
  N: Integer;
  F: TRxFile;
begin
  // Only a path inside our folder: never one the sender chose
  Rel := SafeRelPath(ARel);
  if Rel = '' then
    Rel := 'file';
  if ABatch = 0 then
    Dir := ReceiveFolder
  else
  begin
    if (ABatch <> FClipWantBatch) or not ShareOn then
      Exit;  // not asked for (any more): its data and end are ignored
    Dir := TPath.Combine(ClipFolder, IntToStr(ABatch));
  end;
  Path := TPath.Combine(Dir, Rel);
  Name := ExtractFileName(Path);
  try
    ForceDirectories(ExtractFileDir(Path));
  except
    // the file cannot be made either: said below
  end;
  if ABatch = 0 then
  begin
    // Never over a file that is there already
    Base := TPath.Combine(ExtractFileDir(Path), TPath.GetFileNameWithoutExtension(Name));
    Ext := ExtractFileExt(Name);
    N := 2;
    while FileExists(Path) do
    begin
      Path := Format('%s (%d)%s', [Base, N, Ext]);
      Inc(N);
    end;
  end;
  F := TRxFile.Create;
  F.Path := Path;
  F.Size := ASize;
  F.Batch := ABatch;
  try
    F.Stream := TFileStream.Create(Path, fmCreate);
  except
    on E: Exception do
    begin
      F.Free;
      Note('Could not save ' + Name + ': ' + E.Message);
      Exit;
    end;
  end;
  FRx.AddOrSetValue(AID, F);
  if ABatch = 0 then
    Note(Format('Receiving %s (%s)...', [StringReplace(Rel, '\', '/', [rfReplaceAll]),
      SizeText(ASize)]));
end;

procedure TSessionTools.GotFileData(const AData: TBytes);
var
  ID: Cardinal;
  F: TRxFile;
begin
  if Length(AData) < 4 then
    Exit;
  Move(AData[0], ID, 4);
  if not FRx.TryGetValue(ID, F) or (F.Stream = nil) then
    Exit;
  if Length(AData) > 4 then
    try
      F.Stream.WriteBuffer(AData[4], Length(AData) - 4);
    except
      on E: Exception do
      begin
        // Disk full or the like: give up on this file. Raising here would hit
        // every following piece too, inside the network receive loop.
        FreeAndNil(F.Stream);
        System.SysUtils.DeleteFile(F.Path);
        Note('Could not save ' + ExtractFileName(F.Path) + ': ' + E.Message);
        FRx.Remove(ID);  // frees F; its later pieces and end are ignored
        Exit;
      end;
    end;
  Inc(F.Done, Length(AData) - 4);
  if (FForm <> nil) and (TThread.GetTickCount64 - FLastProgress > 250) then
  begin
    FLastProgress := TThread.GetTickCount64;
    if F.Size > 0 then
      FForm.SetProgress(Format('Receiving %d%%', [F.Done * 100 div F.Size]));
  end;
end;

procedure TSessionTools.GotFileEnd(const AData: TBytes; ACancelled: Boolean);
var
  ID: Cardinal;
  F: TRxFile;
  Name: string;
begin
  if Length(AData) < 4 then
    Exit;
  Move(AData[0], ID, 4);
  if not FRx.TryGetValue(ID, F) then
    Exit;
  FreeAndNil(F.Stream);
  Name := ExtractFileName(F.Path);
  if ACancelled then
  begin
    System.SysUtils.DeleteFile(F.Path);
    Note('Cancelled: ' + Name);
  end
  else
  begin
    Inc(FFilesReceived);
    if F.Batch = 0 then
      Note('Received ' + Name + ' (in Downloads\Reach Out)');
  end;
  FRx.Remove(ID);  // frees F
  if FForm <> nil then
    FForm.SetProgress('');
end;

procedure TSessionTools.Tick;
begin
  PumpFiles;
  PumpImage;
  ReportProgress;
  // Host: fresh little pictures of the screens every 1.5 s while the helper
  // shows them (and not while a file transfer fills the link)
  if not FIsViewer and FThumbsOn and (Length(FMonitors) > 1) and
     (TThread.GetTickCount64 - FLastThumbs >= ThumbEveryMs) and
     (FChannel.Backlog < 8) then
  begin
    FLastThumbs := TThread.GetTickCount64;
    try
      SendThumbs;
    except
      // a failed little picture is simply skipped
    end;
  end;
  if (FTx <> nil) and (FForm <> nil) and (FTxSize > 0) and
     (TThread.GetTickCount64 - FLastProgress > 250) then
  begin
    FLastProgress := TThread.GetTickCount64;
    FForm.SetProgress(Format('Sending %d%%', [FTxDone * 100 div FTxSize]));
  end;
end;

procedure TSessionTools.SendProfile;
var
  Ini: TIniFile;
  Name, Company, Email, Phone, PicPath: string;
  Pic: TPicture;
  Bmp: TBitmap;
  W, H, Row: Integer;
  Raw, Zipped, Data: TBytes;
  Sz: Word;
  HasPic: Boolean;

  function Clean(const S: string): string;
  begin
    Result := StringReplace(S, '|', '/', [rfReplaceAll]);
  end;

begin
  // Settings > Profile, saved in %APPDATA%\Reach\Reach.ini
  Ini := TIniFile.Create(IncludeTrailingPathDelimiter(
    GetEnvironmentVariable('APPDATA')) + 'Reach\Reach.ini');
  try
    Name := Ini.ReadString('Profile', 'Name', GetEnvironmentVariable('USERNAME'));
    Company := Ini.ReadString('Profile', 'Company', '');
    Email := Ini.ReadString('Profile', 'Email', '');
    Phone := Ini.ReadString('Profile', 'Phone', '');
    PicPath := Ini.ReadString('Profile', 'Picture', '');
  finally
    Ini.Free;
  end;
  // The picture, scaled to at most 96 x 96, as plain BGR rows
  Raw := nil;
  W := 0;
  H := 0;
  if (PicPath <> '') and FileExists(PicPath) then
  begin
    Pic := TPicture.Create;
    Bmp := TBitmap.Create;
    try
      try
        Pic.LoadFromFile(PicPath);
        if (Pic.Width > 0) and (Pic.Height > 0) then
        begin
          if Pic.Width >= Pic.Height then
          begin
            W := 96;
            H := Max(1, Round(96 * Pic.Height / Pic.Width));
          end
          else
          begin
            H := 96;
            W := Max(1, Round(96 * Pic.Width / Pic.Height));
          end;
          Bmp.PixelFormat := pf24bit;
          Bmp.SetSize(W, H);
          SetStretchBltMode(Bmp.Canvas.Handle, HALFTONE);
          SetBrushOrgEx(Bmp.Canvas.Handle, 0, 0, nil);
          Bmp.Canvas.StretchDraw(Rect(0, 0, W, H), Pic.Graphic);
          SetLength(Raw, W * H * 3);
          for Row := 0 to H - 1 do
            Move(Bmp.ScanLine[Row]^, Raw[Row * W * 3], W * 3);
        end;
      except
        Raw := nil;  // not a picture we can read: send the name only
      end;
    finally
      Bmp.Free;
      Pic.Free;
    end;
  end;
  HasPic := Length(Raw) > 0;
  FChannel.PostText(mkProfile, Clean(Name) + '|' + Clean(Company) + '|' +
    Clean(Email) + '|' + Clean(Phone) + '|' + IntToStr(Ord(HasPic)));
  if HasPic then
  begin
    ZCompress(Raw, Zipped);
    SetLength(Data, 4 + Length(Zipped));
    Sz := W;
    Move(Sz, Data[0], 2);
    Sz := H;
    Move(Sz, Data[2], 2);
    Move(Zipped[0], Data[4], Length(Zipped));
    FChannel.PostBytes(mkProfilePic, Data);
  end;
end;

procedure TSessionTools.GotProfilePic(const AData: TBytes);
var
  W, H, Row: Integer;
  Sz: Word;
  Raw: TBytes;
begin
  if Length(AData) > 4 then
  begin
    Move(AData[0], Sz, 2);
    W := Sz;
    Move(AData[2], Sz, 2);
    H := Sz;
    if (W > 0) and (H > 0) and (W <= 256) and (H <= 256) then
      try
        ZDecompress(Copy(AData, 4, Length(AData) - 4), Raw);
        if Length(Raw) = W * H * 3 then
        begin
          if FHelperPic = nil then
            FHelperPic := TBitmap.Create;
          FHelperPic.PixelFormat := pf24bit;
          FHelperPic.SetSize(W, H);
          for Row := 0 to H - 1 do
            Move(Raw[Row * W * 3], FHelperPic.ScanLine[Row]^, W * 3);
        end;
      except
        FreeAndNil(FHelperPic);  // damaged: show the name only
      end;
  end;
  FProfileDone := True;
  if Assigned(FOnProfile) then
    FOnProfile(Self);
end;

procedure TSessionTools.ReportProgress;
var
  F, Rx: TRxFile;
  Left: Integer;
  It: TTxItem;
begin
  if not Assigned(FOnSendProgress) then
    Exit;
  Rx := nil;
  for F in FRx.Values do
    if (F.Size > 0) and ((Rx = nil) or (F.Done < Rx.Done)) then
      Rx := F;
  if (FTx <> nil) or (Rx <> nil) then
  begin
    if TThread.GetTickCount64 - FLastSendProgress < 150 then
      Exit;
    FLastSendProgress := TThread.GetTickCount64;
    FProgressShown := True;
    if FTx <> nil then
    begin
      Left := 0;
      for It in FSendQueue do
        if It.Path <> '' then
          Inc(Left);
      FOnSendProgress(Self, FTxRel, FTxDone, FTxSize, Left);
    end
    else
      // Receiving: the name starts with "Receiving " (the viewer shows it as is)
      FOnSendProgress(Self, 'Receiving ' + ExtractFileName(Rx.Path), Rx.Done,
        Rx.Size, FRx.Count - 1);
  end
  else if FProgressShown and (FSendQueue.Count = 0) then
  begin
    FProgressShown := False;
    FOnSendProgress(Self, '', 0, 0, 0);  // done: hide the progress
  end;
end;

procedure TSessionTools.GotFileRefuse(const AData: TBytes);
var
  ID: Cardinal;
begin
  if Length(AData) < 4 then
    Exit;
  Move(AData[0], ID, 4);
  if (FTx = nil) or (ID <> FTxID) then
    Exit;
  // The person on the other PC cancelled: stop this file and the queued ones
  FreeAndNil(FTx);
  FSendQueue.Clear;
  Note('The other PC cancelled ' + FTxRel, False);
  if FForm <> nil then
    FForm.SetProgress('');
end;

procedure TSessionTools.CancelSend;
var
  Data: TBytes;
  ID: Cardinal;
  F: TRxFile;
begin
  FSendQueue.Clear;
  // Files coming in stop too: the other PC is asked to stop sending them
  for ID in FRx.Keys.ToArray do
  begin
    F := FRx[ID];
    FreeAndNil(F.Stream);
    System.SysUtils.DeleteFile(F.Path);
    SetLength(Data, 4);
    Move(ID, Data[0], 4);
    FChannel.Post(mkFileRefuse, Data);
    Note('Cancelled receiving ' + ExtractFileName(F.Path), False);
    FRx.Remove(ID);
  end;
  if FTx = nil then
  begin
    if FForm <> nil then
      FForm.SetProgress('');
    Exit;
  end;
  // The other PC deletes the part it already has
  SetLength(Data, 4);
  Move(FTxID, Data[0], 4);
  FChannel.Post(mkFileCancel, Data);
  FreeAndNil(FTx);
  Note('Cancelled sending ' + FTxRel, False);
  if FForm <> nil then
    FForm.SetProgress('');
end;

function TSessionTools.Thumb(AIndex: Integer): TBitmap;
begin
  if (AIndex >= 0) and (AIndex < Length(FThumbs)) then
    Result := FThumbs[AIndex]
  else
    Result := nil;
end;

procedure TSessionTools.SendThumbs;
var
  I, W, H, Row: Integer;
  R: TRect;
  Bmp: TBitmap;
  DC: HDC;
  Raw, Zipped, Data: TBytes;
  Src: PByte;
  Hdr: array[0..4] of Byte;
  Sz: Word;
begin
  for I := 0 to High(FMonitors) do
  begin
    R := FMonitors[I];
    if (R.Width <= 0) or (R.Height <= 0) then
      Continue;
    W := ThumbWidth;
    H := Round(W * R.Height / R.Width);
    if H < 8 then
      H := 8;
    Bmp := TBitmap.Create;
    try
      Bmp.PixelFormat := pf24bit;
      Bmp.SetSize(W, H);
      DC := GetDC(0);
      try
        SetStretchBltMode(Bmp.Canvas.Handle, HALFTONE);
        SetBrushOrgEx(Bmp.Canvas.Handle, 0, 0, nil);
        StretchBlt(Bmp.Canvas.Handle, 0, 0, W, H, DC, R.Left, R.Top, R.Width,
          R.Height, SRCCOPY);
      finally
        ReleaseDC(0, DC);
      end;
      SetLength(Raw, W * H * 3);
      for Row := 0 to H - 1 do
      begin
        Src := Bmp.ScanLine[Row];
        Move(Src^, Raw[Row * W * 3], W * 3);
      end;
    finally
      Bmp.Free;
    end;
    ZCompress(Raw, Zipped);
    Hdr[0] := I;
    Sz := W;
    Move(Sz, Hdr[1], 2);
    Sz := H;
    Move(Sz, Hdr[3], 2);
    SetLength(Data, 5 + Length(Zipped));
    Move(Hdr[0], Data[0], 5);
    Move(Zipped[0], Data[5], Length(Zipped));
    FChannel.PostBytes(mkThumb, Data);
  end;
end;

procedure TSessionTools.GotThumb(const AData: TBytes);
var
  I, W, H, Row: Integer;
  Sz: Word;
  Raw: TBytes;
begin
  if Length(AData) < 6 then
    Exit;
  I := AData[0];
  Move(AData[1], Sz, 2);
  W := Sz;
  Move(AData[3], Sz, 2);
  H := Sz;
  if (W = 0) or (H = 0) or (W > 1024) or (H > 1024) then
    Exit;
  try
    ZDecompress(Copy(AData, 5, Length(AData) - 5), Raw);
  except
    Exit;
  end;
  if Length(Raw) <> W * H * 3 then
    Exit;
  if I >= Length(FThumbs) then
    SetLength(FThumbs, I + 1);
  if FThumbs[I] = nil then
  begin
    FThumbs[I] := TBitmap.Create;
    FThumbs[I].PixelFormat := pf24bit;
  end;
  FThumbs[I].SetSize(W, H);
  for Row := 0 to H - 1 do
    Move(Raw[Row * W * 3], FThumbs[I].ScanLine[Row]^, W * 3);
  FThumbs[I].Modified := True;
  if Assigned(FOnThumb) then
    FOnThumb(Self, I);
end;

{ Screens and restart }

procedure TSessionTools.GotMonitors(const AData: TBytes);
var
  N, I, L, T, W, H: Integer;
begin
  if not FIsViewer or (Length(AData) < 1) then
    Exit;
  N := AData[0];
  if Length(AData) < 1 + N * 17 then
    Exit;
  SetLength(FMonitors, N);
  for I := 0 to N - 1 do
  begin
    Move(AData[1 + I * 17], L, 4);
    Move(AData[5 + I * 17], T, 4);
    Move(AData[9 + I * 17], W, 4);
    Move(AData[13 + I * 17], H, 4);
    FMonitors[I] := Bounds(L, T, W, H);
    if AData[17 + I * 17] <> 0 then
      FPrimary := I;
  end;
  if Assigned(FOnMonitors) then
    FOnMonitors(Self);
end;

procedure TSessionTools.PickMonitor(AIndex: Integer);
begin
  if (AIndex >= 0) and (AIndex < 256) then
    FChannel.Post(mkPickMonitor, TBytes.Create(Byte(AIndex)));
end;

function TSessionTools.GetRestartAsked: Boolean;
begin
  Result := FRestartAsked or FElevateAsked;
end;

procedure TSessionTools.RequestElevate;
begin
  FElevateAsked := True;
  FChannel.Post(mkElevate, nil);
end;

procedure TSessionTools.DoElevate;
begin
  // The Local System broker already provides admin-window support after consent.
  // Do not restart Reach or show UAC when that broker is available.
  if IsProcessElevated or PrivilegedDesktopAgentAvailable then
  begin
    FChannel.Post(mkElevateNo, TBytes.Create(1));
    Exit;
  end;
  // Without the service, the person here must approve elevation in Windows.
  Note('Your helper asks for administrator rights, so they can also work in ' +
    'admin windows. Click Yes in the Windows prompt to allow it.');
  if ShellExecute(0, 'runas', PChar(ParamStr(0)), nil, nil, SW_SHOWNORMAL) > 32 then
    TThread.ForceQueue(nil,
      procedure
      begin
        Application.MainForm.Close;  // the elevated Reach takes over
      end)
  else
  begin
    Note('Admin rights not given.');
    FChannel.Post(mkElevateNo, TBytes.Create(0));
  end;
end;

procedure TSessionTools.MarkRestartAsked;
begin
  FRestartAsked := True;
end;

procedure TSessionTools.RequestRestart;
begin
  FRestartAsked := True;
  FChannel.Post(mkRestart, nil);
end;

function EnableShutdownPrivilege: Boolean;
var
  Token: THandle;
  Tp: TTokenPrivileges;
  Dummy: DWORD;
begin
  Result := False;
  if not OpenProcessToken(GetCurrentProcess, TOKEN_ADJUST_PRIVILEGES or TOKEN_QUERY,
    Token) then
    Exit;
  try
    if not LookupPrivilegeValue(nil, 'SeShutdownPrivilege', Tp.Privileges[0].Luid) then
      Exit;
    Tp.PrivilegeCount := 1;
    Tp.Privileges[0].Attributes := SE_PRIVILEGE_ENABLED;
    Dummy := 0;
    Result := AdjustTokenPrivileges(Token, False, Tp, 0, nil, Dummy);
  finally
    CloseHandle(Token);
  end;
end;

procedure TSessionTools.DoRestart;
var
  Key: HKEY;
  Cmd: string;
begin
  Note('Your helper is restarting this PC. Reach Out starts again after you sign in.');
  // Start Reach once at the next sign-in, so the helper can connect again
  Cmd := '"' + Application.ExeName + '"';
  if RegCreateKeyEx(HKEY_CURRENT_USER,
    'Software\Microsoft\Windows\CurrentVersion\RunOnce', 0, nil, 0, KEY_SET_VALUE,
    nil, Key, nil) = ERROR_SUCCESS then
    try
      RegSetValueEx(Key, 'ReachOut', 0, REG_SZ, PChar(Cmd),
        (Length(Cmd) + 1) * SizeOf(Char));
    finally
      RegCloseKey(Key);
    end;
  EnableShutdownPrivilege;
  // As SYSTEM at the sign-in screen (ReachLogon) ExitWindowsEx only ends this
  // process's own logon session; restart the PC the way services do
  if IsLocalSystemProcess then
    InitiateSystemShutdownEx(nil, nil, 0, True, True, ShutdownReasonPlanned)
  else
    ExitWindowsEx(EWX_REBOOT or EWX_FORCEIFHUNG,
      ShutdownReasonPlanned);
end;

{ Report }

procedure TSessionTools.WriteReport;
var
  F: TextFile;
  Path, Role, Name: string;
  IsNew: Boolean;
begin
  // One line per session, for an overview or billing. Semicolons, so it opens
  // in Excel with Dutch/European settings as columns.
  try
    Path := SessionReportFile;
    ForceDirectories(ExtractFilePath(Path));
    IsNew := not FileExists(Path);
    AssignFile(F, Path);
    if IsNew then
      Rewrite(F)
    else
      Append(F);
    try
      if IsNew then
        WriteLn(F, 'Start;End;Minutes;Role;Partner ID;Partner;Remote PC;' +
          'Files sent;Files received;Chat messages');
      if FIsViewer then
        Role := 'Helper'
      else
        Role := 'Helped';
      Name := StringReplace(FPartnerName, ';', ',', [rfReplaceAll]);
      WriteLn(F, Format('%s;%s;%d;%s;%s;%s;%s;%d;%d;%d', [
        FormatDateTime('yyyy-mm-dd hh:nn', FStart),
        FormatDateTime('yyyy-mm-dd hh:nn', Now),
        Round((Now - FStart) * 24 * 60), Role, FPartnerID, Name,
        StringReplace(FRemoteInfo, ';', ',', [rfReplaceAll]),
        FFilesSent, FFilesReceived, FChats]));
    finally
      CloseFile(F);
    end;
  except
    // the report must never get in the way of ending a session
  end;
end;

end.

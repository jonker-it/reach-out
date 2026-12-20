unit ReachFrames;

{ Packets for the screen sharing session on the direct UDP path of ReachNet.
  Every packet starts with a type byte >= $80, so ReachNet can tell them
  apart from its own text commands (HELLO, PUNCH, MSG, ...).

  Screen updates travel as numbered frames. A frame is one zlib blob split
  into chunks of at most ChunkPayload bytes. The host keeps one frame in
  flight: the viewer answers FRAME_ACK once it has every chunk, or
  FRAME_NACK with the missing chunk numbers, and the host resends those.
  When the host hears nothing it resends the last chunk to get an answer.

  Several frames in flight (2026-10-07): when the viewer says it can
  (mkCaps bit 1), the host keeps up to MaxFramesInFlight frames moving at
  once and sends PKT_FRAME_CHUNK2, which also carries the oldest frame the
  host still sends. The viewer ACKs or NACKs each frame on its own and hands
  the frames on strictly in order (H.264 and tile updates build on the one
  before); a frame older than "oldest" that it does not have was given up by
  the host, which then always starts again with a full picture or key frame.
  So the next frame no longer waits for a whole round trip: 60 frames a
  second also over a link with a 40 ms round trip.

  Input events are numbered. The viewer resends every unacknowledged event
  until the host acknowledges it; the host applies each number once, in
  order. }

interface

uses
  System.SysUtils, System.Classes, System.Generics.Collections, System.Math,
  IdGlobal;

const
  PKT_FRAME_CHUNK = $81;  // [type][frame:4][index:2][count:2][payload]
  PKT_FRAME_ACK   = $82;  // [type][frame:4]
  PKT_FRAME_NACK  = $83;  // [type][frame:4][n:2][index:2 * n]
  PKT_INPUT       = $84;  // [type][n:1][TInputEvent * n]
  PKT_INPUT_ACK   = $85;  // [type][seq:4] highest event applied
  PKT_WANT_FULL   = $86;  // [type] viewer asks for a complete frame
  PKT_MODE        = $87;  // [type][mode:1] host tells the viewer what it may do
  PKT_MSG         = $88;  // [type][seq:4][kind:1][flags:1][payload] reliable message
  PKT_MSG_ACK     = $89;  // [type][seq:4] every message up to seq was delivered
  PKT_AUDIO       = $8A;  // [type][seq:4][mu-law samples] host -> viewer, not resent
  PKT_FRAME_CHUNK2 = $8B; // [type][frame:4][index:2][count:2][oldest:4][payload]
                          // several frames in flight; oldest = the oldest frame
                          // the host still sends (older ones are done or given up)

  // mkCaps flags (viewer -> host)
  capH264     = 1;        // can show H.264 video
  capPipeline = 2;        // takes PKT_FRAME_CHUNK2: several frames in flight

  // Reliable message kinds (TMsgChannel), used in both directions
  mkChat        = 1;      // UTF-8 text; long texts come in parts (mfMore)
  mkClipboard   = 2;      // UTF-8 clipboard text, in parts like chat
  mkFileOffer   = 3;      // [id:4][size:8][UTF-8 file name]; a file from a dropped
                          // folder has a relative path with '/' ("Folder/a/b.txt")
  mkFileData    = 4;      // [id:4][bytes]
  mkFileEnd     = 5;      // [id:4]
  mkFileCancel  = 6;      // [id:4]
  mkMonitors    = 7;      // host -> viewer: [n:1] then n * [left:4][top:4][w:4][h:4][primary:1]
  mkPickMonitor = 8;      // viewer -> host: [index:1]
  mkRestart     = 9;      // viewer -> host: restart this PC, then reconnect
  mkInfo        = 10;     // host -> viewer: UTF-8 "computer name|user name|Windows version"
  mkCaps        = 11;     // viewer -> host: [flags:1] capH264, capPipeline
  mkAudio       = 12;     // viewer -> host: [on:1] send the PC's sound or not (mute)
  mkThumbsOn    = 13;     // viewer -> host: [on:1] send little pictures of the screens
  mkThumb       = 14;     // host -> viewer: [index:1][w:2][h:2][zlib BGR rows], in parts
  mkProfile     = 15;     // viewer -> host: UTF-8 "name|company|email|phone|has picture"
  mkProfilePic  = 16;     // viewer -> host: [w:2][h:2][zlib BGR rows], in parts
  mkWallpaper   = 17;     // viewer -> host: [hide:1] 1 = plain black desktop, 0 = keep it
  mkElevate     = 18;     // viewer -> host: restart Reach as administrator (UAC prompt)
  mkElevateNo   = 19;     // host -> viewer: [why:1] 0 = declined, 1 = already admin
  mkRestartTicket = 20;   // host -> viewer before a restart: [ticket:32]; viewer ->
                          // host on reconnect: the same 32 bytes (sign-in screen)
  mkLogonHandover = 21;   // host -> viewer: the sign-in screen copy leaves because
                          // someone signed in; reconnect to their Reach Out
  mkProbe       = 22;     // viewer -> host: UTF-8 IT check request (ReachProbe)
  mkProbeResult = 23;     // host -> viewer: UTF-8 IT check answer, in parts
  mkScript      = 24;     // viewer -> host: UTF-8 "id TAB admin|user TAB reconnect 0|1 TAB
                          // name" LF script text, in parts (ReachScripts)
  mkScriptOut   = 25;     // host -> viewer: UTF-8 "id TAB start|out|reconnect|done|err
                          // TAB text", in parts
  mkScriptStop  = 26;     // viewer -> host: UTF-8 id; stop that script
  // Shared clipboard (pictures, files) and file transfer extras, both ways.
  // An older Reach Out ignores these kinds, so nothing is sent it cannot use.
  mkClipImage   = 27;     // PNG of the picture on the clipboard, in parts
  mkClipFiles   = 28;     // files were copied: [batch:4][total:8][count:4] then
                          // UTF-8 top-level names (files or folders), LF between
  mkClipFetch   = 29;     // answer to 28: [batch:4] send me that batch
  mkClipFileOffer = 30;   // [id:4][size:8][batch:4][UTF-8 relative path, '/'];
                          // its data, end and cancel are mkFileData/End/Cancel
  mkClipFilesDone = 31;   // [batch:4] every file of the batch was sent
  mkFileRefuse  = 32;     // receiver -> sender: [id:4] stop sending that file
                          // (the person cancelled it there)
  mkGaming      = 33;     // gaming mode. viewer -> host: [on:1].
                          // host -> viewer: [flags:1][top fps:1][screen Hz:1],
                          // flags gfAvailable/gfOn/gfPointerHidden/gfRelay;
                          // sent once when the session starts (announce: this
                          // PC has gaming mode), on every change, and as the
                          // answer to a request. An older PC ignores it.

  // mkGaming flags (host -> viewer)
  gfAvailable     = 1;    // this helped PC knows gaming mode
  gfOn            = 2;    // gaming mode is on now
  gfPointerHidden = 4;    // a program (a game) hid the mouse pointer: lock it
  gfRelay         = 8;    // refused / switched off: the link goes through the
                          // server; gaming mode needs the direct link

  // First byte of every screen frame blob
  fmtTiles = 0;           // then the zlib tile update (ReachCapture)
  fmtH264  = 1;           // then [width:2][height:2] and one H.264 frame (Annex-B)

  mfMore = 1;             // flags: more parts of this message follow
  MsgPayload = 1150;      // payload bytes per message packet

  // PKT_MODE values
  modeViewOnly = 0;
  modeControl  = 1;
  modePaused   = 2;

  ChunkPayload = 1200;    // with headers and the 25 bytes of encryption, datagrams
                          // stay under common 1280-byte MTUs
  ChunkHeader = 9;
  ChunkHeader2 = 13;      // PKT_FRAME_CHUNK2: the oldest frame too
  MaxFramesInFlight = 4;  // frames moving at once with capPipeline: 66 ms of
                          // pictures at 60 a second, more than most round trips
  MaxNackEntries = 500;
  MaxInputPerPacket = 90;
  ProbeIntervalMs = 150;  // host resends the last chunk this often to prompt a reply

  // TInputEvent.Kind
  ikMouseMove = 1;
  ikMouseDown = 2;        // Data: 0 left, 1 right, 2 middle
  ikMouseUp   = 3;
  ikWheel     = 4;        // Data: wheel delta
  ikKeyDown   = 5;        // Data: virtual key code
  ikKeyUp     = 6;
  // Gaming mode only (sent after the host said gfOn; an older host ignores them)
  ikMouseRel  = 7;        // X, Y: how far the mouse moved (counts), no position
  ikMouseButton = 8;      // Data: button 0 left, 1 right, 2 middle, 3 X1, 4 X2,
                          // plus gbUp for a release; where the pointer is now
  ikMouseWheelHere = 9;   // Data: wheel delta; X = 1 for the sideways wheel
  ikScanDown  = 10;       // Data: scan code, plus gsExtended for an E0 key;
  ikScanUp    = 11;       // X: the virtual key (for Ctrl+Alt+End and the log)
  gbUp        = $100;
  gsExtended  = $100;

type
  TInputEvent = packed record
    Seq: Cardinal;
    Kind: Byte;
    X, Y: SmallInt;       // position in host screen pixels
    Data: Integer;
  end;

  TInputApplyProc = reference to procedure(const AEvent: TInputEvent);

  /// Host side: splits a frame into chunks and resends what the viewer misses.
  TFrameSender = class
  private
    FChunks: TArray<TIdBytes>;
    FQueue: TList<Word>;
    FFrameID: Cardinal;
    FInFlight: Boolean;
    FLastSend: UInt64;
  public
    constructor Create;
    destructor Destroy; override;
    /// Starts sending a new frame. Only call when InFlight is False.
    procedure Start(const ABlob: TBytes);
    /// Gives up on the frame in flight (e.g. it never completed). After this
    /// InFlight is False, so the caller can capture and send a fresh one.
    procedure Cancel;
    /// Packets to send now, at most AMax.
    function NextPackets(AMax: Integer): TArray<TIdBytes>;
    procedure HandleAck(const AData: TIdBytes);
    procedure HandleNack(const AData: TIdBytes);
    property InFlight: Boolean read FInFlight;
  end;

  /// Viewer side: puts chunks back together and says what is missing.
  TFrameReceiver = class
  private
    FFrameID: Cardinal;
    FDoneID: Cardinal;
    FChunks: TArray<TIdBytes>;
    FGot: TArray<Boolean>;
    FHave: Integer;
    FLastChunk: UInt64;      // when the last chunk of the frame arrived
    FLastNack: UInt64;       // when PendingNack last asked
    function MakeNack: TIdBytes;
  public
    /// Feeds one FRAME_CHUNK packet. AReply is an ACK or NACK to send back
    /// (empty when nothing needs saying). Returns True with the frame in
    /// ABlob when the frame is complete.
    function HandleChunk(const AData: TIdBytes; out ABlob: TBytes;
      out AReply: TIdBytes): Boolean;
    /// When a frame is partly received but not complete, returns True with a
    /// NACK for the missing chunks. The viewer calls this on a timer so it keeps
    /// asking even if the frame's last chunk was the one that got lost (then it
    /// would never otherwise know to ask).
    /// AQuietMs: only once no chunk has arrived for that long (and not more
    /// often than that), so a NACK goes out as soon as the stream stalls
    /// instead of on the next 100 ms tick, which the host waits for.
    function PendingNack(out AReply: TIdBytes; AQuietMs: Cardinal = 0): Boolean;
  end;

  /// Host side, both kinds of viewer: up to MaxInFlight frames moving at once,
  /// each one resent in parts until the viewer has it. With Legacy (a viewer
  /// without capPipeline) it sends PKT_FRAME_CHUNK and keeps one frame in
  /// flight, exactly as TFrameSender.
  TFrameWindowSender = class
  private
    type
      TTxFrame = class
        ID: Cardinal;
        Chunks: TArray<TIdBytes>;
        Queue: TList<Word>;
        Started: UInt64;     // tick when Start made it
        LastSend: UInt64;    // tick of its last packet, for the probe
        constructor Create;
        destructor Destroy; override;
      end;
    var
      FFrames: TObjectList<TTxFrame>;  // in flight, oldest first
      FNextID: Cardinal;
      FMaxInFlight: Integer;
      FLegacy: Boolean;
    function Find(AID: Cardinal): Integer;
    procedure SetLegacy(AValue: Boolean);
    procedure SetMaxInFlight(AValue: Integer);
  public
    constructor Create;
    destructor Destroy; override;
    /// Fewer than MaxInFlight frames are in flight: a new one may start.
    function CanStart: Boolean;
    /// Starts sending a new frame. Only call when CanStart.
    procedure Start(const ABlob: TBytes);
    /// Gives up on every frame in flight. The next frame must be a full
    /// picture or a key frame: the viewer drops what it did not get.
    procedure Cancel;
    /// Packets to send now, at most AMax: the frames' parts oldest first, or
    /// when everything went out and no answer came, a probe per frame.
    function NextPackets(AMax: Integer): TArray<TIdBytes>;
    /// True when the ACK was for a frame in flight; AMs = how long it took.
    function HandleAck(const AData: TIdBytes; out AMs: Cardinal): Boolean;
    procedure HandleNack(const AData: TIdBytes);
    function InFlight: Boolean;
    function Count: Integer;
    /// When the oldest frame in flight started (0 = none in flight).
    function OldestStarted: UInt64;
    /// One frame at a time with PKT_FRAME_CHUNK (setting it cancels).
    property Legacy: Boolean read FLegacy write SetLegacy;
    property MaxInFlight: Integer read FMaxInFlight write SetMaxInFlight;
  end;

  /// Viewer side for PKT_FRAME_CHUNK2: puts several frames back together at
  /// once and hands them on in order.
  TFrameWindowReceiver = class
  private
    type
      TRxFrame = class
        Chunks: TArray<TIdBytes>;
        Got: TArray<Boolean>;
        Have: Integer;
        Complete: Boolean;
        LastChunk: UInt64;
        LastNack: UInt64;
      end;
    var
      FFrames: TObjectDictionary<Cardinal, TRxFrame>;  // not handed on yet
      FNext: Cardinal;       // the next frame to hand on (0 = none seen yet)
    function MakeNack(AID: Cardinal; F: TRxFrame): TIdBytes;
    procedure DropBefore(AID: Cardinal);
  public
    constructor Create;
    destructor Destroy; override;
    /// Feeds one PKT_FRAME_CHUNK2 packet. AReply is an ACK or NACK to send
    /// back (empty when nothing needs saying). Returns the frames that are now
    /// complete and in order, oldest first (often none, sometimes several).
    function HandleChunk(const AData: TIdBytes; out AReply: TIdBytes): TArray<TBytes>;
    /// A NACK for every frame that is partly in but got no chunk for AQuietMs
    /// (and was not asked for in that time).
    function PendingNacks(AQuietMs: Cardinal): TArray<TIdBytes>;
  end;

  /// Viewer side: numbers input events and resends them until acknowledged.
  TInputSender = class
  private
    FPending: TList<TInputEvent>;
    FNextSeq: Cardinal;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Add(AKind: Byte; AX, AY: SmallInt; AData: Integer);
    /// The oldest unacknowledged events as one packet, or empty.
    function Packet: TIdBytes;
    procedure HandleAck(const AData: TIdBytes);
  end;

  /// Host side: applies each input event once, in order.
  TInputReceiver = class
  private
    FApplied: Cardinal;
  public
    /// Applies new events from an INPUT packet and returns the INPUT_ACK.
    function HandleInput(const AData: TIdBytes;
      const AApply: TInputApplyProc): TIdBytes;
  end;

  TChannelMsg = record
    Kind: Byte;
    More: Boolean;          // more parts of the same message follow
    Data: TBytes;
  end;

  /// A reliable, ordered message stream in both directions over the session's
  /// UDP link, for chat, clipboard, files and commands. Every message is
  /// numbered; the receiver delivers them in order and acknowledges the
  /// highest one it has delivered; the sender resends what is not acknowledged.
  ///
  /// 2026-12-18 (faster file transfer): the window grows and shrinks with the
  /// link (slow start, halved on a loss, at most MsgMaxWindow), the resend
  /// time follows the measured round trip, and the acknowledgement may carry
  /// a bitmap of the messages that arrived ahead of a gap, so only the missing
  /// ones are sent again. Older Reach Out reads only the first 5 bytes of an
  /// acknowledgement and still works.
  TMsgChannel = class
  private
    type
      TOutMsg = record
        Seq: Cardinal;
        Packet: TIdBytes;
        LastSent: Double;   // PreciseMs of the last send, 0 = not sent yet
        Sends: Integer;     // how often it was sent
        Sacked: Boolean;    // the receiver has it (ahead of a gap)
        FastDone: Boolean;  // sent again once because later ones arrived
      end;
    var
      FOut: TList<TOutMsg>;
      FNextSeq: Cardinal;
      FDelivered: Cardinal;  // highest sequence delivered in order
      FEarly: TDictionary<Cardinal, TIdBytes>;  // arrived ahead of a gap
      FAckDue: Boolean;
      FAckUrgent: Boolean;   // a gap or a resend: acknowledge at once
      FRxSinceAck: Integer;  // messages taken since the last acknowledgement
      // Sender: congestion window (messages), round trip and resend time
      FCwnd: Double;
      FSsthresh: Double;
      FSrtt: Double;         // ms, 0 = not measured yet
      FRttVar: Double;
      FRto: Cardinal;        // ms
      FRecoverSeq: Cardinal; // one window reduction per loss
      FLastCut: Double;      // PreciseMs of the last reduction
      // Undo of a reduction that a needless resend caused (the acknowledgement
      // of the original came back right after the resend)
      FUndoCwnd, FUndoSsthresh: Double;
      FUndoValid: Boolean;
      FHighestSacked: Cardinal;
      FLastSend: UInt64;     // when Poll last sent a message
      // Optional pacing (bytes per second, 0 = none): a free relay drops
      // what goes over its limit, so stay under it
      FRate: Integer;
      FTokens: Double;
      FTokLast: UInt64;
    procedure Grow(ACount: Integer);
    procedure LossEvent(AFactor: Double);
    procedure SetRtoFromSrtt;
    function MakeAck: TIdBytes;
    function GetWindow: Integer;
    procedure SetRate(AValue: Integer);
  public
    constructor Create;
    destructor Destroy; override;
    /// Queues one message part (APayload at most MsgPayload bytes).
    procedure Post(AKind: Byte; const APayload: TBytes; AMore: Boolean = False);
    /// Queues a text of any length, split into parts.
    procedure PostText(AKind: Byte; const AText: string);
    /// Queues data of any length, split into parts.
    procedure PostBytes(AKind: Byte; const AData: TBytes);
    /// Messages queued or not yet acknowledged. File transfer keeps this small.
    function Backlog: Integer;
    /// Packets to send now: new messages and resends of unacknowledged ones,
    /// plus an acknowledgement when one is due.
    function Poll: TArray<TIdBytes>;
    /// Feeds a PKT_MSG packet; returns the messages that are now in order.
    function HandleMsg(const AData: TIdBytes): TArray<TChannelMsg>;
    procedure HandleAck(const AData: TIdBytes);
    /// After HandleMsg: an acknowledgement to send right away (every few
    /// messages, or at once after a gap), nil when the timer's Poll can do it.
    function TakeAck: TIdBytes;
    /// Messages that may be on their way at once now (the congestion window).
    property Window: Integer read GetWindow;
    /// Bytes per second the channel may send (0 = no limit).
    property RateLimit: Integer read FRate write SetRate;
  public
    // Counters for the log (only ever go up)
    StatBytesOut: Int64;    // message packets sent, resends included
    StatResendTimeout: Integer;
    StatResendFast: Integer;
    StatMsgsIn: Int64;      // message packets received
    StatDupIn: Integer;     // received again (already delivered)
    StatSpurious: Integer;  // resends found needless (window reduction undone)
    function SrttMs: Integer;
    function RtoMs: Integer;
  end;

function MakePacket(AType: Byte): TIdBytes;
function ReadCardinal(const AData: TIdBytes; AOffset: Integer): Cardinal;
function ReadWord(const AData: TIdBytes; AOffset: Integer): Word;

implementation

uses
  System.Diagnostics;

/// Milliseconds with fractions from the performance counter: GetTickCount64
/// moves in ~16 ms steps, too coarse for the round trip of a fast link
function PreciseMs: Double;
begin
  Result := TStopwatch.GetTimeStamp * 1000.0 / TStopwatch.Frequency;
  if Result <= 0 then
    Result := 1;  // 0 means "not sent yet"
end;

function MakePacket(AType: Byte): TIdBytes;
begin
  SetLength(Result, 1);
  Result[0] := AType;
end;

function ReadCardinal(const AData: TIdBytes; AOffset: Integer): Cardinal;
begin
  Move(AData[AOffset], Result, SizeOf(Result));
end;

function ReadWord(const AData: TIdBytes; AOffset: Integer): Word;
begin
  Move(AData[AOffset], Result, SizeOf(Result));
end;

function MakeFrameAck(AFrame: Cardinal): TIdBytes;
begin
  SetLength(Result, 5);
  Result[0] := PKT_FRAME_ACK;
  Move(AFrame, Result[1], 4);
end;

{ TFrameSender }

constructor TFrameSender.Create;
begin
  inherited Create;
  FQueue := TList<Word>.Create;
end;

destructor TFrameSender.Destroy;
begin
  FQueue.Free;
  inherited;
end;

procedure TFrameSender.Start(const ABlob: TBytes);
var
  Count, I, Len: Integer;
  Index, Total: Word;
begin
  Inc(FFrameID);
  Count := (Length(ABlob) + ChunkPayload - 1) div ChunkPayload;
  if Count = 0 then
    Count := 1;
  Total := Count;
  SetLength(FChunks, Count);
  FQueue.Clear;
  for I := 0 to Count - 1 do
  begin
    Len := Length(ABlob) - I * ChunkPayload;
    if Len > ChunkPayload then
      Len := ChunkPayload;
    if Len < 0 then
      Len := 0;
    Index := I;
    SetLength(FChunks[I], ChunkHeader + Len);
    FChunks[I][0] := PKT_FRAME_CHUNK;
    Move(FFrameID, FChunks[I][1], 4);
    Move(Index, FChunks[I][5], 2);
    Move(Total, FChunks[I][7], 2);
    if Len > 0 then
      Move(ABlob[I * ChunkPayload], FChunks[I][ChunkHeader], Len);
    FQueue.Add(Index);
  end;
  FInFlight := True;
  FLastSend := 0;
end;

procedure TFrameSender.Cancel;
begin
  FInFlight := False;
  FQueue.Clear;
  FChunks := nil;
end;

function TFrameSender.NextPackets(AMax: Integer): TArray<TIdBytes>;
var
  N, I: Integer;
  Tick: UInt64;
begin
  Result := nil;
  if not FInFlight then
    Exit;
  Tick := TThread.GetTickCount64;
  if FQueue.Count > 0 then
  begin
    N := FQueue.Count;
    if N > AMax then
      N := AMax;
    SetLength(Result, N);
    for I := 0 to N - 1 do
      Result[I] := FChunks[FQueue[I]];
    FQueue.DeleteRange(0, N);
    FLastSend := Tick;
  end
  else if Tick - FLastSend >= ProbeIntervalMs then
  begin
    // No answer yet: resend the last chunk, the viewer then ACKs or NACKs
    SetLength(Result, 1);
    Result[0] := FChunks[High(FChunks)];
    FLastSend := Tick;
  end;
end;

procedure TFrameSender.HandleAck(const AData: TIdBytes);
begin
  if (Length(AData) >= 5) and FInFlight and (ReadCardinal(AData, 1) = FFrameID) then
  begin
    FInFlight := False;
    FQueue.Clear;
  end;
end;

procedure TFrameSender.HandleNack(const AData: TIdBytes);
var
  N, I: Integer;
  Index: Word;
begin
  if (Length(AData) < 7) or not FInFlight or (ReadCardinal(AData, 1) <> FFrameID) then
    Exit;
  N := ReadWord(AData, 5);
  if Length(AData) < 7 + N * 2 then
    Exit;
  FQueue.Clear;
  for I := 0 to N - 1 do
  begin
    Index := ReadWord(AData, 7 + I * 2);
    if Index < Length(FChunks) then
      FQueue.Add(Index);
  end;
end;

{ TFrameReceiver }

function TFrameReceiver.MakeNack: TIdBytes;
var
  I: Integer;
  N, Index: Word;
begin
  SetLength(Result, 7 + MaxNackEntries * 2);
  Result[0] := PKT_FRAME_NACK;
  Move(FFrameID, Result[1], 4);
  N := 0;
  for I := 0 to High(FGot) do
    if not FGot[I] then
    begin
      Index := I;
      Move(Index, Result[7 + N * 2], 2);
      Inc(N);
      if N = MaxNackEntries then
        Break;
    end;
  Move(N, Result[5], 2);
  SetLength(Result, 7 + N * 2);
end;

function TFrameReceiver.HandleChunk(const AData: TIdBytes; out ABlob: TBytes;
  out AReply: TIdBytes): Boolean;
var
  Frame: Cardinal;
  Index, Count: Word;
  Dup: Boolean;
  I, Size, Pos: Integer;
begin
  Result := False;
  ABlob := nil;
  AReply := nil;
  if Length(AData) < ChunkHeader then
    Exit;
  Frame := ReadCardinal(AData, 1);
  Index := ReadWord(AData, 5);
  Count := ReadWord(AData, 7);

  if Frame = FDoneID then
  begin
    // Our ACK got lost; say it again
    AReply := MakeFrameAck(Frame);
    Exit;
  end;
  if Frame < FFrameID then
    Exit;  // left over from an older frame
  if Frame > FFrameID then
  begin
    FFrameID := Frame;
    FChunks := nil;
    FGot := nil;
    SetLength(FChunks, Count);
    SetLength(FGot, Count);
    FHave := 0;
  end;
  if (Count <> Length(FChunks)) or (Index >= Count) then
    Exit;

  FLastChunk := TThread.GetTickCount64;
  Dup := FGot[Index];
  if not Dup then
  begin
    FChunks[Index] := Copy(AData, ChunkHeader, Length(AData) - ChunkHeader);
    FGot[Index] := True;
    Inc(FHave);
  end;

  if FHave = Count then
  begin
    Size := 0;
    for I := 0 to Count - 1 do
      Inc(Size, Length(FChunks[I]));
    SetLength(ABlob, Size);
    Pos := 0;
    for I := 0 to Count - 1 do
      if Length(FChunks[I]) > 0 then
      begin
        Move(FChunks[I][0], ABlob[Pos], Length(FChunks[I]));
        Inc(Pos, Length(FChunks[I]));
      end;
    FDoneID := Frame;
    FChunks := nil;
    FGot := nil;
    AReply := MakeFrameAck(Frame);
    Result := True;
  end
  else if Dup or (Index = Count - 1) then
    AReply := MakeNack;
end;

function TFrameReceiver.PendingNack(out AReply: TIdBytes; AQuietMs: Cardinal): Boolean;
var
  Now: UInt64;
begin
  AReply := nil;
  // A frame is in progress (chunks sized) but not all chunks are in yet
  Result := (Length(FGot) > 0) and (FHave > 0) and (FHave < Length(FGot));
  if Result and (AQuietMs > 0) then
  begin
    Now := TThread.GetTickCount64;
    Result := (Now - FLastChunk >= AQuietMs) and (Now - FLastNack >= AQuietMs);
  end;
  if Result then
  begin
    FLastNack := TThread.GetTickCount64;
    AReply := MakeNack;
  end;
end;

{ TFrameWindowSender.TTxFrame }

constructor TFrameWindowSender.TTxFrame.Create;
begin
  inherited Create;
  Queue := TList<Word>.Create;
end;

destructor TFrameWindowSender.TTxFrame.Destroy;
begin
  Queue.Free;
  inherited;
end;

{ TFrameWindowSender }

constructor TFrameWindowSender.Create;
begin
  inherited Create;
  FFrames := TObjectList<TTxFrame>.Create(True);
  FMaxInFlight := 1;
  FLegacy := True;
end;

destructor TFrameWindowSender.Destroy;
begin
  FFrames.Free;
  inherited;
end;

function TFrameWindowSender.Find(AID: Cardinal): Integer;
var
  I: Integer;
begin
  for I := 0 to FFrames.Count - 1 do
    if FFrames[I].ID = AID then
      Exit(I);
  Result := -1;
end;

procedure TFrameWindowSender.SetLegacy(AValue: Boolean);
begin
  if AValue = FLegacy then
    Exit;
  Cancel;
  FLegacy := AValue;
end;

procedure TFrameWindowSender.SetMaxInFlight(AValue: Integer);
begin
  if AValue < 1 then
    AValue := 1;
  if AValue > MaxFramesInFlight then
    AValue := MaxFramesInFlight;
  FMaxInFlight := AValue;
end;

function TFrameWindowSender.CanStart: Boolean;
begin
  // An older viewer only ever has room for one frame
  if FLegacy then
    Result := FFrames.Count = 0
  else
    Result := FFrames.Count < FMaxInFlight;
end;

procedure TFrameWindowSender.Start(const ABlob: TBytes);
var
  F: TTxFrame;
  Count, I, Len, Hdr: Integer;
  Index, Total: Word;
begin
  Inc(FNextID);
  F := TTxFrame.Create;
  F.ID := FNextID;
  if FLegacy then
    Hdr := ChunkHeader
  else
    Hdr := ChunkHeader2;
  Count := (Length(ABlob) + ChunkPayload - 1) div ChunkPayload;
  if Count = 0 then
    Count := 1;
  Total := Count;
  SetLength(F.Chunks, Count);
  for I := 0 to Count - 1 do
  begin
    Len := Length(ABlob) - I * ChunkPayload;
    if Len > ChunkPayload then
      Len := ChunkPayload;
    if Len < 0 then
      Len := 0;
    Index := I;
    SetLength(F.Chunks[I], Hdr + Len);
    if FLegacy then
      F.Chunks[I][0] := PKT_FRAME_CHUNK
    else
      F.Chunks[I][0] := PKT_FRAME_CHUNK2;
    Move(F.ID, F.Chunks[I][1], 4);
    Move(Index, F.Chunks[I][5], 2);
    Move(Total, F.Chunks[I][7], 2);
    // [9..12] = the oldest frame in flight, filled in when it is sent
    if Len > 0 then
      Move(ABlob[I * ChunkPayload], F.Chunks[I][Hdr], Len);
    F.Queue.Add(Index);
  end;
  F.Started := TThread.GetTickCount64;
  F.LastSend := 0;
  FFrames.Add(F);
end;

procedure TFrameWindowSender.Cancel;
begin
  FFrames.Clear;
end;

function TFrameWindowSender.NextPackets(AMax: Integer): TArray<TIdBytes>;
var
  N, I, Take: Integer;
  Tick: UInt64;
  Oldest: Cardinal;
  F: TTxFrame;
  Sent: Boolean;

  procedure Add(const AChunk: TIdBytes);
  var
    P: TIdBytes;
  begin
    // A copy with the current oldest frame in it (it moves on as frames
    // are confirmed)
    P := Copy(AChunk, 0, Length(AChunk));
    if not FLegacy and (Length(P) >= ChunkHeader2) then
      Move(Oldest, P[9], 4);
    SetLength(Result, N + 1);
    Result[N] := P;
    Inc(N);
  end;

begin
  Result := nil;
  N := 0;
  if FFrames.Count = 0 then
    Exit;
  Tick := TThread.GetTickCount64;
  Oldest := FFrames[0].ID;
  Sent := False;
  // The parts still to send, oldest frame first
  for F in FFrames do
  begin
    if N >= AMax then
      Break;
    if F.Queue.Count = 0 then
      Continue;
    Take := F.Queue.Count;
    if Take > AMax - N then
      Take := AMax - N;
    for I := 0 to Take - 1 do
      Add(F.Chunks[F.Queue[I]]);
    F.Queue.DeleteRange(0, Take);
    F.LastSend := Tick;
    Sent := True;
  end;
  if Sent then
    Exit;
  // Everything went out but no answer came: resend each frame's last part,
  // the viewer then ACKs or NACKs it
  for F in FFrames do
    if Tick - F.LastSend >= ProbeIntervalMs then
    begin
      Add(F.Chunks[High(F.Chunks)]);
      F.LastSend := Tick;
    end;
end;

function TFrameWindowSender.HandleAck(const AData: TIdBytes; out AMs: Cardinal): Boolean;
var
  I: Integer;
begin
  AMs := 0;
  Result := False;
  if Length(AData) < 5 then
    Exit;
  I := Find(ReadCardinal(AData, 1));
  if I < 0 then
    Exit;
  AMs := Cardinal(TThread.GetTickCount64 - FFrames[I].Started);
  FFrames.Delete(I);  // frees it
  Result := True;
end;

procedure TFrameWindowSender.HandleNack(const AData: TIdBytes);
var
  N, I, K: Integer;
  Index: Word;
  F: TTxFrame;
begin
  if Length(AData) < 7 then
    Exit;
  K := Find(ReadCardinal(AData, 1));
  if K < 0 then
    Exit;
  F := FFrames[K];
  N := ReadWord(AData, 5);
  if Length(AData) < 7 + N * 2 then
    Exit;
  F.Queue.Clear;
  for I := 0 to N - 1 do
  begin
    Index := ReadWord(AData, 7 + I * 2);
    if Index < Length(F.Chunks) then
      F.Queue.Add(Index);
  end;
end;

function TFrameWindowSender.InFlight: Boolean;
begin
  Result := FFrames.Count > 0;
end;

function TFrameWindowSender.Count: Integer;
begin
  Result := FFrames.Count;
end;

function TFrameWindowSender.OldestStarted: UInt64;
begin
  if FFrames.Count > 0 then
    Result := FFrames[0].Started
  else
    Result := 0;
end;

{ TFrameWindowReceiver }

const
  MaxFramesAhead = 64;  // frames further ahead than this are not kept

constructor TFrameWindowReceiver.Create;
begin
  inherited Create;
  FFrames := TObjectDictionary<Cardinal, TRxFrame>.Create([doOwnsValues]);
end;

destructor TFrameWindowReceiver.Destroy;
begin
  FFrames.Free;
  inherited;
end;

function TFrameWindowReceiver.MakeNack(AID: Cardinal; F: TRxFrame): TIdBytes;
var
  I: Integer;
  N, Index: Word;
begin
  SetLength(Result, 7 + MaxNackEntries * 2);
  Result[0] := PKT_FRAME_NACK;
  Move(AID, Result[1], 4);
  N := 0;
  for I := 0 to High(F.Got) do
    if not F.Got[I] then
    begin
      Index := I;
      Move(Index, Result[7 + N * 2], 2);
      Inc(N);
      if N = MaxNackEntries then
        Break;
    end;
  Move(N, Result[5], 2);
  SetLength(Result, 7 + N * 2);
  F.LastNack := TThread.GetTickCount64;
end;

procedure TFrameWindowReceiver.DropBefore(AID: Cardinal);
var
  Old: TArray<Cardinal>;
  K: Cardinal;
begin
  Old := nil;
  for K in FFrames.Keys do
    if K < AID then
      Old := Old + [K];
  for K in Old do
    FFrames.Remove(K);  // frees it
end;

function TFrameWindowReceiver.HandleChunk(const AData: TIdBytes;
  out AReply: TIdBytes): TArray<TBytes>;
var
  Frame, Oldest: Cardinal;
  Index, Count: Word;
  F: TRxFrame;
  Dup: Boolean;
  I, Size, Pos: Integer;
  Blob: TBytes;
begin
  Result := nil;
  AReply := nil;
  if Length(AData) < ChunkHeader2 then
    Exit;
  Frame := ReadCardinal(AData, 1);
  Index := ReadWord(AData, 5);
  Count := ReadWord(AData, 7);
  Oldest := ReadCardinal(AData, 9);
  if (Count = 0) or (Index >= Count) or (Oldest > Frame) then
    Exit;
  // The host's oldest frame in flight: what lies before it and is not here
  // was given up (the host then starts with a full picture or key frame)
  if FNext = 0 then
    FNext := Oldest
  else if Oldest > FNext then
  begin
    DropBefore(Oldest);
    FNext := Oldest;
  end;
  if Frame < FNext then
  begin
    // Handed on already (our ACK got lost), or given up: say we have it, so
    // the host stops asking
    AReply := MakeFrameAck(Frame);
    Exit;
  end;
  if Frame - FNext > MaxFramesAhead then
    Exit;
  if not FFrames.TryGetValue(Frame, F) then
  begin
    F := TRxFrame.Create;
    SetLength(F.Chunks, Count);
    SetLength(F.Got, Count);
    FFrames.Add(Frame, F);
  end;
  if Count <> Length(F.Chunks) then
    Exit;
  if F.Complete then
  begin
    AReply := MakeFrameAck(Frame);  // waiting for an older one; ACK again
    Exit;
  end;
  F.LastChunk := TThread.GetTickCount64;
  Dup := F.Got[Index];
  if not Dup then
  begin
    F.Chunks[Index] := Copy(AData, ChunkHeader2, Length(AData) - ChunkHeader2);
    F.Got[Index] := True;
    Inc(F.Have);
  end;
  if F.Have = Count then
  begin
    F.Complete := True;
    AReply := MakeFrameAck(Frame);
  end
  else if Dup or (Index = Count - 1) then
    AReply := MakeNack(Frame, F);
  // Hand on every complete frame that is next in line
  while FFrames.TryGetValue(FNext, F) and F.Complete do
  begin
    Size := 0;
    for I := 0 to High(F.Chunks) do
      Inc(Size, Length(F.Chunks[I]));
    SetLength(Blob, Size);
    Pos := 0;
    for I := 0 to High(F.Chunks) do
      if Length(F.Chunks[I]) > 0 then
      begin
        Move(F.Chunks[I][0], Blob[Pos], Length(F.Chunks[I]));
        Inc(Pos, Length(F.Chunks[I]));
      end;
    Result := Result + [Blob];
    Blob := nil;
    FFrames.Remove(FNext);  // frees it
    Inc(FNext);
  end;
end;

function TFrameWindowReceiver.PendingNacks(AQuietMs: Cardinal): TArray<TIdBytes>;
var
  P: TPair<Cardinal, TRxFrame>;
  Now: UInt64;
begin
  Result := nil;
  Now := TThread.GetTickCount64;
  for P in FFrames do
    if not P.Value.Complete and (P.Value.Have > 0) and
       (Now - P.Value.LastChunk >= AQuietMs) and (Now - P.Value.LastNack >= AQuietMs) then
      Result := Result + [MakeNack(P.Key, P.Value)];
end;

{ TInputSender }

constructor TInputSender.Create;
begin
  inherited Create;
  FPending := TList<TInputEvent>.Create;
  FNextSeq := 1;
end;

destructor TInputSender.Destroy;
begin
  FPending.Free;
  inherited;
end;

procedure TInputSender.Add(AKind: Byte; AX, AY: SmallInt; AData: Integer);
var
  E: TInputEvent;
begin
  E.Seq := FNextSeq;
  Inc(FNextSeq);
  E.Kind := AKind;
  E.X := AX;
  E.Y := AY;
  E.Data := AData;
  FPending.Add(E);
end;

function TInputSender.Packet: TIdBytes;
var
  N, I: Integer;
  E: TInputEvent;
begin
  Result := nil;
  N := FPending.Count;
  if N = 0 then
    Exit;
  if N > MaxInputPerPacket then
    N := MaxInputPerPacket;
  SetLength(Result, 2 + N * SizeOf(TInputEvent));
  Result[0] := PKT_INPUT;
  Result[1] := N;
  for I := 0 to N - 1 do
  begin
    E := FPending[I];
    Move(E, Result[2 + I * SizeOf(TInputEvent)], SizeOf(TInputEvent));
  end;
end;

procedure TInputSender.HandleAck(const AData: TIdBytes);
var
  Acked: Cardinal;
begin
  if Length(AData) < 5 then
    Exit;
  Acked := ReadCardinal(AData, 1);
  while (FPending.Count > 0) and (FPending[0].Seq <= Acked) do
    FPending.Delete(0);
end;

{ TInputReceiver }

function TInputReceiver.HandleInput(const AData: TIdBytes;
  const AApply: TInputApplyProc): TIdBytes;
var
  N, I: Integer;
  E: TInputEvent;
begin
  Result := nil;
  if Length(AData) < 2 then
    Exit;
  N := AData[1];
  if Length(AData) < 2 + N * SizeOf(TInputEvent) then
    Exit;
  for I := 0 to N - 1 do
  begin
    Move(AData[2 + I * SizeOf(TInputEvent)], E, SizeOf(TInputEvent));
    if E.Seq = FApplied + 1 then
    begin
      AApply(E);
      FApplied := E.Seq;
    end;
  end;
  SetLength(Result, 5);
  Result[0] := PKT_INPUT_ACK;
  Move(FApplied, Result[1], 4);
end;

{ TMsgChannel }

const
  MsgHeader = 7;          // [type][seq:4][kind:1][flags:1]
  MsgMinWindow = 4;       // messages in flight, at least
  MsgStartWindow = 32;    // at the start, before the link is measured
  MsgMaxWindow = 256;     // at most (older Reach Out keeps 256 ahead of a gap)
  MsgStartRtoMs = 300;    // resend time before a round trip was measured
  // At least 250 ms: both PCs handle packets on their main thread, which video
  // decoding or gaming mode can hold up for tens of ms; a shorter resend time
  // made late acknowledgements look like losses (2026-12-18, build 79)
  MsgMinRtoMs = 250;
  MsgMaxRtoMs = 2000;
  MsgTimerSlackMs = 20;   // acknowledgements may wait for the other PC's timer
  MsgMaxEarly = 512;      // out-of-order messages kept while waiting for a gap
  MsgSackBits = 256;      // acknowledgement bitmap: Delivered+2 .. +257
  MsgAckEvery = 4;        // acknowledge at once after this many messages
  MsgDupThresh = 3;       // a message this far behind one that arrived: lost

constructor TMsgChannel.Create;
begin
  inherited Create;
  FOut := TList<TOutMsg>.Create;
  FEarly := TDictionary<Cardinal, TIdBytes>.Create;
  FNextSeq := 1;
  FCwnd := MsgStartWindow;
  FSsthresh := MsgMaxWindow;
  FRto := MsgStartRtoMs;
end;

destructor TMsgChannel.Destroy;
begin
  FOut.Free;
  FEarly.Free;
  inherited;
end;

procedure TMsgChannel.Post(AKind: Byte; const APayload: TBytes; AMore: Boolean);
var
  M: TOutMsg;
begin
  M := Default(TOutMsg);
  M.Seq := FNextSeq;
  Inc(FNextSeq);
  SetLength(M.Packet, MsgHeader + Length(APayload));
  M.Packet[0] := PKT_MSG;
  Move(M.Seq, M.Packet[1], 4);
  M.Packet[5] := AKind;
  M.Packet[6] := Ord(AMore) * mfMore;
  if Length(APayload) > 0 then
    Move(APayload[0], M.Packet[MsgHeader], Length(APayload));
  M.LastSent := 0;
  FOut.Add(M);
end;

procedure TMsgChannel.PostText(AKind: Byte; const AText: string);
begin
  PostBytes(AKind, TEncoding.UTF8.GetBytes(AText));
end;

procedure TMsgChannel.PostBytes(AKind: Byte; const AData: TBytes);
var
  Bytes, Part: TBytes;
  Pos, Len: Integer;
begin
  Bytes := AData;
  Pos := 0;
  repeat
    Len := Length(Bytes) - Pos;
    if Len > MsgPayload then
      Len := MsgPayload;
    Part := Copy(Bytes, Pos, Len);
    Inc(Pos, Len);
    Post(AKind, Part, Pos < Length(Bytes));
  until Pos >= Length(Bytes);
end;

function TMsgChannel.Backlog: Integer;
begin
  Result := FOut.Count;
end;

function TMsgChannel.SrttMs: Integer;
begin
  Result := Round(FSrtt);
end;

function TMsgChannel.RtoMs: Integer;
begin
  Result := FRto;
end;

function TMsgChannel.GetWindow: Integer;
begin
  Result := Trunc(FCwnd);
  if Result < MsgMinWindow then
    Result := MsgMinWindow
  else if Result > MsgMaxWindow then
    Result := MsgMaxWindow;
end;

procedure TMsgChannel.SetRate(AValue: Integer);
begin
  if AValue < 0 then
    AValue := 0;
  if AValue = FRate then
    Exit;
  FRate := AValue;
  FTokens := 0;
  FTokLast := TThread.GetTickCount64;
end;

procedure TMsgChannel.Grow(ACount: Integer);
var
  I: Integer;
begin
  // Slow start until the first loss, then about one more message per round trip
  for I := 1 to ACount do
    if FCwnd < FSsthresh then
      FCwnd := FCwnd + 1
    else
      FCwnd := FCwnd + 1 / FCwnd;
  if FCwnd > MsgMaxWindow then
    FCwnd := MsgMaxWindow;
end;

procedure TMsgChannel.LossEvent(AFactor: Double);
var
  Now_: Double;
begin
  // Once per recovery period: not again until a message sent after the last
  // reduction is acknowledged, and not within a round trip + resend time of it
  Now_ := PreciseMs;
  if (FOut.Count > 0) and (FOut[0].Seq <= FRecoverSeq) then
    Exit;
  if (FLastCut > 0) and (Now_ - FLastCut < FSrtt + FRto) then
    Exit;
  FUndoCwnd := FCwnd;
  FUndoSsthresh := FSsthresh;
  FUndoValid := True;
  FRecoverSeq := FNextSeq - 1;
  FLastCut := Now_;
  // 1/2 when later messages arrived (a real gap), 3/4 on a timeout alone
  FSsthresh := FCwnd * AFactor;
  if FSsthresh < MsgMinWindow then
    FSsthresh := MsgMinWindow;
  FCwnd := FSsthresh;
end;

procedure TMsgChannel.SetRtoFromSrtt;
begin
  FRto := Round(FSrtt + 4 * FRttVar) + MsgTimerSlackMs;
  if FRto < MsgMinRtoMs then
    FRto := MsgMinRtoMs
  else if FRto > MsgMaxRtoMs then
    FRto := MsgMaxRtoMs;
end;

function TMsgChannel.MakeAck: TIdBytes;
var
  I: Integer;
  Seq: Cardinal;
begin
  FAckDue := False;
  FAckUrgent := False;
  FRxSinceAck := 0;
  if FEarly.Count = 0 then
  begin
    SetLength(Result, 5);
    Result[0] := PKT_MSG_ACK;
    Move(FDelivered, Result[1], 4);
    Exit;
  end;
  // [type][delivered:4][bitmap:32]: bit I = message Delivered + 2 + I arrived
  SetLength(Result, 5 + MsgSackBits div 8);
  FillChar(Result[0], Length(Result), 0);
  Result[0] := PKT_MSG_ACK;
  Move(FDelivered, Result[1], 4);
  for Seq in FEarly.Keys do
  begin
    I := Integer(Seq - FDelivered) - 2;
    if (I >= 0) and (I < MsgSackBits) then
      Result[5 + I div 8] := Result[5 + I div 8] or (1 shl (I mod 8));
  end;
end;

function TMsgChannel.TakeAck: TIdBytes;
begin
  if FAckDue and (FAckUrgent or (FRxSinceAck >= MsgAckEvery)) then
    Result := MakeAck
  else
    Result := nil;
end;

function TMsgChannel.Poll: TArray<TIdBytes>;
var
  I, N, Limit: Integer;
  Tick: UInt64;
  M: TOutMsg;
  Send, Lost: Boolean;
  Now_: Double;
begin
  Result := nil;
  N := 0;
  Tick := TThread.GetTickCount64;
  Now_ := PreciseMs;
  if FRate > 0 then
  begin
    // Refill the pacing bucket; at most a quarter of a second can be saved up
    FTokens := FTokens + (Tick - FTokLast) * FRate / 1000;
    if FTokens > FRate / 4 then
      FTokens := FRate / 4;
    FTokLast := Tick;
  end;
  // After a quiet second the link may have changed: start again moderately
  // instead of firing a whole large window at once
  if (FOut.Count > 0) and (FOut[0].LastSent = 0) and (Tick - FLastSend > 1000) and
     (FCwnd > MsgStartWindow) then
    FCwnd := MsgStartWindow;
  Limit := Min(FOut.Count, Window);
  for I := 0 to Limit - 1 do
  begin
    M := FOut[I];
    if M.Sacked then
      Continue;
    Send := False;
    Lost := False;
    if M.LastSent = 0 then
      Send := True
    else if Now_ - M.LastSent >= FRto then
    begin
      Send := True;
      Lost := True;
      Inc(StatResendTimeout);
      // The same message timed out before: back off
      if M.Sends >= 2 then
      begin
        FRto := FRto * 2;
        if FRto > MsgMaxRtoMs then
          FRto := MsgMaxRtoMs;
      end;
      if FHighestSacked > M.Seq then
        LossEvent(0.5)
      else
        LossEvent(0.75);
    end
    else if not M.FastDone and (FHighestSacked >= M.Seq + MsgDupThresh) then
    begin
      // Later messages arrived and this one did not: send it again now
      Send := True;
      Lost := True;
      M.FastDone := True;
      Inc(StatResendFast);
      LossEvent(0.5);
    end;
    if not Send then
      Continue;
    if (FRate > 0) and (FTokens < Length(M.Packet)) then
      Break;  // over the pace: the next tick goes on
    if FRate > 0 then
      FTokens := FTokens - Length(M.Packet);
    if Lost then
      M.FastDone := True;  // a timeout resend counts as the fast one too
    M.LastSent := Now_;
    FLastSend := Tick;
    Inc(StatBytesOut, Length(M.Packet));
    Inc(M.Sends);
    FOut[I] := M;
    SetLength(Result, N + 1);
    Result[N] := M.Packet;
    Inc(N);
  end;
  if FAckDue then
  begin
    SetLength(Result, N + 1);
    Result[N] := MakeAck;
  end;
end;

function TMsgChannel.HandleMsg(const AData: TIdBytes): TArray<TChannelMsg>;
var
  Seq: Cardinal;
  Pkt: TIdBytes;
  Msg: TChannelMsg;
  N: Integer;
begin
  Result := nil;
  if Length(AData) < MsgHeader then
    Exit;
  FAckDue := True;  // always answer, so a lost acknowledgement is repaired
  Inc(FRxSinceAck);
  Inc(StatMsgsIn);
  Seq := ReadCardinal(AData, 1);
  if Seq <= FDelivered then
  begin
    Inc(StatDupIn);
    FAckUrgent := True;  // a resend: our acknowledgement was lost
    Exit;
  end;
  if Seq > FDelivered + 1 then
  begin
    // Ahead of a gap: keep it until the missing ones arrive, and tell the
    // sender at once which ones are missing
    FAckUrgent := True;
    if (FEarly.Count < MsgMaxEarly) and not FEarly.ContainsKey(Seq) then
      FEarly.Add(Seq, Copy(AData, 0, Length(AData)));
    Exit;
  end;
  if FEarly.Count > 0 then
    FAckUrgent := True;  // a gap is being filled: say so quickly
  // Deliver this one and everything queued behind it
  N := 0;
  Pkt := AData;
  repeat
    Msg.Kind := Pkt[5];
    Msg.More := (Pkt[6] and mfMore) <> 0;
    Msg.Data := Copy(TBytes(Pkt), MsgHeader, Length(Pkt) - MsgHeader);
    SetLength(Result, N + 1);
    Result[N] := Msg;
    Inc(N);
    Inc(FDelivered);
    if not FEarly.TryGetValue(FDelivered + 1, Pkt) then
      Break;
    FEarly.Remove(FDelivered + 1);
  until False;
end;

procedure TMsgChannel.HandleAck(const AData: TIdBytes);
var
  Acked, Seq, First: Cardinal;
  Tick, Sample: Double;
  Newly, I, Idx: Integer;
  M: TOutMsg;
  Spurious: Boolean;

  procedure CheckSpurious(const AMsg: TOutMsg);
  begin
    // Resent, and acknowledged sooner than half a round trip after that: the
    // acknowledgement is for the original, so the resend was not needed
    if (AMsg.Sends >= 2) and (AMsg.LastSent <> 0) and (FSrtt > 0) and
       (Tick - AMsg.LastSent < FSrtt / 2) then
      Spurious := True;
  end;

begin
  if Length(AData) < 5 then
    Exit;
  Acked := ReadCardinal(AData, 1);
  Tick := PreciseMs;
  Sample := -1;
  Spurious := False;
  Newly := 0;
  while (FOut.Count > 0) and (FOut[0].Seq <= Acked) do
  begin
    M := FOut[0];
    // Round trip only from messages sent once (a resend is ambiguous) and not
    // reported before (those waited for a gap to fill, not a round trip)
    if (M.Sends = 1) and (M.LastSent <> 0) and not M.Sacked then
      Sample := Tick - M.LastSent;
    if not M.Sacked then
    begin
      Inc(Newly);
      CheckSpurious(M);
    end;
    FOut.Delete(0);
  end;
  // Messages that arrived ahead of a gap (newer Reach Out only)
  if (Length(AData) >= 5 + MsgSackBits div 8) and (FOut.Count > 0) then
  begin
    First := FOut[0].Seq;
    for I := 0 to MsgSackBits - 1 do
      if (AData[5 + I div 8] and (1 shl (I mod 8))) <> 0 then
      begin
        Seq := Acked + 2 + Cardinal(I);
        if Seq < First then
          Continue;
        Idx := Integer(Seq - First);
        if Idx >= FOut.Count then
          Break;
        M := FOut[Idx];
        if M.Sacked then
          Continue;
        M.Sacked := True;
        FOut[Idx] := M;
        Inc(Newly);
        if Seq > FHighestSacked then
          FHighestSacked := Seq;
        if (M.Sends = 1) and (M.LastSent <> 0) then
          Sample := Tick - M.LastSent;
        CheckSpurious(M);
      end;
  end;
  if Sample >= 0 then
  begin
    if Sample < 0.1 then
      Sample := 0.1;
    if FSrtt = 0 then
    begin
      FSrtt := Sample;
      FRttVar := Sample / 2;
    end
    else
    begin
      FRttVar := 0.75 * FRttVar + 0.25 * Abs(FSrtt - Sample);
      FSrtt := 0.875 * FSrtt + 0.125 * Sample;
    end;
    SetRtoFromSrtt;
  end;
  // A needless resend: give back the window it cost (once per reduction)
  if Spurious then
  begin
    Inc(StatSpurious);
    if FUndoValid then
    begin
      FUndoValid := False;
      if FUndoCwnd > FCwnd then
        FCwnd := FUndoCwnd;
      if FUndoSsthresh > FSsthresh then
        FSsthresh := FUndoSsthresh;
      FRecoverSeq := 0;
      FLastCut := 0;
      SetRtoFromSrtt;
    end;
  end;
  if Newly > 0 then
    Grow(Newly);
end;

end.

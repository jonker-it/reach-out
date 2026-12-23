unit ReachNet;

{ Reach client networking.
  One UDP socket is used for everything. It first sets up an encrypted
  session with the relay (ECDH + AES-256-GCM, relay identity checked against
  the pinned key), registers (HELLO) and asks for a partner (CONNECT). After
  the relay answers with PEER, both PCs derive a shared AES-256-GCM key from
  their own ECDH keys and punch a direct path to each other. Every packet on
  that direct path is encrypted; the relay never sees it. Events fire on the
  main thread. See ReachRelay\PROTOCOL.md. }

interface

uses
  System.SysUtils, System.Classes, System.SyncObjs,
  System.Generics.Collections, Vcl.ExtCtrls,
  IdGlobal, IdSocketHandle, IdUDPServer, IdStack, ReachCrypto;

const
  /// Built-in free license: always accepted by the relay, no signup needed.
  ReachFreeLicenseKey = 'REACH-FREE';
  /// The relay's TCP fallback port, for networks that block UDP.
  /// Several, tried in this order: 8445 is free on most servers, 443 gets
  /// through almost every network, 80 (plain web) is the last resort where
  /// only web traffic is let out.
  DefaultRelayTcpPorts = '8445,443,80';

var
  /// TCP fallback port of the relay (0 = none); from Reach.ini, updated by
  /// the relay's PORTS message. GRelayTcpPortChanged: save it (main window).
  /// Comma separated, in order of preference ('0' = none).
  GRelayTcpPorts: string = DefaultRelayTcpPorts;
  GRelayTcpPortChanged: Boolean;
  /// Relay 1.5: backup servers with the same key, comma separated (Reach.ini
  /// [Relay] BackupRelays, kept up to date from the relay's RELAYS message),
  /// tried in turn when the server cannot be reached at all.
  GRelayBackups: string;
  /// Relay 1.5: the WebSocket address of the server (Reach.ini [Relay]
  /// WebSocketUrl, from the relay's WS message): '' = wss://<server>/reach/ws,
  /// '-' = none. Tried after the TCP fallback ports, for networks that only
  /// let web traffic through (with the PC's proxy settings).
  GRelayWsUrl: string;
  /// How the last link to another PC went (for Help > Test the connection).
  GLastLinkInfo: string;
  /// Open this PC's Reach Out port on the router with UPnP / NAT-PMP (when
  /// the router allows it). Set before the client starts.
  GPortMapping: Boolean = True;

type
  TReachState = (rsOffline, rsRegistered, rsPunching, rsConnected);

  TReachTextEvent = procedure(Sender: TObject; const AText: string) of object;
  TReachDataEvent = procedure(Sender: TObject; const AData: TIdBytes) of object;
  TReachTestEvent = procedure(Sender: TObject; AOK: Boolean; ARoundTripMs: Integer;
    const AInfo: string) of object;
  TReachLicenseEvent = procedure(Sender: TObject; AOK: Boolean;
    const AText: string) of object;

  TReachAddr = record
    IP: string;
    Port: Word;
  end;

  /// One received datagram, captured on the socket thread for the main thread to
  /// process later.
  TRxPacket = record
    Data: TBytes;
    IP: string;
    Port: Word;
  end;

  TReachClient = class
  private
    FUDP: TIdUDPServer;
    FTimer: TTimer;          // once a second: relay handshake, HELLO, timeouts
    FPunchTimer: TTimer;
    FPingTimer: TTimer;
    // Received packets are read on the socket thread into this queue and handled
    // by FRxTimer on the main thread. This keeps the socket from ever waiting on
    // the window's message loop, which stalled (and froze the picture) whenever
    // the Reach window was minimized.
    FRxQueue: TList<TRxPacket>;
    FRxLock: TCriticalSection;
    FRxTimer: TTimer;
    FSendLock: TCriticalSection;  // serialises socket sends across threads
    // A UDP send that Windows refused (e.g. 10051, no route to one of the
    // partner's addresses). Noted under FSendLock, written to the log by Tick.
    FSendErrText: string;
    FSendErrCount: Integer;
    FSendErrLogged: UInt64;
    FRelayHost: string;
    FRelayIP: string;
    FRelayPort: Word;
    FLastResolve: UInt64;
    // Secure session with the relay
    FRelayKey: TBytes;       // pinned relay identity key, empty until known
    FRelayBlocked: Boolean;  // the relay showed a different key: stop
    FRelayEcdh: TEcdhKey;    // our half of a handshake in progress
    FRelayRandom: TBytes;
    FRelay: TSecureChannel;  // nil until the handshake is done
    FLastHandshake: UInt64;
    FLastHello: UInt64;
    FLastRelayRx: UInt64;
    FTestToken: string;
    FTestStart: UInt64;
    // License presented to the relay (the free key by default; a paid key is
    // kept in memory and presented again after each reconnect)
    FLicenseKey: string;
    FLicensed: Boolean;
    FTier: Integer;
    FTierName: string;
    FLicenseExpiry: string;  // 'never' or yyyy-mm-dd, '' until known
    FLicenseSeats: Integer;  // PCs the key may be used on, 0 = no limit / free
    FUnattended: Boolean;    // this PC accepts sessions without the consent box
    // This PC
    FLocalIP: string;
    FMyID: string;
    FIDExpires: UInt64;      // tick count when the relay will replace our ID
    FIDPinned: Boolean;      // the relay keeps our ID indefinitely
    FPinID: string;          // ID to keep ('' = whatever ID we have now)
    FPinSecret: string;      // proves to the relay the pinned ID is ours; '' = no pin
    FState: TReachState;
    FInitiator: Boolean;     // we clicked Connect (the helper)
    // Direct link to the partner
    FPeerKey: TEcdhKey;      // our ECDH key for the next or current partner
    FPeerChannel: TSecureChannel;
    FPartnerID: string;
    FPartnerName: string;    // helper's user name, told to the helped PC
    FCheckNumber: string;
    FCandidates: TArray<TReachAddr>;
    FPunchTries: Integer;
    FPeer: TReachAddr;       // IP '' = through the relay (PKT_RELAY_FORWARD)
    FPeerViaRelay: Boolean;
    FRelaySpeedKbit: Integer; // relay 1.6: RELAYSPEED, the free version's limit (0 = none)
    FPartnerRelay: Char;     // PEER's last field: '-' no relay fallback, U / T
    FRelayPunch: Boolean;    // also punching through the relay
    FLastPeerRx: UInt64;     // last packet from the partner (stuck sessions)
    // TCP fallback: the relay over TCP when UDP gets no answer
    FTcpPorts: TArray<Word>;  // the relay's fallback ports, in order
    FTcpIndex: Integer;      // the one tried now / that worked
    FTcpNext: Boolean;       // the last one failed: try the next one at once
    FTcpPort: Word;          // the port of the link now (or last tried)
    FTcp: TThread;           // TRelayTcpLink, nil = UDP
    FTcpTried: UInt64;
    FUdpTries: Integer;      // handshakes sent on UDP without an answer
    FTcpTries: Integer;      // handshakes sent on TCP without an answer
    // Relay 1.5: backup servers (same key) when this one cannot be reached,
    // and the WebSocket as the last way in
    FHosts: TArray<string>;  // [the server, backup 1, ...] as "host" or "host:port"
    FHostIndex: Integer;     // the one used now
    FHostPorts: TArray<Word>;  // UDP port of each
    FHostSince: UInt64;      // when the server in use was switched to
    FPrimaryIP: string;      // the first server, looked up while on a backup
    FPrimaryProbe: UInt64;   // last handshake sent to it to see whether it is back
    FPrimaryBack: Boolean;   // it answered: go back when no session runs
    FPunchStart: UInt64;     // PEER came: for the LINK report
    // This PC's public address as STUN servers see the Reach Out socket, sent
    // in HELLO: a relay on this PC's own network sees a private address,
    // which a PC outside cannot reach
    FStunRef: IInterface;    // keeps FStunLookup alive for its thread
    FStunLookup: TObject;    // TStunLookup: the servers' addresses
    FStunTid: TBytes;        // transaction ID of the requests sent last
    FStunNext: UInt64;       // when to ask again
    FPublicAddr: string;     // "a.b.c.d:port", '' = not known
    FStunRoundIPs: TArray<string>;  // the STUN servers asked in this round
    FStunSeen: array[0..1] of string;  // what each of them answered
    FNatInfo: string;        // 'E' easy, 'S<step>:<port>' symmetric, 'R' random, '' unknown
    // UPnP / NAT-PMP: a port opened on this network's router (PortMapper)
    FMapRef: IInterface;     // TPortMapState shared with the mapper thread
    FMapState: TObject;
    FOpenAddr: string;       // "a.b.c.d:port" open from anywhere, '' = none
    // The partner's NAT and open port (PEER field 10) and port prediction
    FPartnerNat: Char;       // 'E', 'S', 'R' or '-'
    FPartnerStep: Integer;
    FPartnerBase: Word;      // its port as STUN saw it last
    FPartnerIP: string;
    FPartnerPort: Word;      // its port as the relay sees it
    FPartnerOpen: string;    // "ip:port" it opened on its router, '' = none
    FPredict: Boolean;       // spray predicted ports (the partner is symmetric)
    FPredictK: Integer;
    // From the relay to direct during a session
    FWasRelay: Boolean;      // the session started through the relay
    FUpNonce: string;        // our PATHPROBE challenge
    FUpTries: Integer;
    FUpNext: UInt64;
    FUpCand: TReachAddr;     // an address the partner sent PATHPROBE from
    FLastDirectRx: UInt64;
    FOnPathChanged: TNotifyEvent;
    // Free version: a session between two free licenses ends at FLimitEnd
    FLimitEnd: UInt64;       // 0 = no time limit (relay message LIMIT <seconds>)
    FServerFull: Boolean;    // ERR PC_LIMIT: the free server let this PC not in (told once)
    // Events
    FOnID: TNotifyEvent;
    FOnConnected: TNotifyEvent;
    FOnDisconnected: TNotifyEvent;
    FOnFailed: TReachTextEvent;
    FOnMessage: TReachTextEvent;
    FOnLog: TReachTextEvent;
    FOnData: TReachDataEvent;
    FOnRelayKeyPinned: TReachTextEvent;
    FOnRelayTest: TReachTestEvent;
    FOnRelayStatus: TReachTextEvent;
    FOnLicense: TReachLicenseEvent;
    FOnPin: TReachLicenseEvent;
    FOnBook: TReachTextEvent;
    FOnRegister: TReachTextEvent;
    FOnBrand: TReachTextEvent;
    FOnNotice: TReachTextEvent;
    procedure SendPin;
    procedure UDPRead(AThread: TIdUDPListenerThread; const AData: TIdBytes;
      ABinding: TIdSocketHandle);
    procedure DrainRx(Sender: TObject);
    procedure ProcessPacket(const AData: TBytes; const AIP: string; APort: Word);
    procedure Tick(Sender: TObject);
    procedure PunchTimer(Sender: TObject);
    procedure StunTick;
    function HandleStun(const AData: TBytes; const AIP: string): Boolean;
    procedure MapTick;
    function HelloExtra: string;
    procedure ParsePartnerExtra(const AText: string);
    function NextPredictedPort: Integer;
    procedure PredictBatch(ACount: Integer; const AText: string);
    function CanUpgrade: Boolean;
    procedure UpgradeTick;
    procedure SwitchDirect(const AIP: string; APort: Word);
    procedure PingTimer(Sender: TObject);
    procedure SendRaw(const AIP: string; APort: Word; const AData: TBytes);
    procedure SendRelay(const AText: string);
    procedure SendPeerTo(const AIP: string; APort: Word; const AText: string);
    /// A sealed peer packet to AIP:APort, or through the relay when AIP is ''.
    procedure SendPeerPacket(const AIP: string; APort: Word; const ASealed: TBytes);
    procedure StartTcp;
    procedure StopTcp;
    procedure TcpFailed;
    function TransportCount: Integer;
    function WsUrl: string;
    procedure LoadBackups;
    procedure SwitchHost(AIndex: Integer; const AWhy: string);
    procedure NextHost(const AWhy: string);
    procedure ProbePrimary;
    procedure PeerGone(const AWhy: string);
    function GetTransport: string;
    procedure SendRelayHandshake;
    procedure SendHello;
    procedure DropRelay(const AReason: string);
    procedure HandleRelayPacket(const AData: TBytes);
    procedure HandleWelcome(const AData: TBytes);
    procedure HandleRelayText(const AText: string);
    procedure HandlePeerPacket(const AData: TBytes; const AIP: string; APort: Word);
    procedure HandlePeer(const AParts: TArray<string>);
    procedure LockPeer(const AIP: string; APort: Word);
    procedure EndSession(ANotifyPeer: Boolean);
    procedure NewPeerKey;
    procedure Fail(const AReason: string);
    procedure FreeTimeUp;
    procedure FinishTest(AOK: Boolean; const AInfo: string);
    procedure RelayStatus(const AText: string);
    procedure Log(const AText: string);
    function ResolveRelay: Boolean;
    function LocalPort: Word;
    function GetPeerAddress: string;
    function GetRelaySecure: Boolean;
    function GetRelayFingerprint: string;
    function GetIDSecondsLeft: Integer;
    procedure LicenseResult(AOK: Boolean; const AText: string);
  procedure SendLicense;
  public
    /// ARelayKeyHex is the pinned relay key from Reach.ini (128 hex digits),
    /// or empty to trust and pin the first key the relay shows.
    constructor Create(const ARelayHost: string; ARelayPort: Word;
      const ARelayKeyHex: string);
    destructor Destroy; override;
    /// Opens the socket and starts the secure session with the relay.
    procedure Start;
    /// Asks the relay to introduce us to the PC with this ID.
    procedure ConnectTo(const AID: string);
    /// Checks that the relay answers. The result comes in OnRelayTest.
    procedure TestRelay;
    /// Sets the license key to present to the relay and presents it now (empty
    /// or REACH-FREE = the built-in free license). A valid license is required
    /// before connecting to an ID; the free one is sent automatically on start,
    /// so this is only needed to enter a paid key. Result comes in OnLicense.
    procedure SetLicense(const AKey: string);
    /// Keeps this PC's ID indefinitely instead of a new one-time ID every 10
    /// minutes. AID is a previously pinned ID to claim back, or '' for the
    /// current ID; ASecretHex (64 hex digits) proves it is ours. Kept in memory
    /// and sent again after every reconnect. Result comes in OnPin.
    procedure PinID(const AID, ASecretHex: string);
    /// Back to single-use IDs that expire after 10 minutes.
    procedure UnpinID;
    /// Sends a line of text to the connected partner (test channel).
    procedure SendText(const AText: string);
    /// Sends a binary packet to the connected partner. The first byte must
    /// be >= $80 so it is not mistaken for a text command.
    procedure SendData(const AData: TIdBytes);
    /// Sends one BOOKPUT/BOOKGET line to the relay (synced address book, see
    /// PROTOCOL.md). False when the relay session is not up yet.
    function SendBookCommand(const AText: string): Boolean;
    procedure Disconnect;
    property MyID: string read FMyID;
    /// The server's host name as configured (e.g. relay.arnoldit.nl).
    property RelayHost: string read FRelayHost;
    property State: TReachState read FState;
    property PeerAddress: string read GetPeerAddress;
    property PartnerID: string read FPartnerID;
    /// The helper's user name, on the helped PC; empty when not known.
    property PartnerName: string read FPartnerName;
    /// True once the relay has accepted the presented license (the free one is
    /// accepted automatically, so this is normally true soon after connecting).
    property Licensed: Boolean read FLicensed;
    /// Tier name reported by the relay ("Free", "Pro", ...); empty until known.
    property LicenseTier: string read FTierName;
    property LicenseKey: string read FLicenseKey;
    /// 'never' or yyyy-mm-dd, as the relay reported it; '' until known.
    property LicenseExpiry: string read FLicenseExpiry;
    /// Number of PCs the key may be used on (0 = no limit or the built-in key).
    property LicenseSeats: Integer read FLicenseSeats;
    /// This PC accepts sessions unattended; the relay is told, so unattended
    /// access can be kept to paid (Pro) PCs. Set it from the main window.
    property Unattended: Boolean read FUnattended write FUnattended;
    /// Seconds until the relay replaces this PC's one-time ID.
    property IDSecondsLeft: Integer read GetIDSecondsLeft;
    /// True while the relay keeps this PC's ID indefinitely.
    property IDPinned: Boolean read FIDPinned;
    /// The ID asked to keep (or kept), '' when none.
    property PinnedID: string read FPinID;
    /// The secret that claims the kept ID, '' when no ID is kept.
    property PinSecret: string read FPinSecret;
    /// The pinned relay identity key (128 hex digits), '' while unknown.
    function RelayKeyHex: string;
    /// Stops claiming the kept ID, locally only (nothing is sent). The sign-in
    /// screen client calls this when the person's own Reach Out took the ID.
    procedure ForgetPin;
    /// "123 456" while a partner link exists. Both PCs must show the same.
    property CheckNumber: string read FCheckNumber;
    property RelaySecure: Boolean read GetRelaySecure;
    /// The relay showed a key other than the pinned one; Reach will not use it.
    property RelayBlocked: Boolean read FRelayBlocked;
    property RelayFingerprint: string read GetRelayFingerprint;
    /// 'UDP' or 'TCP <port>': how this PC reaches the server.
    property Transport: string read GetTransport;
    /// The server's address as looked up ('' = not found).
    property RelayIP: string read FRelayIP;
    property RelayPort: Word read FRelayPort;
    /// The session runs through the server (no direct path between the PCs).
    property ViaRelay: Boolean read FPeerViaRelay;
    /// Relay 1.6: the speed limit (kbit/s) when the session goes through the
    /// server with the free version on both PCs; 0 = no limit.
    property RelaySpeedLimit: Integer read FRelaySpeedKbit;
    property OnID: TNotifyEvent read FOnID write FOnID;
    property OnConnected: TNotifyEvent read FOnConnected write FOnConnected;
    property OnDisconnected: TNotifyEvent read FOnDisconnected write FOnDisconnected;
    property OnFailed: TReachTextEvent read FOnFailed write FOnFailed;
    property OnMessage: TReachTextEvent read FOnMessage write FOnMessage;
    property OnLog: TReachTextEvent read FOnLog write FOnLog;
    /// Binary packets from the partner (screen sharing, see ReachFrames).
    property OnData: TReachDataEvent read FOnData write FOnData;
    /// The session moved from the relay to a direct link, or back.
    property OnPathChanged: TNotifyEvent read FOnPathChanged write FOnPathChanged;
    /// The relay key was seen for the first time; save it (hex) in Reach.ini.
    property OnRelayKeyPinned: TReachTextEvent read FOnRelayKeyPinned write FOnRelayKeyPinned;
    property OnRelayTest: TReachTestEvent read FOnRelayTest write FOnRelayTest;
    /// Short description of the server connection, for the status bar.
    property OnRelayStatus: TReachTextEvent read FOnRelayStatus write FOnRelayStatus;
    property OnLicense: TReachLicenseEvent read FOnLicense write FOnLicense;
    /// Answer to PinID: AOK with the pinned ID in AText, or the reason it was
    /// refused (the pin is then dropped).
    property OnPin: TReachLicenseEvent read FOnPin write FOnPin;
    /// Relay replies about the synced address book (BOOK..., BOOKPAIR...,
    /// ERR BOOK_..., ERR BOOKPAIR_...).
    property OnBook: TReachTextEvent read FOnBook write FOnBook;
    /// Relay answers to a license registration (REGISTER..., REGSTATUS...) and
    /// to feedback sent with Help > Request a feature (FEEDBACK...,
    /// ERR FEEDBACK_...).
    property OnRegister: TReachTextEvent read FOnRegister write FOnRegister;
    /// The server's company name and logo (BRAND..., LOGO...).
    property OnBrand: TReachTextEvent read FOnBrand write FOnBrand;
    /// A message for the user about the free version: the time a free session
    /// has, its end, and a server that already serves its maximum of PCs.
    property OnNotice: TReachTextEvent read FOnNotice write FOnNotice;
    /// Seconds left in a free session with a time limit, -1 = no limit.
    function FreeSecondsLeft: Integer;
    /// 0 = a free license, 1 or more = a paid one.
    property LicenseLevel: Integer read FTier;
  end;

type
  /// Called after every HELLO (every 20 s) of every TReachClient; ReachLogon
  /// uses it to hand the kept ID and server to the sign-in screen client.
  TReachClientHook = procedure(AClient: TReachClient);

var
  GHelloHook: TReachClientHook = nil;

/// A stable, anonymous fingerprint of this PC (64 hex): a hash of Windows'
/// own installation id. The relay counts PCs per license key with it.
function MachineFingerprint: string;

/// Formats "123456789" as "123 456 789".
function FormatReachID(const AID: string): string;

/// "8445,443" -> [8445, 443] (at most 4); "0", "" or nothing valid -> [].
function ParsePortList(const S: string): TArray<Word>;
/// [8445, 443] -> "8445,443"; [] -> "0".
function PortListText(const APorts: TArray<Word>): string;

implementation

uses
  Winapi.Windows, System.Math, System.StrUtils, System.Win.Registry, System.IniFiles,
  IdStackConsts, IdTCPClient, IdIOHandler, IdUDPClient, IdHTTP;

const
  TickMs = 1000;
  HandshakeRetryMs = 2000;
  HelloIntervalMs = 20000;  // relay forgets us after 60 s of silence
  RelayTimeoutMs = 65000;   // no answer from the relay this long: start over
  ResolveRetryMs = 10000;
  TestTimeoutMs = 5000;
  PunchIntervalMs = 200;
  PunchMaxTries = 50;       // about 10 seconds
  PingIntervalMs = 5000;    // keeps the NAT mapping open, and shows the link lives
  RxDrainMs = 5;            // how often the main thread handles received packets
  // TCP fallback and relay fallback
  UdpTriesBeforeTcp = 3;    // unanswered UDP handshakes (6 s), then try TCP
  TcpRetryMs = 30000;       // a failed TCP attempt: UDP again, TCP again after this
  TcpConnectTimeoutMs = 5000;
  RelayPunchAfter = 15;     // punch tries (3 s) before also trying through the relay
  PeerTimeoutMs = 35000;    // nothing from the partner this long: the session is over
  PeerTakeoverMs = 12000;   // a new partner may replace one that is this quiet
  PartnerGoneQuietMs = 5000;  // PARTNER GONE counts once the link is this quiet
  TcpDropQueued = 2 * 1024 * 1024;  // a slow TCP link drops screen data beyond this
  // STUN (RFC 5389): this PC's public address for the relay (HELLO field 8)
  StunServerList: array[0..1] of string = ('stun.l.google.com:19302',
    'stun.cloudflare.com:3478');
  StunRefreshMs = 5 * 60 * 1000;  // ask again this often (the address may change)
  StunRetryMs = 30 * 1000;        // no answer yet: ask again after this
  PredictPerTick = 40;      // predicted ports tried per punch tick (200 ms)
  PredictMaxSteps = 1500;   // how far ahead of the partner's last port to guess
  UpgradeMaxTries = 150;    // relay -> direct attempts: 1 s, then 5 s, then 30 s
  DirectQuietMs = 10000;    // direct path silent this long: back to the relay
  MapLeaseSec = 3600;       // UPnP / NAT-PMP lease, renewed every half lease

type
  /// What the port mapper thread found; shared (reference counted) with the
  /// client, so either may go first.
  TPortMapState = class(TInterfacedObject)
  public
    Lock: TCriticalSection;
    Wake: TEvent;
    Stop: Boolean;
    ExtAddr: string;   // "a.b.c.d:port" mapped on the router, '' = none
    Note: string;      // what happened, for the log ('' = nothing new)
    constructor Create;
    destructor Destroy; override;
  end;

  /// Opens this PC's Reach Out UDP port on the router with UPnP IGD, or with
  /// NAT-PMP when there is no UPnP, renews it and removes it again when the
  /// client goes away. A partner behind a symmetric NAT can then reach this PC
  /// from any port it gets.
  TPortMapper = class(TThread)
  private
    FRef: IInterface;
    FState: TPortMapState;
    FLocalIP: string;
    FPort: Word;
    FControlUrl, FService: string;  // UPnP
    FGateway: string;               // NAT-PMP
    FExtPort: Word;
    procedure Note(const AText: string);
    function Soap(const AAction, AArgs: string; out AResponse: string): Boolean;
    function UpnpDiscover: Boolean;
    function UpnpMap: Boolean;
    procedure UpnpUnmap;
    function PmpMap(ALifetime: Cardinal): Boolean;
  protected
    procedure Execute; override;
  public
    constructor Create(const ARef: IInterface; const ALocalIP: string; APort: Word);
  end;

  /// STUN server names looked up on a thread, so the window never waits for DNS
  TStunLookup = class(TInterfacedObject)
  public
    Addrs: TArray<string>;   // "ip:port"
    Done: Boolean;
  end;

  /// The connection to the relay over TCP (the fallback when UDP is blocked).
  /// Its own thread connects, writes what is queued and reads frames (2-byte
  /// length + one packet), which go into the client's receive queue as if
  /// they came from the relay over UDP.
  TRelayTcpLink = class(TThread)
  private
    FOwner: TReachClient;
    FHost: string;
    FPort: Word;
    FFromIP: string;         // the relay address the packets are filed under
    FFromPort: Word;
    FLock: TCriticalSection;
    FOutbox: TList<TBytes>;
    FQueued: Integer;
    FConnected: Boolean;
    FDone: Boolean;          // gave up or closed: the owner frees it
    FError: string;
    FWake: TEvent;           // WebSocket: something to send (nil on TCP)
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TReachClient; const AHost: string; APort: Word;
      const AFromIP: string; AFromPort: Word);
    destructor Destroy; override;
    procedure Send(const AData: TBytes; ADroppable: Boolean);
    property Connected: Boolean read FConnected;
    property Done: Boolean read FDone;
    property Error: string read FError;
    property Port: Word read FPort;
  end;

  /// Relay 1.5: the relay over a WebSocket (wss://<server>/reach/ws, through
  /// a web server on 443 and the PC's own proxy settings), with Windows'
  /// WinHTTP, so nothing extra ships with Reach Out. Each packet is one
  /// binary message (no length in front). Same use as TRelayTcpLink.
  TRelayWsLink = class(TRelayTcpLink)
  private
    FUrl: string;
    FSockLock: TCriticalSection;
    FSocket: Pointer;        // the WebSocket handle (HINTERNET), nil = none
    FRxDone: Boolean;
    FRxError: string;
    procedure CloseSocket;
    procedure ReceiveLoop;
  protected
    procedure Execute; override;
    procedure TerminatedSet; override;
  public
    constructor Create(AOwner: TReachClient; const AUrl, AFromIP: string;
      AFromPort: Word);
    destructor Destroy; override;
  end;

var
  GFingerprint: string;

function MachineFingerprint: string;
var
  Reg: TRegistry;
  Guid: string;
  Ini: TIniFile;
begin
  if GFingerprint = '' then
  begin
    Guid := '';
    // Windows' installation id; the 64-bit view, also from 32-bit Reach
    Reg := TRegistry.Create(KEY_READ or KEY_WOW64_64KEY);
    try
      Reg.RootKey := HKEY_LOCAL_MACHINE;
      if Reg.OpenKeyReadOnly('SOFTWARE\Microsoft\Cryptography') and
         Reg.ValueExists('MachineGuid') then
        Guid := Reg.ReadString('MachineGuid');
    finally
      Reg.Free;
    end;
    if Guid = '' then
    begin
      // Not readable: a random id kept for this user instead
      Ini := TIniFile.Create(IncludeTrailingPathDelimiter(
        GetEnvironmentVariable('APPDATA')) + 'Reach\Reach.ini');
      try
        Guid := Ini.ReadString('ID', 'Machine', '');
        if Guid = '' then
        begin
          Guid := BytesToHex(RandomBytes(16));
          Ini.WriteString('ID', 'Machine', Guid);
        end;
      finally
        Ini.Free;
      end;
    end;
    GFingerprint := LowerCase(BytesToHex(Sha256(TextBytes('ReachOut:' + Guid))));
  end;
  Result := GFingerprint;
end;

function FormatReachID(const AID: string): string;
begin
  if Length(AID) = 9 then
    Result := Copy(AID, 1, 3) + ' ' + Copy(AID, 4, 3) + ' ' + Copy(AID, 7, 3)
  else
    Result := AID;
end;

function ParsePortList(const S: string): TArray<Word>;
var
  Item: string;
  P: Integer;
  W: Word;
  Seen: Boolean;
begin
  Result := nil;
  for Item in S.Split([',', ';', ' ']) do
  begin
    P := StrToIntDef(Trim(Item), 0);
    if (P < 1) or (P > 65535) then
      Continue;
    Seen := False;
    for W in Result do
      if W = P then
        Seen := True;
    if not Seen and (Length(Result) < 4) then
      Result := Result + [Word(P)];
  end;
end;

function PortListText(const APorts: TArray<Word>): string;
var
  W: Word;
begin
  Result := '';
  for W in APorts do
  begin
    if Result <> '' then
      Result := Result + ',';
    Result := Result + IntToStr(W);
  end;
  if Result = '' then
    Result := '0';
end;

/// Writes one [Relay] value to %APPDATA%\Reach\Reach.ini (best effort).
procedure SaveRelaySetting(const AName, AValue: string);
var
  Ini: TIniFile;
begin
  try
    Ini := TIniFile.Create(IncludeTrailingPathDelimiter(
      GetEnvironmentVariable('APPDATA')) + 'Reach\Reach.ini');
    try
      Ini.WriteString('Relay', AName, AValue);
    finally
      Ini.Free;
    end;
  except
    // kept in memory for this run
  end;
end;

function GetLocalIPv4: string;
var
  List: TIdStackLocalAddressList;
  I: Integer;
begin
  Result := '0.0.0.0';
  TIdStack.IncUsage;
  try
    List := TIdStackLocalAddressList.Create;
    try
      GStack.GetLocalAddressList(List);
      for I := 0 to List.Count - 1 do
        if (List[I].IPVersion = Id_IPv4) and (List[I].IPAddress <> '127.0.0.1') then
          Exit(List[I].IPAddress);
    finally
      List.Free;
    end;
  finally
    TIdStack.DecUsage;
  end;
end;

function NewTimer(AInterval: Cardinal; AHandler: TNotifyEvent): TTimer;
begin
  Result := TTimer.Create(nil);
  Result.Enabled := False;
  Result.Interval := AInterval;
  Result.OnTimer := AHandler;
end;

function Ticks: UInt64;
begin
  Result := TThread.GetTickCount64;
end;

{ TRelayTcpLink }

constructor TRelayTcpLink.Create(AOwner: TReachClient; const AHost: string;
  APort: Word; const AFromIP: string; AFromPort: Word);
begin
  FOwner := AOwner;
  FHost := AHost;
  FPort := APort;
  FFromIP := AFromIP;
  FFromPort := AFromPort;
  FLock := TCriticalSection.Create;
  FOutbox := TList<TBytes>.Create;
  inherited Create(False);
end;

destructor TRelayTcpLink.Destroy;
begin
  Terminate;
  inherited;  // waits for Execute to end
  FOutbox.Free;
  FLock.Free;
end;

procedure TRelayTcpLink.Send(const AData: TBytes; ADroppable: Boolean);
var
  Frame: TBytes;
  N: Integer;
begin
  N := Length(AData);
  if (N = 0) or (N > $FFFF) then
    Exit;
  SetLength(Frame, N + 2);
  Frame[0] := Byte(N shr 8);
  Frame[1] := Byte(N);
  Move(AData[0], Frame[2], N);
  FLock.Enter;
  try
    // The link is slower than the screen: drop screen data, never commands
    if ADroppable and (FQueued + Length(Frame) > TcpDropQueued) then
      Exit;
    FOutbox.Add(Frame);
    Inc(FQueued, Length(Frame));
  finally
    FLock.Leave;
  end;
  if FWake <> nil then
    FWake.SetEvent;
end;

procedure TRelayTcpLink.Execute;
var
  Client: TIdTCPClient;
  IO: TIdIOHandler;
  Frames: TArray<TBytes>;
  F: TBytes;
  Buf: TIdBytes;
  Len: Integer;
  Pkt: TRxPacket;
begin
  Client := TIdTCPClient.Create(nil);
  try
    try
      Client.Host := FHost;
      Client.Port := FPort;
      Client.ConnectTimeout := TcpConnectTimeoutMs;
      Client.Connect;
      Client.Socket.Binding.UseNagle := False;  // input goes out at once
      FConnected := True;
      IO := Client.IOHandler;
      while not Terminated do
      begin
        FLock.Enter;
        try
          Frames := FOutbox.ToArray;
          FOutbox.Clear;
          FQueued := 0;
        finally
          FLock.Leave;
        end;
        for F in Frames do
          IO.Write(TIdBytes(F));
        if IO.InputBufferIsEmpty then
        begin
          IO.CheckForDataOnSource(10);
          IO.CheckForDisconnect(True, True);
        end;
        while IO.InputBuffer.Size >= 2 do
        begin
          Len := (IO.InputBuffer.PeekByte(0) shl 8) or IO.InputBuffer.PeekByte(1);
          if Len = 0 then
            raise Exception.Create('bad data from the server');
          if IO.InputBuffer.Size < Len + 2 then
            Break;
          SetLength(Buf, 0);
          IO.ReadBytes(Buf, Len + 2, False);
          Pkt.Data := Copy(TBytes(Buf), 2, Len);
          Pkt.IP := FFromIP;
          Pkt.Port := FFromPort;
          FOwner.FRxLock.Enter;
          try
            FOwner.FRxQueue.Add(Pkt);
          finally
            FOwner.FRxLock.Leave;
          end;
        end;
      end;
    except
      on E: Exception do
        FError := E.Message;
    end;
  finally
    try
      Client.Disconnect;
    except
      // closing anyway
    end;
    Client.Free;
    FConnected := False;
    FDone := True;
  end;
end;

{ TRelayWsLink (WinHTTP WebSocket, Windows 8 and later) }

const
  winhttp = 'winhttp.dll';
  WINHTTP_ACCESS_TYPE_DEFAULT_PROXY = 0;
  WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY = 4;   // Windows 8.1 and later
  WINHTTP_FLAG_SECURE = $00800000;
  WINHTTP_OPTION_SECURITY_FLAGS = 31;
  WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET = 114;
  SECURITY_FLAG_IGNORE_ALL_CERT_ERRORS = $00000100 or $00000200 or $00001000 or $00002000;
  WINHTTP_QUERY_STATUS_CODE = 19;
  WINHTTP_QUERY_FLAG_NUMBER = $20000000;
  WS_BINARY_MESSAGE = 0;
  WS_BINARY_FRAGMENT = 1;
  WS_CLOSE = 4;
  ERROR_WINHTTP_SECURE_FAILURE = 12175;

function WinHttpOpen(pszAgentW: PWideChar; dwAccessType: DWORD; pszProxyW,
  pszProxyBypassW: PWideChar; dwFlags: DWORD): Pointer; stdcall; external winhttp;
function WinHttpConnect(hSession: Pointer; pswzServerName: PWideChar;
  nServerPort: Word; dwReserved: DWORD): Pointer; stdcall; external winhttp;
function WinHttpOpenRequest(hConnect: Pointer; pwszVerb, pwszObjectName, pwszVersion,
  pwszReferrer: PWideChar; ppwszAcceptTypes: Pointer; dwFlags: DWORD): Pointer;
  stdcall; external winhttp;
function WinHttpSetOption(hInternet: Pointer; dwOption: DWORD; lpBuffer: Pointer;
  dwBufferLength: DWORD): BOOL; stdcall; external winhttp;
function WinHttpSetTimeouts(hInternet: Pointer; nResolveTimeout, nConnectTimeout,
  nSendTimeout, nReceiveTimeout: Integer): BOOL; stdcall; external winhttp;
function WinHttpSendRequest(hRequest: Pointer; lpszHeaders: PWideChar;
  dwHeadersLength: DWORD; lpOptional: Pointer; dwOptionalLength, dwTotalLength: DWORD;
  dwContext: NativeUInt): BOOL; stdcall; external winhttp;
function WinHttpReceiveResponse(hRequest: Pointer; lpReserved: Pointer): BOOL;
  stdcall; external winhttp;
function WinHttpQueryHeaders(hRequest: Pointer; dwInfoLevel: DWORD; pwszName: PWideChar;
  lpBuffer: Pointer; var lpdwBufferLength: DWORD; lpdwIndex: PDWORD): BOOL;
  stdcall; external winhttp;
function WinHttpCloseHandle(hInternet: Pointer): BOOL; stdcall; external winhttp;
{$WARN SYMBOL_PLATFORM OFF}  // "delayed": Windows only, as all of Reach Out
function WinHttpWebSocketCompleteUpgrade(hRequest: Pointer; pContext: NativeUInt): Pointer;
  stdcall; external winhttp delayed;
function WinHttpWebSocketSend(hWebSocket: Pointer; eBufferType: DWORD; pvBuffer: Pointer;
  dwBufferLength: DWORD): DWORD; stdcall; external winhttp delayed;
function WinHttpWebSocketReceive(hWebSocket: Pointer; pvBuffer: Pointer;
  dwBufferLength: DWORD; out pdwBytesRead: DWORD; out peBufferType: DWORD): DWORD;
  stdcall; external winhttp delayed;
{$WARN SYMBOL_PLATFORM ON}

/// "wss://host[:port]/path" -> its parts; False when it is not ws:// or wss://.
function ParseWsUrl(const AUrl: string; out ASecure: Boolean; out AHost: string;
  out APort: Word; out APath: string): Boolean;
var
  Rest, HostPort: string;
  P: Integer;
begin
  Result := False;
  if StartsText('wss://', AUrl) then
  begin
    ASecure := True;
    Rest := Copy(AUrl, 7, MaxInt);
    APort := 443;
  end
  else if StartsText('ws://', AUrl) then
  begin
    ASecure := False;
    Rest := Copy(AUrl, 6, MaxInt);
    APort := 80;
  end
  else
    Exit;
  P := Pos('/', Rest);
  if P = 0 then
  begin
    HostPort := Rest;
    APath := '/';
  end
  else
  begin
    HostPort := Copy(Rest, 1, P - 1);
    APath := Copy(Rest, P, MaxInt);
  end;
  P := Pos(':', HostPort);
  if P > 0 then
  begin
    APort := Word(StrToIntDef(Copy(HostPort, P + 1, 5), APort));
    HostPort := Copy(HostPort, 1, P - 1);
  end;
  AHost := HostPort;
  Result := AHost <> '';
end;

constructor TRelayWsLink.Create(AOwner: TReachClient; const AUrl, AFromIP: string;
  AFromPort: Word);
begin
  FUrl := AUrl;
  FSockLock := TCriticalSection.Create;
  FWake := TEvent.Create(nil, False, False, '');
  inherited Create(AOwner, '', 443, AFromIP, AFromPort);
end;

destructor TRelayWsLink.Destroy;
begin
  inherited;  // stops the thread (TerminatedSet closes the socket)
  FWake.Free;
  FSockLock.Free;
end;

procedure TRelayWsLink.CloseSocket;
begin
  FSockLock.Enter;
  try
    if FSocket <> nil then
    begin
      WinHttpCloseHandle(FSocket);  // a receive that waits returns at once
      FSocket := nil;
    end;
  finally
    FSockLock.Leave;
  end;
end;

procedure TRelayWsLink.TerminatedSet;
begin
  inherited;
  CloseSocket;
  if FWake <> nil then
    FWake.SetEvent;
end;

procedure TRelayWsLink.ReceiveLoop;
var
  Buf, Msg: TBytes;
  Read, Kind, Err: DWORD;
  Sock: Pointer;
  Pkt: TRxPacket;
begin
  SetLength(Buf, 8192);
  Msg := nil;
  try
    while not Terminated do
    begin
      FSockLock.Enter;
      Sock := FSocket;
      FSockLock.Leave;
      if Sock = nil then
        Break;
      Err := WinHttpWebSocketReceive(Sock, @Buf[0], Length(Buf), Read, Kind);
      if Err <> 0 then
      begin
        FRxError := 'WebSocket closed (' + IntToStr(Err) + ')';
        Break;
      end;
      if Kind = WS_CLOSE then
      begin
        FRxError := 'the server closed the WebSocket';
        Break;
      end;
      if (Kind = WS_BINARY_MESSAGE) or (Kind = WS_BINARY_FRAGMENT) then
      begin
        Msg := Msg + Copy(Buf, 0, Read);
        if Length(Msg) > 65536 then
        begin
          FRxError := 'bad data from the server';
          Break;
        end;
        if Kind = WS_BINARY_MESSAGE then
        begin
          Pkt.Data := Msg;
          Pkt.IP := FFromIP;
          Pkt.Port := FFromPort;
          FOwner.FRxLock.Enter;
          try
            FOwner.FRxQueue.Add(Pkt);
          finally
            FOwner.FRxLock.Leave;
          end;
          Msg := nil;
        end;
      end
      else
        Msg := nil;  // text: not from a Reach relay
    end;
  finally
    FRxDone := True;
    FWake.SetEvent;
  end;
end;

procedure TRelayWsLink.Execute;
var
  Session, Connect, Request: Pointer;
  Secure, Upgraded: Boolean;
  Host, Path: string;
  Port: Word;
  Status, Len, Flags, Err: DWORD;
  Receiver: TThread;
  Frames: TArray<TBytes>;
  F: TBytes;
  Attempt: Integer;
begin
  Session := nil;
  Connect := nil;
  Request := nil;
  Receiver := nil;
  try
    try
      if not ParseWsUrl(FUrl, Secure, Host, Port, Path) then
        raise Exception.Create('not a WebSocket address: ' + FUrl);
      FHost := Host;
      FPort := Port;
      // The PC's own proxy settings (as a browser), else WinHTTP's own
      Session := WinHttpOpen('ReachOut', WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0);
      if Session = nil then
        Session := WinHttpOpen('ReachOut', WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nil, nil, 0);
      if Session = nil then
        RaiseLastOSError;
      // A reply comes at least every 20 s (the answer to HELLO)
      WinHttpSetTimeouts(Session, 10000, TcpConnectTimeoutMs, 15000, 70000);
      Connect := WinHttpConnect(Session, PChar(Host), Port, 0);
      if Connect = nil then
        RaiseLastOSError;
      Upgraded := False;
      for Attempt := 0 to 1 do
      begin
        if Terminated then
          Exit;
        if Request <> nil then
        begin
          WinHttpCloseHandle(Request);
          Request := nil;
        end;
        if Secure then
          Request := WinHttpOpenRequest(Connect, 'GET', PChar(Path), nil, nil, nil,
            WINHTTP_FLAG_SECURE)
        else
          Request := WinHttpOpenRequest(Connect, 'GET', PChar(Path), nil, nil, nil, 0);
        if Request = nil then
          RaiseLastOSError;
        if not WinHttpSetOption(Request, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, nil, 0) then
          RaiseLastOSError;
        // The second try accepts any certificate (a company proxy that opens
        // TLS, a server without one for its name): the relay still proves who
        // it is with its own key inside, so nobody can pose as it
        if Attempt = 1 then
        begin
          Flags := SECURITY_FLAG_IGNORE_ALL_CERT_ERRORS;
          WinHttpSetOption(Request, WINHTTP_OPTION_SECURITY_FLAGS, @Flags, SizeOf(Flags));
        end;
        if WinHttpSendRequest(Request, nil, 0, nil, 0, 0, 0) and
           WinHttpReceiveResponse(Request, nil) then
        begin
          Upgraded := True;
          Break;
        end;
        Err := GetLastError;
        if not Secure or (Err <> ERROR_WINHTTP_SECURE_FAILURE) then
          RaiseLastOSError(Err);
      end;
      if not Upgraded then
        raise Exception.Create('no WebSocket');
      Status := 0;
      Len := SizeOf(Status);
      WinHttpQueryHeaders(Request, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER,
        nil, @Status, Len, nil);
      if Status <> 101 then
        raise Exception.CreateFmt('%s answers HTTP %d instead of a WebSocket', [Host, Status]);
      FSockLock.Enter;
      try
        FSocket := WinHttpWebSocketCompleteUpgrade(Request, 0);
      finally
        FSockLock.Leave;
      end;
      if FSocket = nil then
        RaiseLastOSError;
      WinHttpCloseHandle(Request);
      Request := nil;
      FConnected := True;
      Receiver := TThread.CreateAnonymousThread(ReceiveLoop);
      Receiver.FreeOnTerminate := False;
      Receiver.Start;
      while not Terminated and not FRxDone do
      begin
        FWake.WaitFor(20);
        FLock.Enter;
        try
          Frames := FOutbox.ToArray;
          FOutbox.Clear;
          FQueued := 0;
        finally
          FLock.Leave;
        end;
        for F in Frames do
        begin
          // Queued with the TCP 2-byte length in front: one message without it
          FSockLock.Enter;
          try
            if FSocket = nil then
              Break;
            Err := WinHttpWebSocketSend(FSocket, WS_BINARY_MESSAGE, @F[2], Length(F) - 2);
          finally
            FSockLock.Leave;
          end;
          if Err <> 0 then
            raise Exception.CreateFmt('WebSocket send failed (%d)', [Err]);
        end;
      end;
      if FRxError <> '' then
        FError := FRxError;
    except
      on E: Exception do
        FError := E.Message;
    end;
  finally
    CloseSocket;
    if Receiver <> nil then
    begin
      Receiver.WaitFor;
      Receiver.Free;
    end;
    if Request <> nil then
      WinHttpCloseHandle(Request);
    if Connect <> nil then
      WinHttpCloseHandle(Connect);
    if Session <> nil then
      WinHttpCloseHandle(Session);
    FConnected := False;
    FDone := True;
  end;
end;

{ TReachClient }

constructor TReachClient.Create(const ARelayHost: string; ARelayPort: Word;
  const ARelayKeyHex: string);
begin
  inherited Create;
  FRelayHost := ARelayHost;
  FRelayPort := ARelayPort;
  FRelayKey := HexToBytes(Trim(ARelayKeyHex));
  if Length(FRelayKey) <> EccPublicSize then
    FRelayKey := nil;
  FMyID := '0';
  FTcpPorts := ParsePortList(GRelayTcpPorts);
  if Length(FTcpPorts) > 0 then
    FTcpPort := FTcpPorts[0];
  LoadBackups;
  FPartnerRelay := '-';
  FLicenseKey := ReachFreeLicenseKey;  // free tier by default; works out of the box
  FRxLock := TCriticalSection.Create;
  FSendLock := TCriticalSection.Create;
  FRxQueue := TList<TRxPacket>.Create;
  FUDP := TIdUDPServer.Create(nil);
  // OnUDPRead runs on the socket thread and only drops the packet in a queue; the
  // main thread handles it from FRxTimer. This way the socket never blocks on the
  // window, so a minimized Reach window no longer freezes the picture.
  FUDP.ThreadedEvent := True;
  FUDP.OnUDPRead := UDPRead;
  FTimer := NewTimer(TickMs, Tick);
  FPunchTimer := NewTimer(PunchIntervalMs, PunchTimer);
  FPingTimer := NewTimer(PingIntervalMs, PingTimer);
  FRxTimer := NewTimer(RxDrainMs, DrainRx);
end;

destructor TReachClient.Destroy;
begin
  if FState = rsConnected then
    Disconnect;
  if FRelay <> nil then
    SendRelay('BYE');  // lets the relay show us as gone right away
  if FTcp <> nil then
    Sleep(50);  // a moment for the TCP link to send that BYE
  StopTcp;  // before the receive queue it writes into is freed
  // The port mapper removes its router mapping and ends by itself
  if FMapState <> nil then
  begin
    TPortMapState(FMapState).Stop := True;
    TPortMapState(FMapState).Wake.SetEvent;
  end;
  FUDP.Active := False;  // stop the socket thread before freeing the queue
  FUDP.Free;
  FTimer.Free;
  FPunchTimer.Free;
  FPingTimer.Free;
  FRxTimer.Free;
  FRxQueue.Free;
  FRxLock.Free;
  FSendLock.Free;
  FRelay.Free;
  FRelayEcdh.Free;
  FPeerChannel.Free;
  FPeerKey.Free;
  inherited;
end;

procedure TReachClient.Start;
begin
  with FUDP.Bindings.Add do
  begin
    IPVersion := Id_IPv4;
    IP := '0.0.0.0';
    Port := 0;  // let Windows pick a free port
  end;
  FUDP.Active := True;
  // Screen frames arrive in bursts; the default 64 KB buffer would drop them
  FUDP.Bindings[0].SetSockOpt(Id_SOL_SOCKET, Id_SO_RCVBUF, 4 * 1024 * 1024);
  FUDP.Bindings[0].SetSockOpt(Id_SOL_SOCKET, Id_SO_SNDBUF, 1024 * 1024);
  FLocalIP := GetLocalIPv4;
  NewPeerKey;
  if ResolveRelay then
    Log(Format('Socket open on %s:%d, server %s (%s:%d)',
      [FLocalIP, LocalPort, FRelayHost, FRelayIP, FRelayPort]));
  if Length(FRelayKey) = 0 then
    Log('No server key in Reach.ini yet; the first key the server shows will be pinned.');
  FTimer.Enabled := True;
  FRxTimer.Enabled := True;
  Tick(nil);
end;

function TReachClient.ResolveRelay: Boolean;
begin
  if FRelayIP = '' then
  begin
    FLastResolve := Ticks;
    try
      FRelayIP := GStack.ResolveHost(FRelayHost, Id_IPv4);
    except
      on E: Exception do
      begin
        FRelayIP := '';
        Log('Cannot find server ' + FRelayHost + ': ' + E.Message);
        RelayStatus('Server not found');
      end;
    end;
  end;
  Result := FRelayIP <> '';
end;

function TReachClient.LocalPort: Word;
begin
  Result := FUDP.Bindings[0].Port;
end;

function TReachClient.GetPeerAddress: string;
begin
  Result := Format('%s:%d', [FPeer.IP, FPeer.Port]);
end;

function TReachClient.GetRelaySecure: Boolean;
begin
  Result := FRelay <> nil;
end;

function TReachClient.GetRelayFingerprint: string;
begin
  Result := KeyFingerprint(FRelayKey);
end;

function TReachClient.GetIDSecondsLeft: Integer;
var
  Now: UInt64;
begin
  Now := Ticks;
  if (FIDExpires = 0) or (Now >= FIDExpires) then
    Result := 0
  else
    Result := Integer((FIDExpires - Now) div 1000);
end;

procedure TReachClient.SetLicense(const AKey: string);
begin
  if Trim(AKey) = '' then
    FLicenseKey := ReachFreeLicenseKey
  else
    FLicenseKey := Trim(AKey);
  FLicensed := False;
  FTier := 0;
  FTierName := '';
  // Not connected yet: the key goes out with the next handshake. That is no
  // refusal, so no LicenseResult (the main window would undo a new key).
  if FRelay <> nil then
    SendLicense
  else
    Log('Not connected to the server yet; the license is presented as soon as it is.');
end;

procedure TReachClient.SendLicense;
begin
  // One token, no spaces. The free key always works; a paid key is verified
  // by the relay against its own signing key.
  if FLicenseKey = '' then
    FLicenseKey := ReachFreeLicenseKey;
  // The PC fingerprint lets the relay limit a key to the PCs it was issued for
  SendRelay('LICENSE ' + FLicenseKey + ' ' + MachineFingerprint);
  // Relay 1.5: this Reach Out ends a session with a time limit (LIMIT) itself;
  // the free version of the server only introduces PCs that say so. An older
  // relay answers ERR BAD_REQUEST, which is only logged.
  SendRelay('CAPS L1');
end;

procedure TReachClient.PinID(const AID, ASecretHex: string);
begin
  FPinID := AID;
  FPinSecret := ASecretHex;
  SendPin;
end;

procedure TReachClient.UnpinID;
begin
  if FIDPinned or (FPinSecret <> '') then
    SendRelay('UNPIN');
  FPinID := '';
  FPinSecret := '';
  FIDPinned := False;
end;

procedure TReachClient.SendPin;
var
  ID: string;
begin
  if FPinSecret = '' then
    Exit;
  ID := FPinID;
  if ID = '' then
    ID := FMyID;
  // Before the first ID the relay would refuse; the next ID message retries
  if (ID = '0') or (FMyID = '0') then
    Exit;
  SendRelay('PIN ' + ID + ' ' + FPinSecret);
end;

procedure TReachClient.LicenseResult(AOK: Boolean; const AText: string);
begin
  FLicensed := AOK;
  Log(AText);
  if Assigned(FOnLicense) then
    FOnLicense(Self, AOK, AText);
end;

procedure TReachClient.SendRaw(const AIP: string; APort: Word; const AData: TBytes);
begin
  // On the TCP fallback everything for the relay goes over that connection
  // (its own lock; screen data forwarded through the relay may be dropped
  // when the connection is slower than the screen)
  if (FTcp <> nil) and (AIP = FRelayIP) and (APort = FRelayPort) and
     (Length(AData) > 0) then
  begin
    FSendLock.Enter;  // StopTcp frees the link under this lock
    try
      if FTcp <> nil then
      begin
        TRelayTcpLink(FTcp).Send(AData, AData[0] = PKT_RELAY_FORWARD);
        Exit;
      end;
    finally
      FSendLock.Leave;
    end;
  end;
  // Frames go out from the capture thread while acks/mode go out from the main
  // thread, so serialise the actual socket send.
  if (AIP <> '') and (Length(AData) > 0) then
  begin
    FSendLock.Enter;
    try
      try
        FUDP.Bindings[0].SendTo(AIP, APort, TIdBytes(AData), Id_IPv4);
      except
        // UDP is fire and forget: a send Windows refuses at once (10051 network
        // unreachable, 10065 host unreachable, ...) is just a lost packet. The
        // connect tries several of the partner's addresses at the same time
        // (LAN, public, predicted ports); one with no route here must not end
        // up as an error on screen while another path works. Logged by Tick.
        on E: Exception do
        begin
          Inc(FSendErrCount);
          FSendErrText := Format('send to %s:%d failed: %s',
            [AIP, APort, StringReplace(E.Message, sLineBreak, ' ', [rfReplaceAll])]);
        end;
      end;
    finally
      FSendLock.Leave;
    end;
  end;
end;

procedure TReachClient.SendRelay(const AText: string);
begin
  if FRelay <> nil then
    SendRaw(FRelayIP, FRelayPort, FRelay.Seal(TextBytes(AText)));
end;

procedure TReachClient.SendPeerTo(const AIP: string; APort: Word; const AText: string);
begin
  if FPeerChannel <> nil then
    SendPeerPacket(AIP, APort, FPeerChannel.Seal(TextBytes(AText)));
end;

procedure TReachClient.SendPeerPacket(const AIP: string; APort: Word;
  const ASealed: TBytes);
begin
  if AIP <> '' then
    SendRaw(AIP, APort, ASealed)
  else if FRelayIP <> '' then
    // Relay fallback: the relay passes it on to the partner as it is (it
    // cannot read it: the key is only known to the two PCs)
    SendRaw(FRelayIP, FRelayPort, ConcatBytes([TBytes.Create(PKT_RELAY_FORWARD),
      ASealed]));
end;

procedure TReachClient.StartTcp;
begin
  if (FTcp <> nil) or (TransportCount = 0) or (FRelayIP = '') then
    Exit;
  if (FTcpIndex < 0) or (FTcpIndex >= TransportCount) then
    FTcpIndex := 0;
  // After the TCP ports: the WebSocket (relay 1.5)
  if FTcpIndex >= Length(FTcpPorts) then
  begin
    FTcpNext := False;
    FTcpTried := Ticks;
    FTcpTries := 0;
    FTcpPort := 0;
    Log('No answer from the server on UDP or TCP; trying the WebSocket ' + WsUrl);
    RelayStatus('Trying the server over a WebSocket...');
    FTcp := TRelayWsLink.Create(Self, WsUrl, FRelayIP, FRelayPort);
    Exit;
  end;
  FTcpPort := FTcpPorts[FTcpIndex];
  FTcpNext := False;
  FTcpTried := Ticks;
  FTcpTries := 0;
  Log(Format('No answer from the server on UDP %d; trying TCP %d instead',
    [FRelayPort, FTcpPort]));
  RelayStatus(Format('Trying the server on TCP port %d...', [FTcpPort]));
  // The relay's address and UDP port label its packets, as on UDP
  FTcp := TRelayTcpLink.Create(Self, FRelayIP, FTcpPort, FRelayIP, FRelayPort);
end;

procedure TReachClient.TcpFailed;
begin
  // This port did not work: the next one straight away; after the last one
  // (the WebSocket) UDP again, and the first port after TcpRetryMs; or,
  // when there are backup servers, the next server
  if FTcpIndex + 1 < TransportCount then
  begin
    Inc(FTcpIndex);
    FTcpNext := True;
  end
  else
  begin
    FTcpIndex := 0;
    FTcpNext := False;
    if Length(FHosts) > 1 then
      NextHost('no answer on UDP, TCP or WebSocket');
  end;
end;

function TReachClient.TransportCount: Integer;
begin
  // The TCP fallback ports, then the WebSocket (when there is one)
  Result := Length(FTcpPorts);
  if WsUrl <> '' then
    Inc(Result);
end;

function TReachClient.WsUrl: string;
var
  Host: string;
begin
  // The server's own WebSocket address (WS message), else wss://<server>/reach/ws;
  // a backup server always its own
  if (FHostIndex = 0) and (GRelayWsUrl <> '') then
  begin
    if GRelayWsUrl = '-' then
      Result := ''
    else
      Result := GRelayWsUrl;
    Exit;
  end;
  Host := FRelayHost;
  if (Host = '') or (Host = '127.0.0.1') or SameText(Host, 'localhost') then
    Exit('');
  Result := 'wss://' + Host + '/reach/ws';
end;

procedure TReachClient.LoadBackups;
var
  Ini: TIniFile;
  Item, Host: string;
  P: Integer;
begin
  // [the server] + backup servers; Reach.ini [Relay] BackupRelays and
  // WebSocketUrl when the main window did not set them
  if (GRelayBackups = '') or (GRelayWsUrl = '') then
    try
      Ini := TIniFile.Create(IncludeTrailingPathDelimiter(
        GetEnvironmentVariable('APPDATA')) + 'Reach\Reach.ini');
      try
        if GRelayBackups = '' then
          GRelayBackups := Trim(Ini.ReadString('Relay', 'BackupRelays', ''));
        if GRelayWsUrl = '' then
          GRelayWsUrl := Trim(Ini.ReadString('Relay', 'WebSocketUrl', ''));
      finally
        Ini.Free;
      end;
    except
      // no settings file: none
    end;
  FHosts := [FRelayHost];
  FHostPorts := [FRelayPort];
  for Item in GRelayBackups.Split([',', ';', ' '], TStringSplitOptions.ExcludeEmpty) do
  begin
    Host := Trim(Item);
    P := Pos(':', Host);
    if SameText(Host, FRelayHost) then
      Continue;
    if P > 0 then
    begin
      FHostPorts := FHostPorts + [Word(StrToIntDef(Copy(Host, P + 1, 5), FRelayPort))];
      Host := Copy(Host, 1, P - 1);
    end
    else
      FHostPorts := FHostPorts + [FRelayPort];
    FHosts := FHosts + [Host];
  end;
end;

procedure TReachClient.SwitchHost(AIndex: Integer; const AWhy: string);
begin
  if (AIndex < 0) or (AIndex >= Length(FHosts)) or (AIndex = FHostIndex) then
    Exit;
  if FRelay <> nil then
    SendRelay('BYE');
  StopTcp;
  FreeAndNil(FRelay);
  FreeAndNil(FRelayEcdh);
  FLicensed := False;
  FHostIndex := AIndex;
  FRelayHost := FHosts[AIndex];
  FRelayPort := FHostPorts[AIndex];
  FRelayIP := '';
  FLastResolve := 0;
  FLastHandshake := 0;
  FUdpTries := 0;
  FTcpTries := 0;
  FTcpIndex := 0;
  FTcpNext := False;
  FTcpTried := 0;
  FHostSince := Ticks;
  FPrimaryBack := False;
  FPrimaryProbe := Ticks;
  if AIndex = 0 then
    Log('Back to the server ' + FRelayHost + ' (' + AWhy + ')')
  else
    Log('Using the backup server ' + FRelayHost + ' (' + AWhy + ')');
  RelayStatus('Connecting to ' + FRelayHost + '...');
end;

procedure TReachClient.NextHost(const AWhy: string);
begin
  if Length(FHosts) > 1 then
    SwitchHost((FHostIndex + 1) mod Length(FHosts), FHosts[FHostIndex] + ': ' + AWhy);
end;

procedure TReachClient.ProbePrimary;
var
  Pkt: TBytes;
  Eph: TEcdhKey;
begin
  // On a backup server over UDP: every 5 minutes a handshake to the first
  // server; its answer (ProcessPacket) means it is back
  if (FHostIndex = 0) or (FTcp <> nil) or (Ticks - FPrimaryProbe < 5 * 60 * 1000) then
    Exit;
  FPrimaryProbe := Ticks;
  try
    FPrimaryIP := GStack.ResolveHost(FHosts[0], Id_IPv4);
  except
    FPrimaryIP := '';
    Exit;
  end;
  Eph := TEcdhKey.Create;
  try
    Pkt := ConcatBytes([TBytes.Create(PKT_RELAY_HELLO, ProtocolVersion),
      Eph.PublicKey, RandomBytes(16)]);
  finally
    Eph.Free;
  end;
  SendRaw(FPrimaryIP, FHostPorts[0], Pkt);
end;

procedure TReachClient.StopTcp;
var
  Link: TThread;
begin
  if FTcp = nil then
    Exit;
  FSendLock.Enter;
  try
    Link := FTcp;
    FTcp := nil;  // from now on nobody sends to it
  finally
    FSendLock.Leave;
  end;
  Link.Free;  // stops and waits for its thread
end;

function TReachClient.GetTransport: string;
begin
  if FTcp is TRelayWsLink then
    Result := 'WebSocket'
  else if FTcp <> nil then
    Result := 'TCP ' + IntToStr(FTcpPort)
  else
    Result := 'UDP ' + IntToStr(FRelayPort);
end;

procedure TReachClient.Log(const AText: string);
begin
  if Assigned(FOnLog) then
    FOnLog(Self, AText);
end;

procedure TReachClient.RelayStatus(const AText: string);
begin
  if Assigned(FOnRelayStatus) then
    FOnRelayStatus(Self, AText);
end;

{ Relay session }

procedure TReachClient.Tick(Sender: TObject);
var
  Now: UInt64;
  ErrText: string;
  ErrCount: Integer;
begin
  Now := Ticks;
  // Refused UDP sends: to the log only, at most every 30 seconds
  if (FSendErrCount > 0) and ((FSendErrLogged = 0) or (Now - FSendErrLogged >= 30000)) then
  begin
    FSendLock.Enter;
    try
      ErrText := FSendErrText;
      ErrCount := FSendErrCount;
      FSendErrCount := 0;
    finally
      FSendLock.Leave;
    end;
    FSendErrLogged := Now;
    Log(Format('Network: %s (%d time(s); ignored, other paths are used)',
      [ErrText, ErrCount]));
  end;
  if (FTestToken <> '') and (Now - FTestStart > TestTimeoutMs) then
  begin
    if FRelayIP = '' then
      FinishTest(False, 'Cannot find server ' + FRelayHost)
    else
      FinishTest(False, 'No answer from the server. Check that it runs and that ' +
        'UDP port ' + IntToStr(FRelayPort) + ' is open in its firewall.');
  end;
  if FRelayBlocked then
    Exit;
  if (FRelayIP = '') and ((FLastResolve = 0) or (Now - FLastResolve >= ResolveRetryMs)) then
  begin
    ResolveRelay;
    // The name cannot be found (DNS): a backup server, when there is one
    if (FRelayIP = '') and (Length(FHosts) > 1) then
      NextHost('the name cannot be found');
  end;
  if FRelayIP = '' then
    Exit;
  StunTick;
  MapTick;
  // On a backup server: back to the first one once it answers again, when
  // no session is running
  if FHostIndex > 0 then
  begin
    ProbePrimary;
    if FPrimaryBack and (FState in [rsOffline, rsRegistered]) then
      SwitchHost(0, 'it answers again');
  end;

  // The TCP link closed or never came up: back to UDP (and TCP again later)
  if (FTcp <> nil) and TRelayTcpLink(FTcp).Done then
  begin
    Log(Format('TCP %d to the server ended: %s', [FTcpPort, TRelayTcpLink(FTcp).Error]));
    StopTcp;
    FUdpTries := 0;
    if FRelay <> nil then
      DropRelay('Lost the TCP connection to the server, reconnecting...')
    else
      TcpFailed;  // never got through on this port
  end;

  // A partner that stopped answering (gone without BYE: crashed, switched
  // off, network lost): end the session, so this PC is free for the next one
  if (FState = rsConnected) and (Now - FLastPeerRx > PeerTimeoutMs) then
    PeerGone('The other PC stopped answering; the session has ended.');
  // Free version: the time of a free session is up (a direct link never
  // passes the relay, so each PC ends the session itself)
  if (FLimitEnd <> 0) and (Now >= FLimitEnd) and (FState = rsConnected) then
    FreeTimeUp;

  if FRelay = nil then
  begin
    if (FLastHandshake = 0) or (Now - FLastHandshake >= HandshakeRetryMs) then
    begin
      if FTcp = nil then
      begin
        // UDP first; when the server does not answer (UDP blocked, as on some
        // phone hotspots and company networks) the TCP fallback port
        // ports, one after the other
        if (TransportCount > 0) and (FTcpNext or ((FUdpTries >= UdpTriesBeforeTcp) and
           ((FTcpTried = 0) or (Now - FTcpTried >= TcpRetryMs)))) then
          StartTcp
        else if (TransportCount = 0) and (Length(FHosts) > 1) and
          (FUdpTries >= 2 * UdpTriesBeforeTcp) then
          NextHost('no answer on UDP')
        else
        begin
          Inc(FUdpTries);
          SendRelayHandshake;
        end;
      end
      else if TRelayTcpLink(FTcp).Connected then
      begin
        // Connected over TCP but no answer to the handshake: not our relay
        // (another program on that port); give up on TCP for now
        if FTcpTries >= UdpTriesBeforeTcp then
        begin
          Log(Format('%s answers, but not as a Reach Out server', [GetTransport]));
          StopTcp;
          FUdpTries := 0;
          TcpFailed;
        end
        else
        begin
          Inc(FTcpTries);
          SendRelayHandshake;
        end;
      end;
    end;
  end
  else if Now - FLastRelayRx > RelayTimeoutMs then
    DropRelay('Lost contact with the server, reconnecting...')
  else if Now - FLastHello >= HelloIntervalMs then
    SendHello;
end;

procedure TReachClient.PeerGone(const AWhy: string);
begin
  if FState <> rsConnected then
    Exit;
  EndSession(False);
  Log(AWhy);
  if Assigned(FOnDisconnected) then
    FOnDisconnected(Self);
end;

procedure TReachClient.SendRelayHandshake;
var
  Pkt: TBytes;
begin
  FreeAndNil(FRelayEcdh);
  FRelayEcdh := TEcdhKey.Create;
  FRelayRandom := RandomBytes(16);
  Pkt := ConcatBytes([TBytes.Create(PKT_RELAY_HELLO, ProtocolVersion),
    FRelayEcdh.PublicKey, FRelayRandom]);
  FLastHandshake := Ticks;
  SendRaw(FRelayIP, FRelayPort, Pkt);
end;

procedure TReachClient.DropRelay(const AReason: string);
begin
  FreeAndNil(FRelay);
  FLicensed := False;  // the license is presented again after the new handshake
  FLastHandshake := 0;
  Log(AReason);
  RelayStatus('Reconnecting to server...');
end;

procedure TReachClient.SendHello;
begin
  FLastHello := Ticks;
  // The relay passes our partner-link public key on to whoever connects to us
  // Field 8 (2026-12-18): our public address as STUN sees it, '-' = unknown;
  // an older relay ignores it
  // Field 9 (2026-12-18): "nat=<E|S<step>:<port>|R>;open=<ip:port>" or '-':
  // this PC's NAT and a port opened on the router; the relay passes it on
  SendRelay(Format('HELLO %s %s %d %s %s %d %s %s', [FMyID, FLocalIP, LocalPort,
    BytesToHex(FPeerKey.PublicKey), FRelayIP, Ord(FUnattended),
    IfThen(FPublicAddr = '', '-', FPublicAddr), HelloExtra]));
  // Sign-in screen support (ReachLogon): never lets the HELLO fail
  if Assigned(GHelloHook) then
    try
      GHelloHook(Self);
    except
      // the local hand-over is best effort
    end;
end;

function TReachClient.RelayKeyHex: string;
begin
  if Length(FRelayKey) = EccPublicSize then
    Result := BytesToHex(FRelayKey)
  else
    Result := '';
end;

procedure TReachClient.ForgetPin;
begin
  FPinID := '';
  FPinSecret := '';
  FIDPinned := False;
end;

procedure TReachClient.NewPeerKey;
begin
  FreeAndNil(FPeerKey);
  FPeerKey := TEcdhKey.Create;
  if FRelay <> nil then
    SendHello;  // so the relay hands out the new key, not the used one
end;

procedure TReachClient.HandleRelayPacket(const AData: TBytes);
var
  Plain: TBytes;
begin
  case AData[0] of
    PKT_RELAY_WELCOME:
      HandleWelcome(AData);
    PKT_RELAY_RESET:
      if FRelay <> nil then
        DropRelay('The server asked for a new secure session');
    PKT_RELAY_DATA:
      if (FRelay <> nil) and FRelay.Open(AData, Plain) then
      begin
        FLastRelayRx := Ticks;
        HandleRelayText(Trim(TEncoding.UTF8.GetString(Plain)));
      end;
  end;
end;

procedure TReachClient.HandleWelcome(const AData: TBytes);
var
  RelayEph, RelayKey, Sig, Secret, C2S, S2C: TBytes;
  Verifier: TEcdsaKey;
  Pinned: Boolean;
begin
  if (FRelay <> nil) or (FRelayEcdh = nil) or (Length(AData) <> RelayWelcomeSize) or
     (AData[1] <> ProtocolVersion) then
    Exit;
  RelayEph := Copy(AData, 2, EccPublicSize);
  RelayKey := Copy(AData, 2 + EccPublicSize, EccPublicSize);
  Sig := Copy(AData, 2 + 2 * EccPublicSize, SignatureSize);

  if (FHostIndex > 0) and (Length(FRelayKey) > 0) and not SameBytes(RelayKey, FRelayKey) then
  begin
    // A backup server must have the same key; this one has not: not used
    FreeAndNil(FRelayEcdh);
    Log('The backup server ' + FRelayHost + ' has another key (' + KeyFingerprint(RelayKey) +
      '); it is not used.');
    SwitchHost(0, 'the backup server has another key');
    Exit;
  end;
  if (Length(FRelayKey) > 0) and not SameBytes(RelayKey, FRelayKey) then
  begin
    // Someone else answers in the name of our server, or the server got a new
    // key. Either way, do not talk to it.
    FRelayBlocked := True;
    FreeAndNil(FRelayEcdh);
    Log('SECURITY: the server identified itself with key ' + KeyFingerprint(RelayKey) +
      ', but Reach.ini expects ' + KeyFingerprint(FRelayKey) + '. Not connecting. ' +
      'If the server was reinstalled, put its new key in Reach.ini.');
    RelayStatus('Server key mismatch');
    FinishTest(False, 'Server key does not match Reach.ini');
    Exit;
  end;

  try
    Verifier := TEcdsaKey.CreateFromPublic(RelayKey);
    try
      if not Verifier.Verify(RelayTranscript(FRelayEcdh.PublicKey, FRelayRandom,
        RelayEph, RelayKey), Sig) then
        Exit;  // stale answer to an earlier attempt, or forged
    finally
      Verifier.Free;
    end;
    Secret := FRelayEcdh.SharedSecret(RelayEph);
  except
    on E: EReachCrypto do
    begin
      Log('Bad handshake from the server: ' + E.Message);
      Exit;
    end;
  end;

  Pinned := Length(FRelayKey) = 0;
  if Pinned then
    FRelayKey := RelayKey;
  DeriveRelayKeys(Secret, FRelayRandom, C2S, S2C);
  FRelay := TSecureChannel.Create(PKT_RELAY_DATA, C2S, S2C, LabelClientToRelay,
    LabelRelayToClient);
  FreeAndNil(FRelayEcdh);
  FLastRelayRx := Ticks;
  FUdpTries := 0;
  FTcpTries := 0;
  if FHostIndex > 0 then
    RelayStatus('Backup server ' + FRelayHost);
  Log('Secure connection to the server (AES-256-GCM) over ' + GetTransport +
    ', server key ' + KeyFingerprint(FRelayKey));
  if Pinned then
  begin
    Log('Server key pinned. Compare ' + KeyFingerprint(FRelayKey) +
      ' with the key shown on the server.');
    if Assigned(FOnRelayKeyPinned) then
      FOnRelayKeyPinned(Self, BytesToHex(FRelayKey));
  end;
  RelayStatus('Secure connection to server');
  SendHello;
  SendLicense;  // present the license (free by default) so connecting works
  // Found the server again during a session (it restarted, or the network
  // came back): tell it the session runs, with the free time left (0 = no
  // limit known), so the free version counts and limits it again
  if FState = rsConnected then
    SendRelay(Format('SESSION START %s %s %d', [FPartnerID, IfThen(FInitiator, 'V', 'H'),
      Max(FreeSecondsLeft, 0)]));
  if FTestToken <> '' then
    SendRelay('PING ' + FTestToken);
end;

procedure TReachClient.HandleRelayText(const AText: string);
var
  Parts: TArray<string>;
  Cmd: string;
  Ports: TArray<Word>;
  Secs: Integer;
begin
  Parts := AText.Split([' ']);
  if Length(Parts) = 0 then
    Exit;
  Cmd := Parts[0];
  // Synced address book replies go to whoever handles the book (Unit2)
  // Registration answers, renewed keys, the price list and the answers to
  // Help > Request a feature (FEEDBACK...) go to the main window
  // (and session reports, REPORTASK / REPORT OK / ERR REPORT_...)
  if (Cmd = 'REGISTER') or (Cmd = 'REGSTATUS') or (Cmd = 'PRICES') or
     (Cmd = 'PUSHKEY') or (Cmd = 'FEEDBACK') or
     (Cmd = 'REPORTASK') or (Cmd = 'REPORT') or
     ((Cmd = 'LICENSE') and (Length(Parts) >= 3) and (Parts[1] = 'RENEW')) or
     ((Cmd = 'ERR') and (Length(Parts) >= 2) and Parts[1].StartsWith('REGISTER')) or
     ((Cmd = 'ERR') and (Length(Parts) >= 2) and Parts[1].StartsWith('FEEDBACK')) or
     ((Cmd = 'ERR') and (Length(Parts) >= 2) and Parts[1].StartsWith('REPORT_')) then
  begin
    if Assigned(FOnRegister) then
      FOnRegister(Self, AText);
    Exit;
  end;
  // The server's company name and logo
  if (Cmd = 'BRAND') or (Cmd = 'LOGO') then
  begin
    if Assigned(FOnBrand) then
      FOnBrand(Self, AText);
    Exit;
  end;
  // (BOOKPAIR and ERR BOOKPAIR_... belong to the book too: pairing another PC)
  if (Cmd = 'BOOK') or (Cmd = 'BOOKPART') or (Cmd = 'BOOKPUT') or (Cmd = 'BOOKPAIR') or
     ((Cmd = 'ERR') and (Length(Parts) >= 2) and Parts[1].StartsWith('BOOK')) then
  begin
    if Assigned(FOnBook) then
      FOnBook(Self, AText);
    Exit;
  end;
  // PORTS <udp> <tcp,tcp,...>: where the server listens; the TCP ports (0 =
  // none) are the fallback for networks that block UDP, kept for next time
  if (Cmd = 'PORTS') and (Length(Parts) >= 3) then
  begin
    Ports := ParsePortList(Parts[2]);
    if PortListText(Ports) <> PortListText(FTcpPorts) then
    begin
      FTcpPorts := Ports;
      FTcpIndex := 0;
      GRelayTcpPorts := PortListText(Ports);
      GRelayTcpPortChanged := True;
      Log('The server''s TCP fallback ports: ' + GRelayTcpPorts);
    end;
    Exit;
  end;
  // Relay 1.6: RELAYSPEED <kbit/s>: both PCs have the free version, so a
  // session through the server is limited (the session bar says so)
  if Cmd = 'RELAYSPEED' then
  begin
    if Length(Parts) >= 2 then
      FRelaySpeedKbit := Max(StrToIntDef(Parts[1], 0), 0);
    Exit;
  end;
  // Relay 1.5: RELAYS <host,host>: backup servers with the same key; WS <url>:
  // the server's WebSocket address. Kept in Reach.ini for next time.
  if (Cmd = 'RELAYS') and (Length(Parts) >= 2) and (FHostIndex = 0) then
  begin
    if Parts[1] <> GRelayBackups then
    begin
      GRelayBackups := Parts[1];
      SaveRelaySetting('BackupRelays', GRelayBackups);
      LoadBackups;
      Log('Backup servers: ' + GRelayBackups);
    end;
    Exit;
  end;
  if (Cmd = 'WS') and (Length(Parts) >= 2) and (FHostIndex = 0) then
  begin
    if Parts[1] <> GRelayWsUrl then
    begin
      GRelayWsUrl := Parts[1];
      SaveRelaySetting('WebSocketUrl', GRelayWsUrl);
      Log('The server''s WebSocket address: ' + GRelayWsUrl);
    end;
    Exit;
  end;
  // PARTNER GONE <id>: the PC we were introduced to left the server. Only
  // believed when our own link to it went quiet too (it may only have lost
  // the server, while the session itself still runs)
  if (Cmd = 'PARTNER') and (Length(Parts) >= 2) and (Parts[1] = 'GONE') then
  begin
    if (FState = rsConnected) and (Ticks - FLastPeerRx > PartnerGoneQuietMs) then
      PeerGone('The other PC went offline; the session has ended.')
    else if FState = rsPunching then
      Fail('The other PC went offline.');
    Exit;
  end;
  // Free version of the server (relay 1.5): LIMIT <seconds> after PEER (again
  // when 5 minutes are left), LIMIT END when the session time is up
  if Cmd = 'LIMIT' then
  begin
    if (Length(Parts) >= 2) and (Parts[1] = 'END') then
      FreeTimeUp
    else if (Length(Parts) >= 2) and (StrToIntDef(Parts[1], -1) >= 0) and
      (FState in [rsPunching, rsConnected]) then
    begin
      Secs := StrToIntDef(Parts[1], 0);
      // During a session a LIMIT can only make it shorter
      if (FState <> rsConnected) or (FLimitEnd = 0) or
        (Ticks + UInt64(Secs) * 1000 < FLimitEnd) then
        FLimitEnd := Ticks + UInt64(Secs) * 1000;
      Log(Format('Free session: %d minute(s) left', [(Secs + 59) div 60]));
      if Assigned(FOnNotice) then
        if Secs <= 6 * 60 then
          FOnNotice(Self, Format('This session ends in %d minute(s): this Reach Out ' +
            'server is the free version.', [(Secs + 59) div 60]))
        else
          FOnNotice(Self, Format('Free version of the server: this session ' +
            'ends after %d minutes.', [(Secs + 59) div 60]));
    end;
    Exit;
  end;
  if (Cmd = 'ID') and (Length(Parts) >= 2) then
  begin
    // ID <id> <seconds left>: IDs are single use and expire after 10 minutes
    // ID <id> pinned: the relay keeps this ID for us indefinitely
    FIDPinned := (Length(Parts) >= 3) and (Parts[2] = 'pinned');
    if (Length(Parts) >= 3) and not FIDPinned then
      FIDExpires := Ticks + UInt64(Max(StrToIntDef(Parts[2], 0), 0)) * 1000
    else
      FIDExpires := 0;
    if FMyID <> Parts[1] then
    begin
      FMyID := Parts[1];
      if FState = rsOffline then
        FState := rsRegistered;
      Log('My ID is ' + FormatReachID(FMyID));
      if Assigned(FOnID) then
        FOnID(Self);
    end;
    // We want a pinned ID but the relay has not (yet) pinned this one: ask
    // (again). Happens after every restart of Reach or of the relay.
    if (FPinSecret <> '') and not FIDPinned then
      SendPin;
  end
  else if (Cmd = 'PIN') and (Length(Parts) >= 3) and (Parts[1] = 'OK') then
  begin
    FPinID := Parts[2];
    FIDPinned := True;
    FIDExpires := 0;
    Log('ID ' + FormatReachID(FPinID) + ' is pinned; it stays valid until you unpin it');
    if Assigned(FOnPin) then
      FOnPin(Self, True, FPinID);
  end
  else if Cmd = 'PEER' then
    HandlePeer(Parts)
  else if (Cmd = 'LICENSE') and (Length(Parts) >= 2) and (Parts[1] = 'OK') then
  begin
    // LICENSE OK <tier> <tier name> <expiry> [<PCs>]
    FServerFull := False;
    FLicenseExpiry := '';
    FLicenseSeats := 0;
    if Length(Parts) >= 5 then
      FLicenseExpiry := Parts[4];
    if Length(Parts) >= 6 then
      FLicenseSeats := StrToIntDef(Parts[5], 0);
    if Length(Parts) >= 3 then
      FTier := StrToIntDef(Parts[2], 0);
    if Length(Parts) >= 4 then
      FTierName := Parts[3]
    else
      FTierName := 'Free';
    if (Length(Parts) >= 5) and (Parts[4] <> 'never') then
      LicenseResult(True, Format('%s license active (valid until %s)',
        [FTierName, Parts[4]]))
    else
      LicenseResult(True, FTierName + ' license active');
  end
  else if (Cmd = 'PONG') and (Length(Parts) >= 5) then
  begin
    if Parts[1] = FTestToken then
      FinishTest(True, Format('server %s, %s online, up %s', [Parts[2], Parts[3],
        Parts[4]]));
  end
  else if Cmd = 'ERR' then
  begin
    if AText = 'ERR UNKNOWN_ID' then
      Fail('That ID is not online.')
    else if AText = 'ERR RATE_LIMIT' then
      Fail('Too many wrong IDs. Wait a minute and try again.')
    else if AText = 'ERR SELF' then
      Fail('That is your own ID.')
    else if (Length(Parts) >= 5) and (Parts[1] = 'PRO_REQUIRED') and
      (Parts[2] = 'FREE_LIMIT') then
      // ERR PRO_REQUIRED FREE_LIMIT <minutes> <seconds until a new session>
      // (PRO_REQUIRED so an older Reach Out stops trying too)
      Fail(Format('These two PCs have used their session time (%s minutes) on ' +
        'this free version of the server. A new session is possible in about ' +
        '%d minute(s).', [Parts[3], (StrToIntDef(Parts[4], 60) + 59) div 60]))
    else if (Length(Parts) >= 5) and (Parts[1] = 'PRO_REQUIRED') and
      (Parts[2] = 'DAY_LIMIT') then
      // ERR PRO_REQUIRED DAY_LIMIT <minutes a day> <seconds until the next day>
      Fail(Format('This PC or the other one has used its %s minutes of sessions ' +
        'for today on this free version of the server. New time in about %d ' +
        'hour(s).', [Parts[3], (StrToIntDef(Parts[4], 3600) + 3599) div 3600]))
    else if (Length(Parts) >= 3) and (Parts[1] = 'PRO_REQUIRED') and
      (Parts[2] = 'KNOWN_ONLY') then
      Fail('This Reach Out server only connects PCs of its own customers, and ' +
        'neither PC has a license key from it. Use your own Reach Out server ' +
        '(the free version is free to download), or ask for a license.')
    else if (Length(Parts) >= 3) and (Parts[1] = 'PRO_REQUIRED') and
      (Parts[2] = 'BUSY') then
      Fail('One of the two PCs is already in a session. On the free version of ' +
        'the server a PC has one session at a time.')
    else if (Length(Parts) >= 3) and (Parts[1] = 'PRO_REQUIRED') and
      (Parts[2] = 'PC_LIMIT') then
      Fail('The other PC cannot use this Reach Out server: it is the free ' +
        'version and already serves its maximum number of PCs.')
    else if (Length(Parts) >= 3) and (Parts[1] = 'PRO_REQUIRED') and
      (Parts[2] = 'UPDATE') then
      Fail('The other PC runs an older Reach Out. This free version of the ' +
        'server needs the latest Reach Out on both PCs: update it there and ' +
        'try again.')
    else if (Length(Parts) >= 2) and (Parts[1] = 'PRO_REQUIRED') then
      Fail('That PC is set to accept help unattended, and neither PC has a paid ' +
        '(Pro) license. Someone there can allow the session instead, or use a Pro ' +
        'license on either PC.')
    else if (Length(Parts) >= 2) and (Parts[1] = 'PC_LIMIT') then
    begin
      // ERR PC_LIMIT <max> (answer to LICENSE): the free version of the server
      // already serves its maximum of PCs, this PC is not let in. Told once;
      // the relay answers the same after every new handshake.
      Cmd := 'This Reach Out server is the free version and already serves its ' +
        'maximum number of PCs, so this PC cannot use it. A PC not used for 30 ' +
        'days frees its place; the owner of the server can get a server ' +
        'license for more PCs.';
      Log(Cmd);
      RelayStatus('Server full (free version)');
      if not FServerFull and Assigned(FOnNotice) then
        FOnNotice(Self, Cmd);
      FServerFull := True;
    end
    else if (Length(Parts) >= 3) and (Parts[1] = 'PIN') then
    begin
      if Parts[2] = 'NOT_READY' then
        Exit;  // sent before the relay knew us; the next ID message retries
      FPinID := '';
      FPinSecret := '';
      FIDPinned := False;
      if Parts[2] = 'TAKEN' then
        Cmd := 'That ID is kept by another PC; this PC keeps its own ID instead.'
      else
        Cmd := 'The server did not accept the request to keep this ID.';
      Log(Cmd + ' (' + AText + ')');
      if Assigned(FOnPin) then
        FOnPin(Self, False, Cmd);
    end
    else if (Length(Parts) >= 2) and (Parts[1] = 'LICENSE') then
    begin
      // ERR LICENSE <reason> : a bad paid key. Fall back to the free license so
      // the user can still give help, and report why the paid key was refused.
      FLicensed := False;
      FLicenseKey := ReachFreeLicenseKey;
      SendLicense;
      LicenseResult(False, Trim(Copy(AText, Length('ERR LICENSE') + 1, MaxInt)));
    end
    else if AText = 'ERR LICENSE_RATE' then
    begin
      FLicensed := False;
      LicenseResult(False, 'Too many license attempts. Wait a minute and try again.');
    end
    else if AText = 'ERR LICENSE_REQUIRED' then
    begin
      FLicensed := False;
      SendLicense;  // present the license again, then the user can retry
      Fail('The server did not have our license yet. Try connecting again.');
    end
    else
      Log('Server error: ' + AText);
  end;
end;

procedure TReachClient.TestRelay;
begin
  if FTestToken <> '' then
    Exit;  // a test is already running
  FTestToken := BytesToHex(RandomBytes(4));
  FTestStart := Ticks;
  if FRelayBlocked then
    FinishTest(False, 'Server key does not match Reach.ini')
  else if FRelay <> nil then
    SendRelay('PING ' + FTestToken)
  else
  begin
    // Handshake now; the PING follows as soon as it completes
    FLastHandshake := 0;
    FLastResolve := 0;
    Tick(nil);
  end;
end;

procedure TReachClient.FinishTest(AOK: Boolean; const AInfo: string);
var
  Ms: Integer;
begin
  if FTestToken = '' then
    Exit;
  FTestToken := '';
  Ms := Integer(Ticks - FTestStart);
  if Assigned(FOnRelayTest) then
    FOnRelayTest(Self, AOK, Ms, AInfo);
end;

{ Partner link }

procedure TReachClient.ConnectTo(const AID: string);
begin
  if FState in [rsPunching, rsConnected] then
    Exit;
  if FRelay = nil then
  begin
    Fail('Not connected to the server yet.');
    Exit;
  end;
  FInitiator := True;
  Log('Asking server for ' + FormatReachID(AID));
  SendRelay(Format('CONNECT %s %s %d %s', [AID, FLocalIP, LocalPort,
    BytesToHex(FPeerKey.PublicKey)]));
end;

procedure TReachClient.HandlePeer(const AParts: TArray<string>);
// PEER <publicip> <publicport> <localip> <localport> <partnerkey> <partnerid> [<helper>]
var
  Pub, Loc: TReachAddr;
  PartnerKey, Secret, SendKey, RecvKey: TBytes;
  SendLabel, RecvLabel: Cardinal;
begin
  if Length(AParts) < 7 then
    Exit;
  // Still "in a session" with a partner that has gone quiet (it vanished
  // without a BYE): that one is over, the new one may come in
  if (FState = rsConnected) and (Ticks - FLastPeerRx > PeerTakeoverMs) then
  begin
    FPunchTimer.Enabled := False;
    FPingTimer.Enabled := False;
    FreeAndNil(FPeerChannel);
    FCheckNumber := '';
    FInitiator := False;
    FState := rsRegistered;
    SendRelay('SESSION END');
    Log('The previous partner stopped answering; it makes way for the new one');
    // (no new partner key here: the relay just handed out the current one)
    if Assigned(FOnDisconnected) then
      FOnDisconnected(Self);
  end;
  if FState in [rsPunching, rsConnected] then
    Exit;
  FPartnerName := '';
  if (Length(AParts) >= 8) and (AParts[7] <> '-') then
    FPartnerName := AParts[7];
  PartnerKey := HexToBytes(AParts[5]);
  try
    Secret := FPeerKey.SharedSecret(PartnerKey);
  except
    on E: EReachCrypto do
    begin
      Fail('The partner sent an invalid key: ' + E.Message);
      Exit;
    end;
  end;
  DerivePeerKeys(Secret, FPeerKey.PublicKey, PartnerKey, SendKey, RecvKey,
    SendLabel, RecvLabel);
  FreeAndNil(FPeerChannel);
  FPeerChannel := TSecureChannel.Create(PKT_PEER_DATA, SendKey, RecvKey,
    SendLabel, RecvLabel);
  FCheckNumber := ReachCrypto.CheckNumber(FPeerKey.PublicKey, PartnerKey);
  FPartnerID := AParts[6];

  Pub.IP := AParts[1];
  Pub.Port := StrToIntDef(AParts[2], 0);
  Loc.IP := AParts[3];
  Loc.Port := StrToIntDef(AParts[4], 0);
  FCandidates := [Pub];
  if (Loc.IP <> Pub.IP) or (Loc.Port <> Pub.Port) then
    FCandidates := FCandidates + [Loc];
  // Relay 1.4 adds whether it can pass packets on when no direct path works:
  // U = the partner is on UDP, T = on the TCP fallback (so no direct path)
  FPartnerRelay := '-';
  if (Length(AParts) >= 9) and (Length(AParts[8]) = 1) and
     CharInSet(AParts[8][1], ['U', 'T']) then
    FPartnerRelay := AParts[8][1];
  FPeerViaRelay := False;
  FRelaySpeedKbit := 0;  // RELAYSPEED follows PEER when it applies
  // 2026-12-18, PEER field 10: the partner's NAT and a port open on its router
  FPartnerIP := Pub.IP;
  FPartnerPort := Pub.Port;
  FPartnerNat := '-';
  FPartnerStep := 0;
  FPartnerBase := 0;
  FPartnerOpen := '';
  FPredict := False;
  FPredictK := 0;
  FWasRelay := False;
  FUpNonce := '';
  FUpCand.IP := '';
  if Length(AParts) >= 10 then
    ParsePartnerExtra(AParts[9]);
  FRelayPunch := (FPartnerRelay <> '-') and ((FPartnerRelay = 'T') or (FTcp <> nil));
  if FRelayPunch then
  begin
    FCandidates := nil;  // one of us is on TCP: only the relay can carry it
    Log(Format('Partner %s; one of us is on the TCP fallback, so the session ' +
      'goes through the server', [FormatReachID(FPartnerID)]));
  end
  else
    Log(Format('Partner %s is at %s:%d (LAN %s:%d), punching...',
      [FormatReachID(FPartnerID), Pub.IP, Pub.Port, Loc.IP, Loc.Port]));
  if not FRelayPunch then
  begin
    // A port the partner opened on its router (UPnP / NAT-PMP): try it too
    if FPartnerOpen <> '' then
    begin
      Loc.IP := Copy(FPartnerOpen, 1, Pos(':', FPartnerOpen) - 1);
      Loc.Port := StrToIntDef(Copy(FPartnerOpen, Pos(':', FPartnerOpen) + 1, 6), 0);
      if (Loc.Port > 0) and ((Loc.IP <> Pub.IP) or (Loc.Port <> Pub.Port)) then
        FCandidates := FCandidates + [Loc];
    end;
    // The partner's NAT gives every destination a new port: guess the one it
    // uses for us (not when ours does the same: then only the relay helps)
    FPredict := CharInSet(FPartnerNat, ['S', 'R']) and
      not ((FNatInfo <> '') and CharInSet(FNatInfo[1], ['S', 'R']));
    if FPartnerNat <> '-' then
      Log(Format('Partner NAT: %s%s%s', [IfThen(FPartnerNat = 'E', 'easy',
        IfThen(FPartnerNat = 'R', 'symmetric, random ports',
        'symmetric, steps of ' + IntToStr(FPartnerStep))),
        IfThen(FPartnerOpen <> '', ', open port ' + FPartnerOpen, ''),
        IfThen(FPredict, '; guessing its ports', '')]));
  end;
  FLimitEnd := 0;  // a new partner: its own LIMIT follows PEER
  FState := rsPunching;
  FPunchTries := 0;
  FPunchStart := Ticks;
  PunchTimer(nil);
  FPunchTimer.Enabled := True;
end;

procedure TReachClient.PunchTimer(Sender: TObject);
var
  Addr: TReachAddr;
begin
  // In a session through the relay: look for a direct path now and then
  if FState = rsConnected then
  begin
    UpgradeTick;
    Exit;
  end;
  Inc(FPunchTries);
  if FPunchTries > PunchMaxTries then
  begin
    GLastLinkInfo := FormatDateTime('yyyy-mm-dd hh:nn', Now) + ': with ' +
      FormatReachID(FPartnerID) + ' FAILED after 10 s (tried ' + IntToStr(Length(FCandidates)) +
      ' direct address(es)' + IfThen(FRelayPunch, ' and the server', '') +
      '; server offers relaying: ' + IfThen(FPartnerRelay = '-', 'no (older server)',
      'yes, other PC on ' + IfThen(FPartnerRelay = 'T', 'TCP', 'UDP')) + ')';
    // Relay 1.5 statistics: how links go (an older relay answers ERR BAD_REQUEST)
    SendRelay(Format('LINK %s F %d', [FPartnerID, Ticks - FPunchStart]));
    if FPartnerRelay = '-' then
      Fail('Could not reach the other PC directly. One of the networks blocks it.')
    else
      Fail('Could not reach the other PC, directly or through the server. ' +
        'Help > Test the connection shows where it stops.');
    Exit;
  end;
  for Addr in FCandidates do
    SendPeerTo(Addr.IP, Addr.Port, 'PUNCH ' + FMyID);
  // A symmetric partner: also the ports it probably uses for us
  if FPredict then
    PredictBatch(PredictPerTick, 'PUNCH ' + FMyID);
  // No direct answer after a few seconds (symmetric NAT, phone hotspots,
  // company networks): try through the server as well; the first path that
  // answers is used, so a direct one still wins when it comes through first
  if (FPartnerRelay <> '-') and (FPunchTries >= RelayPunchAfter) then
    FRelayPunch := True;
  if FRelayPunch then
    SendPeerTo('', 0, 'PUNCH ' + FMyID);
end;

{ TPortMapState }

constructor TPortMapState.Create;
begin
  inherited Create;
  Lock := TCriticalSection.Create;
  Wake := TEvent.Create(nil, False, False, '');
end;

destructor TPortMapState.Destroy;
begin
  Wake.Free;
  Lock.Free;
  inherited;
end;

{ TPortMapper }

type
  TMibIpForwardRow = record
    dwForwardDest, dwForwardMask, dwForwardPolicy, dwForwardNextHop,
    dwForwardIfIndex, dwForwardType, dwForwardProto, dwForwardAge,
    dwForwardNextHopAS, dwForwardMetric1, dwForwardMetric2, dwForwardMetric3,
    dwForwardMetric4, dwForwardMetric5: DWORD;
  end;

function GetBestRoute(dwDestAddr, dwSourceAddr: DWORD;
  var pBestRoute: TMibIpForwardRow): DWORD; stdcall; external 'iphlpapi.dll';

function IsPrivateIP(const AIP: string): Boolean;
var
  P: TArray<string>;
  A, B: Integer;
begin
  P := AIP.Split(['.']);
  Result := True;
  if Length(P) <> 4 then
    Exit;
  A := StrToIntDef(P[0], -1);
  B := StrToIntDef(P[1], -1);
  Result := (A <= 0) or (A = 10) or (A = 127) or ((A = 172) and (B >= 16) and (B <= 31)) or
    ((A = 192) and (B = 168)) or ((A = 169) and (B = 254)) or
    ((A = 100) and (B >= 64) and (B <= 127)) or (A >= 224);
end;

/// The text between <ATag> and </ATag> after position AFrom ('' = none).
function XmlValue(const AXml, ATag: string; AFrom: Integer = 1): string;
var
  I, J: Integer;
begin
  Result := '';
  I := PosEx('<' + ATag + '>', AXml, AFrom);
  if I = 0 then
    Exit;
  Inc(I, Length(ATag) + 2);
  J := PosEx('</' + ATag + '>', AXml, I);
  if J > I then
    Result := Trim(Copy(AXml, I, J - I));
end;

constructor TPortMapper.Create(const ARef: IInterface; const ALocalIP: string;
  APort: Word);
begin
  // Not suspended: AfterConstruction starts the thread once this constructor
  // has set the fields (Start in here as well raised "Cannot call Start")
  inherited Create(False);
  FreeOnTerminate := True;
  FRef := ARef;
  FState := TPortMapState(ARef as TObject);
  FLocalIP := ALocalIP;
  FPort := APort;
end;

procedure TPortMapper.Note(const AText: string);
begin
  FState.Lock.Enter;
  try
    if FState.Note = '' then
      FState.Note := AText
    else
      FState.Note := FState.Note + '; ' + AText;
  finally
    FState.Lock.Leave;
  end;
end;

function TPortMapper.Soap(const AAction, AArgs: string; out AResponse: string): Boolean;
var
  Http: TIdHTTP;
  Body: TStringStream;
begin
  Result := False;
  AResponse := '';
  Http := TIdHTTP.Create(nil);
  Body := TStringStream.Create('<?xml version="1.0"?>' +
    '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" ' +
    's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>' +
    '<u:' + AAction + ' xmlns:u="' + FService + '">' + AArgs + '</u:' + AAction +
    '></s:Body></s:Envelope>', TEncoding.UTF8);
  try
    Http.ConnectTimeout := 3000;
    Http.ReadTimeout := 5000;
    Http.Request.ContentType := 'text/xml';
    Http.Request.CharSet := 'utf-8';
    Http.Request.CustomHeaders.AddValue('SOAPAction', '"' + FService + '#' + AAction + '"');
    try
      AResponse := Http.Post(FControlUrl, Body);
      Result := True;
    except
      on E: EIdHTTPProtocolException do
        AResponse := E.ErrorMessage;  // the router's UPnP error (e.g. 718, 725)
      on E: Exception do
        AResponse := E.Message;
    end;
  finally
    Body.Free;
    Http.Free;
  end;
end;

function TPortMapper.UpnpDiscover: Boolean;
const
  Targets: array[0..2] of string = ('WANIPConnection:2', 'WANIPConnection:1',
    'WANPPPConnection:1');
var
  Udp: TIdUDPClient;
  Http: TIdHTTP;
  Buf: TIdBytes;
  N, I, J: Integer;
  PeerIP, Text, Line, Loc, Xml, Base, Ctrl, Svc: string;
  PeerPort: Word;
  Locations: TStringList;
  Deadline: UInt64;
begin
  Result := False;
  Locations := TStringList.Create;
  Udp := TIdUDPClient.Create(nil);
  try
    Locations.Duplicates := dupIgnore;
    Locations.Sorted := True;
    // SSDP: ask every Internet gateway on this network where it describes itself
    try
      Udp.IPVersion := Id_IPv4;
      Udp.BoundIP := FLocalIP;
      Text := 'M-SEARCH * HTTP/1.1'#13#10'HOST: 239.255.255.250:1900'#13#10 +
        'MAN: "ssdp:discover"'#13#10'MX: 2'#13#10 +
        'ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1'#13#10#13#10;
      Udp.SendBuffer('239.255.255.250', 1900, TIdBytes(TEncoding.ASCII.GetBytes(Text)));
      Deadline := TThread.GetTickCount64 + 3000;
      while (TThread.GetTickCount64 < Deadline) and not FState.Stop do
      begin
        SetLength(Buf, 2048);
        N := Udp.ReceiveBuffer(Buf, PeerIP, PeerPort, 500);
        if N <= 0 then
          Continue;
        Text := TEncoding.ASCII.GetString(TBytes(Buf), 0, N);
        for Line in Text.Split([#10]) do
          if StartsText('LOCATION:', Trim(Line)) then
            Locations.Add(Trim(Copy(Trim(Line), 10, MaxInt)));
      end;
    except
      on E: Exception do
      begin
        Note('UPnP search failed: ' + E.Message);
        Exit;
      end;
    end;
    // The first description with a WAN connection service
    for Loc in Locations do
    begin
      Http := TIdHTTP.Create(nil);
      try
        Http.ConnectTimeout := 3000;
        Http.ReadTimeout := 5000;
        try
          Xml := Http.Get(Loc);
        except
          Continue;
        end;
      finally
        Http.Free;
      end;
      for Svc in Targets do
      begin
        I := Pos('urn:schemas-upnp-org:service:' + Svc, Xml);
        if I = 0 then
          Continue;
        Ctrl := XmlValue(Xml, 'controlURL', I);
        if Ctrl = '' then
          Continue;
        if not StartsText('http', Ctrl) then
        begin
          Base := XmlValue(Xml, 'URLBase');
          if Base = '' then
          begin
            // scheme://host:port of the description's own address
            J := PosEx('/', Loc, Pos('//', Loc) + 2);
            if J = 0 then
              Base := Loc
            else
              Base := Copy(Loc, 1, J - 1);
          end;
          if (Base <> '') and (Base[Length(Base)] = '/') then
            Delete(Base, Length(Base), 1);
          if (Ctrl <> '') and (Ctrl[1] <> '/') then
            Ctrl := '/' + Ctrl;
          Ctrl := Base + Ctrl;
        end;
        FControlUrl := Ctrl;
        FService := 'urn:schemas-upnp-org:service:' + Svc;
        Exit(True);
      end;
    end;
  finally
    Udp.Free;
    Locations.Free;
  end;
end;

function TPortMapper.UpnpMap: Boolean;
var
  Resp, ExtIP: string;
  Ext: Word;
  Try_, Lease: Integer;
begin
  Result := False;
  if FControlUrl = '' then
    Exit;
  if FExtPort <> 0 then
    Ext := FExtPort
  else
    Ext := FPort;
  Lease := MapLeaseSec;
  for Try_ := 1 to 4 do
  begin
    if Soap('AddPortMapping', Format('<NewRemoteHost></NewRemoteHost>' +
      '<NewExternalPort>%d</NewExternalPort><NewProtocol>UDP</NewProtocol>' +
      '<NewInternalPort>%d</NewInternalPort><NewInternalClient>%s</NewInternalClient>' +
      '<NewEnabled>1</NewEnabled><NewPortMappingDescription>Reach Out</NewPortMappingDescription>' +
      '<NewLeaseDuration>%d</NewLeaseDuration>', [Ext, FPort, FLocalIP, Lease]), Resp) then
    begin
      Result := True;
      Break;
    end;
    if ContainsText(Resp, '725') then
      Lease := 0  // OnlyPermanentLeasesSupported
    else if ContainsText(Resp, '718') or ContainsText(Resp, 'Conflict') then
      Ext := 20000 + Random(40000)  // the port is taken: another one
    else
    begin
      Note('UPnP refused the port (' + Trim(Copy(Resp, 1, 80)) + '). On a FRITZ!Box: ' +
        'allow "changes to security settings via UPnP" for this PC');
      Exit;
    end;
  end;
  if not Result then
    Exit;
  FExtPort := Ext;
  ExtIP := '';
  if Soap('GetExternalIPAddress', '', Resp) then
    ExtIP := XmlValue(Resp, 'NewExternalIPAddress');
  if (ExtIP = '') or IsPrivateIP(ExtIP) then
  begin
    // Another router (or the provider) sits in front: the port is open only
    // up to there, which does not help a PC outside
    Note(Format('UPnP opened UDP %d, but the router''s own address is %s (a second ' +
      'router or the provider in front), so it does not help', [Ext,
      IfThen(ExtIP = '', 'unknown', ExtIP)]));
    UpnpUnmap;
    Exit(False);
  end;
  FState.Lock.Enter;
  try
    if FState.ExtAddr <> Format('%s:%d', [ExtIP, Ext]) then
      FState.Note := Format('UPnP opened UDP port %d for Reach Out (%s:%d)',
        [Ext, ExtIP, Ext]);
    FState.ExtAddr := Format('%s:%d', [ExtIP, Ext]);
  finally
    FState.Lock.Leave;
  end;
end;

procedure TPortMapper.UpnpUnmap;
var
  Resp: string;
begin
  if (FControlUrl = '') or (FExtPort = 0) then
    Exit;
  Soap('DeletePortMapping', Format('<NewRemoteHost></NewRemoteHost>' +
    '<NewExternalPort>%d</NewExternalPort><NewProtocol>UDP</NewProtocol>', [FExtPort]),
    Resp);
end;

function TPortMapper.PmpMap(ALifetime: Cardinal): Boolean;
var
  Route: TMibIpForwardRow;
  Udp: TIdUDPClient;
  Req, Resp: TIdBytes;
  N: Integer;
  PeerIP, ExtIP: string;
  PeerPort, Ext: Word;
begin
  Result := False;
  if FGateway = '' then
  begin
    FillChar(Route, SizeOf(Route), 0);
    if GetBestRoute($08080808, 0, Route) <> 0 then
      Exit;
    FGateway := Format('%d.%d.%d.%d', [Route.dwForwardNextHop and $FF,
      (Route.dwForwardNextHop shr 8) and $FF, (Route.dwForwardNextHop shr 16) and $FF,
      Route.dwForwardNextHop shr 24]);
    if (FGateway = '0.0.0.0') or not IsPrivateIP(FGateway) then
    begin
      FGateway := '';
      Exit;
    end;
  end;
  Udp := TIdUDPClient.Create(nil);
  try
    try
      Udp.IPVersion := Id_IPv4;
      Udp.BoundIP := FLocalIP;
      // The router's public address: [version 0][op 0]
      ExtIP := '';
      if ALifetime > 0 then
      begin
        SetLength(Req, 2);
        Req[0] := 0;
        Req[1] := 0;
        Udp.SendBuffer(FGateway, 5351, Req);
        SetLength(Resp, 64);
        N := Udp.ReceiveBuffer(Resp, PeerIP, PeerPort, 1500);
        if (N < 12) or (Resp[1] <> 128) or (Resp[2] <> 0) or (Resp[3] <> 0) then
          Exit;  // no NAT-PMP here
        ExtIP := Format('%d.%d.%d.%d', [Resp[8], Resp[9], Resp[10], Resp[11]]);
        if IsPrivateIP(ExtIP) then
        begin
          Note('NAT-PMP works, but the router''s own address ' + ExtIP +
            ' is private (a second router or the provider in front)');
          Exit;
        end;
      end;
      // Map UDP: [0][1][0 0][internal port][suggested external port][lifetime]
      SetLength(Req, 12);
      Req[0] := 0;
      Req[1] := 1;
      Req[2] := 0;
      Req[3] := 0;
      Req[4] := Hi(FPort);
      Req[5] := Lo(FPort);
      Ext := FPort;
      if FExtPort <> 0 then
        Ext := FExtPort;
      Req[6] := Hi(Ext);
      Req[7] := Lo(Ext);
      Req[8] := (ALifetime shr 24) and $FF;
      Req[9] := (ALifetime shr 16) and $FF;
      Req[10] := (ALifetime shr 8) and $FF;
      Req[11] := ALifetime and $FF;
      Udp.SendBuffer(FGateway, 5351, Req);
      if ALifetime = 0 then
        Exit(True);  // removed; no need to wait
      SetLength(Resp, 64);
      N := Udp.ReceiveBuffer(Resp, PeerIP, PeerPort, 1500);
      if (N < 16) or (Resp[1] <> 129) or (Resp[2] <> 0) or (Resp[3] <> 0) then
        Exit;
      Ext := (Resp[10] shl 8) or Resp[11];
      FExtPort := Ext;
      FState.Lock.Enter;
      try
        if FState.ExtAddr <> Format('%s:%d', [ExtIP, Ext]) then
          FState.Note := Format('NAT-PMP opened UDP port %d for Reach Out (%s:%d)',
            [Ext, ExtIP, Ext]);
        FState.ExtAddr := Format('%s:%d', [ExtIP, Ext]);
      finally
        FState.Lock.Leave;
      end;
      Result := True;
    except
      Result := False;
    end;
  finally
    Udp.Free;
  end;
end;

procedure TPortMapper.Execute;
var
  Method: Integer;  // 0 none, 1 UPnP, 2 NAT-PMP
  WaitMs: Cardinal;
  Told: Boolean;
begin
  NameThreadForDebugging('Reach port mapper');
  Method := 0;
  Told := False;
  try
    while not FState.Stop do
    begin
      if (Method in [0, 1]) and ((FControlUrl <> '') or UpnpDiscover) and UpnpMap then
        Method := 1
      else if (Method in [0, 2]) and PmpMap(MapLeaseSec) then
        Method := 2
      else
      begin
        if (Method = 0) and not Told then
          Note('no port opened with UPnP or NAT-PMP (not offered, switched off ' +
            'or refused); direct links then depend on the NAT alone');
        Told := True;
        Method := 0;
        FControlUrl := '';
        FState.Lock.Enter;
        try
          FState.ExtAddr := '';
        finally
          FState.Lock.Leave;
        end;
      end;
      // Renew at half the lease; nothing found: look again in 10 minutes
      if Method = 0 then
        WaitMs := 10 * 60 * 1000
      else
        WaitMs := MapLeaseSec * 1000 div 2;
      FState.Wake.WaitFor(WaitMs);
    end;
    // Going away: close the port again
    if Method = 1 then
      UpnpUnmap
    else if Method = 2 then
      PmpMap(0);
  except
    // never take Reach Out down for this
  end;
end;

procedure TReachClient.StunTick;
var
  Ref: IInterface;
  Lookup: TStunLookup;
  Req: TBytes;
  Addr: string;
  I: Integer;
begin
  // Only on UDP: over the TCP fallback the partner goes through the relay anyway
  if (FTcp <> nil) or (Ticks < FStunNext) then
    Exit;
  if FStunLookup = nil then
  begin
    // Look the servers up on a thread; the next ticks send the requests
    Lookup := TStunLookup.Create;
    Ref := Lookup;
    FStunRef := Ref;
    FStunLookup := Lookup;
    TThread.CreateAnonymousThread(
      procedure
      var
        Keep: IInterface;
        L: TStunLookup;
        Found: TArray<string>;
        S, Host, IP: string;
      begin
        Keep := Ref;  // alive while this thread runs, even if the client is gone
        L := TStunLookup(Keep as TObject);
        for S in StunServerList do
        begin
          Host := Copy(S, 1, Pos(':', S) - 1);
          try
            IP := GStack.ResolveHost(Host, Id_IPv4);
            if IP <> '' then
              Found := Found + [IP + Copy(S, Pos(':', S), 10)];
          except
            // that server cannot be found; the other may
          end;
        end;
        L.Addrs := Found;
        MemoryBarrier;
        L.Done := True;
      end).Start;
    FStunNext := Ticks + 2000;  // check again in a moment
    Exit;
  end;
  Lookup := TStunLookup(FStunLookup);
  if not Lookup.Done then
  begin
    FStunNext := Ticks + 1000;
    Exit;
  end;
  if Length(Lookup.Addrs) = 0 then
  begin
    // No DNS for them (offline?): look them up again later
    FStunLookup := nil;
    FStunRef := nil;
    FStunNext := Ticks + StunRetryMs;
    Exit;
  end;
  // Binding request, no attributes, a fresh transaction ID; from the same
  // socket as everything else, so the address is the one partners see
  FStunTid := RandomBytes(12);
  SetLength(Req, 20);
  FillChar(Req[0], 20, 0);
  Req[1] := $01;
  Req[4] := $21; Req[5] := $12; Req[6] := $A4; Req[7] := $42;  // magic cookie
  Move(FStunTid[0], Req[8], 12);
  // One round: what each server answers tells the NAT type (HandleStun)
  SetLength(FStunRoundIPs, Length(Lookup.Addrs));
  FStunSeen[0] := '';
  FStunSeen[1] := '';
  for I := 0 to High(Lookup.Addrs) do
  begin
    Addr := Lookup.Addrs[I];
    FStunRoundIPs[I] := Copy(Addr, 1, Pos(':', Addr) - 1);
    try
      SendRaw(FStunRoundIPs[I], StrToIntDef(Copy(Addr, Pos(':', Addr) + 1, 6), 3478),
        Req);
    except
      // best effort
    end;
  end;
  if FPublicAddr = '' then
    FStunNext := Ticks + StunRetryMs
  else
    FStunNext := Ticks + StunRefreshMs;
  // Look the names up again now and then (their addresses can change)
  if FPublicAddr <> '' then
  begin
    FStunLookup := nil;
    FStunRef := nil;
  end;
end;

function TReachClient.HandleStun(const AData: TBytes; const AIP: string): Boolean;
var
  N, P, AttrType, AttrLen, I, Idx, P0, P1, Step: Integer;
  MPort: Word;
  A: array[0..3] of Byte;
  Xor_, Changed: Boolean;
  Addr, Nat: string;

  function IPOf(const S: string): string;
  begin
    Result := Copy(S, 1, Pos(':', S) - 1);
  end;

  function PortOf(const S: string): Integer;
  begin
    Result := StrToIntDef(Copy(S, Pos(':', S) + 1, 6), 0);
  end;

begin
  // A Binding Success Response with our transaction ID
  N := Length(AData);
  Result := (N >= 20) and (AData[0] = $01) and (AData[1] = $01) and
    (AData[4] = $21) and (AData[5] = $12) and (AData[6] = $A4) and (AData[7] = $42) and
    (Length(FStunTid) = 12) and CompareMem(@AData[8], @FStunTid[0], 12);
  if not Result then
    Exit;
  Addr := '';
  P := 20;
  while P + 4 <= N do
  begin
    AttrType := (AData[P] shl 8) or AData[P + 1];
    AttrLen := (AData[P + 2] shl 8) or AData[P + 3];
    if P + 4 + AttrLen > N then
      Break;
    Xor_ := AttrType = $0020;
    if ((AttrType = $0001) or Xor_) and (AttrLen >= 8) and (AData[P + 5] = $01) then
    begin
      MPort := (AData[P + 6] shl 8) or AData[P + 7];
      for I := 0 to 3 do
        A[I] := AData[P + 8 + I];
      if Xor_ then
      begin
        MPort := MPort xor $2112;
        A[0] := A[0] xor $21;
        A[1] := A[1] xor $12;
        A[2] := A[2] xor $A4;
        A[3] := A[3] xor $42;
      end;
      Addr := Format('%d.%d.%d.%d:%d', [A[0], A[1], A[2], A[3], MPort]);
      if Xor_ then
        Break;  // the XOR one is preferred
    end;
    Inc(P, 4 + ((AttrLen + 3) and not 3));
  end;
  if Addr = '' then
    Exit;
  Idx := 0;
  for I := 0 to Min(High(FStunRoundIPs), 1) do
    if FStunRoundIPs[I] = AIP then
      Idx := I;
  FStunSeen[Idx] := Addr;
  Changed := False;
  // The address: a new public IP, or (easy NAT) a new port
  if (FPublicAddr = '') or (IPOf(Addr) <> IPOf(FPublicAddr)) or
     ((FNatInfo = 'E') and (Addr <> FPublicAddr)) then
  begin
    FPublicAddr := Addr;
    FStunNext := Ticks + StunRefreshMs;
    Log('Public address of this PC (STUN): ' + Addr);
    Changed := True;
  end;
  // Both servers answered: the same port for both = an easy NAT; ports that
  // go up (or down) by a small step = a symmetric NAT whose next ports can be
  // guessed; anything else = random ports
  if (FStunSeen[0] <> '') and (FStunSeen[1] <> '') then
  begin
    P0 := PortOf(FStunSeen[0]);
    P1 := PortOf(FStunSeen[1]);
    Step := P1 - P0;
    if FStunSeen[0] = FStunSeen[1] then
      Nat := 'E'
    else if (IPOf(FStunSeen[0]) = IPOf(FStunSeen[1])) and (Step <> 0) and
      (Abs(Step) <= 50) then
      Nat := Format('S%d:%d', [Step, P1])
    else
      Nat := 'R';
    if Nat <> FNatInfo then
    begin
      // A symmetric NAT's port moves every round: only log a new kind
      if (FNatInfo = '') or (FNatInfo[1] <> Nat[1]) then
        Log('NAT of this network (STUN): ' + IfThen(Nat = 'E', 'easy',
          IfThen(Nat = 'R', 'symmetric, random ports',
          'symmetric, ports in steps of ' + IntToStr(Step))));
      FNatInfo := Nat;
      Changed := True;
    end;
  end;
  // Tell the relay now, not at the next HELLO
  if Changed and (FRelay <> nil) then
    SendHello;
end;

function TReachClient.HelloExtra: string;
begin
  Result := '';
  if FNatInfo <> '' then
    Result := 'nat=' + FNatInfo;
  if FOpenAddr <> '' then
    Result := Result + IfThen(Result <> '', ';', '') + 'open=' + FOpenAddr;
  if Result = '' then
    Result := '-';
end;

procedure TReachClient.MapTick;
var
  S: TPortMapState;
  Ext, Note: string;
begin
  if FMapState = nil then
  begin
    if not GPortMapping or (FLocalIP = '') or (FLocalIP = '127.0.0.1') or
       (LocalPort = 0) then
      Exit;
    S := TPortMapState.Create;
    FMapRef := S;
    FMapState := S;  // stays set: a failed start is not retried every tick
    try
      TPortMapper.Create(FMapRef, FLocalIP, LocalPort);
    except
      on E: Exception do
        Log('Router: could not start the port mapper: ' + E.Message);
    end;
    Exit;
  end;
  S := TPortMapState(FMapState);
  S.Lock.Enter;
  try
    Ext := S.ExtAddr;
    Note := S.Note;
    S.Note := '';
  finally
    S.Lock.Leave;
  end;
  if Note <> '' then
    Log('Router: ' + Note);
  if Ext <> FOpenAddr then
  begin
    FOpenAddr := Ext;
    if FRelay <> nil then
      SendHello;
  end;
end;

procedure TReachClient.ParsePartnerExtra(const AText: string);
var
  Item, Key, Value: string;
  I: Integer;
begin
  // "nat=S1:40123;open=1.2.3.4:5000" (PEER field 10); '-' = nothing
  for Item in AText.Split([';']) do
  begin
    I := Pos('=', Item);
    if I < 2 then
      Continue;
    Key := Copy(Item, 1, I - 1);
    Value := Copy(Item, I + 1, MaxInt);
    if (Key = 'nat') and (Value <> '') and CharInSet(Value[1], ['E', 'S', 'R']) then
    begin
      FPartnerNat := Value[1];
      if (Value[1] = 'S') and (Pos(':', Value) > 2) then
      begin
        FPartnerStep := StrToIntDef(Copy(Value, 2, Pos(':', Value) - 2), 0);
        FPartnerBase := StrToIntDef(Copy(Value, Pos(':', Value) + 1, 6), 0);
        if (FPartnerStep = 0) or (Abs(FPartnerStep) > 50) then
          FPartnerNat := 'R';
      end;
    end
    else if (Key = 'open') and (Pos(':', Value) > 7) then
      FPartnerOpen := Value;
  end;
end;

function TReachClient.NextPredictedPort: Integer;
var
  K: Integer;
  Base: Word;
begin
  // Symmetric NAT with a step: the ports after the last ones it gave out,
  // nearest first, after the port the relay saw and the one STUN saw in turn.
  // Random ports: random guesses (a few percent chance per burst).
  Inc(FPredictK);
  if FPartnerNat = 'R' then
    Exit(1024 + Random(65536 - 1024));
  K := (FPredictK + 1) div 2;
  if K > PredictMaxSteps then
  begin
    FPredictK := 1;
    K := 1;
  end;
  if Odd(FPredictK) or (FPartnerBase = 0) then
    Base := FPartnerPort
  else
    Base := FPartnerBase;
  Result := Base + FPartnerStep * K;
  if (Result < 1024) or (Result > 65535) then
    Result := 0;
end;

procedure TReachClient.PredictBatch(ACount: Integer; const AText: string);
var
  I, Port: Integer;
begin
  if (FPartnerIP = '') or (FPeerChannel = nil) then
    Exit;
  for I := 1 to ACount do
  begin
    Port := NextPredictedPort;
    if Port > 0 then
      SendPeerTo(FPartnerIP, Port, AText);
  end;
end;

function TReachClient.CanUpgrade: Boolean;
begin
  // Both on UDP and an address to try (on the TCP fallback only the relay can)
  Result := (FTcp = nil) and (FPartnerRelay = 'U') and (Length(FCandidates) > 0) and
    (FUpNonce <> '');
end;

procedure TReachClient.UpgradeTick;
var
  Addr: TReachAddr;
begin
  // Through the relay: keep looking for a direct path; both PCs do this, and
  // PATHPROBE / PATHOK / PATHOK2 (a challenge each way) move both over
  if not FPeerViaRelay or not CanUpgrade or (FUpTries >= UpgradeMaxTries) then
  begin
    FPunchTimer.Enabled := False;
    Exit;
  end;
  if Ticks < FUpNext then
    Exit;
  Inc(FUpTries);
  for Addr in FCandidates do
    SendPeerTo(Addr.IP, Addr.Port, 'PATHPROBE ' + FUpNonce);
  if FPredict then
    PredictBatch(PredictPerTick, 'PATHPROBE ' + FUpNonce);
  if FUpTries < 30 then
    FUpNext := Ticks + 1000
  else if FUpTries < 90 then
    FUpNext := Ticks + 5000
  else
    FUpNext := Ticks + 30000;
end;

procedure TReachClient.SwitchDirect(const AIP: string; APort: Word);
begin
  if not FPeerViaRelay or (AIP = '') then
    Exit;
  FPeer.IP := AIP;
  FPeer.Port := APort;
  FPeerViaRelay := False;
  FPunchTimer.Enabled := False;
  FLastDirectRx := Ticks;
  GLastLinkInfo := FormatDateTime('yyyy-mm-dd hh:nn', Now) + ': with ' +
    FormatReachID(FPartnerID) + ' first through the server, then directly to ' +
    PeerAddress;
  Log('The session now goes directly to ' + PeerAddress +
    ' (it went through the server)');
  if Assigned(FOnPathChanged) then
    FOnPathChanged(Self);
end;

procedure TReachClient.LockPeer(const AIP: string; APort: Word);
begin
  if FState <> rsPunching then
    Exit;
  FPunchTimer.Enabled := False;
  FPeer.IP := AIP;
  FPeer.Port := APort;
  FPeerViaRelay := AIP = '';
  FState := rsConnected;
  FLastPeerRx := Ticks;
  FPingTimer.Enabled := True;
  // Through the relay: keep trying for a direct path during the session
  FWasRelay := FPeerViaRelay;
  FLastDirectRx := Ticks;
  FUpCand.IP := '';
  if FPeerViaRelay then
  begin
    FUpNonce := BytesToHex(RandomBytes(8));
    FUpTries := 0;
    FUpNext := Ticks + 1000;
    if CanUpgrade then
      FPunchTimer.Enabled := True;
  end;
  if FPeerViaRelay then
    GLastLinkInfo := FormatDateTime('yyyy-mm-dd hh:nn', Now) + ': with ' +
      FormatReachID(FPartnerID) + ' through the server (no direct path found)'
  else
    GLastLinkInfo := FormatDateTime('yyyy-mm-dd hh:nn', Now) + ': with ' +
      FormatReachID(FPartnerID) + ' directly to ' + PeerAddress;
  if FPeerViaRelay then
    Log('Encrypted link to the other PC through the server (no direct path; ' +
      'the server passes the packets on but cannot read them, AES-256-GCM). ' +
      'Check number ' + FCheckNumber)
  else
    Log('Direct encrypted link to ' + PeerAddress + ' (AES-256-GCM). Check number ' +
      FCheckNumber);
  // Relay 1.5 statistics: direct (D), on the same LAN (L) or through the relay
  // (R), and how long it took (an older relay answers ERR BAD_REQUEST)
  if FPeerViaRelay then
    SendRelay(Format('LINK %s R %d', [FPartnerID, Ticks - FPunchStart]))
  else if (Length(FCandidates) > 1) and (AIP = FCandidates[1].IP) then
    SendRelay(Format('LINK %s L %d', [FPartnerID, Ticks - FPunchStart]))
  else
    SendRelay(Format('LINK %s D %d', [FPartnerID, Ticks - FPunchStart]));
  // Only for the relay's statistics; it never sees the session itself
  if FInitiator then
    SendRelay('SESSION START ' + FPartnerID + ' V')
  else
    SendRelay('SESSION START ' + FPartnerID + ' H');
  if Assigned(FOnConnected) then
    FOnConnected(Self);
end;

procedure TReachClient.EndSession(ANotifyPeer: Boolean);
var
  WasConnected: Boolean;
begin
  WasConnected := FState = rsConnected;
  if WasConnected and ANotifyPeer then
    SendPeerTo(FPeer.IP, FPeer.Port, 'BYE');
  FPunchTimer.Enabled := False;
  FPingTimer.Enabled := False;
  if FMyID = '0' then
    FState := rsOffline
  else
    FState := rsRegistered;
  FreeAndNil(FPeerChannel);
  FCheckNumber := '';
  FInitiator := False;
  FPeerViaRelay := False;
  FRelayPunch := False;
  FWasRelay := False;
  FUpNonce := '';
  FUpCand.IP := '';
  FPredict := False;
  FLimitEnd := 0;
  if WasConnected then
    SendRelay('SESSION END');
  NewPeerKey;  // a fresh key for every session
end;

procedure TReachClient.FreeTimeUp;
const
  Why = 'The session time is up, so the session has ended. This Reach Out ' +
    'server is the free version; a Pro server has no time limit.';
begin
  // The free session's time ran out (LIMIT END from the relay, or our own clock)
  FLimitEnd := 0;
  if FState = rsConnected then
  begin
    EndSession(True);
    Log(Why);
    if Assigned(FOnNotice) then
      FOnNotice(Self, Why);
    if Assigned(FOnDisconnected) then
      FOnDisconnected(Self);
  end
  else if FState = rsPunching then
    Fail(Why);
end;

function TReachClient.FreeSecondsLeft: Integer;
begin
  if (FLimitEnd = 0) or (FState <> rsConnected) then
    Result := -1
  else if Ticks >= FLimitEnd then
    Result := 0
  else
    Result := Integer((FLimitEnd - Ticks) div 1000);
end;

procedure TReachClient.Fail(const AReason: string);
begin
  EndSession(False);
  Log(AReason);
  if Assigned(FOnFailed) then
    FOnFailed(Self, AReason);
end;

procedure TReachClient.PingTimer(Sender: TObject);
begin
  if FState <> rsConnected then
    Exit;
  // Moved from the relay to a direct path that went quiet: back to the relay
  // (it still passes our packets on) and look for a direct path again
  if FWasRelay and not FPeerViaRelay and (Ticks - FLastDirectRx > DirectQuietMs) then
  begin
    FPeer.IP := '';
    FPeer.Port := 0;
    FPeerViaRelay := True;
    FUpCand.IP := '';
    FUpTries := 0;
    FUpNext := Ticks + 5000;
    if CanUpgrade then
      FPunchTimer.Enabled := True;
    Log('No answer on the direct path for 10 s: the session goes through the server again');
    if Assigned(FOnPathChanged) then
      FOnPathChanged(Self);
  end;
  SendPeerTo(FPeer.IP, FPeer.Port, 'PING');
end;

procedure TReachClient.SendText(const AText: string);
begin
  if FState = rsConnected then
    SendPeerTo(FPeer.IP, FPeer.Port, 'MSG ' + AText);
end;

procedure TReachClient.SendData(const AData: TIdBytes);
begin
  if (FState = rsConnected) and (FPeerChannel <> nil) and (Length(AData) > 0) then
    SendPeerPacket(FPeer.IP, FPeer.Port, FPeerChannel.Seal(TBytes(AData)));
end;

function TReachClient.SendBookCommand(const AText: string): Boolean;
begin
  Result := FRelay <> nil;
  if Result then
    SendRelay(AText);
end;

procedure TReachClient.Disconnect;
begin
  if FState <> rsConnected then
    Exit;
  EndSession(True);
  Log('Disconnected');
  if Assigned(FOnDisconnected) then
    FOnDisconnected(Self);
end;

procedure TReachClient.HandlePeerPacket(const AData: TBytes; const AIP: string;
  APort: Word);
var
  Plain: TBytes;
  Text, Cmd: string;
  Parts: TArray<string>;
  OffPath: Boolean;
  I: Integer;
begin
  if not (FState in [rsPunching, rsConnected]) or (FPeerChannel = nil) then
    Exit;
  // In a session only the partner's address counts; a session that started
  // through the relay also takes the relay's copies and direct path probes
  OffPath := (FState = rsConnected) and ((AIP <> FPeer.IP) or (APort <> FPeer.Port));
  if OffPath and not FWasRelay then
    Exit;
  // Anything that does not decrypt with this session's key is dropped
  if not FPeerChannel.Open(AData, Plain) or (Length(Plain) = 0) then
    Exit;
  if FState = rsConnected then
  begin
    FLastPeerRx := Ticks;  // the partner is alive
    if (AIP <> '') and not OffPath then
      FLastDirectRx := Ticks;
  end;

  // Binary packets (first byte >= $80) belong to the screen sharing session
  if Plain[0] >= $80 then
  begin
    // Straight from an address the partner probed us from while we still go
    // through the relay: the partner switched to the direct path, follow it
    if OffPath and (AIP <> '') then
    begin
      if FPeerViaRelay and (FUpCand.IP = AIP) and (FUpCand.Port = APort) then
        SwitchDirect(AIP, APort)
      else
        Exit;
    end;
    if (FState = rsConnected) and Assigned(FOnData) then
      FOnData(Self, TIdBytes(Plain));
    Exit;
  end;

  Text := Trim(TEncoding.UTF8.GetString(Plain));
  Parts := Text.Split([' ']);
  if Length(Parts) = 0 then
    Exit;
  Cmd := Parts[0];
  // Relay -> direct during a session (2026-12-18). Older Reach Out ignores these.
  //   PATHPROBE <ours>          sent to the partner's direct addresses
  //   PATHOK <ours> <theirs>    answer, to where the probe came from
  //   PATHOK2 <theirs>          the prober switched; the answerer switches too
  if Cmd = 'PATHPROBE' then
  begin
    if (FState = rsConnected) and FWasRelay and (AIP <> '') and (Length(Parts) >= 2) then
    begin
      SendPeerTo(AIP, APort, 'PATHOK ' + Parts[1] + ' ' +
        IfThen(FUpNonce = '', '-', FUpNonce));
      FUpCand.IP := AIP;
      FUpCand.Port := APort;
    end;
    Exit;
  end;
  if Cmd = 'PATHOK' then
  begin
    if (FState = rsConnected) and FPeerViaRelay and (AIP <> '') and
       (Length(Parts) >= 3) and (FUpNonce <> '') and (Parts[1] = FUpNonce) then
    begin
      SwitchDirect(AIP, APort);
      if Parts[2] <> '-' then
        for I := 1 to 3 do
          SendPeerTo(AIP, APort, 'PATHOK2 ' + Parts[2]);
    end;
    Exit;
  end;
  if Cmd = 'PATHOK2' then
  begin
    if (FState = rsConnected) and FPeerViaRelay and (AIP <> '') and
       (Length(Parts) >= 2) and (FUpNonce <> '') and (Parts[1] = FUpNonce) then
      SwitchDirect(AIP, APort);
    Exit;
  end;
  // Anything else from another direct address (a late punch) is not for us
  if OffPath and (AIP <> '') then
    Exit;
  if Cmd = 'PUNCH' then
  begin
    SendPeerTo(AIP, APort, 'PUNCHACK');
    LockPeer(AIP, APort);
  end
  else if Cmd = 'PUNCHACK' then
    LockPeer(AIP, APort)
  else if FState <> rsConnected then
    Exit
  else if Cmd = 'MSG' then
  begin
    if Assigned(FOnMessage) then
      FOnMessage(Self, Copy(Text, 5, MaxInt));
  end
  else if Cmd = 'BYE' then
  begin
    // The partner ended a free session because its time was up: say so here too
    if (FLimitEnd <> 0) and (Ticks + 5000 >= FLimitEnd) then
    begin
      FreeTimeUp;
      Exit;
    end;
    EndSession(False);
    Log('Partner disconnected');
    if Assigned(FOnDisconnected) then
      FOnDisconnected(Self);
  end;
  // PING needs no answer; receiving it is enough to keep the path open
end;

procedure TReachClient.UDPRead(AThread: TIdUDPListenerThread;
  const AData: TIdBytes; ABinding: TIdSocketHandle);
var
  Pkt: TRxPacket;
begin
  // Runs on the socket thread. Only copy the packet into the queue and return at
  // once, so the socket keeps draining no matter what the window is doing. The
  // actual work happens in DrainRx on the main thread.
  if Length(AData) = 0 then
    Exit;
  Pkt.Data := Copy(TBytes(AData), 0, Length(AData));
  Pkt.IP := ABinding.PeerIP;
  Pkt.Port := ABinding.PeerPort;
  FRxLock.Enter;
  try
    FRxQueue.Add(Pkt);
  finally
    FRxLock.Leave;
  end;
end;

procedure TReachClient.DrainRx(Sender: TObject);
var
  Batch: TArray<TRxPacket>;
  Pkt: TRxPacket;
begin
  // Main thread: take everything the socket thread has queued and handle it.
  FRxLock.Enter;
  try
    if FRxQueue.Count = 0 then
      Exit;
    Batch := FRxQueue.ToArray;
    FRxQueue.Clear;
  finally
    FRxLock.Leave;
  end;
  for Pkt in Batch do
    ProcessPacket(Pkt.Data, Pkt.IP, Pkt.Port);
end;

procedure TReachClient.ProcessPacket(const AData: TBytes; const AIP: string;
  APort: Word);
begin
  if Length(AData) = 0 then
    Exit;
  // A STUN server's answer: our public address (never an encrypted packet)
  if HandleStun(AData, AIP) then
    Exit;
  // On a backup server: the first server answered the probe (ProbePrimary)
  if (FHostIndex > 0) and (FPrimaryIP <> '') and (AIP = FPrimaryIP) and
     (Length(FHostPorts) > 0) and (APort = FHostPorts[0]) then
  begin
    if AData[0] = PKT_RELAY_WELCOME then
    begin
      if not FPrimaryBack then
        Log('The server ' + FHosts[0] + ' answers again');
      FPrimaryBack := True;
    end;
    Exit;
  end;
  if (FRelayIP <> '') and (AIP = FRelayIP) and (APort = FRelayPort) then
  begin
    // A packet of the partner that the relay passed on (relay fallback): as
    // if it came from the "address" '' (see SendPeerPacket)
    if (AData[0] = PKT_RELAY_FORWARD) and (Length(AData) > 1) then
      HandlePeerPacket(Copy(AData, 1, Length(AData) - 1), '', 0)
    else
      HandleRelayPacket(AData);
  end
  else if AData[0] = PKT_PEER_DATA then
    HandlePeerPacket(AData, AIP, APort);
  // Everything else is ignored: all traffic is encrypted
end;

end.

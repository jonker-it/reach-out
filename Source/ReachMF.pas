unit ReachMF;

{ H.264 video through Windows Media Foundation, so the screen can be sent as a
  compact video stream instead of separate picture tiles.

  TH264Encoder turns BGRA pictures into an H.264 byte stream (Annex-B, with
  SPS/PPS in front of every key frame). It uses the graphics card's encoder
  when there is one (Intel Quick Sync, NVIDIA NVENC, AMD AMF) and otherwise the
  Microsoft software encoder; when the hardware encoder fails later on, it
  switches to the software one by itself. TH264Decoder turns that stream back
  into BGRA pictures with the Microsoft H.264 decoder; it decodes on the
  graphics card (DXVA through a D3D11 device) when the PC has one that can,
  and in software otherwise or when that fails. Both work frame in,
  frame out: no B-frames, no lookahead, and Encode returns the data of the
  picture it was just given.

  Delphi ships no Media Foundation units, so the interfaces, GUIDs and
  functions used here are declared in this unit, in the vtable order of the
  Windows SDK headers (mfobjects.h, mftransform.h, mfapi.h, mfidl.h,
  codecapi.h, strmif.h). Mfplat.dll is loaded at run time, so the program
  still starts on PCs without Media Foundation (Windows N editions without the
  Media Feature Pack); MFAvailable then returns False and the constructors
  raise EReachMF. All calls are meant to come from one thread (the VCL main
  thread). }

interface

uses
  System.SysUtils;

type
  EReachMF = class(Exception);

  TH264Encoder = class
  private
    FCore: TObject;  // TEncoderCore, see the implementation section
  public
    /// Raises EReachMF when no H.264 encoder can be set up. AWidth/AHeight are the
    /// real picture size (any size; pad internally to what the encoder needs).
    /// AFavourSpeed (gaming mode): the fastest encoder setting, hardware too, so
    /// each frame is out as soon as possible (a little less sharp).
    constructor Create(AWidth, AHeight, AFps, ABitrateKbps: Integer;
      AFavourSpeed: Boolean = False);
    destructor Destroy; override;
    /// ABgra points at the top row of a BGRA (32-bit, alpha ignored) picture of the
    /// size given to Create; AStride is the byte distance from one row to the next
    /// (may be negative for bottom-up bitmaps). Returns this frame's H.264 data in
    /// Annex-B format (start codes, SPS/PPS included before every key frame). Must
    /// return the frame for THIS input (low latency: no B-frames, no lookahead,
    /// one output per input; drain synchronously if the MFT is async). AForceKey
    /// forces an IDR frame (the receiver lost sync or just joined).
    function Encode(ABgra: PByte; AStride: Integer; AForceKey: Boolean): TBytes;
    /// True while the same still picture is encoded again to sharpen it (after
    /// scrolling or other movement): the encoder may then use a few times its
    /// normal bitrate. Best effort; False goes back to the normal rate.
    procedure SetBoost(AOn: Boolean);
    /// True when a hardware encoder is in use.
    function IsHardware: Boolean;
    /// e.g. 'Intel Quick Sync H.264 Encoder MFT' or 'Microsoft H264 Encoder (software)'
    function EncoderName: string;
  end;

  TH264Decoder = class
  private
    FCore: TObject;  // TDecoderCore, see the implementation section
  public
    /// Raises EReachMF when no decoder is available.
    constructor Create(AWidth, AHeight: Integer);
    destructor Destroy; override;
    /// Feeds one complete frame as produced by TH264Encoder.Encode. When a picture
    /// comes out, writes it as BGRA (alpha 0) into ADest, top row first, rows
    /// ADestStride bytes apart (may be negative), cropped to AWidth x AHeight,
    /// and returns True. Must work frame-in/frame-out with low latency
    /// (CODECAPI_AVLowLatencyMode on the decoder).
    function Decode(const AData: TBytes; ADest: PByte; ADestStride: Integer): Boolean;
    /// True while the graphics card decodes (DXVA).
    function IsHardware: Boolean;
    /// e.g. 'Microsoft H.264 decoder (graphics card, DXVA)'
    function DecoderName: string;
    /// True once after graphics-card decoding failed and the decoder went on in
    /// software: the caller asks the other side for a key frame.
    function TakeRestarted: Boolean;
  end;

  /// Writes BGRA pictures to an MP4 file (H.264) with the Media Foundation sink
  /// writer, for recording a session. Frames come at a fixed rate.
  TMP4Recorder = class
  private
    FWriter: IUnknown;  // IMFSinkWriter, see the implementation section
    FStream: Cardinal;
    FWidth, FHeight: Integer;
    FFrame: Int64;
    FDuration: Int64;
    FDone: Boolean;
    FCounted: Boolean;  // counted in GUsers (Media Foundation started)
    FCom: Boolean;      // CoInitializeEx to undo
  public
    /// Raises EReachMF when the file cannot be made. AWidth/AHeight are rounded
    /// down to even numbers (Width/Height give the real size).
    constructor Create(const AFileName: string; AWidth, AHeight, AFps: Integer);
    destructor Destroy; override;
    /// ABgra: top row of a Width x Height BGRA picture, rows AStride bytes apart.
    procedure AddFrame(ABgra: PByte; AStride: Integer);
    /// Closes the file properly (also done by Destroy).
    procedure Finish;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
  end;

/// True when Media Foundation can be started on this PC (cheap; cache the result).
function MFAvailable: Boolean;

var
  /// False: TH264Decoder always decodes in software (for tests and as a way
  /// out should a graphics driver misbehave).
  GH264HardwareDecode: Boolean = True;

implementation

uses
  Winapi.Windows, Winapi.ActiveX, System.Threading, Winapi.D3DCommon,
  Winapi.D3D11, Winapi.DXGI;

// The MFT structures below must have the C layout (pointers 8-aligned on Win64)
{$ALIGN 8}

const
  // mfapi.h
  MF_VERSION = $00020070;  // MF_SDK_VERSION shl 16 or MF_API_VERSION
  MFSTARTUP_FULL = 0;

  MFT_ENUM_FLAG_SYNCMFT = $00000001;
  MFT_ENUM_FLAG_HARDWARE = $00000004;
  MFT_ENUM_FLAG_LOCALMFT = $00000010;
  MFT_ENUM_FLAG_SORTANDFILTER = $00000040;

  // mftransform.h
  MFT_MESSAGE_COMMAND_FLUSH = $00000000;
  MFT_MESSAGE_NOTIFY_BEGIN_STREAMING = $10000000;
  MFT_MESSAGE_NOTIFY_END_STREAMING = $10000001;
  MFT_MESSAGE_NOTIFY_END_OF_STREAM = $10000002;
  MFT_MESSAGE_NOTIFY_START_OF_STREAM = $10000003;
  MFT_OUTPUT_STREAM_PROVIDES_SAMPLES = $00000100;
  MFT_MESSAGE_SET_D3D_MANAGER = $00000002;

  // d3d11.h, not in Winapi.D3D11
  D3D11_CREATE_DEVICE_VIDEO_SUPPORT = $00000800;

  // mfobjects.h
  MF_EVENT_FLAG_NO_WAIT = $00000001;
  MEError = 1;
  METransformNeedInput = 601;
  METransformHaveOutput = 602;
  MFVideoInterlace_Progressive = 2;

  // codecapi.h
  eAVEncH264VProfile_Base = 66;
  eAVEncH264VProfile_Main = 77;
  eAVEncCommonRateControlMode_CBR = 0;
  eAVEncCommonRateControlMode_LowDelayVBR = 4;

  // mferror.h
  MF_E_NOTACCEPTING = HRESULT($C00D36B5);
  MF_E_NO_EVENTS_AVAILABLE = HRESULT($C00D3E80);
  MF_E_TRANSFORM_STREAM_CHANGE = HRESULT($C00D6D61);
  MF_E_TRANSFORM_NEED_MORE_INPUT = HRESULT($C00D6D72);

  // CREATE_WAITABLE_TIMER_HIGH_RESOLUTION and TIMER_ALL_ACCESS, which
  // Winapi.Windows does not declare
  TimerHighResolution = $00000002;
  TimerAllAccess = $001F0003;

  OneSecond = 10000000;    // sample times and durations are in 100-ns units
  AsyncWaitMs = 200;       // longest wait for a hardware encoder's output
  GopSize = 600;           // key frames come on request; this is only a backstop
  MinCodedSize = 64;       // smallest coded width/height we hand an encoder

  // H.264 NAL unit types
  NalSliceFirst = 1;
  NalIdr = 5;
  NalSps = 7;
  NalPps = 8;
  NalAud = 9;

  // Media types and categories (mfapi.h, wmcodecdsp.h)
  MFMediaType_Video: TGUID = '{73646976-0000-0010-8000-00AA00389B71}';
  MFVideoFormat_H264: TGUID = '{34363248-0000-0010-8000-00AA00389B71}';
  MFVideoFormat_NV12: TGUID = '{3231564E-0000-0010-8000-00AA00389B71}';
  MFT_CATEGORY_VIDEO_ENCODER: TGUID = '{F79EAC7D-E545-4387-BDEE-D647D7BDE42A}';
  MFT_CATEGORY_VIDEO_DECODER: TGUID = '{D6C02D4B-6833-45B4-971A-05A4B04BAB91}';
  CLSID_MSH264EncoderMFT: TGUID = '{6CA50344-051A-4DED-9779-A43305165E35}';
  CLSID_CMSH264DecoderMFT: TGUID = '{62CE7E72-4C71-4D20-B15D-452831A87D9D}';

  // Attribute keys (mfapi.h, mftransform.h)
  MF_MT_MAJOR_TYPE: TGUID = '{48EBA18E-F8C9-4687-BF11-0A74C9F96A8F}';
  MF_MT_SUBTYPE: TGUID = '{F7E34C9A-42E8-4714-B74B-CB29D72C35E5}';
  MF_MT_FRAME_SIZE: TGUID = '{1652C33D-D6B2-4012-B834-72030849A37D}';
  MF_MT_FRAME_RATE: TGUID = '{C459A2E8-3D2C-4E44-B132-FEE5156C7BB0}';
  MF_MT_PIXEL_ASPECT_RATIO: TGUID = '{C6376A1E-8D0A-4027-BE45-6D9A0AD39BB6}';
  MF_MT_AVG_BITRATE: TGUID = '{20332624-FB0D-4D9E-BD0D-CBF6786C102E}';
  MF_MT_INTERLACE_MODE: TGUID = '{E2724BB8-E676-4806-B4B2-A8D6EFB44CCD}';
  MF_MT_MPEG2_PROFILE: TGUID = '{AD76A80B-2D5C-4E0B-B375-64E520137036}';
  MF_MT_DEFAULT_STRIDE: TGUID = '{644B4E48-1E02-4516-B0EB-C01CA9D49AC6}';
  MF_MT_ALL_SAMPLES_INDEPENDENT: TGUID = '{C9173739-5E56-461C-B713-46FB995CB95F}';
  MF_MT_MPEG_SEQUENCE_HEADER: TGUID = '{3C036DE7-3AD0-4C9E-9216-EE6D6AC21CB3}';
  MF_TRANSFORM_ASYNC: TGUID = '{F81A699A-649A-497D-8C73-29F8FED6AD7A}';
  MF_TRANSFORM_ASYNC_UNLOCK: TGUID = '{E5666D6B-3422-4EB6-A421-DA7DB1F8E207}';
  MF_LOW_LATENCY: TGUID = '{9C27891A-ED7A-40E1-88E8-B22727A024EE}';
  MFT_FRIENDLY_NAME_Attribute: TGUID = '{314FFBAE-5B41-4C95-9C19-4E7D586FACE3}';
  MFT_TRANSFORM_CLSID_Attribute: TGUID = '{6821C42B-65A4-4E82-99BC-9A88205ECD0C}';
  MF_SA_D3D11_AWARE: TGUID = '{206B4FC8-FCF9-4C51-AFE3-9764369E33A0}';

  // ICodecAPI properties (codecapi.h)
  CODECAPI_AVLowLatencyMode: TGUID = '{9C27891A-ED7A-40E1-88E8-B22727A024EE}';
  CODECAPI_AVEncCommonQualityVsSpeed: TGUID = '{98332DF8-03CD-476B-89FA-3F9E442DEC9F}';
  CODECAPI_AVEncCommonRateControlMode: TGUID = '{1C0608E9-370C-4710-8A58-CB6181C42423}';
  CODECAPI_AVEncCommonMeanBitRate: TGUID = '{F7222374-2144-4815-B550-A37F8E12EE52}';
  CODECAPI_AVEncCommonMaxBitRate: TGUID = '{9651EAE4-39B9-4EBF-85EF-D7F444EC7465}';
  CODECAPI_AVEncMPVGOPSize: TGUID = '{95F31B26-95A4-41AA-9303-246A7FC6EEF1}';
  CODECAPI_AVEncMPVDefaultBPictureCount: TGUID = '{8D390AAC-DC5C-4200-B57F-814D04BABAB2}';
  CODECAPI_AVEncVideoForceKeyFrame: TGUID = '{398C1B98-8353-475A-9EF2-8F265D260345}';

type
  // MFT_REGISTER_TYPE_INFO
  PMFTRegisterTypeInfo = ^TMFTRegisterTypeInfo;
  TMFTRegisterTypeInfo = record
    guidMajorType: TGUID;
    guidSubtype: TGUID;
  end;

  // MFT_INPUT_STREAM_INFO
  TMFTInputStreamInfo = record
    hnsMaxLatency: Int64;
    dwFlags: DWORD;
    cbSize: DWORD;
    cbMaxLookahead: DWORD;
    cbAlignment: DWORD;
  end;

  // MFT_OUTPUT_STREAM_INFO
  TMFTOutputStreamInfo = record
    dwFlags: DWORD;
    cbSize: DWORD;
    cbAlignment: DWORD;
  end;

  // Methods taking PROPVARIANT, IMFAsyncCallback or IMFAsyncResult are never
  // called here; those parameters are plain pointers.

  IMFAttributes = interface(IUnknown)
    ['{2CD2D921-C447-44A7-A13C-4ADABFC247E3}']
    function GetItem(const guidKey: TGUID; pValue: Pointer): HResult; stdcall;
    function GetItemType(const guidKey: TGUID; out pType: DWORD): HResult; stdcall;
    function CompareItem(const guidKey: TGUID; Value: Pointer; out pbResult: BOOL): HResult; stdcall;
    function Compare(const pTheirs: IMFAttributes; MatchType: DWORD; out pbResult: BOOL): HResult; stdcall;
    function GetUINT32(const guidKey: TGUID; out punValue: UInt32): HResult; stdcall;
    function GetUINT64(const guidKey: TGUID; out punValue: UInt64): HResult; stdcall;
    function GetDouble(const guidKey: TGUID; out pfValue: Double): HResult; stdcall;
    function GetGUID(const guidKey: TGUID; out pguidValue: TGUID): HResult; stdcall;
    function GetStringLength(const guidKey: TGUID; out pcchLength: UInt32): HResult; stdcall;
    function GetString(const guidKey: TGUID; pwszValue: PWideChar; cchBufSize: UInt32;
      pcchLength: PUInt32): HResult; stdcall;
    function GetAllocatedString(const guidKey: TGUID; out ppwszValue: PWideChar;
      out pcchLength: UInt32): HResult; stdcall;
    function GetBlobSize(const guidKey: TGUID; out pcbBlobSize: UInt32): HResult; stdcall;
    function GetBlob(const guidKey: TGUID; pBuf: PByte; cbBufSize: UInt32;
      pcbBlobSize: PUInt32): HResult; stdcall;
    function GetAllocatedBlob(const guidKey: TGUID; out ppBuf: PByte; out pcbSize: UInt32): HResult; stdcall;
    function GetUnknown(const guidKey: TGUID; const riid: TGUID; out ppv): HResult; stdcall;
    function SetItem(const guidKey: TGUID; Value: Pointer): HResult; stdcall;
    function DeleteItem(const guidKey: TGUID): HResult; stdcall;
    function DeleteAllItems: HResult; stdcall;
    function SetUINT32(const guidKey: TGUID; unValue: UInt32): HResult; stdcall;
    function SetUINT64(const guidKey: TGUID; unValue: UInt64): HResult; stdcall;
    function SetDouble(const guidKey: TGUID; fValue: Double): HResult; stdcall;
    function SetGUID(const guidKey: TGUID; const guidValue: TGUID): HResult; stdcall;
    function SetString(const guidKey: TGUID; wszValue: PWideChar): HResult; stdcall;
    function SetBlob(const guidKey: TGUID; pBuf: PByte; cbBufSize: UInt32): HResult; stdcall;
    function SetUnknown(const guidKey: TGUID; const pUnknown: IUnknown): HResult; stdcall;
    function LockStore: HResult; stdcall;
    function UnlockStore: HResult; stdcall;
    function GetCount(out pcItems: UInt32): HResult; stdcall;
    function GetItemByIndex(unIndex: UInt32; out pguidKey: TGUID; pValue: Pointer): HResult; stdcall;
    function CopyAllItems(const pDest: IMFAttributes): HResult; stdcall;
  end;

  IMFMediaType = interface(IMFAttributes)
    ['{44AE0FA8-EA31-4109-8D2E-4CAE4997C555}']
    function GetMajorType(out pguidMajorType: TGUID): HResult; stdcall;
    function IsCompressedFormat(out pfCompressed: BOOL): HResult; stdcall;
    function IsEqual(const pIMediaType: IMFMediaType; out pdwFlags: DWORD): HResult; stdcall;
    function GetRepresentation(guidRepresentation: TGUID; out ppvRepresentation: Pointer): HResult; stdcall;
    function FreeRepresentation(guidRepresentation: TGUID; pvRepresentation: Pointer): HResult; stdcall;
  end;

  IMFMediaBuffer = interface(IUnknown)
    ['{045FA593-8799-42B8-BC8D-8968C6453507}']
    function Lock(out ppbBuffer: PByte; out pcbMaxLength: DWORD;
      out pcbCurrentLength: DWORD): HResult; stdcall;
    function Unlock: HResult; stdcall;
    function GetCurrentLength(out pcbCurrentLength: DWORD): HResult; stdcall;
    function SetCurrentLength(cbCurrentLength: DWORD): HResult; stdcall;
    function GetMaxLength(out pcbMaxLength: DWORD): HResult; stdcall;
  end;

  IMFSample = interface(IMFAttributes)
    ['{C40A00F2-B93A-4D80-AE8C-5A1C634F58E4}']
    function GetSampleFlags(out pdwSampleFlags: DWORD): HResult; stdcall;
    function SetSampleFlags(dwSampleFlags: DWORD): HResult; stdcall;
    function GetSampleTime(out phnsSampleTime: Int64): HResult; stdcall;
    function SetSampleTime(hnsSampleTime: Int64): HResult; stdcall;
    function GetSampleDuration(out phnsSampleDuration: Int64): HResult; stdcall;
    function SetSampleDuration(hnsSampleDuration: Int64): HResult; stdcall;
    function GetBufferCount(out pdwBufferCount: DWORD): HResult; stdcall;
    function GetBufferByIndex(dwIndex: DWORD; out ppBuffer: IMFMediaBuffer): HResult; stdcall;
    function ConvertToContiguousBuffer(out ppBuffer: IMFMediaBuffer): HResult; stdcall;
    function AddBuffer(const pBuffer: IMFMediaBuffer): HResult; stdcall;
    function RemoveBufferByIndex(dwIndex: DWORD): HResult; stdcall;
    function RemoveAllBuffers: HResult; stdcall;
    function GetTotalLength(out pcbTotalLength: DWORD): HResult; stdcall;
    function CopyToBuffer(const pBuffer: IMFMediaBuffer): HResult; stdcall;
  end;

  IMFMediaEvent = interface(IMFAttributes)
    ['{DF598932-F10C-4E39-BBA2-C308F101DAA3}']
    function GetType(out pmet: DWORD): HResult; stdcall;
    function GetExtendedType(out pguidExtendedType: TGUID): HResult; stdcall;
    function GetStatus(out phrStatus: HResult): HResult; stdcall;
    function GetValue(pvValue: Pointer): HResult; stdcall;
  end;

  IMFMediaEventGenerator = interface(IUnknown)
    ['{2CD0BD52-BCD5-4B89-B62C-EADC0C031E7D}']
    function GetEvent(dwFlags: DWORD; out ppEvent: IMFMediaEvent): HResult; stdcall;
    function BeginGetEvent(pCallback: Pointer; const punkState: IUnknown): HResult; stdcall;
    function EndGetEvent(pResult: Pointer; out ppEvent: IMFMediaEvent): HResult; stdcall;
    function QueueEvent(met: DWORD; const guidExtendedType: TGUID; hrStatus: HResult;
      pvValue: Pointer): HResult; stdcall;
  end;

  IMFActivate = interface(IMFAttributes)
    ['{7FEE9E9A-4A89-47A6-899C-B6A53A70FB67}']
    function ActivateObject(const riid: TGUID; out ppv): HResult; stdcall;
    function ShutdownObject: HResult; stdcall;
    function DetachObject: HResult; stdcall;
  end;

  // MFT_OUTPUT_DATA_BUFFER. The interface fields hold one reference each, so
  // whatever the MFT puts there is released when the record goes out of scope.
  PMFTOutputDataBuffer = ^TMFTOutputDataBuffer;
  TMFTOutputDataBuffer = record
    dwStreamID: DWORD;
    pSample: IMFSample;
    dwStatus: DWORD;
    pEvents: IUnknown;  // IMFCollection
  end;

  IMFTransform = interface(IUnknown)
    ['{BF94C121-5B05-4E6F-8000-BA598961414D}']
    function GetStreamLimits(out pdwInputMinimum, pdwInputMaximum, pdwOutputMinimum,
      pdwOutputMaximum: DWORD): HResult; stdcall;
    function GetStreamCount(out pcInputStreams, pcOutputStreams: DWORD): HResult; stdcall;
    function GetStreamIDs(dwInputIDArraySize: DWORD; pdwInputIDs: PDWORD;
      dwOutputIDArraySize: DWORD; pdwOutputIDs: PDWORD): HResult; stdcall;
    function GetInputStreamInfo(dwInputStreamID: DWORD;
      out pStreamInfo: TMFTInputStreamInfo): HResult; stdcall;
    function GetOutputStreamInfo(dwOutputStreamID: DWORD;
      out pStreamInfo: TMFTOutputStreamInfo): HResult; stdcall;
    function GetAttributes(out pAttributes: IMFAttributes): HResult; stdcall;
    function GetInputStreamAttributes(dwInputStreamID: DWORD;
      out pAttributes: IMFAttributes): HResult; stdcall;
    function GetOutputStreamAttributes(dwOutputStreamID: DWORD;
      out pAttributes: IMFAttributes): HResult; stdcall;
    function DeleteInputStream(dwStreamID: DWORD): HResult; stdcall;
    function AddInputStreams(cStreams: DWORD; adwStreamIDs: PDWORD): HResult; stdcall;
    function GetInputAvailableType(dwInputStreamID, dwTypeIndex: DWORD;
      out ppType: IMFMediaType): HResult; stdcall;
    function GetOutputAvailableType(dwOutputStreamID, dwTypeIndex: DWORD;
      out ppType: IMFMediaType): HResult; stdcall;
    function SetInputType(dwInputStreamID: DWORD; const pType: IMFMediaType;
      dwFlags: DWORD): HResult; stdcall;
    function SetOutputType(dwOutputStreamID: DWORD; const pType: IMFMediaType;
      dwFlags: DWORD): HResult; stdcall;
    function GetInputCurrentType(dwInputStreamID: DWORD; out ppType: IMFMediaType): HResult; stdcall;
    function GetOutputCurrentType(dwOutputStreamID: DWORD; out ppType: IMFMediaType): HResult; stdcall;
    function GetInputStatus(dwInputStreamID: DWORD; out pdwFlags: DWORD): HResult; stdcall;
    function GetOutputStatus(out pdwFlags: DWORD): HResult; stdcall;
    function SetOutputBounds(hnsLowerBound, hnsUpperBound: Int64): HResult; stdcall;
    function ProcessEvent(dwInputStreamID: DWORD; const pEvent: IMFMediaEvent): HResult; stdcall;
    function ProcessMessage(eMessage: DWORD; ulParam: NativeUInt): HResult; stdcall;
    function ProcessInput(dwInputStreamID: DWORD; const pSample: IMFSample;
      dwFlags: DWORD): HResult; stdcall;
    function ProcessOutput(dwFlags, cOutputBufferCount: DWORD;
      pOutputSamples: PMFTOutputDataBuffer; out pdwStatus: DWORD): HResult; stdcall;
  end;

  // strmif.h. VARIANT parameters use TVarData, which has the same layout.
  // mfobjects.h: the D3D11 device a decoder may use (DXVA)
  IMFDXGIDeviceManager = interface(IUnknown)
    ['{EB533D5D-2DB6-40F8-97A9-494692014F07}']
    function CloseDeviceHandle(hDevice: THandle): HResult; stdcall;
    function GetVideoService(hDevice: THandle; const riid: TGUID; out ppService): HResult; stdcall;
    function LockDevice(hDevice: THandle; const riid: TGUID; out ppUnkDevice;
      fBlock: BOOL): HResult; stdcall;
    function OpenDeviceHandle(out phDevice: THandle): HResult; stdcall;
    function ResetDevice(const pUnkDevice: IUnknown; resetToken: UINT): HResult; stdcall;
    function TestDevice(hDevice: THandle): HResult; stdcall;
    function UnlockDevice(hDevice: THandle; fSaveState: BOOL): HResult; stdcall;
  end;

  // mfobjects.h, only the first two methods (the rest are never called)
  IMF2DBuffer = interface(IUnknown)
    ['{7DC9D5F9-9ED9-44EC-9BBF-0600BB589FBB}']
    function Lock2D(out pbScanline0: PByte; out plPitch: Longint): HResult; stdcall;
    function Unlock2D: HResult; stdcall;
  end;

  // mfobjects.h: a buffer that holds a D3D11 texture
  IMFDXGIBuffer = interface(IUnknown)
    ['{E7174CFA-1C9E-48B1-8866-626226BFC258}']
    function GetResource(const riid: TGUID; out ppvObject): HResult; stdcall;
    function GetSubresourceIndex(out puSubresource: UINT): HResult; stdcall;
  end;

  // d3d10.h / d3d11_4.h: lets Media Foundation use the device from its threads
  ID3D10MultithreadLite = interface(IUnknown)
    ['{9B7E4E00-342C-4106-A19F-4F2704F689F0}']
    procedure Enter; stdcall;
    procedure Leave; stdcall;
    function SetMultithreadProtected(bMTProtect: BOOL): BOOL; stdcall;
    function GetMultithreadProtected: BOOL; stdcall;
  end;

  ICodecAPI = interface(IUnknown)
    ['{901DB4C7-31CE-41A2-85DC-8FA0BF41B8DA}']
    function IsSupported(const Api: TGUID): HResult; stdcall;
    function IsModifiable(const Api: TGUID): HResult; stdcall;
    function GetParameterRange(const Api: TGUID; ValueMin, ValueMax,
      SteppingDelta: PVarData): HResult; stdcall;
    function GetParameterValues(const Api: TGUID; out Values: PVarData;
      out ValuesCount: ULONG): HResult; stdcall;
    function GetDefaultValue(const Api: TGUID; Value: PVarData): HResult; stdcall;
    function GetValue(const Api: TGUID; Value: PVarData): HResult; stdcall;
    function SetValue(const Api: TGUID; var Value: TVarData): HResult; stdcall;
    function RegisterForEvent(const Api: TGUID; userData: NativeInt): HResult; stdcall;
    function UnregisterForEvent(const Api: TGUID): HResult; stdcall;
    function SetAllDefaults: HResult; stdcall;
    function SetValueWithNotify(const Api: TGUID; var Value: TVarData; out ChangedParam: PGUID;
      out ChangedParamCount: ULONG): HResult; stdcall;
    function SetAllDefaultsWithNotify(out ChangedParam: PGUID;
      out ChangedParamCount: ULONG): HResult; stdcall;
    function GetAllSettings(const pStream: IUnknown): HResult; stdcall;
    function SetAllSettings(const pStream: IUnknown): HResult; stdcall;
    function SetAllSettingsWithNotify(const pStream: IUnknown; out ChangedParam: PGUID;
      out ChangedParamCount: ULONG): HResult; stdcall;
  end;

  // Mfplat.dll functions. MFTEnumEx takes the category GUID by value, as in C:
  // Delphi puts a record passed by value (not const) on the stack for stdcall
  // on Win32, and passes a pointer to a copy on Win64, which is what the C
  // side expects on each.
  TMFStartupFunc = function(Version: ULONG; dwFlags: DWORD): HResult; stdcall;
  TMFShutdownFunc = function: HResult; stdcall;
  TMFCreateMediaTypeFunc = function(out ppMFType: IMFMediaType): HResult; stdcall;
  TMFCreateSampleFunc = function(out ppIMFSample: IMFSample): HResult; stdcall;
  TMFCreateMemoryBufferFunc = function(cbMaxLength: DWORD;
    out ppBuffer: IMFMediaBuffer): HResult; stdcall;
  TMFCreateAlignedMemoryBufferFunc = function(cbMaxLength, cbAligment: DWORD;
    out ppBuffer: IMFMediaBuffer): HResult; stdcall;
  TMFTEnumExFunc = function(guidCategory: TGUID; Flags: UInt32;
    pInputType, pOutputType: PMFTRegisterTypeInfo; out pppMFTActivate: Pointer;
    out pnumMFTActivate: UInt32): HResult; stdcall;
  TMFCreateDXGIDeviceManagerFunc = function(out resetToken: UINT;
    out ppDeviceManager: IMFDXGIDeviceManager): HResult; stdcall;

  PMFPointerList = ^TMFPointerList;
  TMFPointerList = array[0..65535] of Pointer;

  // One NAL unit inside an Annex-B buffer
  TNal = record
    Start: Integer;  // index of the NAL header byte (just after the start code)
    Len: Integer;
    Kind: Integer;   // nal_unit_type
  end;

var
  GLib: HMODULE;
  GLoadTried: Boolean;
  GStartTried: Boolean;
  GStarted: Boolean;
  GFinalized: Boolean;
  GUsers: Integer;  // live encoders and decoders
  GMFStartup: TMFStartupFunc;
  GMFShutdown: TMFShutdownFunc;
  GMFCreateMediaType: TMFCreateMediaTypeFunc;
  GMFCreateSample: TMFCreateSampleFunc;
  GMFCreateMemoryBuffer: TMFCreateMemoryBufferFunc;
  GMFCreateAlignedMemoryBuffer: TMFCreateAlignedMemoryBufferFunc;  // may be nil
  GMFTEnumEx: TMFTEnumExFunc;
  GMFCreateDXGIDeviceManager: TMFCreateDXGIDeviceManagerFunc;  // Windows 8+, may be nil

  // Lookup tables for NV12 -> BGRA (BT.601, limited range)
  GLum: array[0..255] of Integer;
  GVR, GUG, GVG, GUB: array[0..255] of Integer;
  GClip: array[0..2047] of Byte;

{ Media Foundation start-up }

procedure Check(AHr: HResult; const AWhat: string);
begin
  if Failed(AHr) then
    raise EReachMF.CreateFmt('%s failed (0x%.8x)', [AWhat, Cardinal(AHr)]);
end;

/// Makes sure COM runs on this thread. True when the call must be undone with
/// CoUninitialize. RPC_E_CHANGED_MODE (COM already runs here in the other
/// model) is fine for Media Foundation and needs no undo.
function ComEnter: Boolean;
var
  Hr: HResult;
begin
  Hr := CoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  Result := (Hr = S_OK) or (Hr = S_FALSE);
end;

/// Loads Mfplat.dll from System32 (never from the program folder) and finds
/// the functions we use. False on PCs without Media Foundation.
function LoadMF: Boolean;
var
  Dir: array[0..MAX_PATH] of Char;
  Len: UINT;
  Path: string;
  Lib: HMODULE;
begin
  if not GLoadTried then
  begin
    GLoadTried := True;
    Len := GetSystemDirectory(@Dir[0], Length(Dir));
    if (Len > 0) and (Len < UINT(Length(Dir))) then
    begin
      SetString(Path, PChar(@Dir[0]), Integer(Len));
      Lib := LoadLibrary(PChar(Path + '\mfplat.dll'));
      if Lib <> 0 then
      begin
        @GMFStartup := GetProcAddress(Lib, 'MFStartup');
        @GMFShutdown := GetProcAddress(Lib, 'MFShutdown');
        @GMFCreateMediaType := GetProcAddress(Lib, 'MFCreateMediaType');
        @GMFCreateSample := GetProcAddress(Lib, 'MFCreateSample');
        @GMFCreateMemoryBuffer := GetProcAddress(Lib, 'MFCreateMemoryBuffer');
        @GMFCreateAlignedMemoryBuffer := GetProcAddress(Lib, 'MFCreateAlignedMemoryBuffer');
        @GMFTEnumEx := GetProcAddress(Lib, 'MFTEnumEx');
        @GMFCreateDXGIDeviceManager := GetProcAddress(Lib, 'MFCreateDXGIDeviceManager');
        if Assigned(GMFStartup) and Assigned(GMFShutdown) and
           Assigned(GMFCreateMediaType) and Assigned(GMFCreateSample) and
           Assigned(GMFCreateMemoryBuffer) and Assigned(GMFTEnumEx) then
          GLib := Lib
        else
          FreeLibrary(Lib);
      end;
    end;
  end;
  Result := GLib <> 0;
end;

/// Starts Media Foundation once; it stays started until this unit is
/// finalized and the last encoder/decoder is gone.
function StartMF: Boolean;
begin
  if not GStartTried then
  begin
    GStartTried := True;
    GStarted := LoadMF and Succeeded(GMFStartup(MF_VERSION, MFSTARTUP_FULL));
  end;
  Result := GStarted;
end;

procedure StopMF;
begin
  if GStarted then
  begin
    GStarted := False;
    GMFShutdown();
  end;
end;

/// An encoder or decoder is gone. When the unit was finalized while it still
/// lived (it belonged to a form destroyed later), shut down now.
procedure ReleaseMF;
begin
  Dec(GUsers);
  if GFinalized and (GUsers = 0) then
    StopMF;
end;

function MFAvailable: Boolean;
begin
  Result := StartMF;
end;

{ Small helpers }

/// Lists the MFTs of a category that turn video subtype AInSub into AOutSub.
function EnumActivates(const ACategory: TGUID; AFlags: UInt32;
  const AInSub, AOutSub: TGUID): TArray<IMFActivate>;
var
  InInfo, OutInfo: TMFTRegisterTypeInfo;
  P: Pointer;
  List: PMFPointerList;
  Count: UInt32;
  I, N: Integer;
begin
  Result := nil;
  InInfo.guidMajorType := MFMediaType_Video;
  InInfo.guidSubtype := AInSub;
  OutInfo.guidMajorType := MFMediaType_Video;
  OutInfo.guidSubtype := AOutSub;
  P := nil;
  Count := 0;
  if Failed(GMFTEnumEx(ACategory, AFlags, @InInfo, @OutInfo, P, Count)) or (P = nil) then
    Exit;
  List := P;
  try
    SetLength(Result, Count);
    N := 0;
    for I := 0 to Integer(Count) - 1 do
      if List^[I] <> nil then
      begin
        Pointer(Result[N]) := List^[I];  // takes over the reference MFTEnumEx gave us
        Inc(N);
      end;
    SetLength(Result, N);
  finally
    CoTaskMemFree(P);
  end;
end;

function ActivateName(const AActivate: IMFActivate): string;
var
  P: PWideChar;
  Len: UInt32;
begin
  Result := '';
  P := nil;
  if Succeeded(AActivate.GetAllocatedString(MFT_FRIENDLY_NAME_Attribute, P, Len)) and
     (P <> nil) then
  try
    Result := P;
  finally
    CoTaskMemFree(P);
  end;
end;

function ActivateClsid(const AActivate: IMFActivate): TGUID;
begin
  if Failed(AActivate.GetGUID(MFT_TRANSFORM_CLSID_Attribute, Result)) then
    FillChar(Result, SizeOf(Result), 0);
end;

function IsSubtype(const AType: IMFMediaType; const ASub: TGUID): Boolean;
var
  G: TGUID;
begin
  Result := Succeeded(AType.GetGUID(MF_MT_SUBTYPE, G)) and IsEqualGUID(G, ASub);
end;

/// Two 32-bit values in one UINT64, as MF_MT_FRAME_SIZE and MF_MT_FRAME_RATE
/// want them (high part first).
function PackPair(AHigh, ALow: Integer): UInt64;
begin
  Result := (UInt64(Cardinal(AHigh)) shl 32) or Cardinal(ALow);
end;

/// Size handed to the encoder: a multiple of 16 (whole macroblocks), so the
/// picture never needs cropping inside the stream; the decoder crops instead.
function CodedSize(ASize: Integer): Integer;
begin
  Result := (ASize + 15) and not 15;
  if Result < MinCodedSize then
    Result := MinCodedSize;
end;

function CodecSetUInt(const ACodec: ICodecAPI; const AApi: TGUID; AValue: UInt32): Boolean;
var
  V: TVarData;
begin
  FillChar(V, SizeOf(V), 0);
  V.VType := varUInt32;
  V.VUInt32 := AValue;
  Result := Succeeded(ACodec.SetValue(AApi, V));
end;

/// The Microsoft encoder takes a VT_BOOL for on/off properties, the Microsoft
/// decoder only a VT_UI4, so try both.
function CodecSetBool(const ACodec: ICodecAPI; const AApi: TGUID; AValue: Boolean): Boolean;
var
  V: TVarData;
begin
  FillChar(V, SizeOf(V), 0);
  V.VType := varBoolean;
  if AValue then
    V.VSmallInt := -1  // VARIANT_TRUE
  else
    V.VSmallInt := 0;
  Result := Succeeded(ACodec.SetValue(AApi, V));
  if not Result then
    Result := CodecSetUInt(ACodec, AApi, Ord(AValue));
end;

/// A memory buffer, aligned when the MFT asks for that (AAlign in bytes).
function NewBuffer(ASize, AAlign: DWORD; out ABuffer: IMFMediaBuffer): HResult;
var
  Mask: DWORD;
begin
  if (AAlign > 1) and Assigned(GMFCreateAlignedMemoryBuffer) then
  begin
    // MFCreateAlignedMemoryBuffer wants the alignment minus one (a bit mask)
    Mask := 1;
    while (Mask < AAlign) and (Mask < 4096) do
      Mask := Mask shl 1;
    Result := GMFCreateAlignedMemoryBuffer(ASize, Mask - 1, ABuffer);
  end
  else
    Result := GMFCreateMemoryBuffer(ASize, ABuffer);
end;

/// The bytes in a sample (all its buffers joined).
function SampleBytes(const ASample: IMFSample): TBytes;
var
  Buf: IMFMediaBuffer;
  P: PByte;
  MaxLen, CurLen: DWORD;
begin
  Result := nil;
  if Failed(ASample.ConvertToContiguousBuffer(Buf)) or (Buf = nil) then
    Exit;
  if Failed(Buf.Lock(P, MaxLen, CurLen)) then
    Exit;
  try
    SetLength(Result, CurLen);
    if CurLen > 0 then
      Move(P^, Result[0], CurLen);
  finally
    Buf.Unlock;
  end;
end;

{ H.264 byte stream (Annex-B) }

/// Index of the next start code at or after AFrom, or -1. ACodeLen is 4 for
/// 00 00 00 01 and 3 for 00 00 01.
function NextStartCode(const AData: TBytes; AFrom: Integer; out ACodeLen: Integer): Integer;
var
  I, N: Integer;
begin
  N := Length(AData);
  I := AFrom;
  while I + 2 < N do
  begin
    if AData[I + 2] > 1 then
      Inc(I, 3)  // no start code can begin at I, I + 1 or I + 2
    else if (AData[I + 2] = 1) and (AData[I + 1] = 0) and (AData[I] = 0) then
    begin
      if (I > AFrom) and (AData[I - 1] = 0) then
      begin
        Result := I - 1;
        ACodeLen := 4;
      end
      else
      begin
        Result := I;
        ACodeLen := 3;
      end;
      Exit;
    end
    else
      Inc(I);
  end;
  ACodeLen := 0;
  Result := -1;
end;

function FindNals(const AData: TBytes): TArray<TNal>;
var
  P, Q, CodeLen, NextLen, Count, Start, Stop: Integer;
begin
  Result := nil;
  Count := 0;
  P := NextStartCode(AData, 0, CodeLen);
  while P >= 0 do
  begin
    Start := P + CodeLen;
    Q := NextStartCode(AData, Start, NextLen);
    if Q < 0 then
      Stop := Length(AData)
    else
      Stop := Q;
    if Stop > Start then
    begin
      if Count = Length(Result) then
        SetLength(Result, Count * 2 + 8);
      Result[Count].Start := Start;
      Result[Count].Len := Stop - Start;
      Result[Count].Kind := AData[Start] and $1F;
      Inc(Count);
    end;
    P := Q;
    CodeLen := NextLen;
  end;
  SetLength(Result, Count);
end;

/// True when AData holds a coded picture (slice NAL units 1..5).
function HasPicture(const AData: TBytes): Boolean;
var
  Nals: TArray<TNal>;
  I: Integer;
begin
  Nals := FindNals(AData);
  for I := 0 to High(Nals) do
    if (Nals[I].Kind >= NalSliceFirst) and (Nals[I].Kind <= NalIdr) then
      Exit(True);
  Result := False;
end;

/// The first SPS and PPS of AData, each behind a 4-byte start code; nil when
/// AData does not hold both.
function ExtractParameterSets(const AData: TBytes; const ANals: TArray<TNal>): TBytes;
const
  StartCode: array[0..3] of Byte = (0, 0, 0, 1);
var
  I, Sps, Pps: Integer;
begin
  Result := nil;
  Sps := -1;
  Pps := -1;
  for I := 0 to High(ANals) do
    if (ANals[I].Kind = NalSps) and (Sps < 0) then
      Sps := I
    else if (ANals[I].Kind = NalPps) and (Pps < 0) then
      Pps := I;
  if (Sps < 0) or (Pps < 0) then
    Exit;
  SetLength(Result, 8 + ANals[Sps].Len + ANals[Pps].Len);
  Move(StartCode[0], Result[0], 4);
  Move(AData[ANals[Sps].Start], Result[4], ANals[Sps].Len);
  Move(StartCode[0], Result[4 + ANals[Sps].Len], 4);
  Move(AData[ANals[Pps].Start], Result[8 + ANals[Sps].Len], ANals[Pps].Len);
end;

{ Colour conversion (BT.601, limited range, integer maths) }

procedure BuildTables;
var
  I, V: Integer;
begin
  for I := 0 to 255 do
  begin
    // The bias (1024 shl 8) keeps every sum in NV12ToBgra positive, so shr is
    // safe; GClip takes it off again
    GLum[I] := 298 * (I - 16) + 128 + 1024 * 256;
    GVR[I] := 409 * (I - 128);
    GUG[I] := -100 * (I - 128);
    GVG[I] := -208 * (I - 128);
    GUB[I] := 516 * (I - 128);
  end;
  for I := 0 to High(GClip) do
  begin
    V := I - 1024;
    if V < 0 then
      V := 0
    else if V > 255 then
      V := 255;
    GClip[I] := V;
  end;
end;

/// Converts an AW x AH BGRA picture into an NV12 picture of ADstW x ADstH
/// (both even) at ADst: Y plane, then the interleaved UV plane, both with
/// rows ADstW bytes apart. Columns and rows beyond the picture repeat its last
/// column and row, which codes better than black.
/// One band of BgraToNV12: destination rows ARowFrom (even) up to ARowTo.
procedure BgraToNV12Rows(ASrc: PByte; ASrcStride: NativeInt; AW, AH: Integer;
  ADst: PByte; ADstW, ADstH, ARowFrom, ARowTo: Integer);
var
  Row, X, Pairs, Inside, SY0, SY1, XA, XB: Integer;
  S0, S1, P00, P01, P10, P11: PByte;
  DY0, DY1, DUV: PByte;
  R, G, B, SR, SG, SB: Integer;
begin
  Pairs := ADstW div 2;
  Inside := AW div 2;  // column pairs that lie wholly inside the picture
  Row := ARowFrom;
  while Row < ARowTo do
  begin
    SY0 := Row;
    if SY0 >= AH then
      SY0 := AH - 1;
    SY1 := Row + 1;
    if SY1 >= AH then
      SY1 := AH - 1;
    S0 := ASrc + NativeInt(SY0) * ASrcStride;
    S1 := ASrc + NativeInt(SY1) * ASrcStride;
    DY0 := ADst + NativeInt(Row) * ADstW;
    DY1 := DY0 + ADstW;
    DUV := ADst + NativeInt(ADstW) * ADstH + NativeInt(Row shr 1) * ADstW;
    for X := 0 to Pairs - 1 do
    begin
      if X < Inside then
      begin
        XA := X * 8;
        XB := XA + 4;
      end
      else
      begin
        XA := 2 * X;
        if XA >= AW then
          XA := AW - 1;
        XB := 2 * X + 1;
        if XB >= AW then
          XB := AW - 1;
        XA := XA * 4;
        XB := XB * 4;
      end;
      P00 := S0 + XA;
      P01 := S0 + XB;
      P10 := S1 + XA;
      P11 := S1 + XB;

      B := P00[0]; G := P00[1]; R := P00[2];
      DY0[0] := Byte(((66 * R + 129 * G + 25 * B + 128) shr 8) + 16);
      SR := R; SG := G; SB := B;
      B := P01[0]; G := P01[1]; R := P01[2];
      DY0[1] := Byte(((66 * R + 129 * G + 25 * B + 128) shr 8) + 16);
      Inc(SR, R); Inc(SG, G); Inc(SB, B);
      B := P10[0]; G := P10[1]; R := P10[2];
      DY1[0] := Byte(((66 * R + 129 * G + 25 * B + 128) shr 8) + 16);
      Inc(SR, R); Inc(SG, G); Inc(SB, B);
      B := P11[0]; G := P11[1]; R := P11[2];
      DY1[1] := Byte(((66 * R + 129 * G + 25 * B + 128) shr 8) + 16);
      Inc(SR, R); Inc(SG, G); Inc(SB, B);

      // Chroma from the average of the four pixels: the sums are 4x, so
      // round with 4 * 128 and offset with 4 * 128 * 256 before shr 10
      DUV[0] := Byte((112 * SB - 38 * SR - 74 * SG + 131584) shr 10);
      DUV[1] := Byte((112 * SR - 94 * SG - 18 * SB + 131584) shr 10);

      Inc(DY0, 2);
      Inc(DY1, 2);
      Inc(DUV, 2);
    end;
    Inc(Row, 2);
  end;
end;

procedure BgraToNV12(ASrc: PByte; ASrcStride: NativeInt; AW, AH: Integer;
  ADst: PByte; ADstW, ADstH: Integer);
const
  MaxBands = 8;
var
  Bands, BandRows: Integer;
begin
  // A 1080p picture is 2 million pixels: one core needs ~10 ms for that, too
  // slow for 60 frames a second. The bands (an even number of rows each) are
  // done side by side on the CPU's cores; a small picture stays in one piece.
  Bands := CPUCount;
  if Bands > MaxBands then
    Bands := MaxBands;
  if (Bands < 2) or (ADstW * ADstH < 640 * 480) then
  begin
    BgraToNV12Rows(ASrc, ASrcStride, AW, AH, ADst, ADstW, ADstH, 0, ADstH);
    Exit;
  end;
  BandRows := ((ADstH div Bands) + 1) and not 1;
  TParallel.For(0, Bands - 1,
    procedure(I: Integer)
    var
      RowFrom, RowTo: Integer;
    begin
      RowFrom := I * BandRows;
      RowTo := RowFrom + BandRows;
      if RowTo > ADstH then
        RowTo := ADstH;
      if RowFrom < RowTo then
        BgraToNV12Rows(ASrc, ASrcStride, AW, AH, ADst, ADstW, ADstH, RowFrom, RowTo);
    end);
end;

/// One band of NV12ToBgra: rows ARowFrom up to ARowTo.
procedure NV12ToBgraRows(AY, AUV: PByte; AStride: NativeInt; AW: Integer;
  ADest: PByte; ADestStride: NativeInt; ARowFrom, ARowTo: Integer);
var
  Row, X: Integer;
  PY, PUV: PByte;
  PD: PCardinal;
  L, CR, CG, CB: Integer;
begin
  for Row := ARowFrom to ARowTo - 1 do
  begin
    PY := AY + NativeInt(Row) * AStride;
    PUV := AUV + NativeInt(Row shr 1) * AStride;
    PD := PCardinal(ADest + NativeInt(Row) * ADestStride);
    X := 0;
    while X < AW do
    begin
      CB := GUB[PUV[0]];
      CG := GUG[PUV[0]] + GVG[PUV[1]];
      CR := GVR[PUV[1]];
      L := GLum[PY[0]];
      PD^ := Cardinal(GClip[(L + CB) shr 8]) or (Cardinal(GClip[(L + CG) shr 8]) shl 8) or
        (Cardinal(GClip[(L + CR) shr 8]) shl 16);
      Inc(PD);
      if X + 1 < AW then
      begin
        L := GLum[PY[1]];
        PD^ := Cardinal(GClip[(L + CB) shr 8]) or (Cardinal(GClip[(L + CG) shr 8]) shl 8) or
          (Cardinal(GClip[(L + CR) shr 8]) shl 16);
        Inc(PD);
      end;
      Inc(PY, 2);
      Inc(PUV, 2);
      Inc(X, 2);
    end;
  end;
end;

/// Writes the top-left AW x AH part of an NV12 picture as BGRA (alpha 0).
/// Like BgraToNV12, a big picture is done in bands on the CPU's cores.
procedure NV12ToBgra(AY, AUV: PByte; AStride: NativeInt; AW, AH: Integer;
  ADest: PByte; ADestStride: NativeInt);
const
  MaxBands = 8;
var
  Bands, BandRows: Integer;
begin
  Bands := CPUCount;
  if Bands > MaxBands then
    Bands := MaxBands;
  if (Bands < 2) or (AW * AH < 640 * 480) then
  begin
    NV12ToBgraRows(AY, AUV, AStride, AW, ADest, ADestStride, 0, AH);
    Exit;
  end;
  BandRows := (AH + Bands - 1) div Bands;
  TParallel.For(0, Bands - 1,
    procedure(I: Integer)
    var
      RowFrom, RowTo: Integer;
    begin
      RowFrom := I * BandRows;
      RowTo := RowFrom + BandRows;
      if RowTo > AH then
        RowTo := AH;
      if RowFrom < RowTo then
        NV12ToBgraRows(AY, AUV, AStride, AW, ADest, ADestStride, RowFrom, RowTo);
    end);
end;

{ Encoder }

type
  TEncoderCore = class
  private
    FW, FH: Integer;          // real picture size
    FPadW, FPadH: Integer;    // coded size (multiples of 16)
    FFps, FKbps: Integer;
    FSpeed: Boolean;          // gaming mode: fastest setting, also on hardware
    FComInit: Boolean;        // CoInitializeEx must be undone
    FMFUser: Boolean;         // counted in GUsers
    FTimer: THandle;          // high-resolution timer for short waits, or 0
    FActivate: IMFActivate;   // nil when the MFT was created directly
    FTransform: IMFTransform;
    FEvents: IMFMediaEventGenerator;  // only for asynchronous (hardware) MFTs
    FCodec: ICodecAPI;        // nil when the MFT has no ICodecAPI
    FHardware: Boolean;
    FName: string;
    FHwNote: string;     // why no hardware encoder is used (for the log)
    FLastError: string;
    FInId, FOutId: DWORD;
    FInAlign: DWORD;
    FOutFlags, FOutSize, FOutAlign: DWORD;
    FOutBuffer: IMFMediaBuffer;  // reused when we provide the output samples
    FRateMode: Integer;       // rate control mode in use, -1 = not chosen yet
    FBoost: Boolean;          // sharpening a still picture: more bits a second
    FNeedInput: Integer;      // async: inputs the MFT has asked for
    FFrame: Int64;            // pictures given to Encode (sample times)
    FSent: Integer;           // pictures the current MFT has accepted
    FKeyPending: Boolean;     // the next picture must be a key frame
    FMisses: Integer;         // async: Encode calls in a row without output
    FEverOutput: Boolean;     // async: the current MFT has produced output
    FHeaders: TBytes;         // latest SPS + PPS (Annex-B)
    function OpenHardware: Boolean;
    function OpenSoftware: Boolean;
    function OpenActivate(const AActivate: IMFActivate; AHardware: Boolean;
      const AName: string): Boolean;
    function OpenTransform(const ATransform: IMFTransform; AHardware: Boolean;
      const AName: string): Boolean;
    procedure Configure;
    procedure ApplyCodecSettings;
    function MakeOutputType(AProfile: UInt32): IMFMediaType;
    function MakeInputType(const ABase: IMFMediaType): IMFMediaType;
    procedure SetTypes;
    procedure RefreshOutputInfo;
    procedure ReadSequenceHeader;
    procedure ResetOutputType;
    procedure Close;
    function Reopen: Boolean;
    function NewOutputSample: IMFSample;
    function MakeInputSample(ABgra: PByte; AStride: Integer): IMFSample;
    function PullOutput(out AData: TBytes; out ATime: Int64): HResult;
    procedure DrainSync(var AResult: TBytes);
    function EncodeSync(const ASample: IMFSample): TBytes;
    function EncodeAsync(const ASample: IMFSample; ATime, ADuration: Int64): TBytes;
    function EncodeFrame(ABgra: PByte; AStride: Integer): TBytes;
    function AddParameterSets(const AData: TBytes): TBytes;
    procedure ShortWait;
  public
    constructor Create(AWidth, AHeight, AFps, ABitrateKbps: Integer;
      AFavourSpeed: Boolean);
    destructor Destroy; override;
    function Encode(ABgra: PByte; AStride: Integer; AForceKey: Boolean): TBytes;
    procedure SetBoost(AOn: Boolean);
  end;

const
  /// While a still picture is sharpened, the encoder may use this many times
  /// its normal bitrate (nothing moves then, so a bigger frame costs no
  /// smoothness)
  BoostFactor = 2;

constructor TEncoderCore.Create(AWidth, AHeight, AFps, ABitrateKbps: Integer;
  AFavourSpeed: Boolean);
begin
  inherited Create;
  FSpeed := AFavourSpeed;
  if (AWidth < 1) or (AHeight < 1) then
    raise EReachMF.CreateFmt('Bad picture size %d x %d', [AWidth, AHeight]);
  FW := AWidth;
  FH := AHeight;
  FPadW := CodedSize(AWidth);
  FPadH := CodedSize(AHeight);
  FFps := AFps;
  if FFps < 1 then
    FFps := 1
  else if FFps > 120 then
    FFps := 120;
  FKbps := ABitrateKbps;
  if FKbps < 100 then
    FKbps := 100
  else if FKbps > 200000 then
    FKbps := 200000;
  FRateMode := -1;
  FComInit := ComEnter;
  if not StartMF then
    raise EReachMF.Create('Media Foundation is not available on this PC');
  Inc(GUsers);
  FMFUser := True;
  // Waiting on a hardware encoder in 0.5 ms steps; Sleep(1) can take 15 ms.
  // Windows before 10 version 1803 has no such timer: we then use Sleep.
  FTimer := CreateWaitableTimerEx(nil, nil, TimerHighResolution, TimerAllAccess);
  if not OpenHardware and not OpenSoftware then
    raise EReachMF.Create('No H.264 encoder could be set up: ' + FLastError);
end;

destructor TEncoderCore.Destroy;
begin
  Close;
  if FTimer <> 0 then
    CloseHandle(FTimer);
  if FMFUser then
    ReleaseMF;
  if FComInit then
    CoUninitialize;
  inherited;
end;

function TEncoderCore.OpenHardware: Boolean;
var
  Acts: TArray<IMFActivate>;
  I: Integer;
  Name: string;
begin
  Result := False;
  Acts := EnumActivates(MFT_CATEGORY_VIDEO_ENCODER,
    MFT_ENUM_FLAG_HARDWARE or MFT_ENUM_FLAG_SORTANDFILTER,
    MFVideoFormat_NV12, MFVideoFormat_H264);
  if Length(Acts) = 0 then
    FHwNote := 'no hardware H.264 encoder on this PC (graphics driver or virtual machine)';
  for I := 0 to High(Acts) do
  begin
    Name := ActivateName(Acts[I]);
    if Name = '' then
      Name := 'Hardware H.264 encoder';
    if OpenActivate(Acts[I], True, Name) then
      Exit(True);
    FHwNote := 'hardware encoder refused: ' + FLastError;
  end;
end;

function TEncoderCore.OpenSoftware: Boolean;
const
  MsName = 'Microsoft H264 Encoder (software)';
var
  Acts: TArray<IMFActivate>;
  I, Pass: Integer;
  IsMs: Boolean;
  Name: string;
  T: IMFTransform;
begin
  Result := False;
  Acts := EnumActivates(MFT_CATEGORY_VIDEO_ENCODER,
    MFT_ENUM_FLAG_SYNCMFT or MFT_ENUM_FLAG_LOCALMFT or MFT_ENUM_FLAG_SORTANDFILTER,
    MFVideoFormat_NV12, MFVideoFormat_H264);
  // Microsoft's own encoder first (pass 0), then any other one (pass 1)
  for Pass := 0 to 1 do
    for I := 0 to High(Acts) do
    begin
      IsMs := IsEqualGUID(ActivateClsid(Acts[I]), CLSID_MSH264EncoderMFT);
      if (Pass = 0) <> IsMs then
        Continue;
      if IsMs then
        Name := MsName
      else
        Name := ActivateName(Acts[I]) + ' (software)';
      if OpenActivate(Acts[I], False, Name) then
        Exit(True);
    end;
  // Not listed at all (odd registry state): create it by its class ID
  T := nil;
  if Succeeded(CoCreateInstance(CLSID_MSH264EncoderMFT, nil, CLSCTX_INPROC_SERVER,
    IMFTransform, T)) and (T <> nil) then
    Result := OpenTransform(T, False, MsName);
end;

function TEncoderCore.OpenActivate(const AActivate: IMFActivate; AHardware: Boolean;
  const AName: string): Boolean;
var
  T: IMFTransform;
begin
  T := nil;
  if Failed(AActivate.ActivateObject(IMFTransform, T)) or (T = nil) then
  begin
    FLastError := AName + ': could not be created';
    Exit(False);
  end;
  FActivate := AActivate;
  Result := OpenTransform(T, AHardware, AName);
end;

function TEncoderCore.OpenTransform(const ATransform: IMFTransform; AHardware: Boolean;
  const AName: string): Boolean;
begin
  FTransform := ATransform;
  FHardware := AHardware;
  FName := AName;
  try
    Configure;
    Result := True;
  except
    on E: Exception do
    begin
      FLastError := AName + ': ' + E.Message;
      Close;
      Result := False;
    end;
  end;
end;

procedure TEncoderCore.Configure;
var
  Attr: IMFAttributes;
  V: UInt32;
  Async: Boolean;
  InInfo: TMFTInputStreamInfo;
  Hr: HResult;
begin
  Async := False;
  if Succeeded(FTransform.GetAttributes(Attr)) and (Attr <> nil) then
  begin
    // Hardware encoders are asynchronous and stay locked until the caller says
    // it drives them through events
    if Succeeded(Attr.GetUINT32(MF_TRANSFORM_ASYNC, V)) and (V <> 0) then
    begin
      Check(Attr.SetUINT32(MF_TRANSFORM_ASYNC_UNLOCK, 1), 'MF_TRANSFORM_ASYNC_UNLOCK');
      Async := True;
    end;
    Attr.SetUINT32(MF_LOW_LATENCY, 1);
  end;
  FEvents := nil;
  if Async and not Supports(FTransform, IMFMediaEventGenerator, FEvents) then
    raise EReachMF.Create('Asynchronous encoder without events');

  // E_NOTIMPL means the streams simply have IDs 0
  if FTransform.GetStreamIDs(1, @FInId, 1, @FOutId) <> S_OK then
  begin
    FInId := 0;
    FOutId := 0;
  end;

  FCodec := nil;
  if not Supports(FTransform, ICodecAPI, FCodec) then
    FCodec := nil;
  FRateMode := -1;
  // Some encoders take these settings only before the media types are set,
  // others only after; setting them twice does no harm
  ApplyCodecSettings;
  SetTypes;
  ApplyCodecSettings;

  FillChar(InInfo, SizeOf(InInfo), 0);
  if Succeeded(FTransform.GetInputStreamInfo(FInId, InInfo)) then
    FInAlign := InInfo.cbAlignment
  else
    FInAlign := 0;
  RefreshOutputInfo;
  ReadSequenceHeader;

  FTransform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  Hr := FTransform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
  // An asynchronous MFT sends no input requests before this
  if Async then
    Check(Hr, 'MFT_MESSAGE_NOTIFY_START_OF_STREAM');

  FNeedInput := 0;
  FSent := 0;
  FMisses := 0;
  FEverOutput := False;
  FKeyPending := True;
end;

procedure TEncoderCore.ApplyCodecSettings;
var
  Bits: UInt32;
begin
  if FCodec = nil then
    Exit;
  Bits := UInt32(FKbps * 1000);
  if FBoost then
    Bits := Bits * BoostFactor;
  CodecSetBool(FCodec, CODECAPI_AVLowLatencyMode, True);
  // Software (the processor does the work): favour speed, so a frame is ready
  // within the frame time and the picture stays fluid (0 fastest, 100 best)
  // Gaming mode: fastest on hardware too (the graphics card's encoder then
  // skips its slower search modes, so a frame leaves sooner)
  if FSpeed then
    CodecSetUInt(FCodec, CODECAPI_AVEncCommonQualityVsSpeed, 0)
  else if not FHardware then
    CodecSetUInt(FCodec, CODECAPI_AVEncCommonQualityVsSpeed, 33);
  // Low-delay VBR where the encoder has it (some hardware encoders), else
  // constant bitrate (the Microsoft encoder). Both keep every frame small,
  // which a live picture needs.
  if FRateMode < 0 then
  begin
    if CodecSetUInt(FCodec, CODECAPI_AVEncCommonRateControlMode,
      eAVEncCommonRateControlMode_LowDelayVBR) then
      FRateMode := eAVEncCommonRateControlMode_LowDelayVBR
    else if CodecSetUInt(FCodec, CODECAPI_AVEncCommonRateControlMode,
      eAVEncCommonRateControlMode_CBR) then
      FRateMode := eAVEncCommonRateControlMode_CBR;
  end
  else
    CodecSetUInt(FCodec, CODECAPI_AVEncCommonRateControlMode, UInt32(FRateMode));
  CodecSetUInt(FCodec, CODECAPI_AVEncCommonMeanBitRate, Bits);
  if FRateMode = eAVEncCommonRateControlMode_LowDelayVBR then
    CodecSetUInt(FCodec, CODECAPI_AVEncCommonMaxBitRate, Bits);
  CodecSetUInt(FCodec, CODECAPI_AVEncMPVGOPSize, GopSize);
  CodecSetUInt(FCodec, CODECAPI_AVEncMPVDefaultBPictureCount, 0);
end;

function TEncoderCore.MakeOutputType(AProfile: UInt32): IMFMediaType;
begin
  Check(GMFCreateMediaType(Result), 'MFCreateMediaType');
  Check(Result.SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video), 'MF_MT_MAJOR_TYPE');
  Check(Result.SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264), 'MF_MT_SUBTYPE');
  Check(Result.SetUINT32(MF_MT_AVG_BITRATE, UInt32(FKbps * 1000)), 'MF_MT_AVG_BITRATE');
  Check(Result.SetUINT64(MF_MT_FRAME_SIZE, PackPair(FPadW, FPadH)), 'MF_MT_FRAME_SIZE');
  Check(Result.SetUINT64(MF_MT_FRAME_RATE, PackPair(FFps, 1)), 'MF_MT_FRAME_RATE');
  Check(Result.SetUINT64(MF_MT_PIXEL_ASPECT_RATIO, PackPair(1, 1)), 'MF_MT_PIXEL_ASPECT_RATIO');
  Check(Result.SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive),
    'MF_MT_INTERLACE_MODE');
  Check(Result.SetUINT32(MF_MT_MPEG2_PROFILE, AProfile), 'MF_MT_MPEG2_PROFILE');
end;

/// Our NV12 input type; built on ABase (one the encoder offered) when given.
function TEncoderCore.MakeInputType(const ABase: IMFMediaType): IMFMediaType;
begin
  Check(GMFCreateMediaType(Result), 'MFCreateMediaType');
  if ABase <> nil then
    Check(ABase.CopyAllItems(Result), 'CopyAllItems');
  Check(Result.SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video), 'MF_MT_MAJOR_TYPE');
  Check(Result.SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12), 'MF_MT_SUBTYPE');
  Check(Result.SetUINT64(MF_MT_FRAME_SIZE, PackPair(FPadW, FPadH)), 'MF_MT_FRAME_SIZE');
  Check(Result.SetUINT64(MF_MT_FRAME_RATE, PackPair(FFps, 1)), 'MF_MT_FRAME_RATE');
  Check(Result.SetUINT64(MF_MT_PIXEL_ASPECT_RATIO, PackPair(1, 1)), 'MF_MT_PIXEL_ASPECT_RATIO');
  Check(Result.SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive),
    'MF_MT_INTERLACE_MODE');
  Check(Result.SetUINT32(MF_MT_DEFAULT_STRIDE, UInt32(FPadW)), 'MF_MT_DEFAULT_STRIDE');
  Check(Result.SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, 1), 'MF_MT_ALL_SAMPLES_INDEPENDENT');
end;

procedure TEncoderCore.SetTypes;
const
  // Main compresses better (CABAC); Baseline for encoders without Main
  Profiles: array[0..1] of UInt32 = (eAVEncH264VProfile_Main, eAVEncH264VProfile_Base);
var
  I: Integer;
  Hr: HResult;
  T: IMFMediaType;
begin
  // Output type first: an encoder only offers input types once it knows what
  // it is to make
  Hr := FTransform.SetOutputType(FOutId, MakeOutputType(Profiles[0]), 0);
  for I := 1 to High(Profiles) do
  begin
    if Succeeded(Hr) then
      Break;
    Hr := FTransform.SetOutputType(FOutId, MakeOutputType(Profiles[I]), 0);
  end;
  Check(Hr, 'SetOutputType');

  Hr := FTransform.SetInputType(FInId, MakeInputType(nil), 0);
  if Failed(Hr) then
  begin
    // Not accepted as built: take the encoder's own NV12 type and give it our
    // size and frame rate
    I := 0;
    while (I < 64) and Succeeded(FTransform.GetInputAvailableType(FInId, I, T)) and
      (T <> nil) do
    begin
      if IsSubtype(T, MFVideoFormat_NV12) then
      begin
        Hr := FTransform.SetInputType(FInId, MakeInputType(T), 0);
        if Succeeded(Hr) then
          Break;
      end;
      Inc(I);
    end;
  end;
  Check(Hr, 'SetInputType');
end;

procedure TEncoderCore.RefreshOutputInfo;
var
  Info: TMFTOutputStreamInfo;
  RawSize: DWORD;
begin
  FillChar(Info, SizeOf(Info), 0);
  Check(FTransform.GetOutputStreamInfo(FOutId, Info), 'GetOutputStreamInfo');
  FOutFlags := Info.dwFlags;
  FOutAlign := Info.cbAlignment;
  FOutSize := Info.cbSize;
  // Without a size from the encoder, an uncompressed picture's size is a safe
  // upper bound for one coded picture
  RawSize := DWORD(FPadW) * DWORD(FPadH) * 3 div 2;
  if FOutSize < 4096 then
    FOutSize := RawSize;
  FOutBuffer := nil;
end;

/// SPS/PPS as the encoder announces them in its output type, so they are
/// known even before the first key frame comes out.
procedure TEncoderCore.ReadSequenceHeader;
var
  T: IMFMediaType;
  Size: UInt32;
  Blob, Sets: TBytes;
begin
  if Failed(FTransform.GetOutputCurrentType(FOutId, T)) or (T = nil) then
    Exit;
  if Failed(T.GetBlobSize(MF_MT_MPEG_SEQUENCE_HEADER, Size)) or (Size = 0) or
     (Size > 65536) then
    Exit;
  SetLength(Blob, Size);
  if Failed(T.GetBlob(MF_MT_MPEG_SEQUENCE_HEADER, @Blob[0], Size, nil)) then
    Exit;
  Sets := ExtractParameterSets(Blob, FindNals(Blob));
  if Sets <> nil then
    FHeaders := Sets;
end;

/// After MF_E_TRANSFORM_STREAM_CHANGE: take the output type the encoder now
/// offers.
procedure TEncoderCore.ResetOutputType;
var
  T: IMFMediaType;
begin
  Check(FTransform.GetOutputAvailableType(FOutId, 0, T), 'GetOutputAvailableType');
  Check(FTransform.SetOutputType(FOutId, T, 0), 'SetOutputType');
  RefreshOutputInfo;
  ReadSequenceHeader;
end;

procedure TEncoderCore.Close;
begin
  if FTransform <> nil then
  begin
    // Errors do not matter here: the encoder is going away
    FTransform.ProcessMessage(MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
    FTransform.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
    FTransform.ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
  end;
  FEvents := nil;
  FCodec := nil;
  FOutBuffer := nil;
  FTransform := nil;
  if FActivate <> nil then
  begin
    // Frees the encoder (and the graphics card's encoder session) right away
    FActivate.ShutdownObject;
    FActivate := nil;
  end;
  FNeedInput := 0;
end;

/// Sets up a fresh encoder of the same kind; the first picture it gets is
/// always a key frame.
function TEncoderCore.Reopen: Boolean;
var
  WasHardware: Boolean;
begin
  WasHardware := FHardware;
  Close;
  Result := (WasHardware and OpenHardware) or OpenSoftware;
end;

function TEncoderCore.NewOutputSample: IMFSample;
begin
  // A new sample each time (no stale time stamps), around one reused buffer
  if FOutBuffer = nil then
    Check(NewBuffer(FOutSize, FOutAlign, FOutBuffer), 'MFCreateMemoryBuffer');
  Check(FOutBuffer.SetCurrentLength(0), 'SetCurrentLength');
  Check(GMFCreateSample(Result), 'MFCreateSample');
  Check(Result.AddBuffer(FOutBuffer), 'AddBuffer');
end;

function TEncoderCore.MakeInputSample(ABgra: PByte; AStride: Integer): IMFSample;
var
  Buf: IMFMediaBuffer;
  P: PByte;
  Size, MaxLen, CurLen: DWORD;
begin
  // A new buffer per picture: an asynchronous encoder may still be reading
  // the previous one
  Size := DWORD(FPadW) * DWORD(FPadH) * 3 div 2;
  Check(NewBuffer(Size, FInAlign, Buf), 'MFCreateMemoryBuffer');
  Check(Buf.Lock(P, MaxLen, CurLen), 'IMFMediaBuffer.Lock');
  try
    if MaxLen < Size then
      raise EReachMF.Create('Input buffer too small');
    BgraToNV12(ABgra, AStride, FW, FH, P, FPadW, FPadH);
  finally
    Buf.Unlock;
  end;
  Check(Buf.SetCurrentLength(Size), 'SetCurrentLength');
  Check(GMFCreateSample(Result), 'MFCreateSample');
  Check(Result.AddBuffer(Buf), 'AddBuffer');
end;

/// One ProcessOutput call. AData is empty when nothing came out; ATime is the
/// sample time of the output, or -1 when it has none.
function TEncoderCore.PullOutput(out AData: TBytes; out ATime: Int64): HResult;
var
  Buf: TMFTOutputDataBuffer;
  Status: DWORD;
begin
  AData := nil;
  ATime := -1;
  Buf.dwStreamID := FOutId;
  Buf.dwStatus := 0;
  if (FOutFlags and MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) = 0 then
    Buf.pSample := NewOutputSample;
  Status := 0;
  Result := FTransform.ProcessOutput(0, 1, @Buf, Status);
  if Result = MF_E_TRANSFORM_STREAM_CHANGE then
  begin
    ResetOutputType;
    Exit;
  end;
  if Succeeded(Result) and (Buf.pSample <> nil) then
  begin
    AData := SampleBytes(Buf.pSample);
    if Failed(Buf.pSample.GetSampleTime(ATime)) then
      ATime := -1;
  end;
end;

/// Synchronous MFT: takes out everything it has, until it wants more input.
procedure TEncoderCore.DrainSync(var AResult: TBytes);
var
  Guard: Integer;
  Hr: HResult;
  Data: TBytes;
  Time: Int64;
begin
  for Guard := 1 to 16 do
  begin
    Hr := PullOutput(Data, Time);
    if Hr = MF_E_TRANSFORM_NEED_MORE_INPUT then
      Exit;
    if Hr = MF_E_TRANSFORM_STREAM_CHANGE then
      Continue;  // the new output type is set; ask again
    Check(Hr, 'ProcessOutput');
    AResult := AResult + Data;
  end;
end;

function TEncoderCore.EncodeSync(const ASample: IMFSample): TBytes;
var
  Hr: HResult;
begin
  Result := nil;
  Hr := FTransform.ProcessInput(FInId, ASample, 0);
  if Hr = MF_E_NOTACCEPTING then
  begin
    // Output of an earlier picture is still waiting: take it out first
    DrainSync(Result);
    Hr := FTransform.ProcessInput(FInId, ASample, 0);
  end;
  Check(Hr, 'ProcessInput');
  FKeyPending := False;
  Inc(FSent);
  DrainSync(Result);
end;

/// Asynchronous (hardware) MFT: answers its events until the output of this
/// picture is out, or AsyncWaitMs has passed. Output of earlier pictures that
/// came late goes out in front of it.
function TEncoderCore.EncodeAsync(const ASample: IMFSample; ATime, ADuration: Int64): TBytes;
var
  Deadline: UInt64;
  Sent, Done: Boolean;
  Ev: IMFMediaEvent;
  EvType: DWORD;
  EvStatus: HResult;
  Hr: HResult;
  Data: TBytes;
  OutTime: Int64;
begin
  Result := nil;
  Sent := False;
  Done := False;
  Deadline := GetTickCount64 + AsyncWaitMs;
  while True do
  begin
    // Every event that is already waiting, without blocking
    while True do
    begin
      Hr := FEvents.GetEvent(MF_EVENT_FLAG_NO_WAIT, Ev);
      if Hr = MF_E_NO_EVENTS_AVAILABLE then
        Break;
      Check(Hr, 'GetEvent');
      if Ev = nil then
        Break;
      EvType := 0;
      Ev.GetType(EvType);
      if Succeeded(Ev.GetStatus(EvStatus)) and Failed(EvStatus) then
        raise EReachMF.CreateFmt('Encoder reported an error (0x%.8x)', [Cardinal(EvStatus)]);
      case EvType of
        METransformNeedInput:
          Inc(FNeedInput);
        METransformHaveOutput:
          begin
            Hr := PullOutput(Data, OutTime);
            if Hr = MF_E_TRANSFORM_STREAM_CHANGE then
            begin
              // The new output type is set now; the picture this event
              // announced is still in the encoder, so ask once more. A
              // failure here only means there was nothing after all.
              Hr := PullOutput(Data, OutTime);
              if Failed(Hr) then
              begin
                Data := nil;
                Hr := S_OK;
              end;
            end;
            if Hr <> MF_E_TRANSFORM_NEED_MORE_INPUT then
              Check(Hr, 'ProcessOutput');
            if Data <> nil then
            begin
              Result := Result + Data;
              // Encoders keep the input time on the output; without a time,
              // the first picture after ours went in is taken as ours
              if Sent and HasPicture(Data) and
                 ((OutTime < 0) or (OutTime + ADuration div 2 >= ATime)) then
                Done := True;
            end;
          end;
        MEError:
          raise EReachMF.Create('Encoder reported an error');
      end;
      Ev := nil;
    end;

    // Hand over the picture once the encoder has asked for input
    if not Sent and (FNeedInput > 0) then
    begin
      Hr := FTransform.ProcessInput(FInId, ASample, 0);
      if Hr = MF_E_NOTACCEPTING then
        FNeedInput := 0  // it was not ready after all; wait for the next request
      else
      begin
        Check(Hr, 'ProcessInput');
        Dec(FNeedInput);
        Sent := True;
        FKeyPending := False;
        Inc(FSent);
        Continue;  // its output may already be waiting
      end;
    end;

    if Done or (GetTickCount64 >= Deadline) then
      Break;
    ShortWait;
  end;
  if Done then
  begin
    FMisses := 0;
    FEverOutput := True;
  end
  else
    Inc(FMisses);
end;

function TEncoderCore.EncodeFrame(ABgra: PByte; AStride: Integer): TBytes;
var
  Sample: IMFSample;
  Time, Duration: Int64;
begin
  // A fresh encoder starts with a key frame by itself. Otherwise ask for one
  // (CODECAPI_AVEncVideoForceKeyFrame); an encoder that cannot do that is set
  // up again, because only a new stream reliably starts with an IDR frame.
  if FKeyPending and (FSent > 0) and
     not ((FCodec <> nil) and CodecSetUInt(FCodec, CODECAPI_AVEncVideoForceKeyFrame, 1)) then
    if not Reopen then
      raise EReachMF.Create('Encoder restart failed: ' + FLastError);
  Time := FFrame * OneSecond div FFps;
  Duration := OneSecond div FFps;
  Inc(FFrame);
  Sample := MakeInputSample(ABgra, AStride);
  Check(Sample.SetSampleTime(Time), 'SetSampleTime');
  Check(Sample.SetSampleDuration(Duration), 'SetSampleDuration');
  if FEvents = nil then
    Result := EncodeSync(Sample)
  else
    Result := EncodeAsync(Sample, Time, Duration);
  Result := AddParameterSets(Result);
end;

/// Remembers the newest SPS/PPS, and puts them in front of a key frame that
/// comes without them, so a receiver can start at any key frame.
function TEncoderCore.AddParameterSets(const AData: TBytes): TBytes;
var
  Nals: TArray<TNal>;
  Sets: TBytes;
  I, At: Integer;
  HasSps, HasIdr: Boolean;
begin
  Result := AData;
  if Length(AData) = 0 then
    Exit;
  Nals := FindNals(AData);
  HasSps := False;
  HasIdr := False;
  for I := 0 to High(Nals) do
    if Nals[I].Kind = NalSps then
      HasSps := True
    else if Nals[I].Kind = NalIdr then
      HasIdr := True;
  if HasSps then
  begin
    Sets := ExtractParameterSets(AData, Nals);
    if Sets <> nil then
      FHeaders := Sets;
  end
  else if HasIdr and (FHeaders <> nil) then
  begin
    // After an access unit delimiter if the frame starts with one
    if Nals[0].Kind = NalAud then
      At := Nals[0].Start + Nals[0].Len
    else
      At := 0;
    Result := Copy(AData, 0, At) + FHeaders + Copy(AData, At, Length(AData) - At);
  end;
end;

procedure TEncoderCore.ShortWait;
var
  Due: TLargeInteger;
begin
  if FTimer <> 0 then
  begin
    Due := -5000;  // 0.5 ms from now, in 100-ns units
    if SetWaitableTimer(FTimer, Due, 0, nil, nil, False) then
    begin
      WaitForSingleObject(FTimer, 20);
      Exit;
    end;
  end;
  Sleep(1);
end;

function TEncoderCore.Encode(ABgra: PByte; AStride: Integer; AForceKey: Boolean): TBytes;
var
  MissLimit: Integer;
begin
  if ABgra = nil then
    raise EReachMF.Create('No picture to encode');
  if AForceKey then
    FKeyPending := True;
  if FTransform = nil then
  begin
    // An earlier failure left no encoder: try again
    if not (OpenHardware or OpenSoftware) then
      raise EReachMF.Create('No H.264 encoder could be set up: ' + FLastError);
  end;
  if not FHardware then
    Exit(EncodeFrame(ABgra, AStride));

  try
    Result := EncodeFrame(ABgra, AStride);
    // A hardware encoder that keeps giving nothing is stuck; one that never
    // gave anything gets less patience
    if FEverOutput then
      MissLimit := 10
    else
      MissLimit := 2;
    if FMisses >= MissLimit then
      raise EReachMF.Create('no output');
  except
    on E: Exception do
    begin
      // The hardware encoder failed: carry on with the software one
      FLastError := FName + ': ' + E.Message;
      Close;
      if not OpenSoftware then
        raise EReachMF.Create('No H.264 encoder left: ' + FLastError);
      FKeyPending := True;
      Result := EncodeFrame(ABgra, AStride);
    end;
  end;
end;

procedure TEncoderCore.SetBoost(AOn: Boolean);
var
  Bits: UInt32;
begin
  // Best effort: the Microsoft encoder and the graphics-card encoders take a
  // new bitrate while running; one that refuses simply keeps its own, and the
  // repeated pictures still sharpen the screen, only more slowly
  if AOn = FBoost then
    Exit;
  FBoost := AOn;
  if FCodec = nil then
    Exit;
  Bits := UInt32(FKbps * 1000);
  if FBoost then
    Bits := Bits * BoostFactor;
  try
    CodecSetUInt(FCodec, CODECAPI_AVEncCommonMeanBitRate, Bits);
    if FRateMode = eAVEncCommonRateControlMode_LowDelayVBR then
      CodecSetUInt(FCodec, CODECAPI_AVEncCommonMaxBitRate, Bits);
  except
    // never let this stop the picture
  end;
end;

{ Decoder }

type
  TDecoderCore = class
  private
    FW, FH: Integer;          // size to crop the pictures to
    FComInit: Boolean;
    FMFUser: Boolean;
    FActivate: IMFActivate;   // nil when created by class ID
    FTransform: IMFTransform;
    FInId, FOutId: DWORD;
    FInAlign: DWORD;
    FOutFlags, FOutSize, FOutAlign: DWORD;
    FOutBuffer: IMFMediaBuffer;  // reused when we provide the output samples
    FFrameW, FFrameH: Integer;   // decoded (coded) picture size
    FStride: Integer;            // bytes per row of the decoded NV12 picture
    FFrame: Int64;
    FDevice: ID3D11Device;            // graphics-card decoding (DXVA), else nil
    FManager: IMFDXGIDeviceManager;
    FHardware: Boolean;               // the decoder works on the graphics card
    FHwFailures: Integer;             // pictures in a row that could not be read
    FHwNote: string;                  // why the graphics card is not used
    FRestarted: Boolean;              // went over to software; want a key frame
    procedure Open(AHardware: Boolean);
    function AttachGraphicsCard: Boolean;
    function CopyHardwarePicture(const ASample: IMFSample; ADest: PByte;
      ADestStride: Integer): Boolean;
    procedure FallBackToSoftware;
    procedure SelectOutputType;
    procedure RefreshOutputInfo;
    procedure Close;
    procedure Flush;
    function NewOutputSample: IMFSample;
    function MakeInputSample(const AData: TBytes): IMFSample;
    function CopyPicture(const ASample: IMFSample; ADest: PByte; ADestStride: Integer): Boolean;
    function PullPicture(ADest: PByte; ADestStride: Integer; out AGot: Boolean): HResult;
    function Drain(ADest: PByte; ADestStride: Integer): Boolean;
  public
    constructor Create(AWidth, AHeight: Integer);
    destructor Destroy; override;
    function Decode(const AData: TBytes; ADest: PByte; ADestStride: Integer): Boolean;
  end;

constructor TDecoderCore.Create(AWidth, AHeight: Integer);
begin
  inherited Create;
  if (AWidth < 1) or (AHeight < 1) then
    raise EReachMF.CreateFmt('Bad picture size %d x %d', [AWidth, AHeight]);
  FW := AWidth;
  FH := AHeight;
  FComInit := ComEnter;
  if not StartMF then
    raise EReachMF.Create('Media Foundation is not available on this PC');
  Inc(GUsers);
  FMFUser := True;
  if GH264HardwareDecode then
    try
      Open(True);
    except
      on E: Exception do
      begin
        // The graphics card would not take this stream: decode in software
        FHwNote := E.Message;
        Close;
        Open(False);
      end;
    end
  else
  begin
    FHwNote := 'switched off';
    Open(False);
  end;
end;

destructor TDecoderCore.Destroy;
begin
  Close;
  if FMFUser then
    ReleaseMF;
  if FComInit then
    CoUninitialize;
  inherited;
end;

/// Gives the decoder a D3D11 device so it decodes on the graphics card
/// (DXVA). False, with FHwNote saying why, when that is not possible; the
/// decoder then simply works in software.
function TDecoderCore.AttachGraphicsCard: Boolean;
var
  Attr: IMFAttributes;
  Aware: UInt32;
  Dev: ID3D11Device;
  Ctx: ID3D11DeviceContext;
  Level: D3D_FEATURE_LEVEL;
  Mt: ID3D10MultithreadLite;
  Mgr: IMFDXGIDeviceManager;
  Token: UINT;
  Hr: HResult;
begin
  Result := False;
  if not Assigned(GMFCreateDXGIDeviceManager) then
  begin
    FHwNote := 'no DXGI device manager (Windows 7)';
    Exit;
  end;
  Aware := 0;
  if Failed(FTransform.GetAttributes(Attr)) or (Attr = nil) or
     Failed(Attr.GetUINT32(MF_SA_D3D11_AWARE, Aware)) or (Aware = 0) then
  begin
    FHwNote := 'the decoder cannot use D3D11';
    Exit;
  end;
  Hr := D3D11CreateDevice(nil, D3D_DRIVER_TYPE_HARDWARE, 0,
    D3D11_CREATE_DEVICE_VIDEO_SUPPORT, nil, 0, D3D11_SDK_VERSION, Dev, Level, Ctx);
  if Failed(Hr) or (Dev = nil) then
  begin
    FHwNote := Format('no graphics card with video decoding (0x%.8x)', [Cardinal(Hr)]);
    Exit;
  end;
  // Media Foundation uses the device from its own threads too
  if Supports(Dev, ID3D10MultithreadLite, Mt) then
    Mt.SetMultithreadProtected(True);
  Hr := GMFCreateDXGIDeviceManager(Token, Mgr);
  if Succeeded(Hr) and (Mgr <> nil) then
    Hr := Mgr.ResetDevice(Dev, Token);
  if Succeeded(Hr) then
    Hr := FTransform.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER,
      NativeUInt(Pointer(Mgr)));
  if Failed(Hr) then
  begin
    FHwNote := Format('the decoder refused the graphics card (0x%.8x)', [Cardinal(Hr)]);
    Exit;
  end;
  FDevice := Dev;
  FManager := Mgr;
  FHardware := True;
  Result := True;
end;

procedure TDecoderCore.Open(AHardware: Boolean);
var
  T: IMFTransform;
  Acts: TArray<IMFActivate>;
  I: Integer;
  Attr: IMFAttributes;
  Codec: ICodecAPI;
  InType: IMFMediaType;
  InInfo: TMFTInputStreamInfo;
begin
  // The Microsoft decoder by its class ID; through the list of decoders when
  // that does not work
  T := nil;
  if Failed(CoCreateInstance(CLSID_CMSH264DecoderMFT, nil, CLSCTX_INPROC_SERVER,
    IMFTransform, T)) then
  begin
    T := nil;
    Acts := EnumActivates(MFT_CATEGORY_VIDEO_DECODER,
      MFT_ENUM_FLAG_SYNCMFT or MFT_ENUM_FLAG_LOCALMFT or MFT_ENUM_FLAG_SORTANDFILTER,
      MFVideoFormat_H264, MFVideoFormat_NV12);
    for I := 0 to High(Acts) do
    begin
      T := nil;
      if Succeeded(Acts[I].ActivateObject(IMFTransform, T)) and (T <> nil) then
      begin
        FActivate := Acts[I];
        Break;
      end;
      T := nil;
    end;
  end;
  if T = nil then
    raise EReachMF.Create('No H.264 decoder on this PC');
  FTransform := T;
  FHardware := False;
  FHwFailures := 0;
  // The D3D11 device must be set before the media types
  if AHardware then
    AttachGraphicsCard;

  // Low latency: a picture comes out for every frame that goes in, instead of
  // the decoder holding frames back for reordering
  if Succeeded(FTransform.GetAttributes(Attr)) and (Attr <> nil) then
    Attr.SetUINT32(MF_LOW_LATENCY, 1);
  if Supports(FTransform, ICodecAPI, Codec) then
    CodecSetBool(Codec, CODECAPI_AVLowLatencyMode, True);

  if FTransform.GetStreamIDs(1, @FInId, 1, @FOutId) <> S_OK then
  begin
    FInId := 0;
    FOutId := 0;
  end;

  // The size is only a first guess; the stream itself decides (see
  // MF_E_TRANSFORM_STREAM_CHANGE in Drain)
  Check(GMFCreateMediaType(InType), 'MFCreateMediaType');
  Check(InType.SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video), 'MF_MT_MAJOR_TYPE');
  Check(InType.SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264), 'MF_MT_SUBTYPE');
  Check(InType.SetUINT64(MF_MT_FRAME_SIZE, PackPair(CodedSize(FW), CodedSize(FH))),
    'MF_MT_FRAME_SIZE');
  Check(InType.SetUINT64(MF_MT_FRAME_RATE, PackPair(30, 1)), 'MF_MT_FRAME_RATE');
  Check(FTransform.SetInputType(FInId, InType, 0), 'SetInputType');
  SelectOutputType;

  FillChar(InInfo, SizeOf(InInfo), 0);
  if Succeeded(FTransform.GetInputStreamInfo(FInId, InInfo)) then
    FInAlign := InInfo.cbAlignment
  else
    FInAlign := 0;

  FTransform.ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  FTransform.ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
end;

/// Chooses the first NV12 output type the decoder offers and reads the
/// picture size and row distance from it.
procedure TDecoderCore.SelectOutputType;
var
  T, Cur: IMFMediaType;
  I: Integer;
  Size: UInt64;
  Stride: UInt32;
begin
  I := 0;
  while True do
  begin
    if Failed(FTransform.GetOutputAvailableType(FOutId, I, T)) or (T = nil) then
      raise EReachMF.Create('The H.264 decoder offers no NV12 output');
    if IsSubtype(T, MFVideoFormat_NV12) then
      Break;
    Inc(I);
    if I >= 64 then
      raise EReachMF.Create('The H.264 decoder offers no NV12 output');
  end;
  Check(FTransform.SetOutputType(FOutId, T, 0), 'SetOutputType');
  if Succeeded(FTransform.GetOutputCurrentType(FOutId, Cur)) and (Cur <> nil) then
    T := Cur;
  Check(T.GetUINT64(MF_MT_FRAME_SIZE, Size), 'MF_MT_FRAME_SIZE');
  FFrameW := Integer(Size shr 32);
  FFrameH := Integer(Size and $FFFFFFFF);
  if (FFrameW < 2) or (FFrameH < 2) then
    raise EReachMF.CreateFmt('Bad decoded picture size %d x %d', [FFrameW, FFrameH]);
  // NV12 rows are never bottom-up; a missing stride means "width"
  if Succeeded(T.GetUINT32(MF_MT_DEFAULT_STRIDE, Stride)) and (Integer(Stride) >= FFrameW) then
    FStride := Integer(Stride)
  else
    FStride := FFrameW;
  RefreshOutputInfo;
end;

procedure TDecoderCore.RefreshOutputInfo;
var
  Info: TMFTOutputStreamInfo;
  Need: DWORD;
begin
  FillChar(Info, SizeOf(Info), 0);
  Check(FTransform.GetOutputStreamInfo(FOutId, Info), 'GetOutputStreamInfo');
  FOutFlags := Info.dwFlags;
  FOutAlign := Info.cbAlignment;
  FOutSize := Info.cbSize;
  Need := DWORD(FStride) * DWORD(FFrameH) * 3 div 2;
  if FOutSize < Need then
    FOutSize := Need;
  FOutBuffer := nil;  // the next picture gets a buffer of the new size
end;

procedure TDecoderCore.Close;
begin
  FOutBuffer := nil;
  if FTransform <> nil then
  begin
    FTransform.ProcessMessage(MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
    if FManager <> nil then
      FTransform.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, 0);
    FTransform := nil;
  end;
  if FActivate <> nil then
  begin
    FActivate.ShutdownObject;
    FActivate := nil;
  end;
  FManager := nil;
  FDevice := nil;
  FHardware := False;
end;

/// Graphics-card decoding stopped working (driver reset, too many failed
/// reads): go on in software. The next key frame brings the picture back.
procedure TDecoderCore.FallBackToSoftware;
begin
  FHwNote := 'graphics card decoding failed, now in software';
  Close;
  Open(False);
  FRestarted := True;
end;

/// Reads a picture the graphics card decoded: the sample holds a D3D11
/// texture, which IMF2DBuffer.Lock2D copies into memory. In a mapped NV12
/// texture the UV rows start right after all the texture's Y rows.
function TDecoderCore.CopyHardwarePicture(const ASample: IMFSample; ADest: PByte;
  ADestStride: Integer): Boolean;
var
  Buf: IMFMediaBuffer;
  B2: IMF2DBuffer;
  Dx: IMFDXGIBuffer;
  Tex: ID3D11Texture2D;
  Desc: D3D11_TEXTURE2D_DESC;
  P: PByte;
  Pitch: Longint;
  Rows, W, H: Integer;
begin
  Result := False;
  if Failed(ASample.GetBufferByIndex(0, Buf)) or (Buf = nil) or
     not Supports(Buf, IMF2DBuffer, B2) then
    Exit;
  Rows := FFrameH;
  if Supports(Buf, IMFDXGIBuffer, Dx) and
     Succeeded(Dx.GetResource(ID3D11Texture2D, Tex)) and (Tex <> nil) then
  begin
    Tex.GetDesc(Desc);
    if Integer(Desc.Height) >= FFrameH then
      Rows := Desc.Height;
  end;
  W := FW;
  if W > FFrameW then
    W := FFrameW;
  H := FH;
  if H > FFrameH then
    H := FFrameH;
  if Failed(B2.Lock2D(P, Pitch)) then
    Exit;
  try
    if (P = nil) or (Pitch < W) then
      Exit;
    NV12ToBgra(P, P + NativeInt(Pitch) * Rows, Pitch, W, H, ADest, ADestStride);
    Result := True;
  finally
    B2.Unlock2D;
  end;
end;

/// Drops what the decoder holds after damaged data; the next key frame
/// brings the picture back.
procedure TDecoderCore.Flush;
begin
  FTransform.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
end;

function TDecoderCore.NewOutputSample: IMFSample;
begin
  if FOutBuffer = nil then
    Check(NewBuffer(FOutSize, FOutAlign, FOutBuffer), 'MFCreateMemoryBuffer');
  Check(FOutBuffer.SetCurrentLength(0), 'SetCurrentLength');
  Check(GMFCreateSample(Result), 'MFCreateSample');
  Check(Result.AddBuffer(FOutBuffer), 'AddBuffer');
end;

function TDecoderCore.MakeInputSample(const AData: TBytes): IMFSample;
const
  Duration = OneSecond div 30;  // the decoder does not care; times just increase
var
  Buf: IMFMediaBuffer;
  P: PByte;
  MaxLen, CurLen: DWORD;
begin
  Check(NewBuffer(Length(AData), FInAlign, Buf), 'MFCreateMemoryBuffer');
  Check(Buf.Lock(P, MaxLen, CurLen), 'IMFMediaBuffer.Lock');
  try
    if MaxLen < DWORD(Length(AData)) then
      raise EReachMF.Create('Input buffer too small');
    Move(AData[0], P^, Length(AData));
  finally
    Buf.Unlock;
  end;
  Check(Buf.SetCurrentLength(Length(AData)), 'SetCurrentLength');
  Check(GMFCreateSample(Result), 'MFCreateSample');
  Check(Result.AddBuffer(Buf), 'AddBuffer');
  Check(Result.SetSampleTime(FFrame * Duration), 'SetSampleTime');
  Check(Result.SetSampleDuration(Duration), 'SetSampleDuration');
  Inc(FFrame);
end;

function TDecoderCore.CopyPicture(const ASample: IMFSample; ADest: PByte;
  ADestStride: Integer): Boolean;
var
  Buf: IMFMediaBuffer;
  P: PByte;
  MaxLen, CurLen: DWORD;
  W, H, Stride: Integer;
begin
  if FHardware then
  begin
    Result := CopyHardwarePicture(ASample, ADest, ADestStride);
    Exit;
  end;
  Result := False;
  if Failed(ASample.ConvertToContiguousBuffer(Buf)) or (Buf = nil) then
    Exit;
  W := FW;
  if W > FFrameW then
    W := FFrameW;
  H := FH;
  if H > FFrameH then
    H := FFrameH;
  if Failed(Buf.Lock(P, MaxLen, CurLen)) then
    Exit;
  try
    // The UV plane follows the Y plane; check the whole picture is there. A
    // decoder that announced a wider stride but wrote packed rows (exactly
    // width x height x 1.5 bytes) is read with the width as the stride.
    Stride := FStride;
    if (Int64(CurLen) < Int64(Stride) * FFrameH * 3 div 2) and
       (Int64(CurLen) = Int64(FFrameW) * FFrameH * 3 div 2) then
      Stride := FFrameW;
    if Int64(CurLen) < Int64(Stride) * FFrameH * 3 div 2 then
      Exit;
    NV12ToBgra(P, P + NativeInt(Stride) * FFrameH, Stride, W, H, ADest, ADestStride);
    Result := True;
  finally
    Buf.Unlock;
  end;
end;

/// One ProcessOutput call; AGot tells whether a picture was written to ADest.
function TDecoderCore.PullPicture(ADest: PByte; ADestStride: Integer;
  out AGot: Boolean): HResult;
var
  Buf: TMFTOutputDataBuffer;
  Status: DWORD;
begin
  AGot := False;
  Buf.dwStreamID := FOutId;
  Buf.dwStatus := 0;
  if (FOutFlags and MFT_OUTPUT_STREAM_PROVIDES_SAMPLES) = 0 then
    Buf.pSample := NewOutputSample;
  Status := 0;
  Result := FTransform.ProcessOutput(0, 1, @Buf, Status);
  if Succeeded(Result) and (Buf.pSample <> nil) then
  begin
    AGot := CopyPicture(Buf.pSample, ADest, ADestStride);
    if FHardware then
      if AGot then
        FHwFailures := 0
      else
        Inc(FHwFailures);
  end;
end;

/// Takes out every picture the decoder has ready; the last one ends up in
/// ADest. True when at least one came out.
function TDecoderCore.Drain(ADest: PByte; ADestStride: Integer): Boolean;
var
  Guard: Integer;
  Hr: HResult;
  Got: Boolean;
begin
  Result := False;
  for Guard := 1 to 16 do
  begin
    Hr := PullPicture(ADest, ADestStride, Got);
    if Hr = MF_E_TRANSFORM_STREAM_CHANGE then
    begin
      // First picture, or the picture size changed: pick the output type again
      SelectOutputType;
      Continue;
    end;
    if Hr = MF_E_TRANSFORM_NEED_MORE_INPUT then
      Exit;
    if Failed(Hr) then
    begin
      Flush;
      Exit;
    end;
    if Got then
      Result := True;
  end;
end;

function TDecoderCore.Decode(const AData: TBytes; ADest: PByte; ADestStride: Integer): Boolean;
const
  MaxHwFailures = 3;
var
  Sample: IMFSample;
  Hr: HResult;
begin
  Result := False;
  if (Length(AData) = 0) or (ADest = nil) then
    Exit;
  try
    Sample := MakeInputSample(AData);
    Hr := FTransform.ProcessInput(FInId, Sample, 0);
    if Hr = MF_E_NOTACCEPTING then
    begin
      // Pictures from before are still waiting: take them out first
      Result := Drain(ADest, ADestStride);
      Hr := FTransform.ProcessInput(FInId, Sample, 0);
    end;
    if Failed(Hr) then
    begin
      // On the graphics card a failure here usually means the device is
      // gone (driver update, reset): go on in software
      if FHardware and (Hr <> E_INVALIDARG) then
        FallBackToSoftware
      else
        Flush;
      Exit;
    end;
    if Drain(ADest, ADestStride) then
      Result := True;
    if FHardware and (FHwFailures >= MaxHwFailures) then
    begin
      FallBackToSoftware;
      Result := False;
    end;
  except
    if not FHardware then
      raise;
    FallBackToSoftware;
    Result := False;
  end;
end;

{ TH264Encoder }

constructor TH264Encoder.Create(AWidth, AHeight, AFps, ABitrateKbps: Integer;
  AFavourSpeed: Boolean);
begin
  inherited Create;
  FCore := TEncoderCore.Create(AWidth, AHeight, AFps, ABitrateKbps, AFavourSpeed);
end;

destructor TH264Encoder.Destroy;
begin
  FCore.Free;
  inherited;
end;

function TH264Encoder.Encode(ABgra: PByte; AStride: Integer; AForceKey: Boolean): TBytes;
begin
  Result := TEncoderCore(FCore).Encode(ABgra, AStride, AForceKey);
end;

procedure TH264Encoder.SetBoost(AOn: Boolean);
begin
  TEncoderCore(FCore).SetBoost(AOn);
end;

function TH264Encoder.IsHardware: Boolean;
begin
  Result := TEncoderCore(FCore).FHardware;
end;

function TH264Encoder.EncoderName: string;
begin
  Result := TEncoderCore(FCore).FName;
  // Software: say why, so the log shows whether the graphics card could help
  if not TEncoderCore(FCore).FHardware and (TEncoderCore(FCore).FHwNote <> '') then
    Result := Result + ' - ' + TEncoderCore(FCore).FHwNote;
end;

{ TH264Decoder }

constructor TH264Decoder.Create(AWidth, AHeight: Integer);
begin
  inherited Create;
  FCore := TDecoderCore.Create(AWidth, AHeight);
end;

function TH264Decoder.IsHardware: Boolean;
begin
  Result := TDecoderCore(FCore).FHardware;
end;

function TH264Decoder.DecoderName: string;
begin
  if TDecoderCore(FCore).FHardware then
    Result := 'Microsoft H.264 decoder (graphics card, DXVA)'
  else
  begin
    Result := 'Microsoft H.264 decoder (software)';
    if TDecoderCore(FCore).FHwNote <> '' then
      Result := Result + ' - ' + TDecoderCore(FCore).FHwNote;
  end;
end;

function TH264Decoder.TakeRestarted: Boolean;
begin
  Result := TDecoderCore(FCore).FRestarted;
  TDecoderCore(FCore).FRestarted := False;
end;

destructor TH264Decoder.Destroy;
begin
  FCore.Free;
  inherited;
end;

function TH264Decoder.Decode(const AData: TBytes; ADest: PByte; ADestStride: Integer): Boolean;
begin
  Result := TDecoderCore(FCore).Decode(AData, ADest, ADestStride);
end;

{ TMP4Recorder }

type
  // mfreadwrite.h
  IMFSinkWriter = interface(IUnknown)
    ['{3137F1CD-FE5E-4805-A5D8-FB477448CB3D}']
    function AddStream(const pTargetMediaType: IMFMediaType;
      out pdwStreamIndex: DWORD): HResult; stdcall;
    function SetInputMediaType(dwStreamIndex: DWORD; const pInputMediaType: IMFMediaType;
      const pEncodingParameters: IMFAttributes): HResult; stdcall;
    function BeginWriting: HResult; stdcall;
    function WriteSample(dwStreamIndex: DWORD; const pSample: IMFSample): HResult; stdcall;
    function SendStreamTick(dwStreamIndex: DWORD; llTimestamp: Int64): HResult; stdcall;
    function PlaceMarker(dwStreamIndex: DWORD; pvContext: Pointer): HResult; stdcall;
    function NotifyEndOfSegment(dwStreamIndex: DWORD): HResult; stdcall;
    function Flush(dwStreamIndex: DWORD): HResult; stdcall;
    function Finalize: HResult; stdcall;
    function GetServiceForStream(dwStreamIndex: DWORD; const guidService: TGUID;
      const riid: TGUID; out ppvObject): HResult; stdcall;
    function GetStatistics(dwStreamIndex: DWORD; pStats: Pointer): HResult; stdcall;
  end;

  TMFCreateSinkWriterFromURLFunc = function(pwszOutputURL: PWideChar;
    const pByteStream: IUnknown; const pAttributes: IMFAttributes;
    out ppSinkWriter: IMFSinkWriter): HResult; stdcall;

const
  MFVideoFormat_RGB32: TGUID = '{00000016-0000-0010-8000-00AA00389B71}';

var
  GReadWriteLib: HMODULE;
  GCreateSinkWriter: TMFCreateSinkWriterFromURLFunc;

function LoadReadWrite: Boolean;
var
  Dir: array[0..MAX_PATH] of Char;
  Len: UINT;
  Path: string;
begin
  if GReadWriteLib = 0 then
  begin
    Len := GetSystemDirectory(@Dir[0], Length(Dir));
    if (Len > 0) and (Len < UINT(Length(Dir))) then
    begin
      SetString(Path, PChar(@Dir[0]), Integer(Len));
      GReadWriteLib := LoadLibrary(PChar(Path + '\mfreadwrite.dll'));
      if GReadWriteLib <> 0 then
        @GCreateSinkWriter := GetProcAddress(GReadWriteLib, 'MFCreateSinkWriterFromURL');
    end;
  end;
  Result := Assigned(GCreateSinkWriter);
end;

constructor TMP4Recorder.Create(const AFileName: string; AWidth, AHeight, AFps: Integer);
var
  Writer: IMFSinkWriter;
  OutType, InType: IMFMediaType;
  Kbps: Int64;
begin
  inherited Create;
  FCom := ComEnter;
  if not StartMF or not LoadReadWrite then
    raise EReachMF.Create('Video recording needs Windows Media Foundation');
  Inc(GUsers);
  FCounted := True;
  FWidth := AWidth and not 1;
  FHeight := AHeight and not 1;
  if (FWidth < 16) or (FHeight < 16) then
    raise EReachMF.Create('Picture too small to record');
  if AFps < 1 then
    AFps := 10;
  FDuration := OneSecond div AFps;
  Check(GCreateSinkWriter(PWideChar(AFileName), nil, nil, Writer), 'MFCreateSinkWriterFromURL');

  // What goes into the file: H.264
  Kbps := Int64(FWidth) * FHeight * AFps div 1000 div 5;  // ~0.2 bit per pixel
  if Kbps < 1000 then
    Kbps := 1000;
  Check(GMFCreateMediaType(OutType), 'MFCreateMediaType');
  OutType.SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  OutType.SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
  OutType.SetUINT32(MF_MT_AVG_BITRATE, UInt32(Kbps * 1000));
  OutType.SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  OutType.SetUINT64(MF_MT_FRAME_SIZE, (UInt64(FWidth) shl 32) or UInt64(FHeight));
  OutType.SetUINT64(MF_MT_FRAME_RATE, (UInt64(AFps) shl 32) or 1);
  OutType.SetUINT64(MF_MT_PIXEL_ASPECT_RATIO, (UInt64(1) shl 32) or 1);
  Check(Writer.AddStream(OutType, FStream), 'AddStream');

  // What we hand it: top-down BGRA (RGB32); the sink writer converts
  Check(GMFCreateMediaType(InType), 'MFCreateMediaType');
  InType.SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  InType.SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
  InType.SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  InType.SetUINT32(MF_MT_DEFAULT_STRIDE, UInt32(FWidth * 4));
  InType.SetUINT64(MF_MT_FRAME_SIZE, (UInt64(FWidth) shl 32) or UInt64(FHeight));
  InType.SetUINT64(MF_MT_FRAME_RATE, (UInt64(AFps) shl 32) or 1);
  InType.SetUINT64(MF_MT_PIXEL_ASPECT_RATIO, (UInt64(1) shl 32) or 1);
  Check(Writer.SetInputMediaType(FStream, InType, nil), 'SetInputMediaType');
  Check(Writer.BeginWriting, 'BeginWriting');
  FWriter := Writer;
end;

destructor TMP4Recorder.Destroy;
begin
  try
    Finish;
  except
    // a broken file must not stop the session from closing
  end;
  FWriter := nil;
  if FCounted then
    ReleaseMF;
  if FCom then
    CoUninitialize;
  inherited;
end;

procedure TMP4Recorder.AddFrame(ABgra: PByte; AStride: Integer);
var
  Buffer: IMFMediaBuffer;
  Sample: IMFSample;
  Dst: PByte;
  MaxLen, CurLen: DWORD;
  Row, Size: Integer;
begin
  if FDone or (FWriter = nil) then
    Exit;
  Size := FWidth * FHeight * 4;
  Check(GMFCreateMemoryBuffer(Size, Buffer), 'MFCreateMemoryBuffer');
  Check(Buffer.Lock(Dst, MaxLen, CurLen), 'Lock');
  try
    for Row := 0 to FHeight - 1 do
      Move((ABgra + NativeInt(Row) * AStride)^, (Dst + Row * FWidth * 4)^, FWidth * 4);
  finally
    Buffer.Unlock;
  end;
  Buffer.SetCurrentLength(Size);
  Check(GMFCreateSample(Sample), 'MFCreateSample');
  Sample.AddBuffer(Buffer);
  Sample.SetSampleTime(FFrame * FDuration);
  Sample.SetSampleDuration(FDuration);
  Check((FWriter as IMFSinkWriter).WriteSample(FStream, Sample), 'WriteSample');
  Inc(FFrame);
end;

procedure TMP4Recorder.Finish;
begin
  if FDone or (FWriter = nil) then
    Exit;
  FDone := True;
  (FWriter as IMFSinkWriter).Finalize;
end;

initialization
  BuildTables;

finalization
  // Encoders or decoders still alive (owned by a form freed later) shut Media
  // Foundation down when the last of them goes; see ReleaseMF
  GFinalized := True;
  if GUsers = 0 then
    StopMF;

end.

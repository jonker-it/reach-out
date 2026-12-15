unit ReachD2D;

{ Shows the helped PC's picture, scaled to the session window, on the graphics
  card with Direct2D, instead of GDI's HALFTONE StretchBlt, which works on the
  CPU (about 6 ms for a 1080p picture on a fast PC, much more on a slow one).

  TD2DSurface is a child window that the viewer lays exactly over the picture
  rectangle. It draws through an ID2D1HwndRenderTarget, so the scaled picture
  goes straight to the screen without coming back to the CPU (a GDI-bound
  Direct2D target was measured at 5 ms, no faster than GDI, because of that
  copy back). The surface is transparent to the mouse: clicks, moves and the
  cursor belong to the viewer window under it.

  With Direct2D 1.1 (Windows 8 and later) the smooth view uses high-quality
  cubic filtering, which keeps small text readable when the picture is made
  smaller; on Direct2D 1.0 it is bilinear. On a PC without a usable graphics
  card Direct2D itself falls back to its software renderer (WARP). When
  anything fails, Render returns False and the viewer hides the surface and
  draws with GDI as before; after a few failures in a row it stops trying. }

interface

uses
  Winapi.Windows, Winapi.Messages, System.Types, System.Classes, Vcl.Graphics,
  Vcl.Controls;

type
  TD2DSurface = class(TWinControl)
  private
    FFactory: IUnknown;   // ID2D1Factory
    FTarget: IUnknown;    // ID2D1HwndRenderTarget
    FContext: IUnknown;   // ID2D1DeviceContext (Direct2D 1.1), may be nil
    FBitmap: IUnknown;    // ID2D1Bitmap, the picture on the graphics card
    FBmpW, FBmpH: Integer;
    FTargetW, FTargetH: Integer;
    FSource: TBitmap;     // the viewer's picture; not owned
    FSharp: Boolean;
    FFailures: Integer;
    FDisabled: Boolean;
    FLastError: HRESULT;
    function Setup: Boolean;
    procedure DropTarget;
    procedure Failed;
    procedure WMNCHitTest(var Msg: TWMNCHitTest); message WM_NCHITTEST;
    procedure WMEraseBkgnd(var Msg: TWMEraseBkgnd); message WM_ERASEBKGND;
    procedure WMPaint(var Msg: TWMPaint); message WM_PAINT;
    procedure WMDropFiles(var Msg: TMessage); message WM_DROPFILES;
  protected
    procedure CreateWnd; override;
    procedure DestroyWnd; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    /// Draws ASrc (pf32bit) scaled to the whole surface. ASharp: plain pixels
    /// (nearest neighbour) instead of smooth filtering. False: nothing was
    /// drawn; hide the surface and draw with GDI.
    function Render(ASrc: TBitmap; ASharp: Boolean): Boolean;
    /// True once Direct2D failed too often; the viewer uses GDI from then on.
    property Disabled: Boolean read FDisabled;
    /// 'Direct2D 1.1 (cubic)', 'Direct2D 1.0 (bilinear)' or 'GDI'
    function Describe: string;
    property LastError: HRESULT read FLastError;
  end;

implementation

uses
  System.SysUtils, Winapi.ShellAPI, Winapi.D2D1, Winapi.DxgiFormat;

const
  MaxFailures = 3;
  D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC = 5;

type
  /// ID2D1DeviceContext from d2d1_1.h, declared only up to DrawBitmap. The
  /// placeholders keep the vtable order of the header and are never called.
  ID2D1DeviceContextDraw = interface(ID2D1RenderTarget)
    ['{E8F7FE7A-191C-466D-AD95-975678BDA998}']
    procedure _CreateBitmap; stdcall;
    procedure _CreateBitmapFromWicBitmap; stdcall;
    procedure _CreateColorContext; stdcall;
    procedure _CreateColorContextFromFilename; stdcall;
    procedure _CreateColorContextFromWicColorContext; stdcall;
    procedure _CreateBitmapFromDxgiSurface; stdcall;
    procedure _CreateEffect; stdcall;
    procedure _CreateGradientStopCollection; stdcall;
    procedure _CreateImageBrush; stdcall;
    procedure _CreateBitmapBrush; stdcall;
    procedure _CreateCommandList; stdcall;
    procedure _IsDxgiFormatSupported; stdcall;
    procedure _IsBufferPrecisionSupported; stdcall;
    procedure _GetImageLocalBounds; stdcall;
    procedure _GetImageWorldBounds; stdcall;
    procedure _GetGlyphRunWorldBounds; stdcall;
    procedure _GetDevice; stdcall;
    procedure _SetTarget; stdcall;
    procedure _GetTarget; stdcall;
    procedure _SetRenderingControls; stdcall;
    procedure _GetRenderingControls; stdcall;
    procedure _SetPrimitiveBlend; stdcall;
    procedure _GetPrimitiveBlend; stdcall;
    procedure _SetUnitMode; stdcall;
    procedure _GetUnitMode; stdcall;
    procedure _DrawGlyphRun; stdcall;
    procedure _DrawImage; stdcall;
    procedure _DrawGdiMetafile; stdcall;
    procedure DrawBitmap1(const bitmap: ID2D1Bitmap; destinationRectangle: PD2D1RectF;
      opacity: Single; interpolationMode: Cardinal; sourceRectangle: PD2D1RectF;
      perspectiveTransform: Pointer); stdcall;
  end;

constructor TD2DSurface.Create(AOwner: TComponent);
begin
  inherited;
  ControlStyle := ControlStyle + [csOpaque];
  TabStop := False;
end;

destructor TD2DSurface.Destroy;
begin
  DropTarget;
  FFactory := nil;
  inherited;
end;

procedure TD2DSurface.CreateWnd;
begin
  inherited;
  // Files dropped on the picture go to the viewer (see WMDropFiles)
  DragAcceptFiles(Handle, True);
end;

procedure TD2DSurface.DestroyWnd;
begin
  // The render target belongs to the old window handle
  DropTarget;
  inherited;
end;

procedure TD2DSurface.DropTarget;
begin
  FBitmap := nil;
  FContext := nil;
  FTarget := nil;
  FBmpW := 0;
  FBmpH := 0;
  FTargetW := 0;
  FTargetH := 0;
end;

procedure TD2DSurface.Failed;
begin
  DropTarget;
  Inc(FFailures);
  FDisabled := FFailures >= MaxFailures;
end;

procedure TD2DSurface.WMNCHitTest(var Msg: TWMNCHitTest);
begin
  // The viewer window under the surface gets the mouse
  Msg.Result := HTTRANSPARENT;
end;

procedure TD2DSurface.WMEraseBkgnd(var Msg: TWMEraseBkgnd);
begin
  Msg.Result := 1;
end;

procedure TD2DSurface.WMPaint(var Msg: TWMPaint);
var
  PS: TPaintStruct;
begin
  BeginPaint(Handle, PS);
  try
    if FSource <> nil then
      Render(FSource, FSharp);
  finally
    EndPaint(Handle, PS);
  end;
end;

procedure TD2DSurface.WMDropFiles(var Msg: TMessage);
begin
  if (Parent <> nil) and Parent.HandleAllocated then
    Msg.Result := SendMessage(Parent.Handle, WM_DROPFILES, Msg.WParam, 0)
  else
    DragFinish(HDROP(Msg.WParam));
end;

function TD2DSurface.Setup: Boolean;
var
  Factory: ID2D1Factory;
  Props: TD2D1RenderTargetProperties;
  HwndProps: TD2D1HwndRenderTargetProperties;
  Target: ID2D1HwndRenderTarget;
  Ctx: ID2D1DeviceContextDraw;
  Size: TD2D1SizeU;
begin
  Result := False;
  if FTarget <> nil then
  begin
    Target := FTarget as ID2D1HwndRenderTarget;
    if (FTargetW <> ClientWidth) or (FTargetH <> ClientHeight) then
    begin
      Size.width := ClientWidth;
      Size.height := ClientHeight;
      FLastError := Target.Resize(Size);
      if Winapi.Windows.Failed(FLastError) then
        Exit;
      FTargetW := ClientWidth;
      FTargetH := ClientHeight;
    end;
    Result := True;
    Exit;
  end;
  if FFactory = nil then
  begin
    FLastError := D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,
      IID_ID2D1Factory, nil, Factory);
    if Winapi.Windows.Failed(FLastError) or (Factory = nil) then
      Exit;
    FFactory := Factory;
  end
  else
    Factory := FFactory as ID2D1Factory;
  FillChar(Props, SizeOf(Props), 0);
  Props.&type := D2D1_RENDER_TARGET_TYPE_DEFAULT;  // graphics card, else WARP
  Props.pixelFormat.format := DXGI_FORMAT_B8G8R8A8_UNORM;
  Props.pixelFormat.alphaMode := D2D1_ALPHA_MODE_IGNORE;
  Props.dpiX := 96;  // one unit = one pixel
  Props.dpiY := 96;
  Props.usage := D2D1_RENDER_TARGET_USAGE_NONE;
  Props.minLevel := D2D1_FEATURE_LEVEL_DEFAULT;
  HwndProps.hwnd := Handle;
  HwndProps.pixelSize.width := ClientWidth;
  HwndProps.pixelSize.height := ClientHeight;
  // Never wait for the screen's refresh: the viewer runs on the main thread
  HwndProps.presentOptions := D2D1_PRESENT_OPTIONS_IMMEDIATELY;
  FLastError := Factory.CreateHwndRenderTarget(Props, HwndProps, Target);
  if Winapi.Windows.Failed(FLastError) or (Target = nil) then
    Exit;
  FTarget := Target;
  FTargetW := ClientWidth;
  FTargetH := ClientHeight;
  if Supports(Target, ID2D1DeviceContextDraw, Ctx) then
    FContext := Ctx;
  Result := True;
end;

function TD2DSurface.Describe: string;
begin
  if FDisabled or (FTarget = nil) then
    Result := 'GDI'
  else if FContext <> nil then
    Result := 'Direct2D 1.1 (cubic)'
  else
    Result := 'Direct2D 1.0 (bilinear)';
end;

function TD2DSurface.Render(ASrc: TBitmap; ASharp: Boolean): Boolean;
var
  Target: ID2D1HwndRenderTarget;
  Bmp: ID2D1Bitmap;
  Ctx: ID2D1DeviceContextDraw;
  W, H: Integer;
  P0, P1, Base: PByte;
  Pitch: NativeInt;
  BottomUp: Boolean;
  Size: TD2D1SizeU;
  BmpProps: TD2D1BitmapProperties;
  Src: TD2D1RectU;
  Dst: TD2D1RectF;
  M: TD2D1Matrix3x2F;
  Hr: HRESULT;
begin
  Result := False;
  FSource := ASrc;
  FSharp := ASharp;
  if FDisabled or not HandleAllocated or (ASrc = nil) or
     (ASrc.PixelFormat <> pf32bit) then
    Exit;
  W := ASrc.Width;
  H := ASrc.Height;
  if (W < 2) or (H < 2) or (ClientWidth < 1) or (ClientHeight < 1) then
    Exit;
  try
    if not Setup then
    begin
      Failed;
      Exit;
    end;
    Target := FTarget as ID2D1HwndRenderTarget;

    // The rows of a TBitmap usually lie bottom-up in memory; Direct2D wants a
    // positive row distance, so take the lowest row in memory and turn the
    // picture over while drawing
    P0 := ASrc.ScanLine[0];
    P1 := ASrc.ScanLine[1];
    Pitch := P1 - P0;
    BottomUp := Pitch < 0;
    if BottomUp then
    begin
      Pitch := -Pitch;
      Base := ASrc.ScanLine[H - 1];
    end
    else
      Base := P0;
    if Pitch < W * 4 then
      Exit;

    if (FBitmap = nil) or (FBmpW <> W) or (FBmpH <> H) then
    begin
      FBitmap := nil;
      Size.width := W;
      Size.height := H;
      BmpProps.pixelFormat.format := DXGI_FORMAT_B8G8R8A8_UNORM;
      BmpProps.pixelFormat.alphaMode := D2D1_ALPHA_MODE_IGNORE;
      BmpProps.dpiX := 96;
      BmpProps.dpiY := 96;
      FLastError := Target.CreateBitmap(Size, nil, 0, BmpProps, Bmp);
      if Winapi.Windows.Failed(FLastError) or (Bmp = nil) then
        raise EAbort.Create('');
      FBitmap := Bmp;
      FBmpW := W;
      FBmpH := H;
    end
    else
      Bmp := FBitmap as ID2D1Bitmap;

    Src.left := 0;
    Src.top := 0;
    Src.right := W;
    Src.bottom := H;
    FLastError := Bmp.CopyFromMemory(Src, Base, Cardinal(Pitch));
    if Winapi.Windows.Failed(FLastError) then
      raise EAbort.Create('');

    Dst.left := 0;
    Dst.top := 0;
    Dst.right := FTargetW;
    Dst.bottom := FTargetH;
    Target.BeginDraw;
    FillChar(M, SizeOf(M), 0);
    M._11 := 1;
    if BottomUp then
    begin
      M._22 := -1;
      M._32 := FTargetH;
    end
    else
      M._22 := 1;
    Target.SetTransform(M);
    if ASharp then
      Target.DrawBitmap(Bmp, @Dst, 1, D2D1_BITMAP_INTERPOLATION_MODE_NEAREST_NEIGHBOR, nil)
    else if FContext <> nil then
    begin
      Ctx := FContext as ID2D1DeviceContextDraw;
      Ctx.DrawBitmap1(Bmp, @Dst, 1, D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC, nil, nil);
    end
    else
      Target.DrawBitmap(Bmp, @Dst, 1, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, nil);
    Hr := Target.EndDraw(nil, nil);
    FLastError := Hr;
    if Winapi.Windows.Failed(Hr) then
    begin
      // D2DERR_RECREATE_TARGET (graphics driver reset, sleep) or any other
      // failure: make everything again next time
      Failed;
      Exit;
    end;
    FFailures := 0;
    Result := True;
  except
    Failed;
    Result := False;
  end;
end;

end.

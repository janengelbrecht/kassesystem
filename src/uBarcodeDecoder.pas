{ ==============================================================================
  uBarcodeDecoder.pas — TBarcodeService: QR/Code-128 på TCanvas, USB HID-scanner,
  billed-/kamerascanning og kontekstafhængig scanningsruting
  SRS-POS-LZR-2026-V1.3 · [SEC-QRB-001] [FR-POS-004] [FR-NET-001] [ST-13]

  Lavniveau-algoritmerne ligger i under-units ([ARK-MOD-001]):
    uReedSolomon    — GF(256) og Reed-Solomon kodning/fejlrettelse
    uQRCore         — QR-tabeller, funktionsmønstre og zigzag-rækkefølge
    uQRCode         — QR-generator      uQRDecode — QR-dekoder til billeder
    uCode128        — Code-128 generator og dekoder (returstregkode)
    uBarcodeImaging — PNG/JPG/BMP-indlæsning og OS-kamera-capture (CLI-bro)
  Denne unit samler kassens tre krydsplatform-scanningskilder:
  1. USB HID-scanner (tastaturemulering): THIDScannerBuffer skelner scanner fra
     menneskelig indtastning via tid mellem tegn (<= 60 ms) eller valgfrit
     præfikstegn, og afslutter på Enter.
  2. Billedfil (PNG/JPG/BMP) — TBarcodeService.ScanImageFile.
  3. OS-kamera (ffmpeg/fswebcam/imagesnap) — TBarcodeService.ScanFromCamera.
  Mobilscanner-serveren (uScannerServer) afleverer i hovedtråden til samme
  DispatchCode, som ruter efter aktiv fane (TScreenContext):
    scPOS       : bonnummer/returstregkode -> returdialog, ellers vare -> kurv
    scCatalog   : koden indsættes i aktivt SKU-/stregkodefelt
    scInventory : +1 til aktiv varetilgang/optælling
    POSAUTH:... : medarbejder-QR-badge -> GAuth.LoginWithQR (alle faner)
  ============================================================================== }
unit uBarcodeDecoder;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Graphics,
  uTypes, uQRCore, uQRCode, uCode128, uBarcodeImaging, uDatabaseOps, uAuthPrimitives, uSecurityAuth;

type
  TScanSource = (ssHIDScanner, ssImageFile, ssCamera, ssMobileScanner, ssManual);
  TScanAction = (saNone, saAddProduct, saOpenReturn, saCatalogCode, saInventoryIncrement,
    saBadgeLogin, saUnknownCode);

  TScanResult = record
    Code: String;
    Source: TScanSource;
    Context: TScreenContext;
    Action: TScanAction;
    ProductID: Int64;
    LoginResult: TLoginResult;
    Message: String;
  end;
  TScanEvent = procedure(Sender: TObject; const AResult: TScanResult) of object;
  TCodeEvent = procedure(const ACode: String) of object;

  { USB HID-scanner i tastaturemulering. Formen kalder FeedChar fra KeyPress og
    FeedEnter ved VK_RETURN (med GetTickCount64 som tidsstempel). }
  THIDScannerBuffer = class
  private
    FBuffer: String;
    FFirstTick, FLastTick: QWord;
    FPrefix: Char;
    FCapturing: Boolean;
    FMaxInterKeyMs: Integer;
    FMinLength: Integer;
    FOnCode: TCodeEvent;
  public
    constructor Create;
    procedure Reset;
    { True = tegnet tilhører en scanning og bør ikke nå det fokuserede felt. }
    function FeedChar(AChar: Char; ATick: QWord): Boolean;
    { True = en komplet scanning blev afleveret via OnCode. }
    function FeedEnter(ATick: QWord): Boolean;
    property Prefix: Char read FPrefix write FPrefix;
    property MaxInterKeyMs: Integer read FMaxInterKeyMs write FMaxInterKeyMs;
    property MinLength: Integer read FMinLength write FMinLength;
    property OnCode: TCodeEvent read FOnCode write FOnCode;
  end;

  TBarcodeService = class
  private
    FOps: TDatabaseOps;
    FContext: TScreenContext;
    FHID: THIDScannerBuffer;
    FOnScan: TScanEvent;
    FLast: TScanResult;
    FScanCount: Integer;
    FAutoBadgeLogin: Boolean;
    FCameraDevice: String;
    procedure HIDCode(const ACode: String);
  public
    constructor Create(AOps: TDatabaseOps);
    destructor Destroy; override;
    function IsReceiptNumber(const ACode: String): Boolean;
    function DispatchCode(const ACode: String; ASource: TScanSource): TScanResult;
    function DecodeImageFile(const AFileName: String; out ACode: String; out AFormat: TBarcodeFormat): Boolean;
    function ScanImageFile(const AFileName: String; out AResult: TScanResult): Boolean;
    function ScanFromCamera(out AResult: TScanResult; out AError: String): Boolean;
    property ActiveContext: TScreenContext read FContext write FContext;
    property HID: THIDScannerBuffer read FHID;
    property OnScan: TScanEvent read FOnScan write FOnScan;
    property LastResult: TScanResult read FLast;
    property ScanCount: Integer read FScanCount;
    property AutoBadgeLogin: Boolean read FAutoBadgeLogin write FAutoBadgeLogin;
    property CameraDevice: String read FCameraDevice write FCameraDevice;
  end;

const
  SCAN_ACTION_TEXT: array[TScanAction] of String = ('Ingen handling', 'Vare tilføjet',
    'Returdialog åbnet', 'Kode indsat i varefelt', '+1 registreret', 'QR-badge login', 'Ukendt kode');
  SCAN_SOURCE_TEXT: array[TScanSource] of String = ('USB-scanner', 'Billedfil', 'Kamera',
    'Mobilscanner', 'Manuel');

{ Tegning på TCanvas (skærm, kundedisplay, bonforhåndsvisning). Placering sker
  forholdsmæssigt inden for ARect — ingen faste vindueskoordinater. }
procedure DrawQRMatrix(ACanvas: TCanvas; const ARect: TRect; const M: TQRMatrix; AQuiet: Integer = 4);
procedure DrawQRText(ACanvas: TCanvas; const ARect: TRect; const AText: String; AEcc: TQREcc = qeM);
procedure DrawCode128(ACanvas: TCanvas; const ARect: TRect; const AText: String; AShowText: Boolean = True);

var
  GBarcode: TBarcodeService = nil;

implementation

{ ------------------------------------------------------------------------------
  THIDScannerBuffer
  ------------------------------------------------------------------------------ }

constructor THIDScannerBuffer.Create;
begin
  inherited Create;
  FPrefix := #0;
  FMaxInterKeyMs := 60;
  FMinLength := 3;
end;

procedure THIDScannerBuffer.Reset;
begin
  FBuffer := '';
  FCapturing := False;
  FFirstTick := 0;
  FLastTick := 0;
end;

function THIDScannerBuffer.FeedChar(AChar: Char; ATick: QWord): Boolean;
begin
  Result := False;
  if AChar < ' ' then
    Exit;
  if FPrefix <> #0 then
  begin
    { Præfikstilstand: scanneren sender fx STX/'~' før koden }
    if AChar = FPrefix then
    begin
      FBuffer := '';
      FCapturing := True;
      Exit(True);
    end;
    if FCapturing then
      FBuffer := FBuffer + AChar;
    Exit(FCapturing);
  end;
  { Uden præfiks: for lang pause mellem tegn = menneskelig indtastning }
  if (FBuffer <> '') and (ATick - FLastTick > QWord(FMaxInterKeyMs)) then
    FBuffer := '';
  if FBuffer = '' then
    FFirstTick := ATick;
  FBuffer := FBuffer + AChar;
  FLastTick := ATick;
end;

function THIDScannerBuffer.FeedEnter(ATick: QWord): Boolean;
var
  Code: String;
  AvgMs: Double;
begin
  Result := False;
  Code := Trim(FBuffer);
  if Length(Code) >= FMinLength then
  begin
    if FPrefix <> #0 then
      Result := FCapturing
    else
    begin
      AvgMs := (FLastTick - FFirstTick) / (Length(FBuffer) - 1);
      Result := (AvgMs <= FMaxInterKeyMs) and (ATick - FLastTick <= QWord(FMaxInterKeyMs) * 3);
    end;
  end;
  Reset;
  if Result and Assigned(FOnCode) then
    FOnCode(Code);
end;

{ ------------------------------------------------------------------------------
  TCanvas-tegning
  ------------------------------------------------------------------------------ }

procedure DrawQRMatrix(ACanvas: TCanvas; const ARect: TRect; const M: TQRMatrix; AQuiet: Integer);
var
  Px, OX, OY, X, Y, Total: Integer;
begin
  ACanvas.Brush.Style := bsSolid;
  ACanvas.Brush.Color := clWhite;
  ACanvas.Pen.Style := psClear;
  ACanvas.FillRect(ARect);
  Total := M.Size + 2 * AQuiet;
  Px := Max(1, Min(ARect.Right - ARect.Left, ARect.Bottom - ARect.Top) div Total);
  OX := ARect.Left + (ARect.Right - ARect.Left - Px * Total) div 2 + AQuiet * Px;
  OY := ARect.Top + (ARect.Bottom - ARect.Top - Px * Total) div 2 + AQuiet * Px;
  ACanvas.Brush.Color := clBlack;
  for Y := 0 to M.Size - 1 do
    for X := 0 to M.Size - 1 do
      if M.Modules[Y * M.Size + X] then
        ACanvas.FillRect(Rect(OX + X * Px, OY + Y * Px, OX + (X + 1) * Px, OY + (Y + 1) * Px));
  ACanvas.Pen.Style := psSolid;
end;

procedure DrawQRText(ACanvas: TCanvas; const ARect: TRect; const AText: String; AEcc: TQREcc);
begin
  DrawQRMatrix(ACanvas, ARect, QREncodeText(AText, AEcc));
end;

procedure DrawCode128(ACanvas: TCanvas; const ARect: TRect; const AText: String; AShowText: Boolean);
var
  Mods: TBoolArray;
  Px, OX, BarBottom, TextH, I: Integer;
begin
  Mods := Code128Modules(AText);
  ACanvas.Brush.Style := bsSolid;
  ACanvas.Brush.Color := clWhite;
  ACanvas.Pen.Style := psClear;
  ACanvas.FillRect(ARect);
  Px := Max(1, (ARect.Right - ARect.Left) div (Length(Mods) + 2 * C128_QUIET_MODULES));
  OX := ARect.Left + (ARect.Right - ARect.Left - Px * Length(Mods)) div 2;
  TextH := 0;
  if AShowText then
    TextH := ACanvas.TextHeight('0') + 2;
  BarBottom := ARect.Bottom - TextH;
  ACanvas.Brush.Color := clBlack;
  for I := 0 to High(Mods) do
    if Mods[I] then
      ACanvas.FillRect(Rect(OX + I * Px, ARect.Top, OX + (I + 1) * Px, BarBottom));
  ACanvas.Pen.Style := psSolid;
  if AShowText then
  begin
    ACanvas.Brush.Style := bsClear;
    ACanvas.Font.Color := clBlack;
    ACanvas.TextOut(ARect.Left + (ARect.Right - ARect.Left - ACanvas.TextWidth(AText)) div 2,
      BarBottom + 1, AText);
  end;
end;

{ ------------------------------------------------------------------------------
  TBarcodeService
  ------------------------------------------------------------------------------ }

constructor TBarcodeService.Create(AOps: TDatabaseOps);
begin
  inherited Create;
  FOps := AOps;
  FContext := scPOS;
  FAutoBadgeLogin := True;
  FHID := THIDScannerBuffer.Create;
  FHID.OnCode := @HIDCode;
end;

destructor TBarcodeService.Destroy;
begin
  FHID.Free;
  inherited Destroy;
end;

procedure TBarcodeService.HIDCode(const ACode: String);
begin
  DispatchCode(ACode, ssHIDScanner);
end;

{ Bonnummer/returstregkode: <Terminal-ID>-<mindst 4 cifre>, fx K1-0042, og bonen
  findes som SALE i den elektroniske journal (også fra andre terminaler). }
function TBarcodeService.IsReceiptNumber(const ACode: String): Boolean;
var
  P, I: Integer;
  Prefix, Digits: String;
begin
  Result := False;
  P := LastDelimiter('-', ACode);
  if (P < 2) or (P > 9) then
    Exit;
  Prefix := Copy(ACode, 1, P - 1);
  Digits := Copy(ACode, P + 1, MaxInt);
  if Length(Digits) < 4 then
    Exit;
  for I := 1 to Length(Prefix) do
    if not (Prefix[I] in ['A'..'Z', '0'..'9']) then
      Exit;
  for I := 1 to Length(Digits) do
    if not (Digits[I] in ['0'..'9']) then
      Exit;
  Result := (FOps <> nil) and (FOps.DB.QueryInt64('SELECT COUNT(*) FROM electronic_journal ' +
    'WHERE receipt_no = :p1 AND event_type = ''SALE''', [ACode]) > 0);
end;

function TBarcodeService.DispatchCode(const ACode: String; ASource: TScanSource): TScanResult;
begin
  Result := Default(TScanResult);
  Result.Code := Trim(ACode);
  Result.Source := ASource;
  Result.Context := FContext;
  Result.Action := saUnknownCode;
  if Result.Code = '' then
  begin
    Result.Action := saNone;
    Exit;
  end;
  if Copy(Result.Code, 1, Length(QR_BADGE_PREFIX)) = QR_BADGE_PREFIX then
  begin
    { [SEC-QRB-001] Medarbejder-badge virker fra alle faner og alle kilder }
    Result.Action := saBadgeLogin;
    Result.LoginResult := lrInvalidQR;
    if FAutoBadgeLogin and (GAuth <> nil) then
      Result.LoginResult := GAuth.LoginWithQR(Result.Code);
    Result.Message := LOGIN_RESULT_TEXT[Result.LoginResult];
  end
  else
    case FContext of
      scPOS:
        if IsReceiptNumber(Result.Code) then
          Result.Action := saOpenReturn
        else
        begin
          if FOps <> nil then
            Result.ProductID := FOps.FindProductID(Result.Code);
          if Result.ProductID > 0 then
            Result.Action := saAddProduct;
        end;
      scCatalog:
        Result.Action := saCatalogCode;
      scInventory:
        begin
          if FOps <> nil then
            Result.ProductID := FOps.FindProductID(Result.Code);
          if Result.ProductID > 0 then
            Result.Action := saInventoryIncrement;
        end;
    end;
  if Result.Message = '' then
    Result.Message := SCAN_ACTION_TEXT[Result.Action];
  FLast := Result;
  Inc(FScanCount);
  if Assigned(FOnScan) then
    FOnScan(Self, Result);
end;

function TBarcodeService.DecodeImageFile(const AFileName: String; out ACode: String;
  out AFormat: TBarcodeFormat): Boolean;
begin
  ACode := '';
  AFormat := bfNone;
  try
    Result := DecodeGrayImage(LoadGrayImageFromFile(AFileName), ACode, AFormat);
  except
    on E: Exception do
      Result := False;
  end;
end;

function TBarcodeService.ScanImageFile(const AFileName: String; out AResult: TScanResult): Boolean;
var
  Code: String;
  Fmt: TBarcodeFormat;
begin
  AResult := Default(TScanResult);
  Result := DecodeImageFile(AFileName, Code, Fmt);
  if Result then
    AResult := DispatchCode(Code, ssImageFile)
  else
    AResult.Message := 'Ingen QR-kode eller Code-128 fundet i billedet.';
end;

function TBarcodeService.ScanFromCamera(out AResult: TScanResult; out AError: String): Boolean;
var
  TmpFile, Code: String;
  Fmt: TBarcodeFormat;
begin
  AResult := Default(TScanResult);
  TmpFile := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'pos_camera_capture.jpg';
  Result := CaptureCameraStill(FCameraDevice, TmpFile, AError);
  if not Result then
    Exit;
  Result := DecodeImageFile(TmpFile, Code, Fmt);
  DeleteFile(TmpFile);
  if Result then
    AResult := DispatchCode(Code, ssCamera)
  else
    AError := 'Kamerabilledet indeholdt ingen læsbar kode.';
end;

end.

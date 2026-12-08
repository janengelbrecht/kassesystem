{ ==============================================================================
  uReceiptPrinter.pas — Krydsplatform rå ESC/POS, pengeskuffe og A4-udskrift
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-002] [FR-RPT-003] [LEG-RPT-001] [ST-13]

  Adskiller rå ESC/POS-bytestrømme fra OS-sideopsætning:
  - pmThermal58mm / pmThermal80mm: ESC/POS med CP865-tekst og GS v 0 raster
    (ditheret logo, QR og Code-128). Kanaler:
      Windows : WinSpool (OpenPrinter/StartDocPrinter 'RAW'/WritePrinter) eller
                virtuel COM-port (\\.\COMx) via FPC Serial-unit.
      Linux/macOS : seriel enhed (/dev/ttyUSB*, /dev/ttyACM*, /dev/cu.*) eller
                CUPS raw-kø (lp -d <printer> -o raw), så CUPS ikke konverterer.
      Alle OS : 'file:<sti>' (diagnostik/selvtest).
  - pmStandardA4: LCL TPrinter.Canvas (OS-printerdialog/"Gem som PDF" i Fase 5).
  - pmNoneDigitalOnly: Komplet HTML-kvittering i exports/receipts/.
  Pengeskuffe: impuls #27#112#0#25#250 via printerens RJ11 eller direkte port;
  manuel åbning logges altid som 'DRAWER_OPEN' i journalen.
  Rå bytekanaler (WinSpool, seriel, CUPS, fil) ligger i under-unit uPrinterPorts.
  ============================================================================== }
unit uReceiptPrinter;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Graphics, Printers, uTypes, uMoneyTime, uDatabase, uDatabaseOps,
  uQRDecode, uReceiptData, uDitherImaging, uReceiptDesigner, uCustomerDisplay, uPrinterPorts;

type
  TPrinterSettings = record
    Mode: TPrinterMode;
    PrinterName: String;      { WinSpool-/CUPS-navn, COMx, /dev/... eller file:<sti> }
    BaudRate: Integer;
    DrawerMode: TCashDrawerMode;
    DrawerPort: String;       { kun cdmDirectUSB }
  end;

  TReceiptPrinter = class
  private
    FSettings: TPrinterSettings;
    FDesigner: TReceiptDesigner;
    FLastError, FLastHTMLFile, FOutputDir: String;
  public
    constructor Create(ADesigner: TReceiptDesigner; const ASettings: TPrinterSettings);
    function BuildEscPos(const ADoc: TReceiptDocument; ACut: Boolean = True): RawByteString;
    function SendTo(const ATarget: String; const AData: RawByteString): Boolean;
    function SendRaw(const AData: RawByteString): Boolean;
    function PrintDocument(const ADoc: TReceiptDocument; const AName: String): Boolean;
    function PrintReceipt(const AData: TReceiptData): Boolean;
    function PrintA4(const ADoc: TReceiptDocument): Boolean;
    function OpenDrawer: Boolean;
    function OpenDrawerLogged(AOps: TDatabaseOps; const AReason: String): Boolean;
    function PrintTestPage: Boolean;
    property Settings: TPrinterSettings read FSettings write FSettings;
    property LastError: String read FLastError;
    property LastHTMLFile: String read FLastHTMLFile;
    property OutputDir: String read FOutputDir write FOutputDir;
  end;

const
  DRAWER_PULSE: RawByteString = #27#112#0#25#250;
  ESC_INIT: RawByteString = #27'@';
  ESC_CODEPAGE_PC865: RawByteString = #27't'#5;
  ESC_CUT: RawByteString = #29'V'#66#0;

{ GS v 0 rasterbillede (højst 256 rækker pr. blok af hensyn til printerbuffer). }
function EscPosRaster(const ABits: TBitImage): RawByteString;
function LoadPrinterSettings(ADB: TDatabaseManager): TPrinterSettings;
procedure SavePrinterSettings(ADB: TDatabaseManager; const ASettings: TPrinterSettings);

implementation


function EscPosRaster(const ABits: TBitImage): RawByteString;
var
  BytesPerRow, Y0, Rows, Y, X: Integer;
  B: Byte;
  Chunk: RawByteString;
begin
  Result := '';
  if (ABits.Width = 0) or (ABits.Height = 0) then
    Exit;
  BytesPerRow := (ABits.Width + 7) div 8;
  Y0 := 0;
  while Y0 < ABits.Height do
  begin
    Rows := Min(256, ABits.Height - Y0);
    { GS v 0 m xL xH yL yH d1...dk (m = 0: normal tæthed) }
    Chunk := #29'v0'#0 + Chr(BytesPerRow and $FF) + Chr(BytesPerRow shr 8) +
      Chr(Rows and $FF) + Chr(Rows shr 8);
    for Y := Y0 to Y0 + Rows - 1 do
    begin
      B := 0;
      for X := 0 to BytesPerRow * 8 - 1 do
      begin
        B := B shl 1;
        if (X < ABits.Width) and ABits.Dark[Y * ABits.Width + X] then
          B := B or 1;
        if X and 7 = 7 then
        begin
          Chunk := Chunk + Chr(B);
          B := 0;
        end;
      end;
    end;
    Result := Result + Chunk;
    Inc(Y0, Rows);
  end;
end;

function LoadPrinterSettings(ADB: TDatabaseManager): TPrinterSettings;
begin
  Result.Mode := TPrinterMode(StrToEnumDef(TypeInfo(TPrinterMode), ADB.GetSetting('printer_mode', ''),
    Ord(pmThermal80mm)));
  Result.PrinterName := ADB.GetSetting('printer_name', '');
  Result.BaudRate := ADB.GetSettingInt('printer_baud', 9600);
  Result.DrawerMode := TCashDrawerMode(StrToEnumDef(TypeInfo(TCashDrawerMode),
    ADB.GetSetting('cash_drawer_mode', ''), Ord(cdmPrinterRJ11)));
  Result.DrawerPort := ADB.GetSetting('cash_drawer_port', '');
end;

procedure SavePrinterSettings(ADB: TDatabaseManager; const ASettings: TPrinterSettings);
begin
  ADB.SetSetting('printer_mode', EnumToStr(TypeInfo(TPrinterMode), Ord(ASettings.Mode)));
  ADB.SetSetting('printer_name', ASettings.PrinterName);
  ADB.SetSetting('printer_baud', IntToStr(ASettings.BaudRate));
  ADB.SetSetting('cash_drawer_mode', EnumToStr(TypeInfo(TCashDrawerMode), Ord(ASettings.DrawerMode)));
  ADB.SetSetting('cash_drawer_port', ASettings.DrawerPort);
end;

{ ---------------- TReceiptPrinter ---------------- }

constructor TReceiptPrinter.Create(ADesigner: TReceiptDesigner; const ASettings: TPrinterSettings);
begin
  inherited Create;
  FDesigner := ADesigner;
  FSettings := ASettings;
  FOutputDir := GetExportDir + 'receipts' + PathDelim;
end;

function TReceiptPrinter.BuildEscPos(const ADoc: TReceiptDocument; ACut: Boolean): RawByteString;
const
  ALIGN_CMD: array[TReceiptAlign] of Char = (#0, #1, #2);
var
  I: Integer;
  L: TReceiptLine;
  Size: Byte;
begin
  { ESC @ init, ESC t 5 (PC865 Nordisk), font A/B og linjeafstand ESC 3 n }
  Result := ESC_INIT + ESC_CODEPAGE_PC865;
  if ADoc.FontSize = rfsSmall then
    Result := Result + #27'M'#1
  else
    Result := Result + #27'M'#0;
  Result := Result + #27'3' + Chr(EnsureRange(24 + ADoc.LineSpacingPx, 0, 255));
  for I := 0 to High(ADoc.Lines) do
  begin
    L := ADoc.Lines[I];
    case L.Kind of
      rlText:
        begin
          Size := 0;
          if L.Large or (ADoc.FontSize = rfsLarge) then
            Size := $01;  { dobbelt højde — samme antal tegn pr. linje }
          Result := Result + #27'a' + ALIGN_CMD[L.Align] + #29'!' + Chr(Size) +
            #27'E' + Chr(Ord(L.Bold)) + Utf8ToCP865(L.Text) + #10;
        end;
      rlImage:
        Result := Result + #27'a'#1 + EscPosRaster(L.Image) + #10;
      rlFeed:
        Result := Result + #10;
    end;
  end;
  Result := Result + #27'a'#0#29'!'#0#27'E'#0 + #27'd'#4;
  if ACut then
    Result := Result + ESC_CUT;
end;

function TReceiptPrinter.SendTo(const ATarget: String; const AData: RawByteString): Boolean;
begin
  Result := SendToPrinterTarget(ATarget, AData, FSettings.BaudRate, FLastError);
end;

function TReceiptPrinter.SendRaw(const AData: RawByteString): Boolean;
begin
  Result := SendTo(FSettings.PrinterName, AData);
end;

function TReceiptPrinter.PrintA4(const ADoc: TReceiptDocument): Boolean;
var
  Scale: Double;
  Margin: Integer;
begin
  Result := False;
  try
    if (FSettings.PrinterName <> '') and (Printer.Printers.IndexOf(FSettings.PrinterName) >= 0) then
      Printer.SetPrinter(FSettings.PrinterName);
    Printer.Title := APP_NAME + ' kvittering';
    Printer.BeginDoc;
    try
      { Bonen centreres på A4 i ca. halv sidebredde. }
      Scale := Printer.PageWidth * 0.5 / ADoc.DotWidth;
      Margin := Printer.PageWidth div 4;
      FDesigner.RenderToCanvas(Printer.Canvas, Point(Margin, Printer.PageHeight div 20), ADoc, Scale);
    finally
      Printer.EndDoc;
    end;
    Result := True;
  except
    on E: Exception do
      FLastError := 'A4-udskrift: ' + E.Message;
  end;
end;

function TReceiptPrinter.PrintDocument(const ADoc: TReceiptDocument; const AName: String): Boolean;
var
  SL: TStringList;
begin
  case FSettings.Mode of
    pmThermal58mm, pmThermal80mm: Result := SendRaw(BuildEscPos(ADoc));
    pmStandardA4: Result := PrintA4(ADoc);
  else
    begin
      { Kun digital kvittering: HTML-fil (vises/deles via kvitterings-QR). }
      ForceDirectories(FOutputDir);
      FLastHTMLFile := FOutputDir + StringReplace(AName, PathDelim, '_', [rfReplaceAll]) + '.html';
      SL := TStringList.Create;
      try
        SL.Text := FDesigner.DocumentToHTML(ADoc);
        SL.WriteBOM := False;
        SL.SaveToFile(FLastHTMLFile);
        Result := True;
      finally
        SL.Free;
      end;
    end;
  end;
end;

function TReceiptPrinter.PrintReceipt(const AData: TReceiptData): Boolean;
var
  SavedMode: TPrinterMode;
begin
  { Designeren skal følge printerens fysiske bredde (384/576 dots). }
  SavedMode := FDesigner.PrinterMode;
  FDesigner.PrinterMode := FSettings.Mode;
  try
    FDesigner.RebuildLogo;
    Result := PrintDocument(FDesigner.BuildDocument(AData), AData.ReceiptNo);
  finally
    FDesigner.PrinterMode := SavedMode;
    FDesigner.RebuildLogo;
  end;
end;

function TReceiptPrinter.OpenDrawer: Boolean;
begin
  FLastError := '';
  case FSettings.DrawerMode of
    cdmPrinterRJ11:
      if FSettings.Mode in [pmThermal58mm, pmThermal80mm] then
        Result := SendTo(FSettings.PrinterName, DRAWER_PULSE)
      else
      begin
        FLastError := 'RJ11-skuffe kræver en ESC/POS-bonprinter.';
        Result := False;
      end;
    cdmDirectUSB: Result := SendTo(FSettings.DrawerPort, DRAWER_PULSE);
  else
    Result := True;  { ingen skuffe konfigureret }
  end;
end;

function TReceiptPrinter.OpenDrawerLogged(AOps: TDatabaseOps; const AReason: String): Boolean;
var
  Note: String;
begin
  { [FR-RPT-003] Manuel skuffeåbning logges altid — også når impulsen fejler. }
  Result := OpenDrawer;
  Note := AReason;
  if not Result then
    Note := Note + ' (fejl: ' + FLastError + ')';
  AOps.LogJournalEvent(jetDrawerOpen, 0, Note);
end;

function TReceiptPrinter.PrintTestPage: Boolean;
var
  Doc: TReceiptDocument;
  Gray: TGrayImage;
  X, Y, W: Integer;
  L: TReceiptLine;
begin
  { Testprint: gråtonekile ditheret med Floyd-Steinberg + CP865-tegn + papirkut. }
  if FSettings.Mode = pmThermal58mm then W := 384 else W := 576;
  Gray.Width := W;
  Gray.Height := 96;
  Gray.Pix := nil;
  SetLength(Gray.Pix, W * 96);
  for Y := 0 to 95 do
    for X := 0 to W - 1 do
      Gray.Pix[Y * W + X] := X * 255 div (W - 1);
  Doc := Default(TReceiptDocument);
  Doc.DotWidth := W;
  Doc.CharsPerLine := W div 12;
  Doc.FontSize := rfsNormal;
  SetLength(Doc.Lines, 4);
  L := Default(TReceiptLine);
  L.Kind := rlText;
  L.Align := raCenter;
  L.Bold := True;
  L.Text := APP_NAME + ' ESC/POS testprint';
  Doc.Lines[0] := L;
  L.Bold := False;
  L.Text := 'ÆØÅ æøå é ü  ' + CETNowStr;
  Doc.Lines[1] := L;
  L := Default(TReceiptLine);
  L.Kind := rlImage;
  L.Align := raCenter;
  L.Image := FloydSteinbergDither(Gray, 128, 0);
  Doc.Lines[2] := L;
  L := Default(TReceiptLine);
  L.Kind := rlText;
  L.Text := StringOfChar('=', Doc.CharsPerLine);
  Doc.Lines[3] := L;
  if FSettings.Mode in [pmThermal58mm, pmThermal80mm] then
    Result := SendRaw(BuildEscPos(Doc))
  else
    Result := PrintDocument(Doc, 'testprint');
end;

end.

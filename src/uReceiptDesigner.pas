{ ==============================================================================
  uReceiptDesigner.pas — Bon-editor motor: dithering, ramme og låst lovpligtig kerne
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-001] [LEG-RPT-001] [LEG-TRN-001] [ST-13]

  TReceiptDesigner opbygger en printeruafhængig TReceiptDocument (tekst- og
  rasterlinjer), som uReceiptPrinter omsætter til rå ESC/POS (GS v 0) eller
  TPrinter (A4), og som Bon-editoren (Fane 7) viser i en High-DPI TPaintBox.
  - Logo: PNG/JPG/BMP skaleres proportionalt til printerens dot-bredde
    (384 px ved 58 mm, 576 px ved 80 mm) og konverteres til 1-bit med
    Floyd-Steinberg fejldiffusion (justerbar kontrast og tærskel).
  - Brugerdefineret ramme: header, footer, returregler + Code-128 returstregkode,
    kampagne-QR, skriftstørrelse, linjeafstand, SKU/moms én eller flere linjer.
  - Den LÅSTE kerne (firma, CVR, Terminal-ID + bonnr., CET-tidspunkt, varelinjer
    med fortegn, total, moms, pant, betaling og trænings-/demo-/mellemregnings-
    stempler) bygges altid i kode og kan ikke slås fra via layoutet.
  Under-units ([ARK-MOD-001]): uReceiptData (bondata/dokumentmodel),
  uDitherImaging (skalering + Floyd-Steinberg) og uReceiptRender (tekst/HTML/
  High-DPI TCanvas).
  ============================================================================== }
unit uReceiptDesigner;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Graphics, LazUTF8, sqldb, uTypes, uMoneyTime, uDatabase, uQRCore,
  uQRDecode, uQRCode, uCode128, uBarcodeImaging, uReceiptData, uDitherImaging, uReceiptRender;

type
  TReceiptDesigner = class
  private
    FLayout: TReceiptLayoutConfig;
    FPrinterMode: TPrinterMode;
    FLogoGray: TGrayImage;
    FLogoBits: TBitImage;
    procedure Add(var D: TReceiptDocument; const AText: String; AAlign: TReceiptAlign;
      ALocked: Boolean; ABold: Boolean = False; ALarge: Boolean = False);
    procedure AddWrapped(var D: TReceiptDocument; const AText: String; AAlign: TReceiptAlign;
      ALocked: Boolean; ABold: Boolean = False);
    procedure AddImage(var D: TReceiptDocument; const ABits: TBitImage; ALocked: Boolean);
    procedure AddStamp(var D: TReceiptDocument; const AData: TReceiptData);
    procedure AddCore(var D: TReceiptDocument; const AData: TReceiptData);
  public
    constructor Create;
    function LoadTemplate(ADB: TDatabaseManager; ATemplateID: Int64 = 0): Boolean;
    function SaveTemplate(ADB: TDatabaseManager): Int64;
    function LoadLogo(const AFileName: String): Boolean;
    procedure ClearLogo;
    procedure RebuildLogo;
    function DotWidth: Integer;
    function CharsPerLine: Integer;
    function BuildDocument(const AData: TReceiptData): TReceiptDocument;
    function DocumentToText(const ADoc: TReceiptDocument): String;
    function DocumentToHTML(const ADoc: TReceiptDocument): String;
    function DocumentHeight(const ADoc: TReceiptDocument; AScale: Double): Integer;
    { Tegner bonen (papirbredde = DotWidth * AScale) med øverste venstre hjørne i AOrigin. }
    procedure RenderToCanvas(ACanvas: TCanvas; const AOrigin: TPoint; const ADoc: TReceiptDocument;
      AScale: Double);
    property Layout: TReceiptLayoutConfig read FLayout write FLayout;
    property PrinterMode: TPrinterMode read FPrinterMode write FPrinterMode;
    property LogoBits: TBitImage read FLogoBits;
  end;


{ [LEG-RPT-001] Kontrollerer at alle lovpligtige kernefelter findes og er låst. }
function VerifyLockedCore(const ADoc: TReceiptDocument; const AData: TReceiptData;
  out AMissing: String): Boolean;

implementation

{ ---------------- TReceiptDesigner ---------------- }

constructor TReceiptDesigner.Create;
begin
  inherited Create;
  FLayout := DefaultReceiptLayout;
  FPrinterMode := pmThermal80mm;
end;

function TReceiptDesigner.DotWidth: Integer;
begin
  if FPrinterMode = pmThermal58mm then Result := 384 else Result := 576;
end;

function TReceiptDesigner.CharsPerLine: Integer;
begin
  { Font A: 12 dots/tegn; Font B (rfsSmall): 9 dots/tegn. }
  if FLayout.FontSize = rfsSmall then
    Result := DotWidth div 9
  else
    Result := DotWidth div 12;
end;

function TReceiptDesigner.LoadTemplate(ADB: TDatabaseManager; ATemplateID: Int64): Boolean;
var
  Q: TSQLQuery;
begin
  if ATemplateID <= 0 then
    ATemplateID := ADB.GetSettingInt('active_receipt_template_id', 0);
  Q := ADB.OpenQuery('SELECT id, name, COALESCE(logo_path, ''''), logo_dither_threshold, ' +
    'logo_contrast, header_text, footer_text, return_policy_text, print_return_barcode, ' +
    'COALESCE(campaign_qr_data, ''''), COALESCE(campaign_qr_text, ''''), font_size, ' +
    'line_spacing_px, show_sku, multiline_item_details, show_per_item_vat ' +
    'FROM receipt_templates WHERE id = :p1', [ATemplateID]);
  try
    Result := not Q.EOF;
    if not Result then
      Exit;
    FLayout.TemplateID := Q.Fields[0].AsLargeInt;
    FLayout.TemplateName := Q.Fields[1].AsString;
    FLayout.LogoFilePath := Q.Fields[2].AsString;
    FLayout.LogoDitherThreshold := EnsureRange(Q.Fields[3].AsInteger, 0, 255);
    FLayout.LogoContrast := Q.Fields[4].AsInteger;
    FLayout.HeaderText := Q.Fields[5].AsString;
    FLayout.FooterText := Q.Fields[6].AsString;
    FLayout.ReturnPolicyText := Q.Fields[7].AsString;
    FLayout.PrintReturnBarcode := Q.Fields[8].AsInteger <> 0;
    FLayout.CampaignQRData := Q.Fields[9].AsString;
    FLayout.CampaignQRText := Q.Fields[10].AsString;
    FLayout.FontSize := TReceiptFontSize(StrToEnumDef(TypeInfo(TReceiptFontSize),
      Q.Fields[11].AsString, Ord(rfsNormal)));
    FLayout.LineSpacingPx := Q.Fields[12].AsInteger;
    FLayout.ShowSKU := Q.Fields[13].AsInteger <> 0;
    FLayout.MultiLineItemDetails := Q.Fields[14].AsInteger <> 0;
    FLayout.ShowPerItemVAT := Q.Fields[15].AsInteger <> 0;
  finally
    Q.Free;
  end;
  FPrinterMode := TPrinterMode(StrToEnumDef(TypeInfo(TPrinterMode),
    ADB.GetSetting('printer_mode', ''), Ord(pmThermal80mm)));
  if (FLayout.LogoFilePath = '') or not LoadLogo(FLayout.LogoFilePath) then
    ClearLogo;
end;

function TReceiptDesigner.SaveTemplate(ADB: TDatabaseManager): Int64;
var
  FontText: String;
begin
  FontText := EnumToStr(TypeInfo(TReceiptFontSize), Ord(FLayout.FontSize));
  if FLayout.TemplateID > 0 then
    ADB.ExecSQL('UPDATE receipt_templates SET name = :p1, logo_path = NULLIF(:p2, ''''), ' +
      'logo_dither_threshold = :p3, logo_contrast = :p4, header_text = :p5, footer_text = :p6, ' +
      'return_policy_text = :p7, print_return_barcode = :p8, campaign_qr_data = NULLIF(:p9, ''''), ' +
      'campaign_qr_text = NULLIF(:p10, ''''), font_size = :p11, line_spacing_px = :p12, ' +
      'show_sku = :p13, multiline_item_details = :p14, show_per_item_vat = :p15, ' +
      'updated_at = :p16 WHERE id = :p17',
      [FLayout.TemplateName, FLayout.LogoFilePath, Integer(FLayout.LogoDitherThreshold),
       FLayout.LogoContrast, FLayout.HeaderText, FLayout.FooterText, FLayout.ReturnPolicyText,
       FLayout.PrintReturnBarcode, FLayout.CampaignQRData, FLayout.CampaignQRText, FontText,
       FLayout.LineSpacingPx, FLayout.ShowSKU, FLayout.MultiLineItemDetails,
       FLayout.ShowPerItemVAT, CETNowStr, FLayout.TemplateID])
  else
  begin
    ADB.ExecSQL('INSERT INTO receipt_templates (name, logo_path, logo_dither_threshold, ' +
      'logo_contrast, header_text, footer_text, return_policy_text, print_return_barcode, ' +
      'campaign_qr_data, campaign_qr_text, font_size, line_spacing_px, show_sku, ' +
      'multiline_item_details, show_per_item_vat, updated_at) VALUES (:p1, NULLIF(:p2, ''''), ' +
      ':p3, :p4, :p5, :p6, :p7, :p8, NULLIF(:p9, ''''), NULLIF(:p10, ''''), :p11, :p12, :p13, ' +
      ':p14, :p15, :p16)',
      [FLayout.TemplateName, FLayout.LogoFilePath, Integer(FLayout.LogoDitherThreshold),
       FLayout.LogoContrast, FLayout.HeaderText, FLayout.FooterText, FLayout.ReturnPolicyText,
       FLayout.PrintReturnBarcode, FLayout.CampaignQRData, FLayout.CampaignQRText, FontText,
       FLayout.LineSpacingPx, FLayout.ShowSKU, FLayout.MultiLineItemDetails,
       FLayout.ShowPerItemVAT, CETNowStr]);
    FLayout.TemplateID := ADB.LastInsertID;
  end;
  ADB.SetSetting('active_receipt_template_id', IntToStr(FLayout.TemplateID));
  Result := FLayout.TemplateID;
end;

function TReceiptDesigner.LoadLogo(const AFileName: String): Boolean;
begin
  Result := False;
  if not FileExists(AFileName) then
    Exit;
  try
    FLogoGray := LoadGrayImageFromFile(AFileName, 2400);
  except
    Exit;
  end;
  FLayout.LogoFilePath := AFileName;
  RebuildLogo;
  Result := FLogoGray.Width > 0;
end;

procedure TReceiptDesigner.ClearLogo;
begin
  FLogoGray := Default(TGrayImage);
  FLogoBits := Default(TBitImage);
  FLayout.LogoFilePath := '';
end;

procedure TReceiptDesigner.RebuildLogo;
begin
  { Proportional skalering til printerens fysiske bredde + 1-bit dithering. }
  if FLogoGray.Width = 0 then
    Exit;
  FLogoBits := FloydSteinbergDither(ScaleGrayToWidth(FLogoGray, DotWidth),
    FLayout.LogoDitherThreshold, FLayout.LogoContrast);
end;

procedure TReceiptDesigner.Add(var D: TReceiptDocument; const AText: String; AAlign: TReceiptAlign;
  ALocked: Boolean; ABold: Boolean; ALarge: Boolean);
var
  L: TReceiptLine;
begin
  L := Default(TReceiptLine);
  L.Kind := rlText;
  L.Text := AText;
  L.Align := AAlign;
  L.Locked := ALocked;
  L.Bold := ABold;
  L.Large := ALarge;
  SetLength(D.Lines, Length(D.Lines) + 1);
  D.Lines[High(D.Lines)] := L;
end;

procedure TReceiptDesigner.AddWrapped(var D: TReceiptDocument; const AText: String;
  AAlign: TReceiptAlign; ALocked: Boolean; ABold: Boolean);
var
  Src: TStringList;
  I: Integer;
  Para, Line, Word: String;
  Words: TStringArray;
begin
  if Trim(AText) = '' then
    Exit;
  Src := TStringList.Create;
  try
    Src.Text := AText;
    for I := 0 to Src.Count - 1 do
    begin
      Para := Src[I];
      Line := '';
      Words := Para.Split([' ']);
      for Word in Words do
        if Line = '' then
          Line := Word
        else if UTF8Length(Line) + 1 + UTF8Length(Word) <= D.CharsPerLine then
          Line := Line + ' ' + Word
        else
        begin
          Add(D, Line, AAlign, ALocked, ABold);
          Line := Word;
        end;
      Add(D, Line, AAlign, ALocked, ABold);
    end;
  finally
    Src.Free;
  end;
end;

procedure TReceiptDesigner.AddImage(var D: TReceiptDocument; const ABits: TBitImage; ALocked: Boolean);
var
  L: TReceiptLine;
begin
  if ABits.Width = 0 then
    Exit;
  L := Default(TReceiptLine);
  L.Kind := rlImage;
  L.Align := raCenter;
  L.Image := ABits;
  L.Locked := ALocked;
  SetLength(D.Lines, Length(D.Lines) + 1);
  D.Lines[High(D.Lines)] := L;
end;

procedure TReceiptDesigner.AddStamp(var D: TReceiptDocument; const AData: TReceiptData);
begin
  { [LEG-RPT-001] pkt. 6 — særlige markeringer øverst og nederst. }
  if AData.Kind = rkTraining then
    AddWrapped(D, STAMP_TRAINING, raCenter, True, True);
  if AData.IsDemo then
    AddWrapped(D, STAMP_DEMO, raCenter, True, True);
  if AData.Kind = rkProforma then
    AddWrapped(D, STAMP_PROFORMA, raCenter, True, True);
end;

procedure TReceiptDesigner.AddCore(var D: TReceiptDocument; const AData: TReceiptData);
var
  W, I, Sign: Integer;
  Sep, Stamp, Dt, Left: String;
  It: TCartItem;
begin
  W := D.CharsPerLine;
  Sep := StringOfChar('-', W);
  { 1. Virksomhedens oplysninger }
  Add(D, AData.CompanyName, raCenter, True, True, True);
  AddWrapped(D, AData.CompanyAddress, raCenter, True);
  Add(D, 'CVR: ' + AData.CompanyCVR, raCenter, True);
  Add(D, Sep, raLeft, True);
  { 2. Terminal-ID, fortløbende nummer og dansk normaltid (CET) }
  Stamp := AData.Timestamp;
  Dt := Copy(Stamp, 9, 2) + '-' + Copy(Stamp, 6, 2) + '-' + Copy(Stamp, 1, 4) + ' ' +
    Copy(Stamp, 12, 8) + ' CET';
  Add(D, TwoCol('Bon: ' + AData.ReceiptNo, 'Terminal: ' + AData.TerminalID, W), raLeft, True);
  Add(D, 'Dato: ' + Dt, raLeft, True);
  if AData.OrderNo <> '' then
    Add(D, 'Ordre: ' + AData.OrderNo, raLeft, True);
  if AData.CashierName <> '' then
    Add(D, 'Ekspedient: ' + AData.CashierName, raLeft, True);
  if AData.Buyer.IsB2B then
  begin
    Add(D, 'Køber: ' + AData.Buyer.CompanyName, raLeft, True);
    Add(D, 'Købers CVR: ' + AData.Buyer.CVR, raLeft, True);
  end;
  { 3. Varelinjer med tydelig sektionering og eksplicit fortegn }
  if AData.Kind = rkRefund then
  begin
    Sign := -1;
    Add(D, Sep, raLeft, True);
    Add(D, '*** RETURVARER (-) ***', raCenter, True, True);
    Add(D, 'Retur af bon: ' + AData.RefundOfReceiptNo, raLeft, True);
  end
  else
  begin
    Sign := 1;
    Add(D, Sep, raLeft, True);
    Add(D, 'VARER', raCenter, True, True);
  end;
  for I := 0 to High(AData.Items) do
  begin
    It := AData.Items[I];
    Left := FormatFloat('0.###', It.Qty, DanishFormatSettings) + ' x ' + It.Name;
    if FLayout.MultiLineItemDetails then
    begin
      Add(D, FitLeft(Left, W), raLeft, True);
      Add(D, TwoCol('  ' + FormatFloat('0.###', It.Qty, DanishFormatSettings) + ' x ' +
        FormatOre(It.UnitPriceOre + It.ModifierPriceOre), SignedOre(CartItemLineOre(It), Sign), W), raLeft, True);
      if It.ModifiersText <> '' then
        Add(D, FitLeft('  + ' + It.ModifiersText, W), raLeft, True);
      if FLayout.ShowSKU and (It.SKU <> '') then
        Add(D, FitLeft('  Varenr: ' + It.SKU, W), raLeft, True);
      if FLayout.ShowPerItemVAT then
        Add(D, TwoCol('  heraf moms', SignedOre(CartItemVatOre(It), Sign), W), raLeft, True);
    end
    else
    begin
      if It.ModifiersText <> '' then
        Left := Left + ' +' + It.ModifiersText;
      if FLayout.ShowSKU and (It.SKU <> '') then
        Left := Left + ' [' + It.SKU + ']';
      if FLayout.ShowPerItemVAT then
        Left := Left + ' m:' + SignedOre(CartItemVatOre(It), Sign);
      Add(D, TwoCol(Left, SignedOre(CartItemLineOre(It), Sign), W), raLeft, True);
    end;
    if It.DepositOre <> 0 then
      Add(D, TwoCol('  Pant (momsfrit)', SignedOre(CartItemDepositOre(It), Sign), W), raLeft, True);
  end;
  { 4. Total, moms og momsfrit pant }
  Add(D, Sep, raLeft, True);
  Add(D, TwoCol('TOTAL DKK', FormatOre(AData.TotalOre), W), raLeft, True, True, True);
  Add(D, TwoCol('Heraf moms 25%', FormatOre(AData.VatOre), W), raLeft, True);
  if AData.DepositOre <> 0 then
    Add(D, TwoCol('Heraf pant (momsfrit)', FormatOre(AData.DepositOre), W), raLeft, True);
  { 5. Betalingsmiddel }
  if AData.Kind <> rkProforma then
  begin
    Add(D, TwoCol('Betalt med:', PAYMENT_LABELS[AData.Method], W), raLeft, True);
    if AData.Method = pmSplitCashMobilePay then
    begin
      Add(D, TwoCol('  Kontant', FormatOre(AData.TotalOre - AData.MobilePayOre), W), raLeft, True);
      Add(D, TwoCol('  MobilePay', FormatOre(AData.MobilePayOre), W), raLeft, True);
    end;
    if AData.CashReceivedOre <> 0 then
      Add(D, TwoCol('Modtaget kontant', FormatOre(AData.CashReceivedOre), W), raLeft, True);
    if AData.ChangeOre <> 0 then
      Add(D, TwoCol('Byttepenge', FormatOre(AData.ChangeOre), W), raLeft, True);
  end;
  Add(D, Sep, raLeft, True);
end;

function TReceiptDesigner.BuildDocument(const AData: TReceiptData): TReceiptDocument;
var
  M: TQRMatrix;
  ModPx, ModW: Integer;
  Img: TGrayImage;
begin
  Result := Default(TReceiptDocument);
  Result.DotWidth := DotWidth;
  Result.CharsPerLine := CharsPerLine;
  Result.FontSize := FLayout.FontSize;
  Result.LineSpacingPx := FLayout.LineSpacingPx;
  AddStamp(Result, AData);
  { Ramme (frit redigerbar): logo og header }
  AddImage(Result, FLogoBits, False);
  AddWrapped(Result, FLayout.HeaderText, raCenter, False);
  { Den låste lovpligtige kerne }
  AddCore(Result, AData);
  { Ramme: returregler + Code-128 returstregkode (kun ægte salg) }
  AddWrapped(Result, FLayout.ReturnPolicyText, raCenter, False);
  if FLayout.PrintReturnBarcode and (AData.Kind = rkSale) and (AData.ReceiptNo <> '') then
  begin
    ModW := 2;
    if (Length(Code128Modules(AData.ReceiptNo)) + 20) * 2 > Result.DotWidth then
      ModW := 1;
    AddImage(Result, GrayToBits(Code128RenderGray(AData.ReceiptNo, ModW, 64)), False);
    Add(Result, AData.ReceiptNo, raCenter, False);
  end;
  { Ramme: kampagne-QR og digital kvitterings-QR }
  if FLayout.CampaignQRData <> '' then
  begin
    M := QREncodeText(FLayout.CampaignQRData, qeM);
    ModPx := EnsureRange((Result.DotWidth div 2) div (M.Size + 8), 2, 8);
    Img := QRRenderGray(M, ModPx, 4);
    AddImage(Result, GrayToBits(Img), False);
    AddWrapped(Result, FLayout.CampaignQRText, raCenter, False);
  end;
  if AData.ReceiptQRPayload <> '' then
  begin
    M := QREncodeText(AData.ReceiptQRPayload, qeM);
    ModPx := EnsureRange((Result.DotWidth div 2) div (M.Size + 8), 2, 8);
    AddImage(Result, GrayToBits(QRRenderGray(M, ModPx, 4)), False);
    Add(Result, 'Digital kvittering', raCenter, False);
  end;
  AddWrapped(Result, FLayout.FooterText, raCenter, False);
  AddStamp(Result, AData);
end;

function TReceiptDesigner.DocumentToText(const ADoc: TReceiptDocument): String;
begin
  Result := ReceiptDocumentToText(ADoc);
end;

function TReceiptDesigner.DocumentToHTML(const ADoc: TReceiptDocument): String;
begin
  Result := ReceiptDocumentToHTML(ADoc);
end;

function TReceiptDesigner.DocumentHeight(const ADoc: TReceiptDocument; AScale: Double): Integer;
begin
  Result := ReceiptDocumentHeight(ADoc, AScale);
end;

procedure TReceiptDesigner.RenderToCanvas(ACanvas: TCanvas; const AOrigin: TPoint;
  const ADoc: TReceiptDocument; AScale: Double);
begin
  RenderReceiptDocument(ACanvas, AOrigin, ADoc, AScale);
end;

function VerifyLockedCore(const ADoc: TReceiptDocument; const AData: TReceiptData;
  out AMissing: String): Boolean;
var
  Locked: String;
  I, StampCount: Integer;
  procedure Need(const AText, AName: String);
  begin
    if (AText = '') or (Pos(AText, Locked) = 0) then
      AMissing := AMissing + AName + '; ';
  end;
begin
  AMissing := '';
  Locked := '';
  StampCount := 0;
  for I := 0 to High(ADoc.Lines) do
    if (ADoc.Lines[I].Kind = rlText) and ADoc.Lines[I].Locked then
    begin
      Locked := Locked + ADoc.Lines[I].Text + #10;
      if Pos('***', ADoc.Lines[I].Text) = 1 then
        Inc(StampCount);
    end;
  Need(AData.CompanyName, 'firmanavn');
  Need('CVR: ' + AData.CompanyCVR, 'CVR');
  Need('Bon: ' + AData.ReceiptNo, 'bonnummer');
  Need('Terminal: ' + AData.TerminalID, 'Terminal-ID');
  Need(' CET', 'tidspunkt');
  Need('TOTAL DKK', 'total');
  Need('Heraf moms', 'moms');
  if AData.Kind <> rkProforma then
    Need(PAYMENT_LABELS[AData.Method], 'betalingsmiddel');
  if AData.Buyer.IsB2B then
    Need('Købers CVR: ' + AData.Buyer.CVR, 'købers CVR');
  if AData.Kind = rkRefund then
    Need('RETURVARER (-)', 'retursektion');
  for I := 0 to High(AData.Items) do
    Need(UTF8Copy(AData.Items[I].Name, 1, 10), 'vare ' + AData.Items[I].Name);
  { Stempler skal stå både øverst og nederst. }
  if (AData.Kind in [rkTraining, rkProforma]) or AData.IsDemo then
  begin
    if AData.Kind = rkTraining then Need('TRÆNINGSBON', 'træningsstempel');
    if AData.IsDemo then Need('DEMO-BON', 'demostempel');
    if AData.Kind = rkProforma then Need('MELLEMREGNING', 'mellemregningsstempel');
    if StampCount < 2 then
      AMissing := AMissing + 'stempel top+bund; ';
  end;
  Result := AMissing = '';
end;

end.

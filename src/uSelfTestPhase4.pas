{ ==============================================================================
  uSelfTestPhase4.pas — Fase 4-kontroller til systemtjekket (SRS-POS-LZR-2026-V1.3)
  [ST-06] CSV-vareimport (ny + opdatering + afvist linje) og genbestillingsadvarsel
  [ST-10] X-rapport (logges, nulstiller ikke) og Z-rapport med kassedifference
  [ST-11] CSV til Dinero Pro/Starter, Billy, e-conomic, Numina, WebFinance og
          Dynaccount: BOM, header, DD-MM-YYYY, decimalkomma, K1-bilag, 0,00-balance
          samt "Tast-selv" samleoversigt
  [ST-12] 5-faneblades SpreadsheetML med =SUM(), SAF-T XML (registerID, alle
          journalrækker, signaturer) og OIOUBL 2.1 / Peppol BIS 3.0 rundtur
  [ST-13] Floyd-Steinberg dithering, låst lovpligtig kerne (salg/B2B/træning/
          demo/mellemregning), Code-128 returstregkode + kampagne-QR dekodet fra
          bonens raster, ESC/POS (ESC @, PC865, GS v 0, kut) og skuffeimpuls
  [ST-15] CP865 (ÆØÅæøåéü), præcis 2x20 linjeformat, ESC/POS + CD5220-rammer,
          frakoblet seriel port uden fejl og sekundær skærm (skjult vindue)
  Alt kører i en isoleret testdatabase i ATmpDir.
  ============================================================================== }
unit uSelfTestPhase4;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, LazUTF8, uTypes, uMoneyTime, uDatabase, uOpsCatalog, uDatabaseOps,
  uQRDecode, uCode128, uSelfTestPhase3, uDisplayVFD, uCustomerDisplay, uReceiptData,
  uDitherImaging, uReceiptDesigner, uPrinterPorts, uReceiptPrinter, uAccountingVouchers,
  uExportAccounting, uEInvoiceUBL, uExportReports;

procedure RunPhase4SelfCheck(ACheck: TSelfCheckProc; const ATmpDir: String);

implementation

function Items1(AOps: TDatabaseOps; const ASKU: String; AQty: Double): TCartItemArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := AOps.LoadCartItem(AOps.FindProductID(ASKU), AQty);
end;

function Items2(AOps: TDatabaseOps; const A, B: String): TCartItemArray;
begin
  Result := Items1(AOps, A, 1);
  SetLength(Result, 2);
  Result[1] := AOps.LoadCartItem(AOps.FindProductID(B), 1);
end;

function FileText(const AFileName: String): String;
var
  SL: TStringList;
begin
  Result := '';
  if not FileExists(AFileName) then
    Exit;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(AFileName);
    Result := SL.Text;
  finally
    SL.Free;
  end;
end;

function FileBytes(const AFileName: String): RawByteString;
var
  FS: TFileStream;
begin
  Result := '';
  if not FileExists(AFileName) then
    Exit;
  FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then
      FS.ReadBuffer(Result[1], FS.Size);
  finally
    FS.Free;
  end;
end;

function CountOf(const ANeedle, AHay: String): Integer;
var
  P: Integer;
begin
  Result := 0;
  P := Pos(ANeedle, AHay);
  while P > 0 do
  begin
    Inc(Result);
    P := Pos(ANeedle, AHay, P + Length(ANeedle));
  end;
end;

{ [ST-11] Parser en eksporteret CSV og kontrollerer format og 0,00-balance pr. bilag. }
function VerifyCSV(const AFileName: String; ATarget: TAccountingTarget; out AMsg: String): Boolean;
var
  Raw: RawByteString;
  SL, Vouchers: TStringList;
  F: TStringArray;
  I, Idx, AmtCol: Integer;
  Amount, Credit: Int64;
  Sums: array of Int64;
  SalesCode: Boolean;
begin
  AMsg := '';
  Raw := FileBytes(AFileName);
  if Copy(Raw, 1, 3) <> UTF8_BOM then
    AMsg := AMsg + 'mangler BOM; ';
  SL := TStringList.Create;
  Vouchers := TStringList.Create;
  try
    SL.Text := Copy(Raw, 4, MaxInt);
    if (SL.Count < 2) or (SL[0] <> CSV_HEADERS[ATarget]) then
      AMsg := AMsg + 'forkert header; ';
    Sums := nil;
    SalesCode := False;
    AmtCol := 5;  { Beløb (Billy: Debet; Kredit i kolonne 6) }
    for I := 1 to SL.Count - 1 do
    begin
      F := SplitCSVLine(SL[I], ';');
      if Length(F) < 7 then
      begin
        AMsg := AMsg + Format('linje %d for kort; ', [I + 1]);
        Continue;
      end;
      if (Length(F[0]) <> 10) or (F[0][3] <> '-') or (F[0][6] <> '-') then
        AMsg := AMsg + 'dato ikke DD-MM-YYYY; ';
      if Copy(F[1], 1, 3) <> 'K1-' then
        AMsg := AMsg + 'bilag uden Terminal-ID; ';
      if (Pos('.', F[AmtCol]) > 0) or ((Length(F) > 6) and (Pos('.', F[6]) > 0)) then
        AMsg := AMsg + 'punktum i beløb; ';
      if F[4] = SALES_VAT_CODES[ATarget] then
        SalesCode := True;
      Amount := 0;
      Credit := 0;
      ParseOre(F[AmtCol], Amount);
      if ATarget = atBilly then
      begin
        ParseOre(F[6], Credit);
        Amount := Amount - Credit;
      end;
      Idx := Vouchers.IndexOf(F[1]);
      if Idx < 0 then
      begin
        Idx := Vouchers.Add(F[1]);
        SetLength(Sums, Vouchers.Count);
        Sums[Idx] := 0;
      end;
      Inc(Sums[Idx], Amount);
    end;
    for I := 0 to Vouchers.Count - 1 do
      if Sums[I] <> 0 then
        AMsg := AMsg + Format('bilag %s = %s; ', [Vouchers[I], FormatCSVAmount(Sums[I])]);
    if not SalesCode then
      AMsg := AMsg + 'salgsmomskode mangler; ';
    if Vouchers.Count < 2 then
      AMsg := AMsg + 'for få bilag; ';
    if AMsg = '' then
      AMsg := Format('%d linjer, %d bilag i balance', [SL.Count - 1, Vouchers.Count]);
    Result := Pos(';', AMsg) = 0;
  finally
    Vouchers.Free;
    SL.Free;
  end;
end;

function DocHasCode(const ADoc: TReceiptDocument; const AExpected: String; AQR: Boolean): Boolean;
var
  I: Integer;
  Txt: String;
begin
  Result := False;
  for I := 0 to High(ADoc.Lines) do
    if ADoc.Lines[I].Kind = rlImage then
    begin
      if AQR then
        Result := QRDecodeGray(BitsToGray(ADoc.Lines[I].Image), Txt) and (Txt = AExpected)
      else
        Result := Code128DecodeGray(BitsToGray(ADoc.Lines[I].Image), Txt) and (Txt = AExpected);
      if Result then
        Exit;
    end;
end;

function DarkRatio(const B: TBitImage): Double;
var
  I, N: Integer;
begin
  N := 0;
  for I := 0 to High(B.Dark) do
    if B.Dark[I] then
      Inc(N);
  Result := N / Max(1, Length(B.Dark));
end;

function FlatGray(AW, AH: Integer; AValue: Byte): TGrayImage;
begin
  Result.Width := AW;
  Result.Height := AH;
  Result.Pix := nil;
  SetLength(Result.Pix, AW * AH);
  FillChar(Result.Pix[0], AW * AH, AValue);
end;

procedure CheckReceipts(ACheck: TSelfCheckProc; Ops: TDatabaseOps; const ATmpDir, AB2BReceipt: String);
var
  Des: TReceiptDesigner;
  Prn: TReceiptPrinter;
  PS: TPrinterSettings;
  L: TReceiptLayoutConfig;
  D: TReceiptData;
  Doc: TReceiptDocument;
  Miss, Miss2, Miss3, Miss4, OutFile, TrainNo, ProNo: String;
  Bin: RawByteString;
  Bits: TBitImage;
  I: Integer;
  Ok: Boolean;
begin
  { Floyd-Steinberg: 50 % grå -> ca. halvdelen sorte prikker, hvid/sort rene. }
  Bits := FloydSteinbergDither(FlatGray(64, 64, 128), 128, 0);
  ACheck('ST-13', 'Floyd-Steinberg 1-bit dithering (50 % grå, hvid, sort, kontrast) og skalering til 576 px',
    InRange(DarkRatio(Bits), 0.45, 0.55) and (DarkRatio(FloydSteinbergDither(FlatGray(16, 16, 255), 128, 0)) = 0) and
    (DarkRatio(FloydSteinbergDither(FlatGray(16, 16, 0), 128, 0)) = 1) and
    (DarkRatio(FloydSteinbergDither(FlatGray(64, 64, 160), 128, 100)) < DarkRatio(FloydSteinbergDither(
    FlatGray(64, 64, 160), 128, 0))) and (ScaleGrayToWidth(FlatGray(1000, 500, 90), 576).Height = 288),
    FormatFloat('0.000', DarkRatio(Bits)));

  Des := TReceiptDesigner.Create;
  try
    Des.LoadTemplate(Ops.DB);
    { Låst kerne: layoutet tømmes helt — kernen skal stadig være komplet. }
    L := Des.Layout;
    L.HeaderText := '';
    L.FooterText := '';
    L.ReturnPolicyText := '';
    L.PrintReturnBarcode := False;
    L.CampaignQRData := '';
    L.ShowSKU := False;
    Des.Layout := L;
    D := ReceiptDataFromJournal(Ops.DB, AB2BReceipt);
    Ok := VerifyLockedCore(Des.BuildDocument(D), D, Miss);
    Ops.TrainingMode := True;
    TrainNo := Ops.CompleteSale(Items1(Ops, 'FADOEL-05', 1), EmptyBuyerInfo, pmCash, 5000, 0).ReceiptNo;
    ProNo := Ops.LogProformaPrint(Items1(Ops, 'TSHIRT-S', 1));
    Ops.TrainingMode := False;
    D := ReceiptDataFromJournal(Ops.DB, TrainNo);
    Ok := Ok and VerifyLockedCore(Des.BuildDocument(D), D, Miss2) and (D.Kind = rkTraining);
    D := ReceiptDataFromJournal(Ops.DB, ProNo);
    Ok := Ok and VerifyLockedCore(Des.BuildDocument(D), D, Miss3) and (D.Kind = rkProforma);
    D := ReceiptDataFromJournal(Ops.DB, AB2BReceipt);
    D.IsDemo := True;
    Ok := Ok and VerifyLockedCore(Des.BuildDocument(D), D, Miss4);
    ACheck('ST-13', 'Låst lovpligtig kerne: firma/CVR, K1-bonnr., CET, varer, moms, betaling, købers CVR, ' +
      'trænings-/demo-/mellemregningsstempel top+bund', Ok, Miss + Miss2 + Miss3 + Miss4);

    { Ramme: Code-128 returstregkode og kampagne-QR dekodes fra bonens raster. }
    L.PrintReturnBarcode := True;
    L.CampaignQRData := 'https://forening.dk/klub?kode=BON10';
    L.CampaignQRText := 'Bliv medlem!';
    Des.Layout := L;
    D := ReceiptDataFromJournal(Ops.DB, AB2BReceipt);
    Doc := Des.BuildDocument(D);
    ACheck('ST-13', 'Code-128 returstregkode (' + AB2BReceipt + ') og kampagne-QR genereret og dekodet',
      DocHasCode(Doc, AB2BReceipt, False) and DocHasCode(Doc, L.CampaignQRData, True), '');

    { 58 mm: 384 dots og maks. 32 tegn pr. linje. }
    Des.PrinterMode := pmThermal58mm;
    Doc := Des.BuildDocument(D);
    Ok := (Doc.DotWidth = 384) and (Doc.CharsPerLine = 32);
    for I := 0 to High(Doc.Lines) do
      if (Doc.Lines[I].Kind = rlText) and (UTF8Length(Doc.Lines[I].Text) > 32) then
        Ok := False;
    ACheck('ST-13', '58 mm-layout: 384 dots, ingen tekstlinje over 32 tegn', Ok, '');

    { ESC/POS til fil-kanal + skuffeimpuls og DRAWER_OPEN-journal. }
    OutFile := ATmpDir + 'escpos_test.bin';
    DeleteFile(OutFile);
    PS.Mode := pmThermal80mm;
    PS.PrinterName := 'file:' + OutFile;
    PS.BaudRate := 9600;
    PS.DrawerMode := cdmPrinterRJ11;
    PS.DrawerPort := '';
    Prn := TReceiptPrinter.Create(Des, PS);
    try
      Ok := Prn.PrintReceipt(ReceiptDataFromJournal(Ops.DB, 'K1-0001'));
      Ok := Ok and Prn.OpenDrawerLogged(Ops, 'Selvtest manuel skuffeåbning');
      Bin := FileBytes(OutFile);
      ACheck('ST-13', 'ESC/POS: ESC @ + PC865, GS v 0 raster, CP865 "ø", papirkut og RJ11-impuls #27#112#0#25#250',
        Ok and (Copy(Bin, 1, 5) = ESC_INIT + ESC_CODEPAGE_PC865) and (Pos(#29'v0'#0, Bin) > 0) and
        (Pos(#$9B, Bin) > 0) and (Pos(ESC_CUT, Bin) > 0) and (Copy(Bin, Length(Bin) - 4, 5) = DRAWER_PULSE) and
        (Ops.DB.QueryInt64('SELECT COUNT(*) FROM electronic_journal WHERE event_type = ''DRAWER_OPEN''', []) = 1) and
        (PrinterChannelOf('file:x') = pchFile), Prn.LastError);
      PS.Mode := pmNoneDigitalOnly;
      Prn.Settings := PS;
      Prn.OutputDir := ATmpDir + 'receipts' + PathDelim;
      Ok := Prn.PrintReceipt(ReceiptDataFromJournal(Ops.DB, AB2BReceipt));
      Miss := FileText(Prn.LastHTMLFile);
      ACheck('ST-13', 'Digital kvittering (pmNoneDigitalOnly): HTML med indlejret PNG-stregkode',
        Ok and (Pos('<!DOCTYPE html>', Miss) = 1) and (Pos('data:image/png;base64,', Miss) > 0) and
        (Pos(AB2BReceipt, Miss) > 0), Prn.LastHTMLFile);
    finally
      Prn.Free;
    end;
  finally
    Des.Free;
  end;
end;

procedure CheckCustomerDisplay(ACheck: TSelfCheckProc; Ops: TDatabaseOps);
var
  Cfg: TCustomerDisplayConfig;
  M: TCustomerDisplayManager;
  Items: TCartItemArray;
  Total, Vat, Dep: Int64;
  Ok: Boolean;
begin
  ACheck('ST-15', 'CP865: Æ Ø Å æ ø å é ü -> 92 9D 8F 91 9B 86 82 81',
    Utf8ToCP865('ÆØÅæøåéü') = #$92#$9D#$8F#$91#$9B#$86#$82#$81, '');
  ACheck('ST-15', '2x20: "Fadøl 0,5L     46,00", afkortning uden overløb og tom linje = 20 mellemrum',
    (FormatDisplayLine('Fadøl 0,5L', '46,00') = 'Fadøl 0,5L     46,00') and
    (UTF8Length(FormatDisplayLine('Meget langt varenavn med ÆØÅ', '1234,00')) = 20) and
    (Copy(FormatDisplayLine('Meget langt varenavn med ÆØÅ', '1234,00'), 14, 7) = '1234,00') and
    (FitDisplayText('') = StringOfChar(' ', 20)) and (UTF8Length(FitDisplayText('ÆØÅ')) = 20), '');
  ACheck('ST-15', 'Protokolrammer: Epson (ESC @, ESC t #2, CLR, US $) og CD5220 (ESC QA / ESC QB)',
    (Copy(BuildVFDFrame(cdpEscPosEpson, 'A', 'B', True), 1, 6) = #27'@'#27't'#2#12) and
    (Pos(#$1F'$'#1#2, BuildVFDFrame(cdpEscPosEpson, 'A', 'B', False)) > 0) and
    (Pos(#27'QA', BuildVFDFrame(cdpCD5220, 'A', 'B', True)) > 0) and
    (Pos(#27'QB', BuildVFDFrame(cdpCD5220, 'A', 'B', True)) > 0), '');

  Items := Items2(Ops, 'FADOEL-05', 'BURGER-HJEM');
  CalcCartTotals(Items, Total, Vat, Dep);
  Cfg := DefaultCustomerDisplayConfig;
  Cfg.Mode := cdmSerialVFD2x20;
  {$IFDEF WINDOWS}
  Cfg.PortName := 'COM249';
  {$ELSE}
  Cfg.PortName := '/dev/ttyUSB99';
  {$ENDIF}
  M := TCustomerDisplayManager.Create(Cfg, omProduction, 'Selvtest', Ops.DB);
  try
    Ok := True;
    try
      M.Open(False);
      M.ShowCart(Items, 1);
      Ok := (M.Line1 = FormatDisplayLine('Hjemmelavet Burger', '75,00')) and
        (M.Line2 = FormatDisplayLine('TOTAL:', FormatOre(Total))) and (Pos(#$91, Utf8ToCP865('æ')) = 1) and
        (Copy(M.LastBytes, 1, 4) = #27'@'#27't');
      M.ShowPayment(12600, 'https://mobilepay.dk/qr/test');
      Ok := Ok and (Pos('Scan MobilePay QR', M.Line1) = 1) and (Pos('126,00', M.Line2) > 0);
      M.ShowChange(20000, 1550);
      Ok := Ok and (M.Line1 = FormatDisplayLine('Modtaget:', '200,00')) and
        (M.Line2 = FormatDisplayLine('Byttepenge:', '15,50'));
      M.OperatingMode := omTraining;
      M.ShowIdle;
      Ok := Ok and (Pos(MARKER_TRAINING, M.Line1) = 1) and not M.Port.IsOpen and (M.Warnings.Count >= 1);
    except
      on E: Exception do
      begin
        Ok := False;
        M.Warnings.Add('Undtagelse: ' + E.Message);
      end;
    end;
    ACheck('ST-15', '2x20 VFD: vare/total, MobilePay, byttepenge, [TRÆNING] og frakoblet port uden fejl', Ok,
      M.Line1 + '|' + M.Line2 + '|' + M.Warnings.Text);
  finally
    M.Free;
  end;

  Cfg.Mode := cdmSecondaryMonitor;
  Cfg.MonitorIndex := 1;
  M := TCustomerDisplayManager.Create(Cfg, omDemo, 'Selvtest Forening', nil);
  try
    Ok := True;
    try
      M.Open(False);  { skjult vindue: ingen skærmovertagelse under test }
      M.ShowCart(Items, 0);
      Ok := (M.Form <> nil) and (Pos(FormatOre(Total), M.Form.TotalLabel.Caption) > 0) and
        (M.Form.ItemList.Items.Count = 2);
      M.ShowPayment(Total, 'https://mobilepay.dk/qr/test');
      Ok := Ok and (M.Form.QRPayload = 'https://mobilepay.dk/qr/test');
      M.ShowChange(50000, 50000 - Total, 'https://kvittering.local/K1-0001');
      Ok := Ok and (M.Form.QRPayload = 'https://kvittering.local/K1-0001');
    except
      on E: Exception do
      begin
        Ok := False;
        M.Warnings.Add('Undtagelse: ' + E.Message);
      end;
    end;
    ACheck('ST-15', 'Sekundær LCL-skærm: kodebaseret vindue, live kurv, total, MobilePay- og kvitterings-QR',
      Ok, M.Warnings.Text);
  finally
    M.Free;
  end;
end;

procedure RunPhase4SelfCheck(ACheck: TSelfCheckProc; const ATmpDir: String);
var
  TestPath, Today, B2BNo, XNo, XText, ZCode, F, Msg, CsvFile: String;
  DB: TDatabaseManager;
  Ops: TDatabaseOps;
  Acc: TAccountingExporter;
  Rep: TExportReports;
  Buyer: TBuyerB2BInfo;
  T, T2: TZReportTotals;
  T1: TAccountingTarget;
  Errors: TStringList;
  Info, Info2: TUBLInvoiceInfo;
  N: Integer;
  Ok: Boolean;
begin
  TestPath := ATmpDir + 'selftest_phase4.db';
  DeleteFile(TestPath);
  DeleteFile(TestPath + '-wal');
  DeleteFile(TestPath + '-shm');
  Today := Copy(CETNowStr, 1, 10);
  DB := TDatabaseManager.Create(TestPath, omProduction);
  Ops := nil;
  Acc := nil;
  Rep := nil;
  Errors := TStringList.Create;
  try
    DB.Connect;
    DB.InitializeSchema;
    Ops := TDatabaseOps.Create(DB);
    Ops.SeedInitialData;
    Ops.CurrentUserID := DB.QueryInt64('SELECT id FROM users WHERE username = ''admin''', []);
    Acc := TAccountingExporter.Create(Ops);
    Rep := TExportReports.Create(Ops);

    { Salgsdag: kontant, MobilePay m. gebyr, delbetaling, B2B, retur, indskud/udtag, udlæg. }
    Ops.CompleteSale(Items1(Ops, 'FADOEL-05', 2), EmptyBuyerInfo, pmCash, 10000, 0);
    Ops.CompleteSale(Items1(Ops, 'KONCERTMENU', 1), EmptyBuyerInfo, pmMobilePay, 0, 126);
    Ops.CompleteSale(Items2(Ops, 'BURGER-HJEM', 'TSHIRT-M'), EmptyBuyerInfo, pmSplitCashMobilePay, 5000, 98);
    Buyer.IsB2B := True;
    Buyer.CompanyName := 'Firma ApS';
    Buyer.CVR := '87654321';
    B2BNo := Ops.CompleteSale(Items1(Ops, 'TSHIRT-L', 2), Buyer, pmMobilePay, 0, 240).ReceiptNo;
    Ops.CreateRefund('K1-0001', Items1(Ops, 'FADOEL-05', 1), pmCash);
    Ops.LogJournalEvent(jetCashIn, 50000, 'Byttepenge fra bank');
    Ops.LogJournalEvent(jetCashOut, 20000, 'Til bank');
    Ops.AddExpense('Frivillig Hansen', 'Indkøb af servietter', 25000, 5000, 2210, '');

    { [ST-10] X-rapport og Z-rapport med kassedifference }
    T := Ops.CalculateZTotals;
    XNo := Acc.CreateXReport(XText);
    T2 := Ops.CalculateZTotals;
    ACheck('ST-10', 'X-rapport logges som X_REPORT (' + XNo + ') og nulstiller ingen tællere',
      (Copy(XNo, 1, 4) = 'K1-X') and (T2.SaleCount = T.SaleCount) and (T2.SalesInclVatOre = T.SalesInclVatOre) and
      (Pos('X-RAPPORT ' + XNo, XText) = 1) and (Pos(FormatOre(T.SalesCashOre), XText) > 0), XNo);
    ZCode := Ops.CloseZReport(0, T.SalesCashOre + T.CashInOre - T.CashOutOre - 150, 'Manglende 1,50 kr.');
    Msg := Acc.ZReportText(ZCode);
    ACheck('ST-10', 'Z-rapport ' + ZCode + ' med kassedifference -1,50 og forklaring',
      (Pos('Kassedifference:      -1,50', Msg) > 0) and (Pos('Manglende 1,50 kr.', Msg) > 0) and
      (Ops.CalculateZTotals.SaleCount = 0), Msg);

    { [ST-11] CSV pr. regnskabssystem }
    Ok := Acc.CheckBalance(Acc.BuildPeriodVouchers(Today, Today, True), Msg);
    ACheck('ST-11', 'Bilag (Z + udlæg) balancerer til 0,00; beløb med decimalkomma (' +
      FormatCSVAmount(-123456) + ')', Ok and (FormatCSVAmount(-123456) = '-1234,56') and
      (IsoToDanishDate('2026-12-08') = '08-12-2026'), Msg);
    for T1 := Low(TAccountingTarget) to High(TAccountingTarget) do
    begin
      CsvFile := Acc.ExportCSV(T1, Today, Today, ATmpDir + 'export_' + TARGET_FILE_TAGS[T1] + '.csv');
      Ok := VerifyCSV(CsvFile, T1, Msg);
      ACheck('ST-11', 'CSV ' + ACCOUNTING_TARGET_NAMES[T1] + ': BOM, header, DD-MM-YYYY, decimalkomma, ' +
        'K1-bilag og 0,00-balance', Ok, Msg);
    end;
    F := Acc.ExportTastSelv(atDineroStarter, Today, Today, ATmpDir + 'tast_selv.txt');
    Msg := FileText(F);
    ACheck('ST-11', '"Tast-selv" samlelinjer pr. konto/momskode med netto 0,00',
      (Pos('TAST-SELV', Msg) > 0) and (Pos('I alt (skal give 0,00)', Msg) > 0) and
      (Pos(' 0,00', Copy(Msg, Pos('I alt', Msg), MaxInt)) > 0), F);

    { [ST-12] Excel, SAF-T og e-faktura }
    F := Rep.ExportExcelWorkbook(Today, Today, ATmpDir + 'regnskab.xml');
    Msg := FileText(F);
    ACheck('ST-12', '5-faneblades SpreadsheetML (well-formed XML) med =SUM()-formler',
      ValidateXMLFile(F, XText) and (CountOf('<Worksheet ', Msg) = 5) and (CountOf('=SUM(', Msg) >= 10) and
      (Pos('Resultatopgørelse', Msg) > 0) and (Pos('Kassekladde og bilagsliste', Msg) > 0), XText);
    F := Rep.ExportSAFTXML(Now - 1, Now + 1, ATmpDir + 'saft.xml');
    Msg := FileText(F);
    N := DB.QueryInt64('SELECT COUNT(*) FROM electronic_journal', []);
    ACheck('ST-12', Format('SAF-T Cash Register XML: <registerID>K1</registerID>, %d journalrækker, signaturer', [N]),
      ValidateXMLFile(F, XText) and (Pos('<registerID>K1</registerID>', Msg) > 0) and
      (CountOf('<Event>', Msg) = N) and (CountOf('<SignatureValue>', Msg) = N) and (Pos('<Header>', Msg) > 0) and
      (Pos('<MasterFiles>', Msg) > 0) and (Pos('<EventType>Z_REPORT</EventType>', Msg) > 0), XText);
    Info := Rep.ImportInvoiceUBL(Rep.ExportInvoiceUBL(B2BNo, upOIOUBL21, ATmpDir + 'oioubl.xml'));
    Info2 := Rep.ImportInvoiceUBL(Rep.ExportInvoiceUBL(B2BNo, upPeppolBIS3, ATmpDir + 'peppol.xml'));
    N := DB.QueryInt64('SELECT COUNT(*) FROM expenses', []);
    Rep.RegisterInvoiceAsExpense(Info2, ATmpDir + 'peppol.xml', 2210);
    ACheck('ST-12', 'OIOUBL 2.1 + Peppol BIS 3.0: eksport -> import (240,00, moms 48,00, CVR) -> udlæg m. bilag',
      (Info.Profile = upOIOUBL21) and (Info2.Profile = upPeppolBIS3) and (Info.PayableOre = 24000) and
      (Info2.PayableOre = 24000) and (Info.TaxOre = 4800) and (Info.SupplierCVR = '12345678') and
      (Info.InvoiceID = B2BNo) and (Info.LineCount = 1) and
      (DB.QueryInt64('SELECT COUNT(*) FROM expenses WHERE attachment_id IS NOT NULL', []) = 1) and
      (DB.QueryInt64('SELECT COUNT(*) FROM expenses', []) = N + 1),
      Format('%d/%d/%s', [Info.PayableOre, Info.TaxOre, Info.SupplierCVR]));

    { [ST-13] Bon-editor, ESC/POS og skuffe — [ST-15] kundedisplay }
    CheckReceipts(ACheck, Ops, ATmpDir, B2BNo);
    CheckCustomerDisplay(ACheck, Ops);

    { [ST-06] CSV-vareimport (sidst, så prisændringen ikke påvirker salgstallene) }
    F := ATmpDir + 'vareimport.csv';
    with TStringList.Create do
    try
      Add(UTF8_BOM + 'SKU;Stregkode;Navn;Kategori;Type;Pris;Moms;Pant;Konto;Lager;Minimum;Køkken');
      Add('SODAVAND-33;5701234567890;Sodavand 0,33L;Drikkevarer;stocked;25,00;25;1,00;1010;48;60;nej');
      Add('FADOEL-05;;Fadøl 0,5L;Drikkevarer;stocked;47,00;25;1,00;1010;0;24;nej');
      Add('UGYLDIG;;;Diverse;stocked;abc;25;0;1000;0;0;nej');
      WriteBOM := False;
      SaveToFile(F);
    finally
      Free;
    end;
    N := Ops.LowStockCount;
    Ok := Acc.ImportProductsCSV(F, Errors) = 2;
    ACheck('ST-06', 'CSV-vareimport: 1 ny (stregkode + startlager), 1 opdateret pris, 1 afvist; genbestillingsadvarsel',
      Ok and (Errors.Count = 1) and (Ops.FindProductID('5701234567890') = Ops.FindProductID('SODAVAND-33')) and
      (DB.QueryFloat('SELECT stock_qty FROM products WHERE sku = ''SODAVAND-33''', []) = 48) and
      (DB.QueryInt64('SELECT price_incl_vat FROM products WHERE sku = ''FADOEL-05''', []) = 4700) and
      (Ops.LowStockCount = N + 1), Errors.Text);
  finally
    Errors.Free;
    Rep.Free;
    Acc.Free;
    Ops.Free;
    DB.Free;
  end;
end;

end.

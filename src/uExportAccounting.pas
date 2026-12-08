{ ==============================================================================
  uExportAccounting.pas — X/Z-rapport, multi-regnskabs CSV, "Tast-selv" og vareimport
  SRS-POS-LZR-2026-V1.3 · [FR-ACC-001] [FR-ACC-002] [FR-ACC-004] [ARK-SYS-005] [ST-10] [ST-11]

  TAccountingExporter arver bilagsbygningen fra uAccountingVouchers.TVoucherBuilder
  ([ARK-MOD-001]): Z-rapporter og udlæg som flerbenede bilag, der hver summerer
  til 0,00. Denne unit leverer X-/Z-rapporttekst, CSV pr. regnskabssystem,
  "Tast-selv" samleoversigt og CSV-vareimport.
  CSV: semikolon, UTF-8 med BOM, DD-MM-YYYY og decimalkomma via
  DanishFormatSettings — uafhængigt af OS-locale.
  Kontonumre (app_settings acc_account_*) og momskoder (acc_vatcode_*_<n>) kan
  tilpasses i Fane 8; standardværdierne følger kravspecifikationen.
  ============================================================================== }
unit uExportAccounting;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, jsonparser, sqldb, uTypes, uMoneyTime, uDatabase,
  uOpsCatalog, uDatabaseOps, uAccountingVouchers;

type
  TAccountingExporter = class(TVoucherBuilder)
  public
    { [FR-ACC-001] X-rapport (nulstiller intet) og Z-rapporttekst. }
    function XReportText(const T: TZReportTotals): String;
    function CreateXReport(out AText: String): String;
    function ZReportText(const AZCode: String): String;

    { [FR-ACC-002] CSV pr. regnskabssystem; datoer som 'yyyy-mm-dd'. }
    function FormatCSV(ATarget: TAccountingTarget; const ALines: TVoucherLines): String;
    function ExportCSV(ATarget: TAccountingTarget; const AFromDate, AToDate, AFileName: String;
      AIncludeExpenses: Boolean = True): String;
    function ExportExpensesCSV(ATarget: TAccountingTarget; const AFromDate, AToDate, AFileName: String): String;
    function ExportTastSelv(ATarget: TAccountingTarget; const AFromDate, AToDate, AFileName: String): String;
    { [FR-ACC-004] CSV-vareimport (opretter nye, opdaterer eksisterende SKU). }
    function ImportProductsCSV(const AFileName: String; AErrors: TStrings): Integer;
  end;

const
  UTF8_BOM = #$EF#$BB#$BF;
  CSV_HEADERS: array[TAccountingTarget] of String = (
    'Dato;Bilagsnr;Tekst;Konto;Momskode;Beløb;Modkonto',
    'Dato;Bilagsnr;Tekst;Konto;Momskode;Beløb;Modkonto',
    'Dato;Bilagsnr;Beskrivelse;Konto;Momskode;Debet;Kredit',
    'Dato;Bilag;Tekst;Konto;Momskode;Beløb;Modkonto;Valuta',
    'Dato;Bilagsnr;Tekst;Konto;Momskode;Beløb;Modkonto',
    'Dato;Bilagsnr;Tekst;Konto;Momskode;Beløb;Modkonto',
    'Dato;Bilag;Tekst;Kontonr;Momskode;Beløb;Modkonto');

function SplitCSVLine(const ALine: String; ASep: Char): TStringArray;
procedure SaveUtf8BOM(const AText, AFileName: String);

implementation

function CSVField(const S: String): String;
begin
  if (Pos(';', S) > 0) or (Pos('"', S) > 0) or (Pos(#10, S) > 0) then
    Result := '"' + StringReplace(S, '"', '""', [rfReplaceAll]) + '"'
  else
    Result := S;
end;

function SplitCSVLine(const ALine: String; ASep: Char): TStringArray;
var
  I, N: Integer;
  Cur: String;
  InQ: Boolean;
begin
  Result := nil;
  N := 0;
  Cur := '';
  InQ := False;
  I := 1;
  while I <= Length(ALine) do
  begin
    if InQ then
    begin
      if ALine[I] = '"' then
      begin
        if (I < Length(ALine)) and (ALine[I + 1] = '"') then
        begin
          Cur := Cur + '"';
          Inc(I);
        end
        else
          InQ := False;
      end
      else
        Cur := Cur + ALine[I];
    end
    else if ALine[I] = '"' then
      InQ := True
    else if ALine[I] = ASep then
    begin
      SetLength(Result, N + 1);
      Result[N] := Trim(Cur);
      Inc(N);
      Cur := '';
    end
    else
      Cur := Cur + ALine[I];
    Inc(I);
  end;
  SetLength(Result, N + 1);
  Result[N] := Trim(Cur);
end;

procedure SaveUtf8BOM(const AText, AFileName: String);
var
  FS: TFileStream;
  Data: RawByteString;
begin
  ForceDirectories(ExtractFilePath(ExpandFileName(AFileName)));
  Data := UTF8_BOM + AText;
  FS := TFileStream.Create(AFileName, fmCreate);
  try
    FS.WriteBuffer(Data[1], Length(Data));
  finally
    FS.Free;
  end;
end;

{ ---------------- X- og Z-rapport ---------------- }

function TAccountingExporter.XReportText(const T: TZReportTotals): String;
var
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    SL.Add('X-RAPPORT (midtvejsstatus - nulstiller ikke)');
    SL.Add('Terminal: ' + FOps.Journal.TerminalID + '   Udskrevet: ' + FOps.Journal.CurrentTimestamp);
    SL.Add('Periode startet: ' + T.OpenedAt);
    SL.Add(Format('Antal salg: %d   Antal returer: %d', [T.SaleCount, T.RefundCount]));
    SL.Add('Omsætning inkl. moms: ' + FormatOre(T.SalesInclVatOre));
    SL.Add('  heraf moms:         ' + FormatOre(T.VatOre));
    SL.Add('  heraf pant:         ' + FormatOre(T.DepositOre));
    SL.Add('  heraf returer:      ' + FormatOre(T.RefundTotalOre));
    SL.Add('Kontant:              ' + FormatOre(T.SalesCashOre));
    SL.Add('MobilePay:            ' + FormatOre(T.SalesMobilePayOre));
    SL.Add('MobilePay-gebyrer:    ' + FormatOre(T.MobilePayFeesOre));
    SL.Add('Indskud (CASH_IN):    ' + FormatOre(T.CashInOre));
    SL.Add('Udtag (CASH_OUT):     ' + FormatOre(T.CashOutOre));
    Result := SL.Text;
  finally
    SL.Free;
  end;
end;

function TAccountingExporter.CreateXReport(out AText: String): String;
var
  T: TZReportTotals;
  Extra: TJSONObject;
begin
  T := FOps.CalculateZTotals;
  AText := XReportText(T);
  Extra := TJSONObject.Create;
  try
    Extra.Add('sale_count', T.SaleCount);
    Extra.Add('refund_count', T.RefundCount);
    Extra.Add('sales_incl_vat_ore', T.SalesInclVatOre);
    Extra.Add('vat_ore', T.VatOre);
    Extra.Add('deposit_ore', T.DepositOre);
    Extra.Add('sales_cash_ore', T.SalesCashOre);
    Extra.Add('sales_mobilepay_ore', T.SalesMobilePayOre);
    Result := FOps.LogJournalEvent(jetXReport, T.SalesInclVatOre, 'X-rapport', Extra);
  finally
    Extra.Free;
  end;
  AText := StringReplace(AText, 'X-RAPPORT', 'X-RAPPORT ' + Result, []);
end;

function TAccountingExporter.ZReportText(const AZCode: String): String;
var
  Q: TSQLQuery;
  SL: TStringList;
begin
  SL := TStringList.Create;
  Q := FDB.OpenQuery('SELECT terminal_id, opened_at, closed_at, event_name, opening_float_ore, ' +
    'total_sales_incl_vat_ore, total_vat_ore, total_deposit_ore, sales_cash_ore, sales_mobilepay_ore, ' +
    'mobilepay_fees_ore, cash_in_ore, cash_out_ore, counted_cash_ore, cash_difference_ore, ' +
    'COALESCE(difference_note, '''') FROM z_reports WHERE z_report_code = :p1', [AZCode]);
  try
    if Q.EOF then
      raise EPOSOperationError.CreateFmt('Z-rapport %s findes ikke.', [AZCode]);
    SL.Add('Z-RAPPORT ' + AZCode + '   Terminal: ' + Q.Fields[0].AsString);
    SL.Add('Event: ' + Q.Fields[3].AsString);
    SL.Add('Åbnet: ' + Q.Fields[1].AsString + '   Lukket: ' + Q.Fields[2].AsString);
    SL.Add('Byttepenge ved start: ' + FormatOre(Q.Fields[4].AsLargeInt));
    SL.Add('Omsætning inkl. moms: ' + FormatOre(Q.Fields[5].AsLargeInt));
    SL.Add('  heraf moms:         ' + FormatOre(Q.Fields[6].AsLargeInt));
    SL.Add('  heraf pant:         ' + FormatOre(Q.Fields[7].AsLargeInt));
    SL.Add('Kontant:              ' + FormatOre(Q.Fields[8].AsLargeInt));
    SL.Add('MobilePay:            ' + FormatOre(Q.Fields[9].AsLargeInt));
    SL.Add('MobilePay-gebyrer:    ' + FormatOre(Q.Fields[10].AsLargeInt));
    SL.Add('Indskud / udtag:      ' + FormatOre(Q.Fields[11].AsLargeInt) + ' / ' +
      FormatOre(Q.Fields[12].AsLargeInt));
    SL.Add('Optalt kontant:       ' + FormatOre(Q.Fields[13].AsLargeInt));
    SL.Add('Kassedifference:      ' + FormatOre(Q.Fields[14].AsLargeInt));
    if Q.Fields[15].AsString <> '' then
      SL.Add('Forklaring: ' + Q.Fields[15].AsString);
    Result := SL.Text;
  finally
    Q.Free;
    SL.Free;
  end;
end;

{ ---------------- CSV ---------------- }

function TAccountingExporter.FormatCSV(ATarget: TAccountingTarget; const ALines: TVoucherLines): String;
var
  SL: TStringList;
  I: Integer;
  L: TVoucherLine;
  Base: String;
begin
  SL := TStringList.Create;
  try
    SL.LineBreak := #13#10;
    SL.Add(CSV_HEADERS[ATarget]);
    for I := 0 to High(ALines) do
    begin
      L := ALines[I];
      Base := L.Date + ';' + CSVField(L.VoucherNo) + ';' + CSVField(L.Text) + ';' +
        IntToStr(L.Account) + ';' + VatCode(ATarget, L.VatBP, L.IsPurchase) + ';';
      case ATarget of
        atBilly:
          if L.AmountOre >= 0 then
            SL.Add(Base + FormatCSVAmount(L.AmountOre) + ';')
          else
            SL.Add(Base + ';' + FormatCSVAmount(-L.AmountOre));
        atEconomic:
          SL.Add(Base + FormatCSVAmount(L.AmountOre) + ';;DKK');
      else
        SL.Add(Base + FormatCSVAmount(L.AmountOre) + ';');
      end;
    end;
    Result := SL.Text;
  finally
    SL.Free;
  end;
end;

function TAccountingExporter.ExportCSV(ATarget: TAccountingTarget; const AFromDate, AToDate,
  AFileName: String; AIncludeExpenses: Boolean): String;
var
  Lines: TVoucherLines;
  Err: String;
begin
  Lines := BuildPeriodVouchers(AFromDate, AToDate, AIncludeExpenses);
  if not CheckBalance(Lines, Err) then
    raise EPOSOperationError.Create('Eksport afbrudt: ' + Err);
  Result := AFileName;
  if Result = '' then
    Result := GetExportDir + Format('%s_%s_%s_%s.csv', [FOps.Journal.TerminalID,
      TARGET_FILE_TAGS[ATarget], AFromDate, AToDate]);
  SaveUtf8BOM(FormatCSV(ATarget, Lines), Result);
  FDB.ExecSQL('UPDATE z_reports SET exported_to_accounting_at = :p1, exported_system = :p2 ' +
    'WHERE substr(closed_at, 1, 10) BETWEEN :p3 AND :p4',
    [FOps.Journal.CurrentTimestamp, ACCOUNTING_TARGET_NAMES[ATarget], AFromDate, AToDate]);
  if AIncludeExpenses then
    FDB.ExecSQL('UPDATE expenses SET exported_at = :p1 WHERE substr(created_at, 1, 10) BETWEEN :p2 AND :p3',
      [FOps.Journal.CurrentTimestamp, AFromDate, AToDate]);
  FDB.WriteAuditLog(FOps.CurrentUserID, 'ACCOUNTING_EXPORT', ACCOUNTING_TARGET_NAMES[ATarget] + ' ' + Result);
end;

function TAccountingExporter.ExportExpensesCSV(ATarget: TAccountingTarget; const AFromDate, AToDate,
  AFileName: String): String;
var
  Lines: TVoucherLines;
  Err: String;
begin
  Lines := BuildExpenseVouchers(AFromDate, AToDate);
  if not CheckBalance(Lines, Err) then
    raise EPOSOperationError.Create('Eksport afbrudt: ' + Err);
  Result := AFileName;
  if Result = '' then
    Result := GetExportDir + Format('%s_udlaeg_%s_%s_%s.csv', [FOps.Journal.TerminalID,
      TARGET_FILE_TAGS[ATarget], AFromDate, AToDate]);
  SaveUtf8BOM(FormatCSV(ATarget, Lines), Result);
  FDB.ExecSQL('UPDATE expenses SET exported_at = :p1 WHERE substr(created_at, 1, 10) BETWEEN :p2 AND :p3',
    [FOps.Journal.CurrentTimestamp, AFromDate, AToDate]);
end;

function TAccountingExporter.ExportTastSelv(ATarget: TAccountingTarget; const AFromDate, AToDate,
  AFileName: String): String;
var
  Lines: TVoucherLines;
  Keys: TStringList;
  I, Idx: Integer;
  Key: String;
  Debit, Credit: array of Int64;
  SL: TStringList;
  TotD, TotC: Int64;
begin
  { "Tast-selv": samlelinjer pr. konto og momskode til manuel indtastning
    (Dinero Starter / gratisplaner). }
  Lines := BuildPeriodVouchers(AFromDate, AToDate, True);
  Keys := TStringList.Create;
  SL := TStringList.Create;
  try
    Debit := nil;
    Credit := nil;
    for I := 0 to High(Lines) do
    begin
      Key := Format('%.6d;%s', [Lines[I].Account, VatCode(ATarget, Lines[I].VatBP, Lines[I].IsPurchase)]);
      Idx := Keys.IndexOf(Key);
      if Idx < 0 then
      begin
        Idx := Keys.Add(Key);
        SetLength(Debit, Keys.Count);
        SetLength(Credit, Keys.Count);
        Debit[Idx] := 0;
        Credit[Idx] := 0;
      end;
      if Lines[I].AmountOre > 0 then
        Inc(Debit[Idx], Lines[I].AmountOre)
      else
        Dec(Credit[Idx], Lines[I].AmountOre);
    end;
    SL.LineBreak := #13#10;
    SL.Add('TAST-SELV BILAGSOVERSIGT — ' + ACCOUNTING_TARGET_NAMES[ATarget]);
    SL.Add(FDB.GetSetting('company_name', '') + '   CVR ' + FDB.GetSetting('company_cvr', ''));
    SL.Add('Periode: ' + IsoToDanishDate(AFromDate) + ' til ' + IsoToDanishDate(AToDate) +
      '   Terminal: ' + FOps.Journal.TerminalID);
    SL.Add('');
    SL.Add(Format('%-8s %-9s %14s %14s %14s', ['Konto', 'Momskode', 'Debet', 'Kredit', 'Netto']));
    SL.Add(StringOfChar('-', 63));
    TotD := 0;
    TotC := 0;
    for I := 0 to Keys.Count - 1 do
    begin
      SL.Add(Format('%-8d %-9s %14s %14s %14s', [StrToInt(Copy(Keys[I], 1, 6)), Copy(Keys[I], 8, 10),
        FormatCSVAmount(Debit[I]), FormatCSVAmount(Credit[I]), FormatCSVAmount(Debit[I] - Credit[I])]));
      Inc(TotD, Debit[I]);
      Inc(TotC, Credit[I]);
    end;
    SL.Add(StringOfChar('-', 63));
    SL.Add(Format('%-18s %14s %14s %14s', ['I alt (skal give 0,00)', FormatCSVAmount(TotD),
      FormatCSVAmount(TotC), FormatCSVAmount(TotD - TotC)]));
    Result := AFileName;
    if Result = '' then
      Result := GetExportDir + Format('%s_tast_selv_%s_%s.txt', [FOps.Journal.TerminalID, AFromDate, AToDate]);
    SaveUtf8BOM(SL.Text, Result);
  finally
    SL.Free;
    Keys.Free;
  end;
end;

{ ---------------- CSV-vareimport [FR-ACC-004] ---------------- }

function TAccountingExporter.ImportProductsCSV(const AFileName: String; AErrors: TStrings): Integer;
const
  COLS: array[0..11] of String = ('sku', 'stregkode', 'navn', 'kategori', 'type', 'pris', 'moms',
    'pant', 'konto', 'lager', 'minimum', 'køkken');
var
  SL: TStringList;
  Hdr, F: TStringArray;
  Map: array[0..11] of Integer;
  I, C, R: Integer;
  Sep: Char;
  Def: TProductDef;
  Ore: Int64;
  V: Double;
  Txt: String;
  function Col(AIdx: Integer): String;
  begin
    if (Map[AIdx] >= 0) and (Map[AIdx] <= High(F)) then Result := F[Map[AIdx]] else Result := '';
  end;
begin
  Result := 0;
  SL := TStringList.Create;
  try
    SL.LoadFromFile(AFileName);
    if SL.Count = 0 then
      Exit;
    if Copy(SL[0], 1, 3) = UTF8_BOM then
      SL[0] := Copy(SL[0], 4, MaxInt);
    if Pos(';', SL[0]) > 0 then Sep := ';' else Sep := ',';
    Hdr := SplitCSVLine(LowerCase(SL[0]), Sep);
    for C := 0 to High(COLS) do
    begin
      Map[C] := -1;
      for I := 0 to High(Hdr) do
        if Hdr[I] = COLS[C] then
          Map[C] := I;
    end;
    if (Map[0] < 0) or (Map[2] < 0) or (Map[5] < 0) then
      raise EPOSOperationError.Create('CSV skal mindst have kolonnerne SKU;Navn;Pris.');
    FDB.BeginTransaction;
    try
      for R := 1 to SL.Count - 1 do
      begin
        if Trim(SL[R]) = '' then
          Continue;
        F := SplitCSVLine(SL[R], Sep);
        Def := Default(TProductDef);
        Def.SKU := UpperCase(Col(0));
        Def.BarcodeRaw := Col(1);
        Def.Name := Col(2);
        Def.Category := Col(3);
        if Def.Category = '' then Def.Category := 'Diverse';
        Txt := LowerCase(Col(4));
        if (Txt = 'recipe') or (Txt = 'opskrift') then Def.ProductType := ptRecipe
        else if Txt = 'combo' then Def.ProductType := ptCombo
        else Def.ProductType := ptStocked;
        if (Def.SKU = '') or (Def.Name = '') or not ParseOre(Col(5), Ore) or (Ore < 0) then
        begin
          if AErrors <> nil then
            AErrors.Add(Format('Linje %d: ugyldig SKU, navn eller pris.', [R + 1]));
          Continue;
        end;
        Def.PriceInclVatOre := Ore;
        V := StrToFloatDef(StringReplace(Col(6), '%', '', []), 25, DanishFormatSettings);
        if V > 1 then V := V / 100;
        Def.VatRate := V;
        if ParseOre(Col(7), Ore) then Def.DepositOre := Ore;
        Def.AccountNo := StrToIntDef(Col(8), 1000);
        Def.StockQty := StrToFloatDef(Col(9), 0, DanishFormatSettings);
        Def.ReorderThreshold := StrToFloatDef(Col(10), 0, DanishFormatSettings);
        Txt := LowerCase(Col(11));
        Def.RequiresKitchen := (Txt = '1') or (Txt = 'ja') or (Txt = 'true');
        Def.ButtonColor := '#1E40AF';
        if FOps.FindProductID(Def.SKU) > 0 then
          FDB.ExecSQL('UPDATE products SET barcode_raw = NULLIF(:p1, ''''), name = :p2, category = :p3, ' +
            'price_incl_vat = :p4, vat_rate = :p5, deposit_amount_incl_vat = :p6, accounting_account_no = :p7, ' +
            'reorder_threshold = :p8, requires_kitchen = :p9, is_active = 1 WHERE sku = :p10',
            [Def.BarcodeRaw, Def.Name, Def.Category, Def.PriceInclVatOre, Def.VatRate, Def.DepositOre,
             Def.AccountNo, Def.ReorderThreshold, Def.RequiresKitchen, Def.SKU])
        else
          FOps.AddProduct(Def);
        Inc(Result);
      end;
      FDB.WriteAuditLog(FOps.CurrentUserID, 'PRODUCT_IMPORT', Format('%d varer fra %s',
        [Result, ExtractFileName(AFileName)]));
      FDB.CommitTransaction;
    except
      FDB.RollbackTransaction;
      raise;
    end;
  finally
    SL.Free;
  end;
end;

end.

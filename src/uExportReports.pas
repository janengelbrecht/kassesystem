{ ==============================================================================
  uExportReports.pas — 5-faneblades Excel, SAF-T Cash Register XML og OIOUBL/Peppol
  SRS-POS-LZR-2026-V1.3 · [FR-ACC-003] [LEG-SAFT-001] [FR-ACC-004] [ST-12]

  - ExportExcelWorkbook: SpreadsheetML 2003 (.xml, åbnes direkte af Excel og
    LibreOffice) uden eksterne biblioteker. 5 faneblade med indbyggede =SUM():
    (1) Resultatopgørelse, (2) Event- & afdelingsregnskab, (3) Z-rapporter &
    kasseafstemning, (4) Moms- & pantopgørelse, (5) Kassekladde & bilagsliste.
  - ExportSAFTXML: UTF-8 XML med <Header>, <MasterFiles> (konti, momskoder,
    varer, brugere) og <SourceDocuments> med SAMTLIGE journalrækker i perioden
    (salg, retur, annulleringer, X/Z, skuffe, træning, urjustering) inkl.
    kæde-hash og OCES3-signatur. <registerID> = kassens Terminal-ID.
  - OIOUBL 2.1 / Peppol BIS 3.0: e-faktura fra et B2B-salg samt importparser;
    arves fra basisklassen i uEInvoiceUBL
  ([ARK-MOD-001]). XML-talværdier bruger punktum (XML Schema decimal) — CSV-
  eksporten bruger dansk decimalkomma via DanishFormatSettings.
  ============================================================================== }
unit uExportReports;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, fpjson, jsonparser, sqldb, uTypes, uMoneyTime, uDatabase,
  uOpsCatalog, uDatabaseOps, uAccountingVouchers, uExportAccounting, uEInvoiceUBL;

type
  TExportReports = class(TEInvoiceUBL)
  private
    FAcc: TAccountingExporter;
  public
    constructor Create(AOps: TDatabaseOps); override;
    destructor Destroy; override;
    function ExportExcelWorkbook(const AFromDate, AToDate, AFileName: String): String;
    function ExportSAFTXML(AStartDate, AEndDate: TDateTime; const AOutputFile: String): String;
  end;

implementation

{ ---------------- Aggregering af varelinjer i en periode ---------------- }

type
  TItemAgg = record
    Account, VatBP: Integer;
    Gross, Vat: Int64;
  end;
  TItemAggs = array of TItemAgg;

procedure CollectItems(ADB: TDatabaseManager; const AFrom, ATo: String; out AAggs: TItemAggs;
  out ADeposit: Int64);
var
  Q: TSQLQuery;
  Root: TJSONData;
  Arr: TJSONArray;
  I, J, Acc, Bp: Integer;
begin
  AAggs := nil;
  ADeposit := 0;
  Q := ADB.OpenQuery('SELECT payload_json FROM electronic_journal WHERE is_training = 0 AND ' +
    'event_type IN (''SALE'', ''REFUND'') AND substr(timestamp, 1, 10) BETWEEN :p1 AND :p2', [AFrom, ATo]);
  try
    while not Q.EOF do
    begin
      Root := GetJSON(Q.Fields[0].AsString);
      try
        Arr := TJSONObject(Root).Find('items') as TJSONArray;
        if Arr <> nil then
          for I := 0 to Arr.Count - 1 do
          begin
            Acc := Arr.Objects[I].Get('account_no', 0);
            Bp := Arr.Objects[I].Get('vat_bp', 0);
            Inc(ADeposit, Arr.Objects[I].Get('deposit_ore', Int64(0)));
            J := 0;
            while (J <= High(AAggs)) and not ((AAggs[J].Account = Acc) and (AAggs[J].VatBP = Bp)) do
              Inc(J);
            if J > High(AAggs) then
            begin
              SetLength(AAggs, J + 1);
              AAggs[J] := Default(TItemAgg);
              AAggs[J].Account := Acc;
              AAggs[J].VatBP := Bp;
            end;
            Inc(AAggs[J].Gross, Arr.Objects[I].Get('line_total_ore', Int64(0)));
            Inc(AAggs[J].Vat, Arr.Objects[I].Get('vat_ore', Int64(0)));
          end;
      finally
        Root.Free;
      end;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

{ ---------------- SpreadsheetML-hjælpere ---------------- }

function CellS(const AText: String): String;
begin
  Result := '<Cell><Data ss:Type="String">' + XmlEsc(AText) + '</Data></Cell>';
end;

function CellH(const AText: String): String;
begin
  Result := '<Cell ss:StyleID="h"><Data ss:Type="String">' + XmlEsc(AText) + '</Data></Cell>';
end;

function CellN(AOre: Int64): String;
begin
  Result := '<Cell ss:StyleID="kr"><Data ss:Type="Number">' + OreToXml(AOre) + '</Data></Cell>';
end;

function CellI(AValue: Int64): String;
begin
  Result := '<Cell><Data ss:Type="Number">' + IntToStr(AValue) + '</Data></Cell>';
end;

{ =SUM over rækker AFrom..ATo i kolonne ACol (absolutte R1C1-referencer). }
function CellSum(AFrom, ATo, ACol: Integer): String;
begin
  if ATo < AFrom then
    Exit('<Cell ss:StyleID="kr"><Data ss:Type="Number">0</Data></Cell>');
  Result := Format('<Cell ss:StyleID="kr" ss:Formula="=SUM(R%dC%d:R%dC%d)"><Data ss:Type="Number">0</Data></Cell>',
    [AFrom, ACol, ATo, ACol]);
end;

function CellF(const AFormula: String): String;
begin
  Result := '<Cell ss:StyleID="kr" ss:Formula="' + XmlEsc(AFormula) +
    '"><Data ss:Type="Number">0</Data></Cell>';
end;

procedure AddRow(ARows: TStringList; const ACells: array of String);
var
  I: Integer;
  S: String;
begin
  S := '<Row>';
  for I := 0 to High(ACells) do
    S := S + ACells[I];
  ARows.Add(S + '</Row>');
end;

function SheetXML(const AName: String; ARows: TStringList): String;
begin
  Result := '<Worksheet ss:Name="' + XmlEsc(AName) + '"><Table>' + ARows.Text + '</Table></Worksheet>';
  ARows.Clear;
end;

{ ---------------- TExportReports ---------------- }

constructor TExportReports.Create(AOps: TDatabaseOps);
begin
  inherited Create(AOps);
  FAcc := TAccountingExporter.Create(AOps);
end;

destructor TExportReports.Destroy;
begin
  FAcc.Free;
  inherited Destroy;
end;

function TExportReports.ExportExcelWorkbook(const AFromDate, AToDate, AFileName: String): String;
var
  R: TStringList;
  Book: String;
  Aggs: TItemAggs;
  Deposit, FeeTotal: Int64;
  Q: TSQLQuery;
  I, First, IncomeRow, ExpenseRow, SalesVatRow, PurchVatRow: Integer;
  Lines: TVoucherLines;
begin
  CollectItems(FDB, AFromDate, AToDate, Aggs, Deposit);
  FeeTotal := FDB.QueryInt64('SELECT COALESCE(SUM(mobilepay_fee_ore), 0) FROM electronic_journal ' +
    'WHERE is_training = 0 AND substr(timestamp, 1, 10) BETWEEN :p1 AND :p2', [AFromDate, AToDate]);
  R := TStringList.Create;
  try
    Book := '<?xml version="1.0" encoding="UTF-8"?><?mso-application progid="Excel.Sheet"?>' +
      '<Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet" ' +
      'xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet"><Styles>' +
      '<Style ss:ID="h"><Font ss:Bold="1"/></Style><Style ss:ID="kr"><NumberFormat ss:Format="#,##0.00"/></Style>' +
      '</Styles>';

    { (1) Resultatopgørelse }
    AddRow(R, [CellH('Resultatopgørelse ' + IsoToDanishDate(AFromDate) + ' - ' + IsoToDanishDate(AToDate))]);
    AddRow(R, [CellH('Konto'), CellH('Tekst'), CellH('Beløb ekskl. moms')]);
    First := R.Count + 1;
    for I := 0 to High(Aggs) do
      AddRow(R, [CellI(Aggs[I].Account), CellS('Omsætning'), CellN(Aggs[I].Gross - Aggs[I].Vat)]);
    AddRow(R, [CellI(FAcc.Accounts.Deposit), CellS('Pant (momsfrit)'), CellN(Deposit)]);
    AddRow(R, [CellS(''), CellH('Indtægter i alt'), CellSum(First, R.Count, 3)]);
    IncomeRow := R.Count;
    Q := FDB.OpenQuery('SELECT account_no, SUM(amount_incl_vat_ore - vat_ore) FROM expenses WHERE ' +
      'substr(created_at, 1, 10) BETWEEN :p1 AND :p2 GROUP BY account_no ORDER BY account_no', [AFromDate, AToDate]);
    try
      First := R.Count + 1;
      while not Q.EOF do
      begin
        AddRow(R, [CellI(Q.Fields[0].AsLargeInt), CellS('Udlæg/omkostning'), CellN(-Q.Fields[1].AsLargeInt)]);
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    AddRow(R, [CellI(FAcc.Accounts.Fee), CellS('MobilePay-gebyrer'), CellN(-FeeTotal)]);
    AddRow(R, [CellS(''), CellH('Udgifter i alt'), CellSum(First, R.Count, 3)]);
    ExpenseRow := R.Count;
    AddRow(R, [CellS(''), CellH('Resultat'), CellF(Format('=R%dC3+R%dC3', [IncomeRow, ExpenseRow]))]);
    Book := Book + SheetXML('Resultatopgørelse', R);

    { (2) Event- & afdelingsregnskab }
    AddRow(R, [CellH('Event'), CellH('Dato'), CellH('Omsætning inkl. moms'), CellH('Moms'), CellH('Pant'),
      CellH('Udlæg')]);
    Q := FDB.OpenQuery('SELECT e.name, e.event_date, ' +
      '(SELECT COALESCE(SUM(total_incl_vat_ore), 0) FROM electronic_journal j WHERE j.event_id = e.id AND ' +
      'j.is_training = 0 AND j.event_type IN (''SALE'',''REFUND'') AND substr(j.timestamp, 1, 10) BETWEEN :p1 AND :p2), ' +
      '(SELECT COALESCE(SUM(total_vat_ore), 0) FROM electronic_journal j WHERE j.event_id = e.id AND ' +
      'j.is_training = 0 AND j.event_type IN (''SALE'',''REFUND'') AND substr(j.timestamp, 1, 10) BETWEEN :p1 AND :p2), ' +
      '(SELECT COALESCE(SUM(total_deposit_ore), 0) FROM electronic_journal j WHERE j.event_id = e.id AND ' +
      'j.is_training = 0 AND j.event_type IN (''SALE'',''REFUND'') AND substr(j.timestamp, 1, 10) BETWEEN :p1 AND :p2), ' +
      '(SELECT COALESCE(SUM(amount_incl_vat_ore), 0) FROM expenses x WHERE x.event_id = e.id AND ' +
      'substr(x.created_at, 1, 10) BETWEEN :p1 AND :p2) FROM events e ORDER BY e.event_date, e.id',
      [AFromDate, AToDate]);
    try
      First := R.Count + 1;
      while not Q.EOF do
      begin
        AddRow(R, [CellS(Q.Fields[0].AsString), CellS(Q.Fields[1].AsString), CellN(Q.Fields[2].AsLargeInt),
          CellN(Q.Fields[3].AsLargeInt), CellN(Q.Fields[4].AsLargeInt), CellN(Q.Fields[5].AsLargeInt)]);
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    I := R.Count;
    AddRow(R, [CellH('I alt'), CellS(''), CellSum(First, I, 3), CellSum(First, I, 4), CellSum(First, I, 5),
      CellSum(First, I, 6)]);
    Book := Book + SheetXML('Event- og afdelingsregnskab', R);

    { (3) Z-rapporter & kasseafstemning }
    AddRow(R, [CellH('Z-rapport'), CellH('Lukket'), CellH('Omsætning'), CellH('Kontant'), CellH('MobilePay'),
      CellH('Gebyrer'), CellH('Optalt'), CellH('Difference'), CellH('Forklaring')]);
    Q := FDB.OpenQuery('SELECT z_report_code, closed_at, total_sales_incl_vat_ore, sales_cash_ore, ' +
      'sales_mobilepay_ore, mobilepay_fees_ore, counted_cash_ore, cash_difference_ore, ' +
      'COALESCE(difference_note, '''') FROM z_reports WHERE substr(closed_at, 1, 10) BETWEEN :p1 AND :p2 ' +
      'ORDER BY z_report_no', [AFromDate, AToDate]);
    try
      First := R.Count + 1;
      while not Q.EOF do
      begin
        AddRow(R, [CellS(Q.Fields[0].AsString), CellS(Q.Fields[1].AsString), CellN(Q.Fields[2].AsLargeInt),
          CellN(Q.Fields[3].AsLargeInt), CellN(Q.Fields[4].AsLargeInt), CellN(Q.Fields[5].AsLargeInt),
          CellN(Q.Fields[6].AsLargeInt), CellN(Q.Fields[7].AsLargeInt), CellS(Q.Fields[8].AsString)]);
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    I := R.Count;
    AddRow(R, [CellH('I alt'), CellS(''), CellSum(First, I, 3), CellSum(First, I, 4), CellSum(First, I, 5),
      CellSum(First, I, 6), CellSum(First, I, 7), CellSum(First, I, 8)]);
    Book := Book + SheetXML('Z-rapporter og kasseafstemning', R);

    { (4) Moms- & pantopgørelse }
    AddRow(R, [CellH('Post'), CellH('Momssats %'), CellH('Grundlag'), CellH('Moms')]);
    First := R.Count + 1;
    for I := 0 to High(Aggs) do
      AddRow(R, [CellS('Salg konto ' + IntToStr(Aggs[I].Account)), CellI(Aggs[I].VatBP div 100),
        CellN(Aggs[I].Gross - Aggs[I].Vat), CellN(Aggs[I].Vat)]);
    AddRow(R, [CellH('Salgsmoms i alt'), CellS(''), CellSum(First, R.Count, 3), CellSum(First, R.Count, 4)]);
    SalesVatRow := R.Count;
    AddRow(R, [CellS('Købsmoms (udlæg)'), CellI(25), CellN(FDB.QueryInt64('SELECT COALESCE(SUM(' +
      'amount_incl_vat_ore - vat_ore), 0) FROM expenses WHERE substr(created_at, 1, 10) BETWEEN :p1 AND :p2',
      [AFromDate, AToDate])), CellN(FDB.QueryInt64('SELECT COALESCE(SUM(vat_ore), 0) FROM expenses ' +
      'WHERE substr(created_at, 1, 10) BETWEEN :p1 AND :p2', [AFromDate, AToDate]))]);
    PurchVatRow := R.Count;
    AddRow(R, [CellH('Moms til betaling'), CellS(''), CellS(''),
      CellF(Format('=R%dC4-R%dC4', [SalesVatRow, PurchVatRow]))]);
    AddRow(R, [CellS('Pant (momsfrit)'), CellI(0), CellN(Deposit), CellN(0)]);
    Book := Book + SheetXML('Moms- og pantopgørelse', R);

    { (5) Kassekladde & bilagsliste }
    Lines := FAcc.BuildPeriodVouchers(AFromDate, AToDate, True);
    AddRow(R, [CellH('Dato'), CellH('Bilag'), CellH('Tekst'), CellH('Konto'), CellH('Momskode'), CellH('Beløb')]);
    First := R.Count + 1;
    for I := 0 to High(Lines) do
      AddRow(R, [CellS(Lines[I].Date), CellS(Lines[I].VoucherNo), CellS(Lines[I].Text),
        CellI(Lines[I].Account), CellS(FAcc.VatCode(atDineroPro, Lines[I].VatBP, Lines[I].IsPurchase)),
        CellN(Lines[I].AmountOre)]);
    I := R.Count;
    AddRow(R, [CellH('Balance (skal være 0,00)'), CellS(''), CellS(''), CellS(''), CellS(''), CellSum(First, I, 6)]);
    Q := FDB.OpenQuery('SELECT a.ref_type, a.ref_id, a.file_path, a.sha256_hash, a.fiscal_year FROM attachments a ' +
      'WHERE substr(a.created_at, 1, 10) BETWEEN :p1 AND :p2 ORDER BY a.id', [AFromDate, AToDate]);
    try
      AddRow(R, [CellS('')]);
      AddRow(R, [CellH('Bilagstype'), CellH('Reference'), CellH('Fil'), CellH('SHA-256'), CellH('Regnskabsår')]);
      while not Q.EOF do
      begin
        AddRow(R, [CellS(Q.Fields[0].AsString), CellS(Q.Fields[1].AsString), CellS(Q.Fields[2].AsString),
          CellS(Q.Fields[3].AsString), CellI(Q.Fields[4].AsLargeInt)]);
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    Book := Book + SheetXML('Kassekladde og bilagsliste', R) + '</Workbook>';
  finally
    R.Free;
  end;
  Result := AFileName;
  if Result = '' then
    Result := GetExportDir + Format('%s_regnskab_%s_%s.xml', [FOps.Journal.TerminalID, AFromDate, AToDate]);
  SaveText(Book, Result);
end;

function TExportReports.ExportSAFTXML(AStartDate, AEndDate: TDateTime; const AOutputFile: String): String;
var
  SB: TStringList;
  Q: TSQLQuery;
  FromS, ToS, TID, Ts: String;
  Root: TJSONData;
  Arr: TJSONArray;
  I: Integer;
begin
  FromS := FormatDateTime('yyyy"-"mm"-"dd', AStartDate);
  ToS := FormatDateTime('yyyy"-"mm"-"dd', AEndDate);
  TID := FOps.Journal.TerminalID;
  SB := TStringList.Create;
  try
    SB.Add('<?xml version="1.0" encoding="UTF-8"?>');
    SB.Add('<AuditFile xmlns="urn:StandardAuditFile-Taxation-CashRegister:DK">');
    SB.Add('<Header>' + Tag('AuditFileVersion', '1.0') + Tag('AuditFileCountry', 'DK') +
      Tag('AuditFileDateCreated', Copy(CETNowStr, 1, 10)) + Tag('SoftwareCompanyName', APP_NAME) +
      Tag('SoftwareID', APP_NAME) + Tag('SoftwareVersion', APP_VERSION) +
      '<Company>' + Tag('RegistrationNumber', FDB.GetSetting('company_cvr', '')) +
      Tag('Name', FDB.GetSetting('company_name', '')) + '<Address>' +
      Tag('StreetName', FDB.GetSetting('company_address', '')) + Tag('Country', 'DK') + '</Address></Company>' +
      Tag('DefaultCurrencyCode', 'DKK') + '<SelectionCriteria>' + Tag('SelectionStartDate', FromS) +
      Tag('SelectionEndDate', ToS) + '</SelectionCriteria>' + Tag('TaxAccountingBasis', 'Kasseregister') +
      Tag('TimeZone', 'CET (UTC+01:00, dansk normaltid)') + '</Header>');

    { MasterFiles: konti, momskoder, varer og brugere }
    SB.Add('<MasterFiles><GeneralLedgerAccounts>');
    Q := FDB.OpenQuery('SELECT DISTINCT accounting_account_no FROM products ORDER BY 1', []);
    try
      while not Q.EOF do
      begin
        SB.Add('<Account>' + Tag('AccountID', Q.Fields[0].AsString) +
          Tag('AccountDescription', 'Salg') + '</Account>');
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    with FAcc.Accounts do
      SB.Add('<Account>' + Tag('AccountID', IntToStr(Cash)) + Tag('AccountDescription', 'Kasse') + '</Account>' +
        '<Account>' + Tag('AccountID', IntToStr(MobilePay)) + Tag('AccountDescription', 'MobilePay') + '</Account>' +
        '<Account>' + Tag('AccountID', IntToStr(Deposit)) + Tag('AccountDescription', 'Pant') + '</Account>' +
        '<Account>' + Tag('AccountID', IntToStr(Difference)) + Tag('AccountDescription', 'Kassedifference') +
        '</Account>');
    SB.Add('</GeneralLedgerAccounts><TaxTable><TaxTableEntry>' + Tag('TaxType', 'MOMS') +
      Tag('Description', 'Dansk moms') + '<TaxCodeDetails>' + Tag('TaxCode', 'U25') +
      Tag('TaxPercentage', '25.00') + Tag('Description', 'Udgående moms 25 %') + '</TaxCodeDetails>' +
      '<TaxCodeDetails>' + Tag('TaxCode', 'I25') + Tag('TaxPercentage', '25.00') +
      Tag('Description', 'Indgående moms 25 %') + '</TaxCodeDetails><TaxCodeDetails>' + Tag('TaxCode', 'U0') +
      Tag('TaxPercentage', '0.00') + Tag('Description', 'Momsfri (pant)') + '</TaxCodeDetails>' +
      '</TaxTableEntry></TaxTable><Products>');
    Q := FDB.OpenQuery('SELECT sku, name, category, price_incl_vat, vat_rate, accounting_account_no ' +
      'FROM products ORDER BY sku', []);
    try
      while not Q.EOF do
      begin
        SB.Add('<Product>' + Tag('ProductCode', Q.Fields[0].AsString) + Tag('ProductDescription',
          Q.Fields[1].AsString) + Tag('ProductGroup', Q.Fields[2].AsString) + Tag('UnitPrice',
          OreToXml(Q.Fields[3].AsLargeInt)) + Tag('TaxPercentage', OreToXml(Round(Q.Fields[4].AsFloat * 10000))) +
          Tag('AccountID', Q.Fields[5].AsString) + '</Product>');
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    SB.Add('</Products><Employees>');
    Q := FDB.OpenQuery('SELECT id, username, full_name, role FROM users ORDER BY id', []);
    try
      while not Q.EOF do
      begin
        SB.Add('<Employee>' + Tag('EmployeeID', Q.Fields[0].AsString) + Tag('UserName', Q.Fields[1].AsString) +
          Tag('Name', Q.Fields[2].AsString) + Tag('Role', Q.Fields[3].AsString) + '</Employee>');
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    SB.Add('</Employees></MasterFiles>');

    { SourceDocuments: samtlige journalrækker i perioden inkl. signaturer }
    SB.Add('<SourceDocuments><CashRegister>' + Tag('registerID', TID) +
      Tag('RegisterDescription', APP_NAME + ' terminal ' + TID) + '<Events>');
    Q := FDB.OpenQuery('SELECT entry_id, event_type, is_training, receipt_no, COALESCE(refund_of_receipt_no, ''''), ' +
      'COALESCE(buyer_company_name, ''''), COALESCE(buyer_cvr, ''''), COALESCE(payment_method, ''''), ' +
      'total_incl_vat_ore, total_vat_ore, total_deposit_ore, cash_paid_ore, mobilepay_paid_ore, ' +
      'mobilepay_fee_ore, user_id, timestamp, payload_json, prev_entry_hash, payload_hash, signature, ' +
      'certificate_serial, terminal_id FROM electronic_journal WHERE substr(timestamp, 1, 10) ' +
      'BETWEEN :p1 AND :p2 ORDER BY entry_id', [FromS, ToS]);
    try
      while not Q.EOF do
      begin
        Ts := Q.Fields[15].AsString;
        SB.Add('<Event>' + Tag('EventID', Q.Fields[0].AsString) + Tag('EventType', Q.Fields[1].AsString) +
          Tag('TerminalID', Q.Fields[21].AsString) + Tag('TransactionID', Q.Fields[3].AsString) +
          Tag('EmployeeID', Q.Fields[14].AsString) + Tag('EventDate', Copy(Ts, 1, 10)) +
          Tag('EventTime', Copy(Ts, 12, 8)) + Tag('Timestamp', Ts) +
          Tag('Training', LowerCase(BoolToStr(Q.Fields[2].AsInteger <> 0, True))));
        if Q.Fields[4].AsString <> '' then SB.Add(Tag('RefundOfReceipt', Q.Fields[4].AsString));
        if Q.Fields[6].AsString <> '' then
          SB.Add('<Buyer>' + Tag('Name', Q.Fields[5].AsString) + Tag('RegistrationNumber', Q.Fields[6].AsString) +
            '</Buyer>');
        SB.Add('<Amounts>' + Tag('PaymentMethod', Q.Fields[7].AsString) + Tag('TotalInclVat',
          OreToXml(Q.Fields[8].AsLargeInt)) + Tag('VatAmount', OreToXml(Q.Fields[9].AsLargeInt)) +
          Tag('DepositAmount', OreToXml(Q.Fields[10].AsLargeInt)) + Tag('CashAmount',
          OreToXml(Q.Fields[11].AsLargeInt)) + Tag('MobilePayAmount', OreToXml(Q.Fields[12].AsLargeInt)) +
          Tag('MobilePayFee', OreToXml(Q.Fields[13].AsLargeInt)) + '</Amounts>');
        Root := GetJSON(Q.Fields[16].AsString);
        try
          Arr := TJSONObject(Root).Find('items') as TJSONArray;
          if Arr <> nil then
          begin
            SB.Add('<Lines>');
            for I := 0 to Arr.Count - 1 do
              with Arr.Objects[I] do
                SB.Add('<Line>' + Tag('LineID', IntToStr(I + 1)) + Tag('ProductCode', Get('sku', '')) +
                  Tag('Description', Get('name', '')) + Tag('Quantity', OreToXml(Get('qty_milli', Int64(0)) div 10)) +
                  Tag('UnitPrice', OreToXml(Get('unit_price_ore', Int64(0)))) + Tag('LineAmountInclVat',
                  OreToXml(Get('line_total_ore', Int64(0)))) + Tag('VatAmount', OreToXml(Get('vat_ore', Int64(0)))) +
                  Tag('TaxPercentage', OreToXml(Get('vat_bp', 0))) + Tag('AccountID',
                  IntToStr(Get('account_no', 0))) + '</Line>');
            SB.Add('</Lines>');
          end;
        finally
          Root.Free;
        end;
        SB.Add('<Signature>' + Tag('PreviousHash', Q.Fields[17].AsString) + Tag('PayloadHash',
          Q.Fields[18].AsString) + Tag('SignatureValue', Q.Fields[19].AsString) +
          Tag('CertificateSerial', Q.Fields[20].AsString) + Tag('Algorithm', 'RSA-SHA256') +
          '</Signature></Event>');
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    SB.Add('</Events></CashRegister></SourceDocuments></AuditFile>');
    Result := AOutputFile;
    if Result = '' then
      Result := GetExportDir + Format('SAF-T_%s_%s_%s.xml', [TID, FromS, ToS]);
    SB.WriteBOM := False;
    ForceDirectories(ExtractFilePath(ExpandFileName(Result)));
    SB.SaveToFile(Result);
  finally
    SB.Free;
  end;
  FDB.WriteAuditLog(FOps.CurrentUserID, 'SAFT_EXPORT', Result);
end;

end.

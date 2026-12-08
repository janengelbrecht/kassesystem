{ ==============================================================================
  uDatabaseOps.pas — TDatabaseOps: Z-rapport, udlæg/bilag, seeding og demo-mode
  SRS-POS-LZR-2026-V1.3 · [FR-ACC-001] [FR-ACC-004] [DB-SEED-001] [FR-DEM-001]

  TDatabaseOps er det samlede forretningslag, som GUI, eksport og selvtest
  kalder. Det er opbygget som arvekæde for at overholde [ARK-MOD-001]:
    TOpsCatalog (uOpsCatalog) : brugere, events/kloning, varer, opskrifter, lager
    TOpsSales   (uOpsSales)   : salg, delbetaling, retur, køkkenkø, journalhændelser
    TDatabaseOps (denne unit) : Z-rapport m. kassedifference, udlæg, bilag,
                                SeedInitialData og RecreateDemoDatabase
  Globale instanser GDatabase/GOps oprettes af OpenApplicationDatabase.
  ============================================================================== }
unit uDatabaseOps;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, sqldb, uTypes, uMoneyTime, uHashUtils, uDatabase, uJournal,
  uOpsCatalog, uOpsSales;

type
  { [SEC-BKP-001] Kaldes efter en committet Z-rapport (TOCESCryptoManager tager
    AES-256-backup). Fejl i hooket må aldrig rulle Z-rapporten tilbage. }
  TZReportClosedEvent = procedure(const AZReportCode: String) of object;

  TDatabaseOps = class(TOpsSales)
  private
    FOnZReportClosed: TZReportClosedEvent;
  public
    property OnZReportClosed: TZReportClosedEvent read FOnZReportClosed write FOnZReportClosed;
    { [DB-SEED-001] Standarddata ved tom database. }
    procedure SeedInitialData;
    { [FR-DEM-001] Sletter og genskaber den isolerede pos_demo.db. }
    class procedure RecreateDemoDatabase(const ADemoPath: String);

    { [FR-ACC-001] Tal siden seneste Z og afslutning med kassedifference-tjek. }
    function CalculateZTotals: TZReportTotals;
    function CloseZReport(AOpeningFloatOre, ACountedCashOre: Int64; const ADifferenceNote: String): String;

    { [FR-ACC-004] Udlæg med foto/PDF-bilag (SHA-256 + regnskabsår til 5-års arkiv). }
    function AddAttachment(const ARefType, ARefID, AFilePath: String): Int64;
    function AddExpense(const APaidBy, ADescription: String; AAmountInclOre, AVatOre: Int64;
      AAccountNo: Integer; const AAttachmentFile: String): Int64;
  end;

var
  GDatabase: TDatabaseManager = nil;
  GOps: TDatabaseOps = nil;

{ Åbner produktions- eller (frisk) demodatabase og opretter GDatabase/GOps. }
procedure OpenApplicationDatabase(AMode: TOperatingMode);
procedure CloseApplicationDatabase;

implementation

uses
  uDemoSeed;

procedure TDatabaseOps.SeedInitialData;
begin
  if FDB.IsDatabaseEmpty then
    SeedStandardData(Self);
end;

class procedure TDatabaseOps.RecreateDemoDatabase(const ADemoPath: String);
begin
  BuildDemoDatabase(ADemoPath);
end;

{ ---------------- Z-rapport [FR-ACC-001] ---------------- }

function TDatabaseOps.CalculateZTotals: TZReportTotals;
var
  Q: TSQLQuery;
  EvType: TJournalEventType;
begin
  Result := Default(TZReportTotals);
  Result.LastZEntryID := FDB.QueryInt64('SELECT COALESCE(MAX(entry_id), 0) FROM electronic_journal ' +
    'WHERE event_type = ''Z_REPORT''', []);
  Result.OpenedAt := FDB.QueryString('SELECT MIN(timestamp) FROM electronic_journal WHERE entry_id > :p1',
    [Result.LastZEntryID], FJournal.CurrentTimestamp);
  Q := FDB.OpenQuery('SELECT event_type, COUNT(*), SUM(total_incl_vat_ore), SUM(total_vat_ore), ' +
    'SUM(total_deposit_ore), SUM(cash_paid_ore), SUM(mobilepay_paid_ore), SUM(mobilepay_fee_ore) ' +
    'FROM electronic_journal WHERE entry_id > :p1 AND is_training = 0 GROUP BY event_type',
    [Result.LastZEntryID]);
  try
    while not Q.EOF do
    begin
      EvType := StrToJournalEvent(Q.Fields[0].AsString);
      if EvType in [jetSale, jetRefund] then
      begin
        if EvType = jetSale then
          Result.SaleCount := Q.Fields[1].AsInteger
        else
        begin
          Result.RefundCount := Q.Fields[1].AsInteger;
          Result.RefundTotalOre := Q.Fields[2].AsLargeInt;
        end;
        Inc(Result.SalesInclVatOre, Q.Fields[2].AsLargeInt);
        Inc(Result.VatOre, Q.Fields[3].AsLargeInt);
        Inc(Result.DepositOre, Q.Fields[4].AsLargeInt);
        Inc(Result.SalesCashOre, Q.Fields[5].AsLargeInt);
        Inc(Result.SalesMobilePayOre, Q.Fields[6].AsLargeInt);
        Inc(Result.MobilePayFeesOre, Q.Fields[7].AsLargeInt);
      end
      else if EvType = jetCashIn then
        Result.CashInOre := Q.Fields[5].AsLargeInt
      else if EvType = jetCashOut then
        Result.CashOutOre := Q.Fields[5].AsLargeInt;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TDatabaseOps.CloseZReport(AOpeningFloatOre, ACountedCashOre: Int64;
  const ADifferenceNote: String): String;
var
  T: TZReportTotals;
  ExpectedCash, Difference, EntryID, EvID: Int64;
  Payload: TJSONObject;
  Entry: TJournalEntryData;
  ClosedAt, EventName: String;
begin
  RequireUser;
  if FTrainingMode then
    raise EPOSOperationError.Create('Z-rapport kan ikke afsluttes i træningstilstand.');
  T := CalculateZTotals;
  ExpectedCash := AOpeningFloatOre + T.SalesCashOre + T.CashInOre - T.CashOutOre;
  Difference := ACountedCashOre - ExpectedCash;
  if (Difference <> 0) and (Trim(ADifferenceNote) = '') then
    raise EPOSOperationError.CreateFmt('Kassedifference på %s kr. kræver en skriftlig forklaring.',
      [FormatOre(Difference)]);
  EvID := ActiveEventID;
  EventName := FDB.QueryString('SELECT name FROM events WHERE id = :p1', [EvID], '(Intet event)');

  FDB.BeginTransaction;
  try
    Result := FJournal.NextDocumentNo(dkZReport);
    ClosedAt := FJournal.CurrentTimestamp;
    Payload := TJSONObject.Create;
    try
      Payload.Add('z_report_code', Result);
      Payload.Add('opened_at', T.OpenedAt);
      Payload.Add('closed_at', ClosedAt);
      Payload.Add('event_name', EventName);
      Payload.Add('sale_count', T.SaleCount);
      Payload.Add('refund_count', T.RefundCount);
      Payload.Add('opening_float_ore', AOpeningFloatOre);
      Payload.Add('sales_incl_vat_ore', T.SalesInclVatOre);
      Payload.Add('vat_ore', T.VatOre);
      Payload.Add('deposit_ore', T.DepositOre);
      Payload.Add('sales_cash_ore', T.SalesCashOre);
      Payload.Add('sales_mobilepay_ore', T.SalesMobilePayOre);
      Payload.Add('mobilepay_fees_ore', T.MobilePayFeesOre);
      Payload.Add('cash_in_ore', T.CashInOre);
      Payload.Add('cash_out_ore', T.CashOutOre);
      Payload.Add('expected_cash_ore', ExpectedCash);
      Payload.Add('counted_cash_ore', ACountedCashOre);
      Payload.Add('cash_difference_ore', Difference);
      Payload.Add('difference_note', ADifferenceNote);
      Entry := Default(TJournalEntryData);
      Entry.EventType := jetZReport;
      Entry.ReceiptNo := Result;
      Entry.TotalInclVatOre := T.SalesInclVatOre;
      Entry.TotalVatOre := T.VatOre;
      Entry.TotalDepositOre := T.DepositOre;
      Entry.CashPaidOre := T.SalesCashOre;
      Entry.MobilePayPaidOre := T.SalesMobilePayOre;
      Entry.MobilePayFeeOre := T.MobilePayFeesOre;
      Entry.EventID := EvID;
      Entry.UserID := FCurrentUserID;
      Entry.Payload := Payload;
      EntryID := FJournal.AppendEntry(Entry);
    finally
      Payload.Free;
    end;
    FDB.ExecSQL('INSERT INTO z_reports (z_report_code, terminal_id, opened_at, closed_at, event_id, ' +
      'event_name, opening_float_ore, total_sales_incl_vat_ore, total_vat_ore, total_deposit_ore, ' +
      'sales_cash_ore, sales_mobilepay_ore, mobilepay_fees_ore, cash_in_ore, cash_out_ore, ' +
      'counted_cash_ore, cash_difference_ore, difference_note, journal_entry_id) VALUES (:p1, :p2, ' +
      ':p3, :p4, NULLIF(:p5, 0), :p6, :p7, :p8, :p9, :p10, :p11, :p12, :p13, :p14, :p15, :p16, ' +
      ':p17, NULLIF(:p18, ''''), :p19)',
      [Result, FJournal.TerminalID, T.OpenedAt, ClosedAt, EvID, EventName, AOpeningFloatOre,
       T.SalesInclVatOre, T.VatOre, T.DepositOre, T.SalesCashOre, T.SalesMobilePayOre,
       T.MobilePayFeesOre, T.CashInOre, T.CashOutOre, ACountedCashOre, Difference,
       ADifferenceNote, EntryID]);
    FDB.WriteAuditLog(FCurrentUserID, 'Z_REPORT', Result + ' afsluttet, difference ' + FormatOre(Difference));
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
  { Efter commit: automatisk krypteret backup (fejl logges af hooket selv). }
  if Assigned(FOnZReportClosed) then
  try
    FOnZReportClosed(Result);
  except
    on E: Exception do
      FDB.WriteAuditLog(FCurrentUserID, 'BACKUP_FAILED', Result + ': ' + E.Message);
  end;
end;

{ ---------------- Udlæg og bilag [FR-ACC-004] ---------------- }

function TDatabaseOps.AddAttachment(const ARefType, ARefID, AFilePath: String): Int64;
var
  Stamp: String;
begin
  if not FileExists(AFilePath) then
    raise EPOSOperationError.CreateFmt('Bilagsfilen findes ikke: %s', [AFilePath]);
  Stamp := FJournal.CurrentTimestamp;
  FDB.ExecSQL('INSERT INTO attachments (ref_type, ref_id, file_path, sha256_hash, fiscal_year, ' +
    'created_at) VALUES (:p1, :p2, :p3, :p4, :p5, :p6)',
    [ARefType, ARefID, AFilePath, SHA256FileHex(AFilePath), StrToIntDef(Copy(Stamp, 1, 4), 0), Stamp]);
  Result := FDB.LastInsertID;
end;

function TDatabaseOps.AddExpense(const APaidBy, ADescription: String; AAmountInclOre, AVatOre: Int64;
  AAccountNo: Integer; const AAttachmentFile: String): Int64;
var
  AttID: Int64;
begin
  RequireUser;
  if AAmountInclOre <= 0 then
    raise EPOSOperationError.Create('Udlæggets beløb skal være større end 0,00 kr.');
  FDB.BeginTransaction;
  try
    FDB.ExecSQL('INSERT INTO expenses (event_id, user_id, paid_by_name, description, ' +
      'amount_incl_vat_ore, vat_ore, account_no, created_at) VALUES (NULLIF(:p1, 0), :p2, :p3, ' +
      ':p4, :p5, :p6, :p7, :p8)', [ActiveEventID, FCurrentUserID, APaidBy, ADescription,
      AAmountInclOre, AVatOre, AAccountNo, FJournal.CurrentTimestamp]);
    Result := FDB.LastInsertID;
    if AAttachmentFile <> '' then
    begin
      AttID := AddAttachment('expense', IntToStr(Result), AAttachmentFile);
      FDB.ExecSQL('UPDATE expenses SET attachment_id = :p1 WHERE id = :p2', [AttID, Result]);
    end;
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

{ ---------------- Globale instanser ---------------- }

procedure OpenApplicationDatabase(AMode: TOperatingMode);
var
  Path: String;
  DbMode: TOperatingMode;
begin
  CloseApplicationDatabase;
  EnsureDataDirectories;
  if AMode = omDemo then
  begin
    { [FR-DEM-001] Altid en frisk, isoleret demodatabase — prod røres aldrig. }
    Path := GetDataDir + DEMO_DB_FILENAME;
    TDatabaseOps.RecreateDemoDatabase(Path);
    DbMode := omDemo;
  end
  else
  begin
    Path := GetDataDir + PROD_DB_FILENAME;
    DbMode := omProduction;
  end;
  GDatabase := TDatabaseManager.Create(Path, DbMode);
  GDatabase.Connect;
  GDatabase.InitializeSchema;
  GOps := TDatabaseOps.Create(GDatabase);
  GOps.SeedInitialData;
  GOps.TrainingMode := AMode = omTraining;
end;

procedure CloseApplicationDatabase;
begin
  FreeAndNil(GOps);
  FreeAndNil(GDatabase);
end;

finalization
  CloseApplicationDatabase;

end.

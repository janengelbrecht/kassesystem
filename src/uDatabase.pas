{ ==============================================================================
  uDatabase.pas — SQLite3-forbindelse, skemaoprettelse, transaktioner og 5-års lås
  (DDL-sætningerne ligger i under-unit uDatabaseSchema.pas, [ARK-MOD-001])
  SRS-POS-LZR-2026-V1.3 · [DB-GEN-001] [DB-TAB-001..008] [DB-TRG-001]
                          [LEG-RET-001] [ARK-SYS-004]

  TDatabaseManager er den ENESTE klasse, der åbner forbindelse til SQLite-filen
  (Single-Writer-arkitektur). Forbindelsen kører i SQLite autocommit-tilstand
  (stoUseImplicit), og atomiske forløb styres eksplicit med BEGIN IMMEDIATE /
  SAVEPOINT, så PRAGMA journal_mode = WAL kan udføres uden for transaktion.

  Parametre bindes positionelt: SQL skrives med :p1, :p2, ... og værdierne
  gives som "array of const" (Int64, Integer, String, Boolean, Double, nil=NULL).
  ============================================================================== }
unit uDatabase;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DB, sqldb, sqlite3conn, DateUtils, uTypes, uMoneyTime, uDatabaseSchema;

type
  { Basis-undtagelse for datalaget. }
  EPOSDatabaseError = class(Exception);
  { Rejses når en sletning afvises af 5-års opbevaringslåsen [LEG-RET-001]. }
  ERetentionLockError = class(EPOSDatabaseError);

  { TDatabaseManager — forbindelse, skema, parametriserede kald og låse. }
  TDatabaseManager = class
  private
    FConn: TSQLite3Connection;
    FTrans: TSQLTransaction;
    FDbPath: String;
    FMode: TOperatingMode;
    FTxDepth: Integer;
    procedure BindParams(AQuery: TSQLQuery; const AArgs: array of const);
    function NewQuery(const ASQL: String; const AArgs: array of const): TSQLQuery;
    procedure CreateTables;
    procedure CreateTriggersAndIndexes;
    procedure EnforceRetention(const ATimestampOrYear: String; const AWhat: String);
  public
    constructor Create(const ADbPath: String; AMode: TOperatingMode);
    destructor Destroy; override;

    { Åbner filen og udfører de 4 obligatoriske PRAGMA'er før alt andet. }
    procedure Connect;
    procedure Disconnect;
    function Connected: Boolean;
    { Opretter alle tabeller, triggers og indekser (idempotent). }
    procedure InitializeSchema;

    { Parametriserede SQL-kald (:p1..:pN). }
    procedure ExecSQL(const ASQL: String; const AArgs: array of const);
    function OpenQuery(const ASQL: String; const AArgs: array of const): TSQLQuery;
    function QueryInt64(const ASQL: String; const AArgs: array of const; ADefault: Int64 = 0): Int64;
    function QueryString(const ASQL: String; const AArgs: array of const; const ADefault: String = ''): String;
    function QueryFloat(const ASQL: String; const AArgs: array of const; ADefault: Double = 0): Double;
    function LastInsertID: Int64;

    { Indlejrbare transaktioner: yderste niveau = BEGIN IMMEDIATE, indre = SAVEPOINT. }
    procedure BeginTransaction;
    procedure CommitTransaction;
    procedure RollbackTransaction;
    function InTransaction: Boolean;

    { app_settings og audit_log. }
    function GetSetting(const AKey, ADefault: String): String;
    function GetSettingInt(const AKey: String; ADefault: Int64): Int64;
    procedure SetSetting(const AKey, AValue: String);
    procedure WriteAuditLog(AUserID: Int64; const AAction, ADetails: String);

    { Diagnostik (Teknikermenu / selvtest ST-01). }
    function GetPragma(const AName: String): String;
    function IsDatabaseEmpty: Boolean;
    function DatabaseFileSize: Int64;

    { [LEG-RET-001] 5-års opbevaringslås. }
    class function RetentionExpiryDate(AFiscalYear: Integer): TDateTime;
    function IsRetentionLocked(AFiscalYear: Integer): Boolean;
    procedure DeleteZReport(AZReportNo: Int64);
    procedure DeleteExpense(AExpenseID: Int64);
    procedure DeleteAttachment(AAttachmentID: Int64);

    property DbPath: String read FDbPath;
    property OperatingMode: TOperatingMode read FMode write FMode;
    property Connection: TSQLite3Connection read FConn;
  end;

implementation

{ ------------------------------------------------------------------------------
  TDatabaseManager
  ------------------------------------------------------------------------------ }

constructor TDatabaseManager.Create(const ADbPath: String; AMode: TOperatingMode);
begin
  inherited Create;
  FDbPath := ADbPath;
  FMode := AMode;
  FTxDepth := 0;
  FConn := TSQLite3Connection.Create(nil);
  FTrans := TSQLTransaction.Create(nil);
  { Autocommit: sqldb udsender ikke selv BEGIN; vi styrer transaktioner manuelt. }
  FTrans.Options := [stoUseImplicit];
  FTrans.DataBase := FConn;
  FConn.Transaction := FTrans;
  FConn.DatabaseName := ADbPath;
  { INTEGER-kolonner læses som 64-bit, så øre-beløb aldrig afkortes. }
  FConn.AlwaysUseBigint := True;
end;

destructor TDatabaseManager.Destroy;
begin
  Disconnect;
  FTrans.Free;
  FConn.Free;
  inherited Destroy;
end;

procedure TDatabaseManager.Connect;
begin
  if FConn.Connected then
    Exit;
  ForceDirectories(ExtractFilePath(ExpandFileName(FDbPath)));
  FConn.Open;
  { [DB-GEN-001] Udføres øjeblikkeligt før alle andre kald. }
  FConn.ExecuteDirect('PRAGMA foreign_keys = ON;');
  FConn.ExecuteDirect('PRAGMA journal_mode = WAL;');
  FConn.ExecuteDirect('PRAGMA synchronous = FULL;');
  FConn.ExecuteDirect('PRAGMA busy_timeout = 5000;');
end;

procedure TDatabaseManager.Disconnect;
begin
  if not FConn.Connected then
    Exit;
  if FTxDepth > 0 then
  begin
    { Ufuldendte forløb rulles tilbage ved lukning — aldrig halve bilag. }
    FTxDepth := 1;
    RollbackTransaction;
  end;
  if FTrans.Active then
    FTrans.Commit;
  FConn.Close(True);
end;

function TDatabaseManager.Connected: Boolean;
begin
  Result := FConn.Connected;
end;

procedure TDatabaseManager.InitializeSchema;
begin
  CreateTables;
  CreateTriggersAndIndexes;
  if GetSetting('schema_version', '') = '' then
    SetSetting('schema_version', '1');
end;

procedure TDatabaseManager.CreateTables;
var
  I: Integer;
begin
  FConn.ExecuteDirect(DDL_SETTINGS);
  for I := Low(DDL_TABLES) to High(DDL_TABLES) do
    FConn.ExecuteDirect(DDL_TABLES[I]);
end;

procedure TDatabaseManager.CreateTriggersAndIndexes;
var
  I: Integer;
begin
  for I := Low(DDL_TRIGGERS_INDEXES) to High(DDL_TRIGGERS_INDEXES) do
    FConn.ExecuteDirect(DDL_TRIGGERS_INDEXES[I]);
end;

procedure TDatabaseManager.BindParams(AQuery: TSQLQuery; const AArgs: array of const);
var
  I: Integer;
  P: TParam;
begin
  for I := 0 to High(AArgs) do
  begin
    P := AQuery.Params.FindParam('p' + IntToStr(I + 1));
    if P = nil then
      raise EPOSDatabaseError.CreateFmt('SQL mangler parameter :p%d', [I + 1]);
    case AArgs[I].VType of
      vtInteger:       P.AsLargeInt := AArgs[I].VInteger;
      vtInt64:         P.AsLargeInt := AArgs[I].VInt64^;
      vtQWord:         P.AsLargeInt := Int64(AArgs[I].VQWord^);
      vtBoolean:       P.AsLargeInt := Ord(AArgs[I].VBoolean);
      vtExtended:      P.AsFloat := AArgs[I].VExtended^;
      vtCurrency:      P.AsFloat := AArgs[I].VCurrency^;
      vtAnsiString:    P.AsString := AnsiString(AArgs[I].VAnsiString);
      vtUnicodeString: P.AsString := UTF8Encode(UnicodeString(AArgs[I].VUnicodeString));
      vtWideString:    P.AsString := UTF8Encode(WideString(AArgs[I].VWideString));
      vtString:        P.AsString := AArgs[I].VString^;
      vtChar:          P.AsString := AArgs[I].VChar;
      vtPChar:         P.AsString := StrPas(AArgs[I].VPChar);
      vtPointer:
        begin
          { nil => SQL NULL }
          P.DataType := ftString;
          P.Clear;
        end;
    else
      raise EPOSDatabaseError.CreateFmt('Ikke-understøttet parametertype ved :p%d', [I + 1]);
    end;
  end;
end;

function TDatabaseManager.NewQuery(const ASQL: String; const AArgs: array of const): TSQLQuery;
begin
  Result := TSQLQuery.Create(nil);
  try
    Result.DataBase := FConn;
    Result.Transaction := FTrans;
    Result.SQL.Text := ASQL;
    BindParams(Result, AArgs);
  except
    Result.Free;
    raise;
  end;
end;

procedure TDatabaseManager.ExecSQL(const ASQL: String; const AArgs: array of const);
var
  Q: TSQLQuery;
begin
  Q := NewQuery(ASQL, AArgs);
  try
    Q.ExecSQL;
  finally
    Q.Free;
  end;
end;

function TDatabaseManager.OpenQuery(const ASQL: String; const AArgs: array of const): TSQLQuery;
begin
  { Kalderen ejer og frigør den returnerede forespørgsel. }
  Result := NewQuery(ASQL, AArgs);
  try
    Result.Open;
  except
    Result.Free;
    raise;
  end;
end;

function TDatabaseManager.QueryInt64(const ASQL: String; const AArgs: array of const; ADefault: Int64): Int64;
var
  Q: TSQLQuery;
begin
  Result := ADefault;
  Q := OpenQuery(ASQL, AArgs);
  try
    if not Q.EOF and not Q.Fields[0].IsNull then
      Result := Q.Fields[0].AsLargeInt;
  finally
    Q.Free;
  end;
end;

function TDatabaseManager.QueryString(const ASQL: String; const AArgs: array of const; const ADefault: String): String;
var
  Q: TSQLQuery;
begin
  Result := ADefault;
  Q := OpenQuery(ASQL, AArgs);
  try
    if not Q.EOF and not Q.Fields[0].IsNull then
      Result := Q.Fields[0].AsString;
  finally
    Q.Free;
  end;
end;

function TDatabaseManager.QueryFloat(const ASQL: String; const AArgs: array of const; ADefault: Double): Double;
var
  Q: TSQLQuery;
begin
  Result := ADefault;
  Q := OpenQuery(ASQL, AArgs);
  try
    if not Q.EOF and not Q.Fields[0].IsNull then
      Result := Q.Fields[0].AsFloat;
  finally
    Q.Free;
  end;
end;

function TDatabaseManager.LastInsertID: Int64;
begin
  Result := FConn.GetInsertID;
end;

procedure TDatabaseManager.BeginTransaction;
begin
  if FTxDepth = 0 then
    FConn.ExecuteDirect('BEGIN IMMEDIATE')  { skrivelås med det samme }
  else
    FConn.ExecuteDirect('SAVEPOINT sp_' + IntToStr(FTxDepth));
  Inc(FTxDepth);
end;

procedure TDatabaseManager.CommitTransaction;
begin
  if FTxDepth <= 0 then
    raise EPOSDatabaseError.Create('CommitTransaction uden aktiv transaktion.');
  Dec(FTxDepth);
  if FTxDepth = 0 then
    FConn.ExecuteDirect('COMMIT')
  else
    FConn.ExecuteDirect('RELEASE sp_' + IntToStr(FTxDepth));
end;

procedure TDatabaseManager.RollbackTransaction;
begin
  if FTxDepth <= 0 then
    Exit;
  Dec(FTxDepth);
  if FTxDepth = 0 then
    FConn.ExecuteDirect('ROLLBACK')
  else
  begin
    FConn.ExecuteDirect('ROLLBACK TO sp_' + IntToStr(FTxDepth));
    FConn.ExecuteDirect('RELEASE sp_' + IntToStr(FTxDepth));
  end;
end;

function TDatabaseManager.InTransaction: Boolean;
begin
  Result := FTxDepth > 0;
end;

function TDatabaseManager.GetSetting(const AKey, ADefault: String): String;
begin
  Result := QueryString('SELECT setting_value FROM app_settings WHERE setting_key = :p1',
    [AKey], ADefault);
end;

function TDatabaseManager.GetSettingInt(const AKey: String; ADefault: Int64): Int64;
begin
  Result := StrToInt64Def(GetSetting(AKey, ''), ADefault);
end;

procedure TDatabaseManager.SetSetting(const AKey, AValue: String);
begin
  ExecSQL('INSERT INTO app_settings (setting_key, setting_value) VALUES (:p1, :p2) ' +
    'ON CONFLICT(setting_key) DO UPDATE SET setting_value = excluded.setting_value',
    [AKey, AValue]);
end;

procedure TDatabaseManager.WriteAuditLog(AUserID: Int64; const AAction, ADetails: String);
begin
  if AUserID > 0 then
    ExecSQL('INSERT INTO audit_log (user_id, action, details, created_at) VALUES (:p1, :p2, :p3, :p4)',
      [AUserID, AAction, ADetails, CETNowStr])
  else
    ExecSQL('INSERT INTO audit_log (user_id, action, details, created_at) VALUES (:p1, :p2, :p3, :p4)',
      [nil, AAction, ADetails, CETNowStr]);
end;

function TDatabaseManager.GetPragma(const AName: String): String;
var
  Q: TSQLQuery;
begin
  { Kun bogstaver og '_' tillades i navnet (ingen SQL-injektion). }
  if (AName = '') or (Trim(AName) <> AName) or (Pos(';', AName) > 0) or (Pos(' ', AName) > 0) then
    raise EPOSDatabaseError.Create('Ugyldigt PRAGMA-navn.');
  Q := OpenQuery('PRAGMA ' + AName, []);
  try
    if Q.EOF then
      Result := ''
    else
      Result := Q.Fields[0].AsString;
  finally
    Q.Free;
  end;
end;

function TDatabaseManager.IsDatabaseEmpty: Boolean;
begin
  Result := QueryInt64('SELECT COUNT(*) FROM users', []) = 0;
end;

function TDatabaseManager.DatabaseFileSize: Int64;
var
  SR: TSearchRec;
begin
  Result := 0;
  if FindFirst(FDbPath, faAnyFile, SR) = 0 then
  begin
    Result := SR.Size;
    FindClose(SR);
  end;
end;

{ ------------------------------------------------------------------------------
  [LEG-RET-001] 5-års opbevaringslås: udløb = 31. december (regnskabsår + 5).
  Låsen håndhæves kun i produktionsdrift; demo/træning er isoleret.
  ------------------------------------------------------------------------------ }

class function TDatabaseManager.RetentionExpiryDate(AFiscalYear: Integer): TDateTime;
begin
  Result := EncodeDate(AFiscalYear + 5, 12, 31);
end;

function TDatabaseManager.IsRetentionLocked(AFiscalYear: Integer): Boolean;
begin
  Result := DateOf(GetDanishNormalTime) < RetentionExpiryDate(AFiscalYear);
end;

procedure TDatabaseManager.EnforceRetention(const ATimestampOrYear: String; const AWhat: String);
var
  FiscalYear: Integer;
begin
  if FMode <> omProduction then
    Exit;
  FiscalYear := StrToIntDef(Copy(ATimestampOrYear, 1, 4), 0);
  if FiscalYear < 1900 then
    raise ERetentionLockError.CreateFmt('%s: regnskabsår kunne ikke bestemmes — sletning afvist.', [AWhat]);
  if IsRetentionLocked(FiscalYear) then
    raise ERetentionLockError.CreateFmt(
      '%s fra regnskabsåret %d er omfattet af Bogføringslovens 5-års opbevaringspligt ' +
      'og kan tidligst slettes %s.',
      [AWhat, FiscalYear, FormatDanishDate(RetentionExpiryDate(FiscalYear))]);
end;

procedure TDatabaseManager.DeleteZReport(AZReportNo: Int64);
begin
  EnforceRetention(QueryString('SELECT closed_at FROM z_reports WHERE z_report_no = :p1',
    [AZReportNo]), 'Z-rapport');
  ExecSQL('DELETE FROM z_reports WHERE z_report_no = :p1', [AZReportNo]);
end;

procedure TDatabaseManager.DeleteExpense(AExpenseID: Int64);
begin
  EnforceRetention(QueryString('SELECT created_at FROM expenses WHERE id = :p1',
    [AExpenseID]), 'Udlægsbilag');
  ExecSQL('DELETE FROM expenses WHERE id = :p1', [AExpenseID]);
end;

procedure TDatabaseManager.DeleteAttachment(AAttachmentID: Int64);
var
  FilePath: String;
begin
  EnforceRetention(QueryString('SELECT fiscal_year FROM attachments WHERE id = :p1',
    [AAttachmentID]), 'Bilag');
  FilePath := QueryString('SELECT file_path FROM attachments WHERE id = :p1', [AAttachmentID]);
  ExecSQL('UPDATE expenses SET attachment_id = NULL WHERE attachment_id = :p1', [AAttachmentID]);
  ExecSQL('DELETE FROM attachments WHERE id = :p1', [AAttachmentID]);
  if (FilePath <> '') and FileExists(FilePath) then
    DeleteFile(FilePath);
end;

end.

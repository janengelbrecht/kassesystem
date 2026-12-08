{ ==============================================================================
  uSelfTestCore.pas — Fase 1–2-kontroller til systemtjekket (SRS-POS-LZR-2026-V1.3)
  [ST-01] SQLite WAL/foreign_keys/busy_timeout  [ST-02] append-only triggers
  [ST-03] 5-års opbevaringslås  [ST-04] CET/UTC+1 + TIME_ADJUST
  [ST-05] OpenSSL 3, SHA-256 kæde, PKCS#12-signering, AES-256 backup
  [ST-06] opskrift/combo-lagertræk  [ST-07] kontant/delbetaling i øre
  [ST-08] hel/delvis retur  [ST-09] træning/mellemregning  [ST-10] Z-rapport
  samt [SEC-AUT-001] [SEC-ROL-001] [SEC-QRB-001] og isoleret demodatabase.

  Flyttet fra CashRegisterPOS.lpr i Fase 4, så TSystemSelfTest (uSystemSelfTest)
  kan afvikle dem både headless (--selftest) og fra Teknikermenuen. Alt kører i
  isolerede temp-databaser; globale tjenester (GAuth) gemmes og genskabes.
  ============================================================================== }
unit uSelfTestCore;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, fpjson, uTypes, uMoneyTime, uHashUtils, uDatabase, uJournal,
  uOpsCatalog, uOpsSales, uDatabaseOps, uAES256, uOpenSSL3, uAuthPrimitives, uSecurityAuth,
  uCryptoOCES, uSelfTestPhase3;

{ Datalagets kernekontroller (Fase 1) i en isoleret midlertidig database. }
procedure RunCoreDataSelfCheck(ACheck: TSelfCheckProc);
{ Kryptografi, brugerstyring, signaturkæde, urkontrol og backup (Fase 2). }
procedure RunSecuritySelfCheck(ACheck: TSelfCheckProc);

implementation

var
  GCheck: TSelfCheckProc = nil;

procedure Check(const ACode, ADescription: String; ACondition: Boolean; const ADetails: String = '');
begin
  GCheck(ACode, ADescription, ACondition, ADetails);
end;

{ Returnerer True, hvis SQL'en kaster en undtagelse (forventet afvisning). }
function SQLIsRejected(ADB: TDatabaseManager; const ASQL: String): Boolean;
begin
  Result := False;
  try
    ADB.ExecSQL(ASQL, []);
  except
    Result := True;
  end;
end;

function StockOf(AOps: TDatabaseOps; const ASKU: String): Double;
begin
  Result := AOps.DB.QueryFloat('SELECT stock_qty FROM products WHERE sku = :p1', [ASKU]);
end;

function OneItem(AOps: TDatabaseOps; const ASKU: String; AQty: Double): TCartItemArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := AOps.LoadCartItem(AOps.FindProductID(ASKU), AQty);
end;

{ Datalagets kernekontroller i en isoleret midlertidig database. }
procedure RunCoreDataSelfCheck(ACheck: TSelfCheckProc);
var
  TmpDir, TestPath, DemoPath, Msg: String;
  DB: TDatabaseManager;
  Ops: TDatabaseOps;
  S: TSaleResult;
  Items: TCartItemArray;
  Before: Double;
  ZBefore: TZReportTotals;
  Broken: Int64;
  Rejected: Boolean;
begin
  GCheck := ACheck;
  Check('HASH', 'SHA-256 testvektor "abc"', SHA256Hex('abc') =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
  Check('HASH', 'PBKDF2-HMAC-SHA256 RFC-testvektor (2 iterationer)',
    BytesToHex(PBKDF2SHA256(StrToBytesRaw('password'), StrToBytesRaw('salt'), 2, 32)) =
    'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43');
  Check('FMT', 'DanishFormatSettings bruger decimalkomma',
    FormatFloat('0.00', 1234.5, DanishFormatSettings) = '1234,50');
  Check('FMT', 'Øre-formatering og moms (46,00 / 25 % af 75,00 = 15,00)',
    (FormatOre(4600) = '46,00') and (CalcVatFromInclOre(7500, 2500) = 1500));

  TmpDir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'CashRegisterPOS_selftest' + PathDelim;
  ForceDirectories(TmpDir);
  TestPath := TmpDir + 'selftest_core.db';
  if FileExists(TestPath) then DeleteFile(TestPath);
  if FileExists(TestPath + '-wal') then DeleteFile(TestPath + '-wal');
  if FileExists(TestPath + '-shm') then DeleteFile(TestPath + '-shm');

  DB := TDatabaseManager.Create(TestPath, omProduction);
  Ops := nil;
  try
    DB.Connect;
    DB.InitializeSchema;
    Ops := TDatabaseOps.Create(DB);
    Ops.SeedInitialData;
    Ops.CurrentUserID := DB.QueryInt64('SELECT id FROM users WHERE username = ''admin''', []);

    Check('ST-01', 'SQLite WAL, foreign_keys og busy_timeout',
      SameText(DB.GetPragma('journal_mode'), 'wal') and (DB.GetPragma('foreign_keys') = '1')
      and (DB.GetPragma('busy_timeout') = '5000'));
    Check('SEED', 'Standarddata: 3 brugere, 9 varer, 1 aktivt event',
      (DB.QueryInt64('SELECT COUNT(*) FROM users', []) = 3)
      and (DB.QueryInt64('SELECT COUNT(*) FROM products', []) = 9) and (Ops.ActiveEventID > 0));

    { Opskrift/combo-lagertræk }
    Before := StockOf(Ops, 'BURGER-BOLLE');
    S := Ops.CompleteSale(OneItem(Ops, 'KONCERTMENU', 1), EmptyBuyerInfo, pmCash, 20000, 0);
    Check('ST-06', 'Combo-salg trækker bolle, bøf, fadøl og T-Shirt L',
      (StockOf(Ops, 'BURGER-BOLLE') = Before - 1) and (StockOf(Ops, 'BURGER-BOEF') = 99)
      and (StockOf(Ops, 'FADOEL-05') = 199) and (StockOf(Ops, 'TSHIRT-L') = 24)
      and (S.ChangeOre = 2000) and (S.KitchenOrderID > 0));
    Check('TID', 'Bon-/ordrenummer med Terminal-ID (K1-0001 / K1-#001)',
      (S.ReceiptNo = 'K1-0001') and (S.OrderNo = 'K1-#001'), S.ReceiptNo + ' ' + S.OrderNo);

    { Delbetaling i øre }
    Items := OneItem(Ops, 'KONCERTMENU', 1);
    SetLength(Items, 2);
    Items[1] := Ops.LoadCartItem(Ops.FindProductID('FADOEL-05'), 1);
    S := Ops.CompleteSale(Items, EmptyBuyerInfo, pmSplitCashMobilePay, 10000, 126);
    Check('ST-07', 'Delbetaling: 226,00 = 100,00 kontant + 126,00 MobilePay',
      (S.TotalOre = 22600) and (S.CashAppliedOre = 10000) and (S.MobilePayOre = 12600)
      and (S.DepositOre = 100));

    { Append-only triggers }
    Check('ST-02', 'UPDATE på electronic_journal afvises',
      SQLIsRejected(DB, 'UPDATE electronic_journal SET total_incl_vat_ore = 0'));
    Check('ST-02', 'DELETE på electronic_journal afvises',
      SQLIsRejected(DB, 'DELETE FROM electronic_journal'));

    { Delvis retur med lager-tilbageførsel og overreturneringsspærre }
    Ops.CompleteSale(OneItem(Ops, 'FADOEL-05', 3), EmptyBuyerInfo, pmMobilePay, 0, 0);
    Before := StockOf(Ops, 'FADOEL-05');
    S := Ops.CreateRefund(Ops.LastSaleReceiptNo, OneItem(Ops, 'FADOEL-05', 2), pmMobilePay);
    Rejected := False;
    try
      Ops.CreateRefund('K1-0003', OneItem(Ops, 'FADOEL-05', 2), pmCash);
    except
      Rejected := True;
    end;
    Check('ST-08', 'Delvis retur (-92,00) tilbagefører lager og afviser overretur',
      (S.TotalOre = -9200) and (StockOf(Ops, 'FADOEL-05') = Before + 2) and Rejected);

    { Træningssalg isoleret fra lager og Z }
    ZBefore := Ops.CalculateZTotals;
    Before := StockOf(Ops, 'FADOEL-05');
    Ops.TrainingMode := True;
    S := Ops.CompleteSale(OneItem(Ops, 'FADOEL-05', 5), EmptyBuyerInfo, pmCash, 50000, 0);
    Ops.LogProformaPrint(OneItem(Ops, 'FADOEL-05', 1));
    Ops.TrainingMode := False;
    Check('ST-09', 'Træningssalg/mellemregning påvirker hverken lager eller Z',
      S.IsTraining and (Copy(S.ReceiptNo, 1, 4) = 'K1-T') and (StockOf(Ops, 'FADOEL-05') = Before)
      and (Ops.CalculateZTotals.SalesInclVatOre = ZBefore.SalesInclVatOre));

    { Træningsordre i køkkenkøen: egen K1-T#-serie, [TRÆNING]-mærke, intet lagertræk }
    Before := StockOf(Ops, 'BURGER-BOLLE');
    Ops.TrainingMode := True;
    S := Ops.CompleteSale(OneItem(Ops, 'BURGER-HJEM', 1), EmptyBuyerInfo, pmCash, 10000, 0);
    Ops.TrainingMode := False;
    Check('ST-09', 'Træningsordre i køkkenkø som K1-T#001 mærket [TRÆNING] uden lagertræk',
      (S.OrderNo = 'K1-T#001') and (S.KitchenOrderID > 0) and IsTrainingOrderNo(S.OrderNo)
      and (Pos(KITCHEN_TRAINING_MARKER, DB.QueryString('SELECT items_summary FROM kitchen_orders ' +
        'WHERE id = :p1', [S.KitchenOrderID])) = 1) and (StockOf(Ops, 'BURGER-BOLLE') = Before),
      S.OrderNo);

    { Z-rapport med kassedifference }
    Rejected := False;
    try
      Ops.CloseZReport(0, 12345, '');
    except
      Rejected := True;
    end;
    Msg := Ops.CloseZReport(0, Ops.CalculateZTotals.SalesCashOre, '');
    Check('ST-10', 'Z-rapport kræver forklaring ved difference og lukker ved 0,00',
      Rejected and (Msg = 'K1-Z001') and (Ops.CalculateZTotals.SaleCount = 0), Msg);

    { Hash-kæde }
    Check('CHAIN', 'SHA-256 signaturkæde er intakt', Ops.Journal.VerifyChain(Broken, Msg), Msg);

    { 5-års opbevaringslås }
    Ops.AddExpense('Test', 'Låsetest', 1000, 200, 2210, '');
    Rejected := False;
    try
      DB.DeleteExpense(DB.LastInsertID);
    except
      on E: ERetentionLockError do
        Rejected := True;
    end;
    Check('ST-03', '5-års opbevaringslås afviser sletning af årets udlæg', Rejected);
  finally
    Ops.Free;
    DB.Free;
  end;

  { Isoleret demodatabase }
  DemoPath := TmpDir + DEMO_DB_FILENAME;
  TDatabaseOps.RecreateDemoDatabase(DemoPath);
  DB := TDatabaseManager.Create(DemoPath, omDemo);
  Ops := nil;
  try
    DB.Connect;
    Ops := TDatabaseOps.Create(DB);
    Check('DEMO', 'Demo: 12 salg, 1 delvis retur, 1 delbetaling',
      (DB.QueryInt64('SELECT COUNT(*) FROM electronic_journal WHERE event_type = ''SALE''', []) = 12)
      and (DB.QueryInt64('SELECT COUNT(*) FROM electronic_journal WHERE event_type = ''REFUND''', []) = 1)
      and (DB.QueryInt64('SELECT COUNT(*) FROM electronic_journal WHERE payment_method = ''SPLIT_CASH_MOBILEPAY''', []) = 1));
    Check('DEMO', 'Demo: 2 aktive køkkenordrer, 2 udlæg, DEMO-Z001, 2 varer under minimum',
      (DB.QueryInt64('SELECT COUNT(*) FROM kitchen_orders WHERE status <> ''DELIVERED''', []) = 2)
      and (DB.QueryInt64('SELECT COUNT(*) FROM expenses WHERE attachment_id IS NOT NULL', []) = 2)
      and (DB.QueryString('SELECT z_report_code FROM z_reports', []) = 'DEMO-Z001')
      and (Ops.LowStockCount = 2));
    Check('DEMO', 'Demo: signaturkæde intakt', Ops.Journal.VerifyChain(Broken, Msg), Msg);
  finally
    Ops.Free;
    DB.Free;
  end;
end;


function CountRows(ADB: TDatabaseManager; const ASQL: String): Int64;
begin
  Result := ADB.QueryInt64(ASQL, []);
end;

{ Fase 2: kryptografi, brugerstyring, signaturkæde, urkontrol og backup
  ([SEC-AUT-001] [SEC-ROL-001] [SEC-QRB-001] [LEG-CHN-001] [LEG-CLK-001] [SEC-BKP-001]). }
procedure RunSecuritySelfCheck(ACheck: TSelfCheckProc);
const
  RFC6238_SECRET = '12345678901234567890';
var
  TmpDir, TestPath, Secret, Badge, Msg, Code, BkpFile, Restored: String;
  DB, RDB: TDatabaseManager;
  Ops, ROps: TDatabaseOps;
  Auth: TSecurityAuth;
  Crypto: TOCESCryptoManager;
  Ctx: TAES256Context;
  Blk: TAESBlock;
  Key, Plain, Enc: TBytes;
  I, Checked, Failed: Integer;
  AdminID, Broken, JournalCount: Int64;
  LR: TLoginResult;
  SavedAuth: TSecurityAuth;
  Rejected, LockOk: Boolean;
  SR: TSearchRec;
begin
  GCheck := ACheck;
  SavedAuth := GAuth;
  { AES-256 (FIPS-197 C.3) og passphrase-beholder }
  Key := nil;
  SetLength(Key, 32);
  for I := 0 to 31 do
    Key[I] := I;
  for I := 0 to 15 do
    Blk[I] := (I shl 4) or I;
  AES256Init(Ctx, Key);
  AES256EncryptBlock(Ctx, Blk);
  Plain := nil;
  SetLength(Plain, 16);
  Move(Blk[0], Plain[0], 16);
  Msg := BytesToHex(Plain);
  AES256DecryptBlock(Ctx, Blk);
  Check('ST-05', 'AES-256 FIPS-197 testvektor (krypter + dekrypter)',
    (Msg = '8ea2b7ca516745bfeafc49904b496089') and (Blk[1] = $11) and (Blk[15] = $FF), Msg);
  Plain := StrToBytesRaw('Kassebackup ÆØÅ 1234567890');
  Enc := EncryptBytesWithPassphrase(Plain, 'hemmelig-frase', 2000);
  Rejected := False;
  Enc[50] := Enc[50] xor 1;
  try
    DecryptBytesWithPassphrase(Enc, 'hemmelig-frase');
  except
    on E: EAESError do Rejected := True;
  end;
  Enc[50] := Enc[50] xor 1;
  Check('BKP', 'AES-256-CBC + HMAC: rundtur og afvisning af manipuleret fil',
    (BytesToHex(DecryptBytesWithPassphrase(Enc, 'hemmelig-frase')) = BytesToHex(Plain)) and Rejected);

  { RFC 6238 TOTP-testvektorer (SHA-1) }
  Check('SEC-AUT', 'TOTP RFC 6238 (T=59 -> 94287082, T=1111111109 -> 07081804)',
    (ComputeTOTP(StrToBytesRaw(RFC6238_SECRET), 59, 8) = '94287082') and
    (ComputeTOTP(StrToBytesRaw(RFC6238_SECRET), 1111111109, 8) = '07081804') and
    (BytesToHex(Base32Decode(Base32Encode(StrToBytesRaw(RFC6238_SECRET)))) =
     BytesToHex(StrToBytesRaw(RFC6238_SECRET))));

  TmpDir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'CashRegisterPOS_selftest' + PathDelim;
  ForceDirectories(TmpDir + 'backups');
  if FindFirst(TmpDir + 'backups' + PathDelim + '*.enc', faAnyFile, SR) = 0 then
  begin
    repeat
      DeleteFile(TmpDir + 'backups' + PathDelim + SR.Name);
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  TestPath := TmpDir + 'selftest_security.db';
  DeleteFile(TestPath); DeleteFile(TestPath + '-wal'); DeleteFile(TestPath + '-shm');
  DeleteFile(TmpDir + 'selftest_security_test_cert.p12');

  DB := TDatabaseManager.Create(TestPath, omProduction);
  Ops := nil;
  Auth := nil;
  Crypto := nil;
  try
    DB.Connect;
    DB.InitializeSchema;
    Ops := TDatabaseOps.Create(DB);
    Ops.SeedInitialData;
    Auth := TSecurityAuth.Create(Ops);
    GAuth := Auth;
    AdminID := DB.QueryInt64('SELECT id FROM users WHERE username = ''admin''', []);

    { Login, PIN, lockout }
    LR := Auth.LoginWithPIN('admin', '9999');
    Check('SEC-AUT', 'Forkert PIN afvises og logges i audit_log',
      (LR = lrWrongSecret) and not Auth.IsLoggedIn and
      (CountRows(DB, 'SELECT COUNT(*) FROM audit_log WHERE action = ''LOGIN_FAIL''') = 1));
    for I := 1 to MAX_LOGIN_FAILURES do
      Auth.LoginWithPIN('bar1', '1111');
    LockOk := Auth.LoginWithPIN('bar1', '0000') = lrLockedOut;
    LR := Auth.LoginWithPIN('admin', '1234');
    Check('SEC-AUT', 'Korrekt PIN logger ind; 5 fejlforsøg spærrer brugeren',
      (LR = lrSuccess) and (Ops.CurrentUserID = AdminID) and LockOk);

    { RBAC }
    Check('SEC-ROL', 'RBAC: Frivillig = Fane 1-2, Kasseansvarlig = Fane 1-5, Admin uden Teknikermenu',
      RoleCanAccessScreen(rvVolunteer, scKitchen) and not RoleCanAccessScreen(rvVolunteer, scCatalog) and
      RoleCanAccessScreen(rvManager, scReconciliation) and not RoleCanAccessScreen(rvManager, scAccounting) and
      (permRegisterExpense in RolePermissions(rvManager)) and RoleCanAccessScreen(rvAdmin, scSettings) and
      not RoleCanAccessScreen(rvAdmin, scTechnician) and RoleCanAccessScreen(rvTechnician, scTechnician) and
      Auth.HasPermission(permManageUsers) and not Auth.HasPermission(permTechnicianMenu));

    { TOTP-tilmelding, 2FA-krav og replay-værn }
    Secret := Auth.BeginTOTPEnrollment(AdminID);
    Code := ComputeTOTP(Base32Decode(Secret), CurrentUnixTimeUTC);
    Rejected := Auth.ConfirmTOTPEnrollment(AdminID, Code);
    Auth.Logout;
    LR := Auth.LoginWithPIN('admin', '1234');
    Check('SEC-AUT', 'TOTP 2FA: tilmelding, krav om engangskode, replay afvises, næste kode accepteres',
      Rejected and (LR = lrTOTPRequired) and (Auth.LoginWithPIN('admin', '1234', Code) = lrWrongTOTP) and
      (Auth.LoginWithPIN('admin', '1234', ComputeTOTP(Base32Decode(Secret),
        CurrentUnixTimeUTC + TOTP_STEP_SECONDS)) = lrSuccess));

    { QR-badge }
    Badge := Auth.GenerateQRBadge(AdminID);
    Auth.Logout;
    LR := Auth.LoginWithQR(Badge);
    Msg := DB.QueryString('SELECT login_qr_token_hash FROM users WHERE id = :p1', [AdminID]);
    Auth.RevokeQRBadge(AdminID);
    Check('SEC-QRB', 'QR-badge POSAUTH:<id>:<64 hex>, kun SHA-256 gemt, login og tilbagekaldelse',
      (LR = lrSuccess) and (Length(Badge) = Length('POSAUTH:') + Length(IntToStr(AdminID)) + 65) and
      (Pos(Copy(Badge, Length(Badge) - 63, 64), Msg) = 0) and (Length(Msg) = 64) and
      (Auth.LoginWithQR(Badge) = lrInvalidQR) and
      (CountRows(DB, 'SELECT COUNT(*) FROM audit_log WHERE action = ''QR_LOGIN''') = 1));

    { OpenSSL 3, testcertifikat og signaturkæde }
    Crypto := TOCESCryptoManager.Create(Ops);
    Crypto.CertDir := TmpDir;
    Crypto.BackupDir := TmpDir + 'backups';
    LockOk := Crypto.InitializeOpenSSL;
    Check('ST-05', 'OpenSSL 3 indlæst: ' + OpenSSL3VersionText + ' (' + OpenSSL3LibraryPath + ')', LockOk,
      Crypto.OpenSSLError);
    Check('ST-05', 'Selvsigneret PKCS#12 testcertifikat genereret og indlæst',
      Crypto.EnsureSigningCertificate and Crypto.Certificate.IsTest and
      (Copy(Crypto.Certificate.Serial, 1, 5) = 'TEST-') and (Crypto.Certificate.DaysUntilExpiry > 3000),
      Crypto.Certificate.Subject);
    Crypto.AttachToJournal;
    Ops.CompleteSale(OneItem(Ops, 'FADOEL-05', 2), EmptyBuyerInfo, pmCash, 10000, 0);
    Ops.CompleteSale(OneItem(Ops, 'KONCERTMENU', 1), EmptyBuyerInfo, pmMobilePay, 0, 0);
    Check('ST-05', 'Journal signeret med RSA/SHA-256 (EVP_DigestSign) og verificeret',
      Crypto.VerifyJournalSignatures(Checked, Failed, Msg) and (Checked = 2) and
      Ops.Journal.VerifyChain(Broken, Code) and
      not Crypto.VerifyPayloadSignature('manipuleret', DB.QueryString(
        'SELECT signature FROM electronic_journal ORDER BY entry_id DESC LIMIT 1', [])), Msg);

    { Urkontrol (dansk normaltid, TIME_ADJUST) }
    DB.SetSetting('last_known_cet_time', FormatCETTimestamp(IncHour(GetDanishNormalTime, 1)));
    Rejected := Crypto.CheckClock = ccBackward;
    Crypto.ClockOverride := IncSecond(GetDanishNormalTime, 600);
    Rejected := Rejected and (Crypto.CheckClock = ccForwardJump);
    Crypto.ClockOverride := 0;
    Check('ST-04', 'Urkontrol: tilbagestilling og fremspring > 300 sek. logges som signeret TIME_ADJUST',
      Rejected and (CountRows(DB, 'SELECT COUNT(*) FROM electronic_journal WHERE ' +
        'event_type = ''TIME_ADJUST'' AND certificate_serial LIKE ''TEST-%''') = 2) and
      (Pos('+01:00', DB.GetSetting('last_known_cet_time', '')) > 0));

    { Z-rapport udløser automatisk AES-256 backup; gendannelse }
    Ops.CloseZReport(0, Ops.CalculateZTotals.SalesCashOre, '');
    BkpFile := '';
    if FindFirst(TmpDir + 'backups' + PathDelim + 'K1_backup_*.enc', faAnyFile, SR) = 0 then
    begin
      BkpFile := TmpDir + 'backups' + PathDelim + SR.Name;
      FindClose(SR);
    end;
    JournalCount := Ops.Journal.EntryCount;
    Rejected := False;
    try
      Crypto.RestoreBackupArchive(BkpFile, 'forkert-frase', TmpDir + 'restore_bad');
    except
      on E: EAESError do Rejected := True;
    end;
    Restored := '';
    if BkpFile <> '' then
      Restored := Crypto.RestoreBackupArchive(BkpFile, Crypto.BackupPassphrase, TmpDir + 'restore');
    RDB := TDatabaseManager.Create(Restored, omProduction);
    ROps := nil;
    try
      if Restored <> '' then
      begin
        RDB.Connect;
        ROps := TDatabaseOps.Create(RDB);
      end;
      Check('ST-05', 'Z-rapport -> K1_backup_*.enc (VACUUM INTO + ZIP + AES-256), gendannet og intakt',
        (BkpFile <> '') and Rejected and (ROps <> nil) and
        (ROps.Journal.EntryCount = JournalCount) and ROps.Journal.VerifyChain(Broken, Msg) and
        (CountRows(DB, 'SELECT COUNT(*) FROM audit_log WHERE action = ''BACKUP_CREATED''') = 1),
        BkpFile + ' ' + Msg);
    finally
      ROps.Free;
      RDB.Free;
    end;
    Crypto.DetachFromJournal;
  finally
    GAuth := SavedAuth;
    Crypto.Free;
    Auth.Free;
    Ops.Free;
    DB.Free;
  end;
end;
end.

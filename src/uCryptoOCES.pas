{ ==============================================================================
  uCryptoOCES.pas — TOCESCryptoManager: OCES3/PKCS#12-signering, urkontrol, backup
  SRS-POS-LZR-2026-V1.3 · [LEG-CHN-001] [LEG-CLK-001] [SEC-BKP-001] [ST-04] [ST-05]

  Ansvar (lavniveau-detaljer ligger i under-units, [ARK-MOD-001]):
  1. OpenSSL 3 runtime-loader med platformspecifikke stier (uOpenSSL3).
  2. Indlæsning af PKCS#12 (.p12/.pfx) OCES3-virksomhedscertifikat og signering
     af journalens payload_hash med EVP_DigestSign (SHA256withRSA/ECDSA), Base64.
     Uden produktionscertifikat genereres et lokalt selvsigneret RSA-2048 test-
     certifikat; certifikatserien præfikses 'TEST-', så boner markeres som test.
  3. Tilslutning til TJournalWriter.Signer — kæde-hashing (prev_entry_hash,
     kanonisk JSON, payload_hash) udføres af uJournal med uHashUtils.SHA256Hex.
  4. Urkontrol: dansk normaltid (CET/UTC+1) sammenlignes ved opstart og hvert
     60. sekund med 'last_known_cet_time'; afvigelser > 300 sek. logges som
     signeret TIME_ADJUST-post med før- og eftertidspunkt.
  5. Krypteret backup (uBackupArchive): automatisk efter hver Z-rapport i
     produktionsdrift samt manuelt; adgangsfrase i app_settings.
  ============================================================================== }
unit uCryptoOCES;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, fpjson, base64, sqldb,
  uTypes, uMoneyTime, uHashUtils, uDatabase, uJournal, uDatabaseOps,
  uOpenSSL3, uAES256, uAuthPrimitives, uSecurityAuth, uBackupArchive;

type
  ECryptoError = class(Exception);

  { Oplysninger om det aktive signeringscertifikat (vises i Fane 8). }
  TCertificateInfo = record
    Loaded, IsTest: Boolean;
    FilePath, Serial, Subject, Issuer: String;
    DaysUntilExpiry: Integer;
  end;

  TClockCheckResult = (ccOK, ccFirstRun, ccBackward, ccForwardJump);

  TOCESCryptoManager = class
  private
    FOps: TDatabaseOps;
    FDB: TDatabaseManager;
    FOpenSSLError: String;
    FKey: PEVP_PKEY;
    FCert: PX509;
    FCertInfo: TCertificateInfo;
    FClockBaseValid: Boolean;
    FClockBaseTime: TDateTime;
    FClockBaseTick: QWord;
    FClockOverride: TDateTime;
    FBackupDir, FCertDir: String;
    procedure FreeKeyMaterial;
    procedure HandleZReportClosed(const AZReportCode: String);
    procedure LogTimeAdjust(const ABefore, AAfter: TDateTime; ADeviationSec: Int64; const ADirection: String);
    function TestCertificatePath: String;
  public
    constructor Create(AOps: TDatabaseOps);
    destructor Destroy; override;

    { ---------- OpenSSL 3 og certifikater [LEG-CHN-001] ---------- }
    function InitializeOpenSSL: Boolean;
    function LoadPKCS12(const AFileName, APassword: String; AIsTest: Boolean = False): Boolean;
    function CreateSelfSignedTestCertificate(const AFileName, APassword, ACommonName: String;
      AValidDays: Integer = 3650): Boolean;
    { Produktionscertifikat fra app_settings, ellers lokalt testcertifikat. }
    function EnsureSigningCertificate: Boolean;
    { Kopierer .p12/.pfx til certs/, beskytter filen og gemmer stien. }
    function InstallProductionCertificate(const ASourceFile, APassword: String): Boolean;
    { TJournalSignFunc-kompatibel signer. }
    function SignPayloadHash(const APayloadHash: String; out ASignature, ACertSerial: String): Boolean;
    function VerifyPayloadSignature(const APayloadHash, ASignatureB64: String): Boolean;
    { Verificerer alle journalposter signeret med det aktive certifikat. }
    function VerifyJournalSignatures(out AChecked, AFailed: Integer; out AMessage: String): Boolean;
    { Sætter Journal.Signer (hvis nøgle er indlæst) og Z-rapport-backuphook. }
    procedure AttachToJournal;
    procedure DetachFromJournal;
    function StatusText: String;

    { ---------- Urkontrol [LEG-CLK-001] ---------- }
    function CurrentCETTime: TDateTime;
    function CheckClock: TClockCheckResult;

    { ---------- Krypteret backup [SEC-BKP-001] ---------- }
    function BackupPassphrase: String;
    procedure SetBackupPassphrase(const APassphrase: String);
    function CreateEncryptedBackup(const APassphrase: String = ''; const AReason: String = 'MANUAL'): String;
    { Dekrypterer og udpakker; returnerer stien til den gendannede database. }
    function RestoreBackupArchive(const ABackupFile, APassphrase, ATargetDir: String): String;

    property OpenSSLError: String read FOpenSSLError;
    property Certificate: TCertificateInfo read FCertInfo;
    property ClockOverride: TDateTime read FClockOverride write FClockOverride;
    property BackupDir: String read FBackupDir write FBackupDir;
    property CertDir: String read FCertDir write FCertDir;
  end;

const
  CLOCK_TOLERANCE_SECONDS = 300;
  CLOCK_CHECK_INTERVAL_MS = 60000;   { GUI-timeren (Fase 5) kalder CheckClock }
  TEST_SERIAL_PREFIX = 'TEST-';

var
  GCrypto: TOCESCryptoManager = nil;

implementation

function BytesToRawString(const AData: TBytes): String;
begin
  Result := '';
  SetLength(Result, Length(AData));
  if Length(AData) > 0 then
    Move(AData[0], Result[1], Length(AData));
end;

{ ------------------------------------------------------------------------------
  Livscyklus
  ------------------------------------------------------------------------------ }

constructor TOCESCryptoManager.Create(AOps: TDatabaseOps);
begin
  inherited Create;
  FOps := AOps;
  FDB := AOps.DB;
  FKey := nil;
  FCert := nil;
  FCertInfo := Default(TCertificateInfo);
  FClockBaseValid := False;
  FClockOverride := 0;
  FBackupDir := GetBackupDir;
  FCertDir := GetCertDir;
end;

destructor TOCESCryptoManager.Destroy;
begin
  { Kalderen skal kalde DetachFromJournal, før databasen lukkes. }
  FreeKeyMaterial;
  inherited Destroy;
end;

procedure TOCESCryptoManager.FreeKeyMaterial;
begin
  if (FKey <> nil) and OpenSSL3Loaded then
    EVP_PKEY_free(FKey);
  if (FCert <> nil) and OpenSSL3Loaded then
    X509_free(FCert);
  FKey := nil;
  FCert := nil;
  FCertInfo := Default(TCertificateInfo);
end;

function TOCESCryptoManager.InitializeOpenSSL: Boolean;
begin
  Result := LoadOpenSSL3(FOpenSSLError);
  if not Result then
    FDB.WriteAuditLog(0, 'OPENSSL_MISSING', FOpenSSLError);
end;

{ ------------------------------------------------------------------------------
  Certifikater
  ------------------------------------------------------------------------------ }

function TOCESCryptoManager.LoadPKCS12(const AFileName, APassword: String; AIsTest: Boolean): Boolean;
var
  NewKey: PEVP_PKEY;
  NewCert: PX509;
begin
  Result := False;
  if not OpenSSL3Loaded or not FileExists(AFileName) then
    Exit;
  if not OSSLParsePKCS12(ReadFileBytes(AFileName), APassword, NewKey, NewCert) then
  begin
    FDB.WriteAuditLog(0, 'CERT_LOAD_FAILED', AFileName + ': ' + OpenSSLLastErrorText);
    Exit;
  end;
  FreeKeyMaterial;
  FKey := NewKey;
  FCert := NewCert;
  FCertInfo.Loaded := True;
  FCertInfo.IsTest := AIsTest;
  FCertInfo.FilePath := AFileName;
  FCertInfo.Serial := OSSLCertSerialHex(FCert);
  if AIsTest then
    FCertInfo.Serial := TEST_SERIAL_PREFIX + FCertInfo.Serial;
  FCertInfo.Subject := OSSLCertSubject(FCert);
  FCertInfo.Issuer := OSSLCertIssuer(FCert);
  FCertInfo.DaysUntilExpiry := OSSLCertDaysUntilExpiry(FCert);
  if FCertInfo.DaysUntilExpiry < 30 then
    FDB.WriteAuditLog(0, 'CERT_EXPIRY_WARNING', Format('%s udløber om %d dage',
      [FCertInfo.Serial, FCertInfo.DaysUntilExpiry]));
  Result := True;
end;

function TOCESCryptoManager.CreateSelfSignedTestCertificate(const AFileName, APassword,
  ACommonName: String; AValidDays: Integer): Boolean;
var
  Der: TBytes;
begin
  Der := OSSLCreateSelfSignedPKCS12(APassword, FDB.GetSetting('company_name', APP_NAME),
    ACommonName, AValidDays);
  Result := Length(Der) > 0;
  if not Result then
    Exit;
  ForceDirectories(ExtractFilePath(AFileName));
  WriteFileBytes(AFileName, Der);
  ProtectFile(AFileName);
  FDB.WriteAuditLog(0, 'TEST_CERT_CREATED', AFileName);
end;

function TOCESCryptoManager.TestCertificatePath: String;
begin
  { Én testnøgle pr. databasefil, så demo og produktion aldrig deler nøgle. }
  Result := IncludeTrailingPathDelimiter(FCertDir) +
    ChangeFileExt(ExtractFileName(FDB.DbPath), '') + '_test_cert.p12';
end;

function TOCESCryptoManager.EnsureSigningCertificate: Boolean;
var
  ProdPath, TestPass: String;
begin
  Result := False;
  if not OpenSSL3Loaded then
    Exit;
  ProdPath := FDB.GetSetting('oces3_cert_path', '');
  if (ProdPath <> '') and LoadPKCS12(ProdPath, FDB.GetSetting('oces3_cert_password', ''), False) then
    Exit(True);
  TestPass := FDB.GetSetting('local_test_cert_password', '');
  if TestPass = '' then
  begin
    TestPass := SecureRandomHex(24);
    FDB.SetSetting('local_test_cert_password', TestPass);
  end;
  if LoadPKCS12(TestCertificatePath, TestPass, True) then
    Exit(True);
  if CreateSelfSignedTestCertificate(TestCertificatePath, TestPass,
    'TEST ' + FDB.GetSetting('terminal_id', DEFAULT_TERMINAL_ID) + ' (ikke OCES3)') then
    Result := LoadPKCS12(TestCertificatePath, TestPass, True);
end;

function TOCESCryptoManager.InstallProductionCertificate(const ASourceFile, APassword: String): Boolean;
var
  Target: String;
begin
  if GAuth <> nil then
    GAuth.RequirePermission(permManageCertificates);
  Target := IncludeTrailingPathDelimiter(FCertDir) + 'oces3_' + ExtractFileName(ASourceFile);
  ForceDirectories(FCertDir);
  WriteFileBytes(Target, ReadFileBytes(ASourceFile));
  ProtectFile(Target);
  Result := LoadPKCS12(Target, APassword, False);
  if not Result then
  begin
    DeleteFile(Target);
    EnsureSigningCertificate;   { behold/genindlæs det hidtidige certifikat }
    Exit;
  end;
  FDB.SetSetting('oces3_cert_path', Target);
  FDB.SetSetting('oces3_cert_password', APassword);
  FDB.WriteAuditLog(FOps.CurrentUserID, 'CERT_INSTALLED', FCertInfo.Serial + ' ' + FCertInfo.Subject);
  AttachToJournal;
end;

{ ------------------------------------------------------------------------------
  Signering og verifikation (SHA256withRSA/ECDSA via EVP_DigestSign)
  ------------------------------------------------------------------------------ }

function TOCESCryptoManager.SignPayloadHash(const APayloadHash: String;
  out ASignature, ACertSerial: String): Boolean;
var
  Sig: TBytes;
begin
  ASignature := '';
  ACertSerial := '';
  Sig := OSSLSignSHA256(FKey, APayloadHash);
  Result := Length(Sig) > 0;
  if Result then
  begin
    ASignature := EncodeStringBase64(BytesToRawString(Sig));
    ACertSerial := FCertInfo.Serial;
  end;
end;

function TOCESCryptoManager.VerifyPayloadSignature(const APayloadHash, ASignatureB64: String): Boolean;
begin
  Result := OSSLVerifySHA256(FCert, APayloadHash, DecodeStringBase64(ASignatureB64));
end;

function TOCESCryptoManager.VerifyJournalSignatures(out AChecked, AFailed: Integer;
  out AMessage: String): Boolean;
var
  Q: TSQLQuery;
  Other: Int64;
begin
  AChecked := 0;
  AFailed := 0;
  AMessage := '';
  if not FCertInfo.Loaded then
  begin
    AMessage := 'Intet certifikat indlæst — signaturer kan ikke verificeres.';
    Exit(False);
  end;
  Q := FDB.OpenQuery('SELECT entry_id, payload_hash, signature FROM electronic_journal ' +
    'WHERE certificate_serial = :p1 ORDER BY entry_id', [FCertInfo.Serial]);
  try
    while not Q.EOF do
    begin
      Inc(AChecked);
      if not VerifyPayloadSignature(Q.Fields[1].AsString, Q.Fields[2].AsString) then
      begin
        Inc(AFailed);
        if AFailed = 1 then
          AMessage := Format('Første ugyldige signatur: entry_id %d. ', [Q.Fields[0].AsLargeInt]);
      end;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  Other := FDB.QueryInt64('SELECT COUNT(*) FROM electronic_journal WHERE certificate_serial <> :p1',
    [FCertInfo.Serial]);
  AMessage := AMessage + Format('%d poster verificeret med %s, %d fejl; %d poster signeret med ' +
    'andre certifikater.', [AChecked, FCertInfo.Serial, AFailed, Other]);
  Result := AFailed = 0;
end;

procedure TOCESCryptoManager.AttachToJournal;
begin
  if FKey <> nil then
    FOps.Journal.Signer := @SignPayloadHash;
  FOps.OnZReportClosed := @HandleZReportClosed;
end;

procedure TOCESCryptoManager.DetachFromJournal;
begin
  FOps.Journal.Signer := nil;
  FOps.OnZReportClosed := nil;
end;

function TOCESCryptoManager.StatusText: String;
begin
  if not OpenSSL3Loaded then
    Exit('ADVARSEL: OpenSSL 3 er ikke indlæst — journalen signeres med lokal TEST-HMAC. ' +
      FOpenSSLError);
  Result := 'OpenSSL: ' + OpenSSL3VersionText + ' (' + OpenSSL3LibraryPath + ')' + LineEnding;
  if not FCertInfo.Loaded then
    Result := Result + 'ADVARSEL: Intet signeringscertifikat indlæst.'
  else
  begin
    Result := Result + Format('Certifikat: %s, serie %s, udløber om %d dage',
      [FCertInfo.Subject, FCertInfo.Serial, FCertInfo.DaysUntilExpiry]);
    if FCertInfo.IsTest then
      Result := Result + LineEnding + 'ADVARSEL: Selvsigneret TESTcertifikat — boner markeres som test.';
  end;
end;

{ ------------------------------------------------------------------------------
  Urkontrol [LEG-CLK-001]
  ------------------------------------------------------------------------------ }

function TOCESCryptoManager.CurrentCETTime: TDateTime;
begin
  if FClockOverride <> 0 then
    Result := FClockOverride
  else
    Result := GetDanishNormalTime;
end;

procedure TOCESCryptoManager.LogTimeAdjust(const ABefore, AAfter: TDateTime;
  ADeviationSec: Int64; const ADirection: String);
var
  Extra: TJSONObject;
  SavedUser: Int64;
  SavedTraining: Boolean;
begin
  SavedUser := FOps.CurrentUserID;
  SavedTraining := FOps.TrainingMode;
  Extra := TJSONObject.Create;
  try
    Extra.Add('time_before', FormatCETTimestamp(ABefore));
    Extra.Add('time_after', FormatCETTimestamp(AAfter));
    Extra.Add('deviation_seconds', ADeviationSec);
    Extra.Add('direction', ADirection);
    { Urkontrollen kører også før login: posten tilskrives systemets ældste
      aktive administrator/tekniker. }
    if FOps.CurrentUserID <= 0 then
      FOps.CurrentUserID := FDB.QueryInt64('SELECT MIN(id) FROM users WHERE is_active = 1 AND ' +
        'role IN (''rvAdmin'', ''rvTechnician'')', [], 0);
    FOps.TrainingMode := False;
    if FOps.CurrentUserID > 0 then
      FOps.LogJournalEvent(jetTimeAdjust, 0, 'Urafvigelse registreret (' + ADirection + ')', Extra);
  finally
    Extra.Free;
    FOps.CurrentUserID := SavedUser;
    FOps.TrainingMode := SavedTraining;
  end;
end;

function TOCESCryptoManager.CheckClock: TClockCheckResult;
var
  NowCET, Expected, Last: TDateTime;
  Deviation: Int64;
begin
  Result := ccOK;
  NowCET := CurrentCETTime;
  if FClockBaseValid then
    { Under drift: forventet tid = sidste kontrol + forløbet monoton tid. }
    Expected := FClockBaseTime + (GetTickCount64 - FClockBaseTick) / MSecsPerDay
  else if ParseCETTimestamp(FDB.GetSetting('last_known_cet_time', ''), Last) then
    Expected := Last   { ved opstart: uret må kun gå fremad siden sidste kørsel }
  else
  begin
    Result := ccFirstRun;
    Expected := NowCET;
  end;
  Deviation := Round((NowCET - Expected) * SecsPerDay);
  if Deviation < -CLOCK_TOLERANCE_SECONDS then
    Result := ccBackward
  else if FClockBaseValid and (Deviation > CLOCK_TOLERANCE_SECONDS) then
    Result := ccForwardJump;
  if Result = ccBackward then
    LogTimeAdjust(Expected, NowCET, Deviation, 'BACKWARD')
  else if Result = ccForwardJump then
    LogTimeAdjust(Expected, NowCET, Deviation, 'FORWARD');
  FDB.SetSetting('last_known_cet_time', FormatCETTimestamp(NowCET));
  FClockBaseTime := NowCET;
  FClockBaseTick := GetTickCount64;
  FClockBaseValid := True;
end;

{ ------------------------------------------------------------------------------
  Krypteret backup [SEC-BKP-001]
  ------------------------------------------------------------------------------ }

function TOCESCryptoManager.BackupPassphrase: String;
begin
  Result := FDB.GetSetting('backup_passphrase', '');
  if Result = '' then
  begin
    Result := SecureRandomHex(16);
    FDB.SetSetting('backup_passphrase', Result);
    FDB.WriteAuditLog(0, 'BACKUP_KEY_GENERATED', 'Ny backup-adgangsfrase genereret (vises i Fane 8).');
  end;
end;

procedure TOCESCryptoManager.SetBackupPassphrase(const APassphrase: String);
begin
  if GAuth <> nil then
    GAuth.RequirePermission(permSettings);
  if Length(APassphrase) < 12 then
    raise ECryptoError.Create('Backup-adgangsfrasen skal være mindst 12 tegn.');
  FDB.SetSetting('backup_passphrase', APassphrase);
  FDB.WriteAuditLog(FOps.CurrentUserID, 'BACKUP_KEY_CHANGED', 'Backup-adgangsfrase ændret.');
end;

function TOCESCryptoManager.CreateEncryptedBackup(const APassphrase, AReason: String): String;
var
  Req: TBackupRequest;
begin
  Req := Default(TBackupRequest);
  Req.DB := FDB;
  Req.TerminalID := FOps.Journal.TerminalID;
  Req.BackupDir := FBackupDir;
  Req.Passphrase := APassphrase;
  if Req.Passphrase = '' then
    Req.Passphrase := BackupPassphrase;
  Req.Reason := AReason;
  Req.JournalEntries := FOps.Journal.EntryCount;
  Req.CreatedAt := CurrentCETTime;
  Req.UserID := FOps.CurrentUserID;
  Result := CreateEncryptedBackupArchive(Req);
end;

function TOCESCryptoManager.RestoreBackupArchive(const ABackupFile, APassphrase,
  ATargetDir: String): String;
begin
  Result := RestoreEncryptedBackupArchive(ABackupFile, APassphrase, ATargetDir);
  FDB.WriteAuditLog(FOps.CurrentUserID, 'BACKUP_RESTORED',
    ExtractFileName(ABackupFile) + ' -> ' + ATargetDir);
end;

procedure TOCESCryptoManager.HandleZReportClosed(const AZReportCode: String);
begin
  { Automatisk backup kun i produktionsdrift (ikke træning/demo). }
  if FDB.OperatingMode = omProduction then
    CreateEncryptedBackup('', 'Z_REPORT ' + AZReportCode);
end;

end.

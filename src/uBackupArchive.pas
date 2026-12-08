{ ==============================================================================
  uBackupArchive.pas — Atomisk, AES-256-krypteret backup og gendannelse
  SRS-POS-LZR-2026-V1.3 · [SEC-BKP-001] · under-unit til uCryptoOCES ([ARK-MOD-001])

  Forløb ved CreateEncryptedBackupArchive:
  1. VACUUM INTO '<temp>/database.db' — konsistent kopi, også mens WAL er aktiv
     og kassen kører (Single-Writer-forbindelsen bruges, [ARK-SYS-004]).
  2. ZIP-arkiv (FPC zipper) med database/, attachments/ (alle filer registreret
     i attachments-tabellen) og manifest.json (version, Terminal-ID, tidspunkt,
     årsag, databasens SHA-256, antal bilag og journalposter).
  3. Kryptering med AES-256-CBC + HMAC-SHA256 og PBKDF2-nøgleafledning (uAES256)
     til <TerminalID>_backup_YYYYMMDD_HHNNSS.enc i backups/.
  4. Filen beskyttes (chmod 0600 / icacls), og arbejdsmappen slettes altid.
  RestoreEncryptedBackupArchive dekrypterer (MAC verificeres før dekryptering)
  og udpakker til en valgfri mappe uden at røre den kørende database.
  ============================================================================== }
unit uBackupArchive;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, zipper, sqldb, uTypes, uMoneyTime, uHashUtils, uDatabase,
  uAES256, uAuthPrimitives;

type
  EBackupError = class(Exception);

  { Parametre til én backupkørsel. }
  TBackupRequest = record
    DB: TDatabaseManager;
    TerminalID: String;
    BackupDir: String;
    Passphrase: String;
    Reason: String;          { f.eks. 'MANUAL' eller 'Z_REPORT K1-Z004' }
    JournalEntries: Int64;
    CreatedAt: TDateTime;    { dansk normaltid (CET) }
    UserID: Int64;           { til audit_log (0 = system) }
  end;

{ Returnerer den fulde sti til den krypterede .enc-fil. }
function CreateEncryptedBackupArchive(const AReq: TBackupRequest): String;
{ Returnerer stien til den gendannede databasefil i ATargetDir/database/. }
function RestoreEncryptedBackupArchive(const ABackupFile, APassphrase, ATargetDir: String): String;
{ Sletter en mappe rekursivt (bruges til midlertidige arbejdsmapper). }
procedure RemoveDirectoryTree(const ADir: String);

implementation

procedure RemoveDirectoryTree(const ADir: String);
var
  SR: TSearchRec;
  Dir: String;
begin
  Dir := IncludeTrailingPathDelimiter(ADir);
  if FindFirst(Dir + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name <> '.') and (SR.Name <> '..') then
        if (SR.Attr and faDirectory) <> 0 then
          RemoveDirectoryTree(Dir + SR.Name)
        else
          DeleteFile(Dir + SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  RemoveDir(Dir);
end;

function NewWorkDir(const APrefix: String): String;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + APrefix + SecureRandomHex(6) + PathDelim;
  ForceDirectories(Result);
end;

{ Tilføjer alle eksisterende bilagsfiler; returnerer antallet. }
function AddAttachmentEntries(ADB: TDatabaseManager; AZip: TZipper): Integer;
var
  Q: TSQLQuery;
  Path: String;
begin
  Result := 0;
  Q := ADB.OpenQuery('SELECT id, file_path FROM attachments ORDER BY id', []);
  try
    while not Q.EOF do
    begin
      Path := Q.Fields[1].AsString;
      if FileExists(Path) then
      begin
        AZip.Entries.AddFileEntry(Path, 'attachments/' + Q.Fields[0].AsString + '_' + ExtractFileName(Path));
        Inc(Result);
      end;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function UniqueBackupName(const AReq: TBackupRequest): String;
var
  Base: String;
  N: Integer;
begin
  Base := IncludeTrailingPathDelimiter(AReq.BackupDir) + AReq.TerminalID + '_backup_' +
    FormatDateTime('yyyymmdd"_"hhnnss', AReq.CreatedAt, DanishFormatSettings);
  Result := Base + '.enc';
  N := 1;
  while FileExists(Result) do
  begin
    Inc(N);
    Result := Base + '_' + IntToStr(N) + '.enc';
  end;
end;

function CreateEncryptedBackupArchive(const AReq: TBackupRequest): String;
var
  Work, TmpDb: String;
  Zip: TZipper;
  Manifest: TJSONObject;
  ManifestFile: TStringList;
  AttCount: Integer;
begin
  if AReq.DB.InTransaction then
    raise EBackupError.Create('Backup kan ikke tages midt i en transaktion.');
  if AReq.Passphrase = '' then
    raise EBackupError.Create('Backup kræver en adgangsfrase.');
  Work := NewWorkDir('CashRegisterPOS_bkp_');
  try
    { 1. Atomisk kopi af databasen }
    TmpDb := Work + 'database.db';
    AReq.DB.ExecSQL('VACUUM INTO ' + QuotedStr(TmpDb), []);
    { 2. ZIP med database, bilag og manifest }
    Zip := TZipper.Create;
    Manifest := TJSONObject.Create;
    ManifestFile := TStringList.Create;
    try
      Zip.FileName := Work + 'backup.zip';
      Zip.Entries.AddFileEntry(TmpDb, 'database/' + ExtractFileName(AReq.DB.DbPath));
      AttCount := AddAttachmentEntries(AReq.DB, Zip);
      Manifest.Add('app_version', APP_VERSION);
      Manifest.Add('terminal_id', AReq.TerminalID);
      Manifest.Add('created_at', FormatCETTimestamp(AReq.CreatedAt));
      Manifest.Add('reason', AReq.Reason);
      Manifest.Add('operating_mode', OperatingModeToStr(AReq.DB.OperatingMode));
      Manifest.Add('database_sha256', SHA256FileHex(TmpDb));
      Manifest.Add('attachment_count', AttCount);
      Manifest.Add('journal_entries', AReq.JournalEntries);
      Manifest.Add('encryption', 'AES-256-CBC + HMAC-SHA256, PBKDF2-HMAC-SHA256');
      ManifestFile.Text := Manifest.FormatJSON;
      ManifestFile.SaveToFile(Work + 'manifest.json');
      Zip.Entries.AddFileEntry(Work + 'manifest.json', 'manifest.json');
      Zip.ZipAllFiles;
    finally
      ManifestFile.Free;
      Manifest.Free;
      Zip.Free;
    end;
    { 3. Kryptering til backups/<TerminalID>_backup_YYYYMMDD_HHNNSS.enc }
    ForceDirectories(AReq.BackupDir);
    Result := UniqueBackupName(AReq);
    EncryptFileWithPassphrase(Work + 'backup.zip', Result, AReq.Passphrase);
    ProtectFile(Result);
    AReq.DB.WriteAuditLog(AReq.UserID, 'BACKUP_CREATED',
      Format('%s (%s, %d bilag, sha256 %s)', [ExtractFileName(Result), AReq.Reason, AttCount,
        SHA256FileHex(Result)]));
  finally
    RemoveDirectoryTree(Work);
  end;
end;

function RestoreEncryptedBackupArchive(const ABackupFile, APassphrase, ATargetDir: String): String;
var
  Work, Target: String;
  UnZip: TUnZipper;
  SR: TSearchRec;
begin
  Result := '';
  if not FileExists(ABackupFile) then
    raise EBackupError.CreateFmt('Backupfilen findes ikke: %s', [ABackupFile]);
  Target := IncludeTrailingPathDelimiter(ATargetDir);
  ForceDirectories(Target);
  Work := NewWorkDir('CashRegisterPOS_rst_');
  try
    { Integritet (HMAC) kontrolleres før dekryptering i uAES256. }
    DecryptFileWithPassphrase(ABackupFile, Work + 'backup.zip', APassphrase);
    UnZip := TUnZipper.Create;
    try
      UnZip.FileName := Work + 'backup.zip';
      UnZip.OutputPath := Target;
      UnZip.UnZipAllFiles;
    finally
      UnZip.Free;
    end;
  finally
    RemoveDirectoryTree(Work);
  end;
  if FindFirst(Target + 'database' + PathDelim + '*.db', faAnyFile, SR) = 0 then
  try
    Result := Target + 'database' + PathDelim + SR.Name;
  finally
    FindClose(SR);
  end;
  if Result = '' then
    raise EBackupError.Create('Backuparkivet indeholder ingen database.');
end;

end.

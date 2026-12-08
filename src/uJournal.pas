{ ==============================================================================
  uJournal.pas — Append-only elektronisk journal med SHA-256 kæde og nummerserier
  SRS-POS-LZR-2026-V1.3 · [DB-TAB-006] [LEG-CHN-001] [LEG-CLK-001] (Terminal-ID)

  Under-unit ([ARK-MOD-001]) der samler al skrivning til electronic_journal:
  1. prev_entry_hash := SHA256Hex(signatur fra seneste række | 'GENESIS_HASH')
  2. payload_json    := kanonisk JSON (sorterede nøgler, ingen whitespace)
  3. payload_hash    := SHA256Hex(timestamp + terminal_id + event_type +
                                  payload_json + prev_entry_hash)
  4. signature       := Signer(payload_hash) — OCES3/PKCS#12 via TOCESCryptoManager
                        (Fase 2). Uden tilsluttet signer bruges en lokal
                        test-signatur, og certifikatserien markeres som TEST.
  Desuden leveres fortløbende dokumentnumre med Terminal-ID-præfiks
  (K1-0001, K1-#042, K1-Z104 ...), gemt atomisk i app_settings.
  ============================================================================== }
unit uJournal;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, fpjson, sqldb, uTypes, uMoneyTime, uHashUtils, uDatabase;

type
  { Signer-hook: modtager payload_hash og returnerer Base64-signatur + certifikat-
    serienummer. Returnerer False, hvis signering ikke kunne udføres. }
  TJournalSignFunc = function(const APayloadHash: String;
    out ASignature, ACertSerial: String): Boolean of object;

  { Data for én journalpost. Payload ejes af kalderen. }
  TJournalEntryData = record
    EventType: TJournalEventType;
    IsTraining: Boolean;
    ReceiptNo, RefundOfReceiptNo: String;
    Buyer: TBuyerB2BInfo;
    PaymentMethod: String;            { '' => NULL }
    TotalInclVatOre, TotalVatOre, TotalDepositOre: Int64;
    CashPaidOre, MobilePayPaidOre, MobilePayFeeOre: Int64;
    EventID: Int64;                   { 0 => NULL }
    UserID: Int64;
    Payload: TJSONObject;
  end;

  EJournalError = class(Exception);

  { TJournalWriter — eneste vej ind i electronic_journal. }
  TJournalWriter = class
  private
    FDB: TDatabaseManager;
    FSigner: TJournalSignFunc;
    FTimestampOverride: TDateTime;
    function LocalTestSign(const APayloadHash: String; out ASignature, ACertSerial: String): Boolean;
  public
    constructor Create(ADB: TDatabaseManager);
    function TerminalID: String;
    { Aktuelt CET-tidsstempel (eller den historiske overstyring under demo-seeding). }
    function CurrentTimestamp: String;
    { Næste fortløbende nummer i den angivne serie — kald inden for transaktion. }
    function NextDocumentNo(AKind: TDocumentKind): String;
    { Beregner kæde-hash, signerer og indsætter. Returnerer entry_id. }
    function AppendEntry(const AEntry: TJournalEntryData): Int64;
    { Gennemløber hele kæden og kontrollerer prev_entry_hash og payload_hash. }
    function VerifyChain(out ABrokenEntryID: Int64; out AMessage: String): Boolean;
    function EntryCount: Int64;

    property Signer: TJournalSignFunc read FSigner write FSigner;
    property TimestampOverride: TDateTime read FTimestampOverride write FTimestampOverride;
  end;

const
  TEST_CERT_SERIAL = 'TEST-LOCAL-NO-OCES3';

{ Bygger hash-input præcis som [LEG-CHN-001] trin 3 foreskriver. }
function JournalPayloadHash(const ATimestamp, ATerminalID, AEventType, APayloadJson,
  APrevEntryHash: String): String;

implementation

const
  { Nøgle i app_settings og printf-format pr. nummerserie. }
  DOC_SEQ_KEYS: array[TDocumentKind] of String = ('seq_receipt', 'seq_order',
    'seq_zreport', 'seq_xreport', 'seq_training', 'seq_proforma', 'seq_cash_in',
    'seq_cash_out', 'seq_drawer', 'seq_time_adjust', 'seq_void', 'seq_training_order');
  DOC_FORMATS: array[TDocumentKind] of String = ('%s-%.4d', '%s-#%.3d', '%s-Z%.3d',
    '%s-X%.4d', '%s-T%.4d', '%s-P%.4d', '%s-CI%.4d', '%s-CO%.4d', '%s-D%.4d',
    '%s-TA%.4d', '%s-V%.4d', '%s-T#%.3d');

function JournalPayloadHash(const ATimestamp, ATerminalID, AEventType, APayloadJson,
  APrevEntryHash: String): String;
begin
  Result := SHA256Hex(ATimestamp + ATerminalID + AEventType + APayloadJson + APrevEntryHash);
end;

constructor TJournalWriter.Create(ADB: TDatabaseManager);
begin
  inherited Create;
  FDB := ADB;
  FSigner := nil;
  FTimestampOverride := 0;
end;

function TJournalWriter.TerminalID: String;
begin
  Result := FDB.GetSetting('terminal_id', DEFAULT_TERMINAL_ID);
end;

function TJournalWriter.CurrentTimestamp: String;
begin
  if FTimestampOverride > 0 then
    Result := FormatCETTimestamp(FTimestampOverride)
  else
    Result := CETNowStr;
end;

function TJournalWriter.NextDocumentNo(AKind: TDocumentKind): String;
var
  NextNo: Int64;
  Prefix: String;
begin
  NextNo := FDB.GetSettingInt(DOC_SEQ_KEYS[AKind], 0) + 1;
  FDB.SetSetting(DOC_SEQ_KEYS[AKind], IntToStr(NextNo));
  Prefix := TerminalID;
  { [FR-DEM-001] Z-rapporter i den isolerede demodatabase hedder DEMO-Z001 osv. }
  if (AKind = dkZReport) and (FDB.OperatingMode = omDemo) then
    Prefix := 'DEMO';
  Result := Format(DOC_FORMATS[AKind], [Prefix, NextNo]);
end;

function TJournalWriter.LocalTestSign(const APayloadHash: String;
  out ASignature, ACertSerial: String): Boolean;
begin
  { Lokal test-signatur (deterministisk HMAC over terminalens hemmelige test-
    nøgle). Bruges kun, når intet OCES3-certifikat er tilsluttet; posten bærer
    derfor certifikatserien TEST-LOCAL-NO-OCES3 og bonen markeres som test. }
  ASignature := 'TEST:' + BytesToHex(HMACSHA256(
    StrToBytesRaw(FDB.GetSetting('local_test_sign_key', 'K1-LOCAL-TEST-KEY')),
    StrToBytesRaw(APayloadHash)));
  ACertSerial := TEST_CERT_SERIAL;
  Result := True;
end;

function TJournalWriter.AppendEntry(const AEntry: TJournalEntryData): Int64;
var
  PrevSignature, PrevHash, PayloadJson, PayloadHash, Signature, CertSerial: String;
  Timestamp, TermID, EventTypeStr: String;
  Ok: Boolean;
begin
  if AEntry.Payload = nil then
    raise EJournalError.Create('Journalpost uden payload er ikke tilladt.');
  if AEntry.ReceiptNo = '' then
    raise EJournalError.Create('Journalpost kræver et bonnummer (receipt_no).');
  if AEntry.UserID <= 0 then
    raise EJournalError.Create('Ingen ekspedition uden aktiv, autentificeret bruger.');

  FDB.BeginTransaction;
  try
    TermID := TerminalID;
    Timestamp := CurrentTimestamp;
    EventTypeStr := JOURNAL_EVENT_DB[AEntry.EventType];

    { Trin 1: kædens forrige signatur }
    PrevSignature := FDB.QueryString(
      'SELECT signature FROM electronic_journal ORDER BY entry_id DESC LIMIT 1', [], GENESIS_HASH);
    PrevHash := SHA256Hex(PrevSignature);
    { Trin 2+3: kanonisk JSON og payload-hash }
    PayloadJson := CanonicalJSON(AEntry.Payload);
    PayloadHash := JournalPayloadHash(Timestamp, TermID, EventTypeStr, PayloadJson, PrevHash);
    { Trin 4: signering }
    if Assigned(FSigner) then
      Ok := FSigner(PayloadHash, Signature, CertSerial)
    else
      Ok := LocalTestSign(PayloadHash, Signature, CertSerial);
    if not Ok or (Signature = '') then
      raise EJournalError.Create('Signering af journalpost mislykkedes — posten er ikke gemt.');

    FDB.ExecSQL('INSERT INTO electronic_journal (terminal_id, event_type, is_training, ' +
      'receipt_no, refund_of_receipt_no, buyer_company_name, buyer_cvr, payment_method, ' +
      'total_incl_vat_ore, total_vat_ore, total_deposit_ore, cash_paid_ore, ' +
      'mobilepay_paid_ore, mobilepay_fee_ore, event_id, user_id, timestamp, payload_json, ' +
      'prev_entry_hash, payload_hash, signature, certificate_serial) VALUES (:p1, :p2, :p3, ' +
      ':p4, NULLIF(:p5, ''''), NULLIF(:p6, ''''), NULLIF(:p7, ''''), NULLIF(:p8, ''''), ' +
      ':p9, :p10, :p11, :p12, :p13, :p14, NULLIF(:p15, 0), :p16, :p17, :p18, ' +
      ':p19, :p20, :p21, :p22)',
      { Tomme tekster og event_id = 0 gemmes som SQL NULL via NULLIF. }
      [TermID, EventTypeStr, AEntry.IsTraining, AEntry.ReceiptNo,
       AEntry.RefundOfReceiptNo, AEntry.Buyer.CompanyName, AEntry.Buyer.CVR,
       AEntry.PaymentMethod,
       AEntry.TotalInclVatOre, AEntry.TotalVatOre, AEntry.TotalDepositOre,
       AEntry.CashPaidOre, AEntry.MobilePayPaidOre, AEntry.MobilePayFeeOre,
       AEntry.EventID, AEntry.UserID, Timestamp, PayloadJson, PrevHash, PayloadHash,
       Signature, CertSerial]);
    Result := FDB.LastInsertID;
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

function TJournalWriter.VerifyChain(out ABrokenEntryID: Int64; out AMessage: String): Boolean;
var
  Q: TSQLQuery;
  PrevSignature, ExpectedPrev, ExpectedPayload: String;
begin
  Result := True;
  ABrokenEntryID := 0;
  AMessage := 'Kæden er intakt.';
  PrevSignature := GENESIS_HASH;
  Q := FDB.OpenQuery('SELECT entry_id, timestamp, terminal_id, event_type, payload_json, ' +
    'prev_entry_hash, payload_hash, signature FROM electronic_journal ORDER BY entry_id', []);
  try
    while not Q.EOF do
    begin
      ExpectedPrev := SHA256Hex(PrevSignature);
      if Q.FieldByName('prev_entry_hash').AsString <> ExpectedPrev then
      begin
        ABrokenEntryID := Q.FieldByName('entry_id').AsLargeInt;
        AMessage := Format('Post %d: prev_entry_hash matcher ikke forrige signatur.', [ABrokenEntryID]);
        Exit(False);
      end;
      ExpectedPayload := JournalPayloadHash(Q.FieldByName('timestamp').AsString,
        Q.FieldByName('terminal_id').AsString, Q.FieldByName('event_type').AsString,
        Q.FieldByName('payload_json').AsString, ExpectedPrev);
      if Q.FieldByName('payload_hash').AsString <> ExpectedPayload then
      begin
        ABrokenEntryID := Q.FieldByName('entry_id').AsLargeInt;
        AMessage := Format('Post %d: payload_hash er ugyldig (data ændret).', [ABrokenEntryID]);
        Exit(False);
      end;
      PrevSignature := Q.FieldByName('signature').AsString;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TJournalWriter.EntryCount: Int64;
begin
  Result := FDB.QueryInt64('SELECT COUNT(*) FROM electronic_journal', []);
end;

end.

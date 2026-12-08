{ ==============================================================================
  uPaymentMobilePay.pas — MobilePay POS/AppSwitch-klient, delbetaling og Nød-MobilePay
  SRS-POS-LZR-2026-V1.3 · [FR-PAY-001] [ARK-SYS-004] [SEC-ROL-001] [ST-07]

  Under-units ([ARK-MOD-001]):
    uMobilePayAPI    — HTTPS-klient til Vipps MobilePay ePayment API
    uMobilePayWorker — typer, CalcSplitPayment/CalcMobilePayFee og betalingstråd
  TMobilePayClient (hovedtråden):
  - StartPayment opretter en betaling for det EKSAKTE beløb (ingen manuel
    beløbsindtastning) og starter en TMobilePayWorker (online eller offline-
    simulator). QR-indholdet (QRPayload) vises på skærm og kundedisplay.
  - Arbejdstråde afleverer statusændringer via en TThreadList + ikke-blokerende
    TThread.Queue; DeliverUpdates (hovedtråd) skriver audit_log og kalder
    OnStatusChanged, hvorefter GUI'en afslutter salget automatisk ved
    mpsCaptured med TOpsSales.CompleteSale(..., FeeOre) ([ARK-SYS-004]).
  - Delbetaling: GUI beregner CalcSplitPayment og kalder StartPayment med
    restbeløbet og ACashPartOre (gemmes særskilt som cash/mobilepay i journalen).
  - Nød-MobilePay: ActivateEmergency kræver administrator-PIN eller QR-badge med
    permEmergencyMobilePay og et obligatorisk journalnotat (>= 10 tegn).
    Kunden betaler til foreningens nummer; ConfirmEmergencyPayment bekræfter
    manuelt med notat. Alt logges i audit_log (EMERGENCY_MOBILEPAY_*).
  ============================================================================== }
unit uPaymentMobilePay;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, SyncObjs, sqldb,
  uTypes, uMoneyTime, uHashUtils, uDatabase, uAuthPrimitives, uMobilePayAPI, uMobilePayWorker;

type
  EMobilePayError = class(Exception);
  TMobilePayStatusEvent = procedure(Sender: TObject; const APayment: TMobilePayPayment) of object;

  TMobilePayClient = class
  private
    FDB: TDatabaseManager;
    FCfg: TMobilePayConfig;
    FLock: TCriticalSection;
    FPayments: array of TMobilePayPayment;
    FWorkers: TList;
    FUpdates: TThreadList;
    FOnStatus: TMobilePayStatusEvent;
    FEmergencyActive: Boolean;
    FEmergencyUserID: Int64;
    FEmergencyNote: String;
    FSeq: Integer;
    function IndexOf(const ARef: String): Integer;
    function NewReference: String;
    procedure PruneWorkers;
    procedure RequireNote(const ANote: String);
    procedure SetDecision(const ARef: String; ADecision: Integer);
  public
    constructor Create(ADB: TDatabaseManager);
    destructor Destroy; override;
    procedure LoadConfig;
    procedure SaveConfig;
    function StartPayment(AAmountOre: Int64; const ADescription: String; ACashPartOre: Int64 = 0): String;
    function GetPayment(const ARef: String; out APayment: TMobilePayPayment): Boolean;
    procedure CancelPayment(const ARef: String);
    procedure SimulateApprove(const ARef: String);
    procedure SimulateReject(const ARef: String);
    { Trådsikre callbacks til TMobilePayWorker. }
    procedure PostUpdate(const APayment: TMobilePayPayment);
    function ReadControl(const ARef: String; out ASimDecision: Integer; out ACancel: Boolean): Boolean;
    { Hovedtråd: leverer køede statusændringer (kaldes via TThread.Queue). }
    procedure DeliverUpdates;
    function VerifyApprover(const AUsernameOrBadge, APIN: String; out AUserID: Int64): Boolean;
    function ActivateEmergency(const AUsernameOrBadge, APIN, ANote: String): Boolean;
    procedure DeactivateEmergency(const ANote: String);
    function ConfirmEmergencyPayment(const ARef, AConfirmNote: String): Boolean;
    function ActiveWorkerCount: Integer;
    property Config: TMobilePayConfig read FCfg write FCfg;
    property EmergencyActive: Boolean read FEmergencyActive;
    property OnStatusChanged: TMobilePayStatusEvent read FOnStatus write FOnStatus;
  end;

const
  MIN_EMERGENCY_NOTE_LENGTH = 10;

var
  GMobilePay: TMobilePayClient = nil;

implementation

constructor TMobilePayClient.Create(ADB: TDatabaseManager);
begin
  inherited Create;
  FDB := ADB;
  FLock := TCriticalSection.Create;
  FWorkers := TList.Create;
  FUpdates := TThreadList.Create;
  LoadConfig;
end;

destructor TMobilePayClient.Destroy;
var
  I: Integer;
  L: TList;
begin
  for I := 0 to FWorkers.Count - 1 do
    TMobilePayWorker(FWorkers[I]).Terminate;
  for I := 0 to FWorkers.Count - 1 do
  begin
    TMobilePayWorker(FWorkers[I]).WaitFor;
    TMobilePayWorker(FWorkers[I]).Free;
  end;
  FWorkers.Free;
  { Ingen ventende TThread.Queue-kald må ramme et frigivet objekt }
  TThread.RemoveQueuedEvents(@DeliverUpdates);
  L := FUpdates.LockList;
  try
    for I := 0 to L.Count - 1 do
      Dispose(PMobilePayPayment(L[I]));
    L.Clear;
  finally
    FUpdates.UnlockList;
  end;
  FUpdates.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TMobilePayClient.LoadConfig;
begin
  FCfg := LoadMobilePayConfig(FDB);
end;

procedure TMobilePayClient.SaveConfig;
begin
  SaveMobilePayConfig(FDB, FCfg);
end;

function TMobilePayClient.IndexOf(const ARef: String): Integer;
begin
  for Result := 0 to High(FPayments) do
    if FPayments[Result].Reference = ARef then
      Exit;
  Result := -1;
end;

{ Reference: <Terminal-ID>-MP-<CET-tid>-<løbenr>-<tilfældig> (8–64 tegn, [A-Za-z0-9-]). }
function TMobilePayClient.NewReference: String;
begin
  Inc(FSeq);
  Result := Format('%s-MP-%s-%d-%s', [FDB.GetSetting('terminal_id', DEFAULT_TERMINAL_ID),
    FormatDateTime('yyyymmddhhnnss', GetDanishNormalTime), FSeq, SecureRandomHex(3)]);
end;

procedure TMobilePayClient.PruneWorkers;
var
  I: Integer;
begin
  { FPC fjerner en tråds ventende TThread.Queue-kald, når tråden frigives
    (match på ThreadID). Lever derfor ventende opdateringer først (hovedtråd). }
  for I := 0 to FWorkers.Count - 1 do
    if TMobilePayWorker(FWorkers[I]).Finished then
    begin
      DeliverUpdates;
      Break;
    end;
  for I := FWorkers.Count - 1 downto 0 do
    if TMobilePayWorker(FWorkers[I]).Finished then
    begin
      TMobilePayWorker(FWorkers[I]).WaitFor;
      TMobilePayWorker(FWorkers[I]).Free;
      FWorkers.Delete(I);
    end;
end;

function TMobilePayClient.ActiveWorkerCount: Integer;
begin
  PruneWorkers;
  Result := FWorkers.Count;
end;

function TMobilePayClient.StartPayment(AAmountOre: Int64; const ADescription: String;
  ACashPartOre: Int64): String;
var
  P: TMobilePayPayment;
begin
  if AAmountOre <= 0 then
    raise EMobilePayError.Create('MobilePay-beløbet skal være større end 0,00.');
  PruneWorkers;
  P := Default(TMobilePayPayment);
  P.Reference := NewReference;
  P.Description := Copy(ADescription, 1, 100);
  P.AmountOre := AAmountOre;
  P.CashPartOre := ACashPartOre;
  P.IsSplit := ACashPartOre > 0;
  P.FeeOre := CalcMobilePayFee(AAmountOre, FCfg.FeeBasisPoints, FCfg.FeeFixedOre).FeeOre;
  P.Status := mpsCreated;
  if FEmergencyActive then
  begin
    { Nød-MobilePay: intet netværk — kunden betaler til foreningens nummer }
    P.IsEmergency := True;
    P.Status := mpsAwaitingCustomer;
    P.QRPayload := MOBILEPAY_EMERGENCY_PREFIX + FCfg.EmergencyNumber + ':' + IntToStr(AAmountOre);
    P.Message := Format('NØD-MOBILEPAY: Kunden betaler %s kr. til nr. %s — bekræft manuelt',
      [FormatOre(AAmountOre), FCfg.EmergencyNumber]);
  end;
  FLock.Enter;
  try
    SetLength(FPayments, Length(FPayments) + 1);
    FPayments[High(FPayments)] := P;
  finally
    FLock.Leave;
  end;
  FDB.WriteAuditLog(0, 'MOBILEPAY_START', Format('%s %s kr. (%s)',
    [P.Reference, FormatOre(AAmountOre), BoolToStr(P.IsEmergency, 'NØD', 'normal')]));
  if not P.IsEmergency then
    FWorkers.Add(TMobilePayWorker.Create(P, FCfg, @PostUpdate, @ReadControl));
  Result := P.Reference;
end;

function TMobilePayClient.GetPayment(const ARef: String; out APayment: TMobilePayPayment): Boolean;
var
  I: Integer;
begin
  FLock.Enter;
  try
    I := IndexOf(ARef);
    Result := I >= 0;
    if Result then
      APayment := FPayments[I]
    else
      APayment := Default(TMobilePayPayment);
  finally
    FLock.Leave;
  end;
end;

procedure TMobilePayClient.CancelPayment(const ARef: String);
var
  I: Integer;
begin
  FLock.Enter;
  try
    I := IndexOf(ARef);
    if I >= 0 then
    begin
      FPayments[I].CancelRequested := True;
      if FPayments[I].IsEmergency and not IsFinalStatus(FPayments[I].Status) then
        FPayments[I].Status := mpsCancelled;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TMobilePayClient.SetDecision(const ARef: String; ADecision: Integer);
var
  I: Integer;
begin
  FLock.Enter;
  try
    I := IndexOf(ARef);
    if I >= 0 then
      FPayments[I].SimDecision := ADecision;
  finally
    FLock.Leave;
  end;
end;

procedure TMobilePayClient.SimulateApprove(const ARef: String);
begin
  SetDecision(ARef, 1);
end;

procedure TMobilePayClient.SimulateReject(const ARef: String);
begin
  SetDecision(ARef, 2);
end;

function TMobilePayClient.ReadControl(const ARef: String; out ASimDecision: Integer;
  out ACancel: Boolean): Boolean;
var
  I: Integer;
begin
  FLock.Enter;
  try
    I := IndexOf(ARef);
    Result := I >= 0;
    ASimDecision := 0;
    ACancel := False;
    if Result then
    begin
      ASimDecision := FPayments[I].SimDecision;
      ACancel := FPayments[I].CancelRequested;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TMobilePayClient.PostUpdate(const APayment: TMobilePayPayment);
var
  I: Integer;
  P: PMobilePayPayment;
begin
  FLock.Enter;
  try
    I := IndexOf(APayment.Reference);
    if I >= 0 then
    begin
      FPayments[I].Status := APayment.Status;
      FPayments[I].Message := APayment.Message;
      FPayments[I].QRPayload := APayment.QRPayload;
      FPayments[I].RedirectURL := APayment.RedirectURL;
      FPayments[I].PspReference := APayment.PspReference;
    end;
  finally
    FLock.Leave;
  end;
  New(P);
  P^ := APayment;
  FUpdates.Add(P);
  TThread.Queue(nil, @DeliverUpdates);
end;

procedure TMobilePayClient.DeliverUpdates;
var
  L: TList;
  Items: array of TMobilePayPayment;
  I: Integer;
begin
  Items := nil;
  L := FUpdates.LockList;
  try
    SetLength(Items, L.Count);
    for I := 0 to L.Count - 1 do
    begin
      Items[I] := PMobilePayPayment(L[I])^;
      Dispose(PMobilePayPayment(L[I]));
    end;
    L.Clear;
  finally
    FUpdates.UnlockList;
  end;
  for I := 0 to High(Items) do
  begin
    if IsFinalStatus(Items[I].Status) then
      FDB.WriteAuditLog(0, 'MOBILEPAY_' + MOBILEPAY_STATUS_CODE[Items[I].Status],
        Items[I].Reference + ' ' + FormatOre(Items[I].AmountOre) + ' kr. — ' + Items[I].Message);
    if Assigned(FOnStatus) then
      FOnStatus(Self, Items[I]);
  end;
end;

{ Godkender en administrator/tekniker uden at skifte aktiv bruger: brugernavn + PIN
  eller medarbejder-QR-badge (POSAUTH:...). Kræver permEmergencyMobilePay. }
function TMobilePayClient.VerifyApprover(const AUsernameOrBadge, APIN: String; out AUserID: Int64): Boolean;
const
  SQL_USER = 'SELECT id, role, is_active, password_salt, COALESCE(pin_hash, ''''), ' +
    'COALESCE(login_qr_token_hash, '''') FROM users WHERE ';
var
  Q: TSQLQuery;
  BadgeID: Int64;
  Token: String;
  IsBadge: Boolean;
begin
  Result := False;
  AUserID := 0;
  IsBadge := ParseQRBadgePayload(AUsernameOrBadge, BadgeID, Token);
  if IsBadge then
    Q := FDB.OpenQuery(SQL_USER + 'id = :p1', [BadgeID])
  else
    Q := FDB.OpenQuery(SQL_USER + 'username = :p1 COLLATE NOCASE', [Trim(AUsernameOrBadge)]);
  try
    if Q.EOF or (Q.Fields[2].AsInteger <> 1) or
       not (permEmergencyMobilePay in RolePermissions(StrToUserRole(Q.Fields[1].AsString))) then
      Exit;
    if IsBadge then
      Result := (Q.Fields[5].AsString <> '') and ConstantTimeEquals(SHA256Hex(Token), Q.Fields[5].AsString)
    else
      Result := (Q.Fields[4].AsString <> '') and VerifySecret(APIN, Q.Fields[3].AsString, Q.Fields[4].AsString);
    if Result then
      AUserID := Q.Fields[0].AsLargeInt;
  finally
    Q.Free;
  end;
end;

procedure TMobilePayClient.RequireNote(const ANote: String);
begin
  if Length(Trim(ANote)) < MIN_EMERGENCY_NOTE_LENGTH then
    raise EMobilePayError.CreateFmt('Journalnotat er obligatorisk (mindst %d tegn).',
      [MIN_EMERGENCY_NOTE_LENGTH]);
end;

function TMobilePayClient.ActivateEmergency(const AUsernameOrBadge, APIN, ANote: String): Boolean;
var
  UserID: Int64;
begin
  RequireNote(ANote);
  if Trim(FCfg.EmergencyNumber) = '' then
    raise EMobilePayError.Create('Angiv foreningens MobilePay-nummer til Nød-MobilePay i Indstillinger.');
  Result := VerifyApprover(AUsernameOrBadge, APIN, UserID);
  if not Result then
  begin
    FDB.WriteAuditLog(0, 'EMERGENCY_MOBILEPAY_DENIED', 'Ugyldig administratorgodkendelse');
    Exit;
  end;
  FEmergencyActive := True;
  FEmergencyUserID := UserID;
  FEmergencyNote := Trim(ANote);
  FDB.WriteAuditLog(UserID, 'EMERGENCY_MOBILEPAY_ON', 'Netudfald: ' + FEmergencyNote +
    ' (' + CETNowStr + ')');
end;

procedure TMobilePayClient.DeactivateEmergency(const ANote: String);
begin
  if not FEmergencyActive then
    Exit;
  FEmergencyActive := False;
  FDB.WriteAuditLog(FEmergencyUserID, 'EMERGENCY_MOBILEPAY_OFF', Trim(ANote));
  FEmergencyUserID := 0;
  FEmergencyNote := '';
end;

function TMobilePayClient.ConfirmEmergencyPayment(const ARef, AConfirmNote: String): Boolean;
var
  I: Integer;
  P: TMobilePayPayment;
begin
  RequireNote(AConfirmNote);
  P := Default(TMobilePayPayment);
  FLock.Enter;
  try
    I := IndexOf(ARef);
    Result := (I >= 0) and FPayments[I].IsEmergency and (FPayments[I].Status = mpsAwaitingCustomer);
    if Result then
    begin
      FPayments[I].Status := mpsCaptured;
      FPayments[I].PspReference := 'NOED-' + ARef;
      FPayments[I].Message := 'Nød-MobilePay bekræftet: ' + Trim(AConfirmNote);
      P := FPayments[I];
    end;
  finally
    FLock.Leave;
  end;
  if Result then
  begin
    FDB.WriteAuditLog(FEmergencyUserID, 'EMERGENCY_MOBILEPAY_PAYMENT', Format('%s %s kr. — %s / %s',
      [ARef, FormatOre(P.AmountOre), FEmergencyNote, Trim(AConfirmNote)]));
    if Assigned(FOnStatus) then
      FOnStatus(Self, P);
  end;
end;

end.

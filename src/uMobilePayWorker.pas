{ ==============================================================================
  uMobilePayWorker.pas — MobilePay-typer, delbetaling/gebyr og betalingstråd
  SRS-POS-LZR-2026-V1.3 · [FR-PAY-001] [ARK-SYS-004] [ST-07]
  Under-unit til uPaymentMobilePay ([ARK-MOD-001]).

  - CalcSplitPayment: fordeler en total i øre på kontant + MobilePay-rest.
  - CalcMobilePayFee: gebyr = afrundet procentsats (basispoint) + fast gebyr.
    Gebyret er en momsfri finansiel ydelse (momslovens § 13, stk. 1, nr. 11),
    så FeeVatOre er altid 0, og salgets moms/omsætning påvirkes ikke.
  - TMobilePayWorker: én baggrundstråd pr. betaling. Den kender kun to
    callbacks (statusopdatering og kontrolaflæsning), som klienten leverer
    trådsikkert. Tråden rører aldrig databasen eller GUI'en ([ARK-SYS-004]).
      Online   : opret (QR/AppSwitch) -> poll status -> hæv (capture)
      Simulator: QR "MOBILEPAY-SIM:<ref>:<øre>" -> godkend manuelt/automatisk
  ============================================================================== }
unit uMobilePayWorker;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, uTypes, uMoneyTime, uDatabase, uMobilePayAPI;

type
  TMobilePayMode = (mpmSimulator, mpmOnline);
  TMobilePayStatus = (mpsCreated, mpsAwaitingCustomer, mpsCaptured, mpsRejected, mpsCancelled,
    mpsExpired, mpsFailed);

  TMobilePayPayment = record
    Reference, Description, QRPayload, RedirectURL, PspReference, Message: String;
    AmountOre, FeeOre, CashPartOre: Int64;
    Status: TMobilePayStatus;
    IsEmergency, IsSplit: Boolean;
    SimDecision: Integer;          { 0 = ingen, 1 = godkend, 2 = afvis (simulator) }
    CancelRequested: Boolean;
  end;
  PMobilePayPayment = ^TMobilePayPayment;

  TMobilePayConfig = record
    Mode: TMobilePayMode;
    Api: TMobilePayApiConfig;
    FeeBasisPoints: Integer;       { 100 = 1,00 % }
    FeeFixedOre: Int64;
    SimulatorApproveSeconds: Integer;   { 0 = kun manuel godkendelse i simulator }
    TimeoutSeconds, PollIntervalMs: Integer;
    EmergencyNumber: String;       { foreningens MobilePay-nummer til Nød-MobilePay }
  end;

  TMobilePayFee = record
    GrossOre, FeeOre, FeeVatOre, NetSettlementOre: Int64;
  end;

  TSplitPayment = record
    TotalOre, CashOre, MobilePayOre: Int64;
    Valid: Boolean;
    Message: String;
  end;

  TMobilePayPostProc = procedure(const APayment: TMobilePayPayment) of object;
  TMobilePayControlFunc = function(const ARef: String; out ASimDecision: Integer;
    out ACancel: Boolean): Boolean of object;

  TMobilePayWorker = class(TThread)
  private
    FPayment: TMobilePayPayment;
    FCfg: TMobilePayConfig;
    FPost: TMobilePayPostProc;
    FControl: TMobilePayControlFunc;
    procedure Post(AStatus: TMobilePayStatus; const AMessage: String);
    procedure RunSimulator;
    procedure RunOnline;
  protected
    procedure Execute; override;
  public
    constructor Create(const APayment: TMobilePayPayment; const ACfg: TMobilePayConfig;
      APost: TMobilePayPostProc; AControl: TMobilePayControlFunc);
  end;

const
  MOBILEPAY_STATUS_TEXT: array[TMobilePayStatus] of String = ('Oprettet',
    'Afventer kunden', 'Betalt', 'Afvist af kunden', 'Annulleret', 'Udløbet', 'Fejl');
  MOBILEPAY_STATUS_CODE: array[TMobilePayStatus] of String = ('CREATED', 'AWAITING',
    'CAPTURED', 'REJECTED', 'CANCELLED', 'EXPIRED', 'FAILED');
  MOBILEPAY_SIM_PREFIX = 'MOBILEPAY-SIM:';
  MOBILEPAY_EMERGENCY_PREFIX = 'MOBILEPAY-NOED:';

function CalcSplitPayment(ATotalOre, ACashOre: Int64): TSplitPayment;
function CalcMobilePayFee(AAmountOre: Int64; AFeeBasisPoints: Integer; AFixedFeeOre: Int64): TMobilePayFee;
function IsFinalStatus(AStatus: TMobilePayStatus): Boolean;
function LoadMobilePayConfig(ADB: TDatabaseManager): TMobilePayConfig;
procedure SaveMobilePayConfig(ADB: TDatabaseManager; const ACfg: TMobilePayConfig);

implementation

function CalcSplitPayment(ATotalOre, ACashOre: Int64): TSplitPayment;
begin
  Result := Default(TSplitPayment);
  Result.TotalOre := ATotalOre;
  Result.CashOre := ACashOre;
  if ATotalOre <= 0 then
    Result.Message := 'Totalen skal være positiv ved delbetaling.'
  else if ACashOre <= 0 then
    Result.Message := 'Indtast kontantbeløbet (større end 0,00).'
  else if ACashOre >= ATotalOre then
    Result.Message := 'Kontantbeløbet dækker hele købet — vælg Kontant.'
  else
  begin
    Result.MobilePayOre := ATotalOre - ACashOre;
    Result.Valid := True;
    Result.Message := Format('Kontant %s + MobilePay %s',
      [FormatOre(ACashOre), FormatOre(Result.MobilePayOre)]);
  end;
end;

function CalcMobilePayFee(AAmountOre: Int64; AFeeBasisPoints: Integer; AFixedFeeOre: Int64): TMobilePayFee;
begin
  Result.GrossOre := AAmountOre;
  Result.FeeOre := 0;
  if AAmountOre > 0 then
    Result.FeeOre := (AAmountOre * AFeeBasisPoints + 5000) div 10000 + AFixedFeeOre;
  Result.FeeVatOre := 0;
  Result.NetSettlementOre := AAmountOre - Result.FeeOre;
end;

function IsFinalStatus(AStatus: TMobilePayStatus): Boolean;
begin
  Result := AStatus in [mpsCaptured, mpsRejected, mpsCancelled, mpsExpired, mpsFailed];
end;

{ Indlæser MobilePay-opsætningen fra app_settings (hovedtråd). }
function LoadMobilePayConfig(ADB: TDatabaseManager): TMobilePayConfig;
begin
  Result := Default(TMobilePayConfig);
  if SameText(ADB.GetSetting('mobilepay_mode', 'simulator'), 'online') then
    Result.Mode := mpmOnline
  else
    Result.Mode := mpmSimulator;
  Result.Api.BaseURL := ADB.GetSetting('mobilepay_api_url', MOBILEPAY_TEST_URL);
  Result.Api.ClientID := ADB.GetSetting('mobilepay_client_id', '');
  Result.Api.ClientSecret := ADB.GetSetting('mobilepay_client_secret', '');
  Result.Api.SubscriptionKey := ADB.GetSetting('mobilepay_subscription_key', '');
  Result.Api.MerchantSerialNumber := ADB.GetSetting('mobilepay_merchant_id', '');
  Result.Api.SystemName := APP_NAME;
  Result.Api.SystemVersion := APP_VERSION;
  Result.Api.UseAppSwitch := SameText(ADB.GetSetting('mobilepay_user_flow', 'QR'), 'APPSWITCH');
  Result.Api.ReturnURL := ADB.GetSetting('mobilepay_return_url', '');
  Result.Api.TimeoutMs := 10000;
  Result.FeeBasisPoints := ADB.GetSettingInt('mobilepay_fee_bp', 100);
  Result.FeeFixedOre := ADB.GetSettingInt('mobilepay_fee_fixed_ore', 0);
  Result.SimulatorApproveSeconds := ADB.GetSettingInt('mobilepay_sim_seconds', 0);
  Result.TimeoutSeconds := ADB.GetSettingInt('mobilepay_timeout_sec', 300);
  Result.PollIntervalMs := ADB.GetSettingInt('mobilepay_poll_ms', 2000);
  Result.EmergencyNumber := ADB.GetSetting('mobilepay_emergency_number', '');
end;

{ Gemmer MobilePay-opsætningen i app_settings (hovedtråd). }
procedure SaveMobilePayConfig(ADB: TDatabaseManager; const ACfg: TMobilePayConfig);
const
  MODES: array[TMobilePayMode] of String = ('simulator', 'online');
  FLOWS: array[Boolean] of String = ('QR', 'APPSWITCH');
begin
  ADB.SetSetting('mobilepay_mode', MODES[ACfg.Mode]);
  ADB.SetSetting('mobilepay_api_url', ACfg.Api.BaseURL);
  ADB.SetSetting('mobilepay_client_id', ACfg.Api.ClientID);
  ADB.SetSetting('mobilepay_client_secret', ACfg.Api.ClientSecret);
  ADB.SetSetting('mobilepay_subscription_key', ACfg.Api.SubscriptionKey);
  ADB.SetSetting('mobilepay_merchant_id', ACfg.Api.MerchantSerialNumber);
  ADB.SetSetting('mobilepay_user_flow', FLOWS[ACfg.Api.UseAppSwitch]);
  ADB.SetSetting('mobilepay_return_url', ACfg.Api.ReturnURL);
  ADB.SetSetting('mobilepay_fee_bp', IntToStr(ACfg.FeeBasisPoints));
  ADB.SetSetting('mobilepay_fee_fixed_ore', IntToStr(ACfg.FeeFixedOre));
  ADB.SetSetting('mobilepay_sim_seconds', IntToStr(ACfg.SimulatorApproveSeconds));
  ADB.SetSetting('mobilepay_timeout_sec', IntToStr(ACfg.TimeoutSeconds));
  ADB.SetSetting('mobilepay_poll_ms', IntToStr(ACfg.PollIntervalMs));
  ADB.SetSetting('mobilepay_emergency_number', ACfg.EmergencyNumber);
end;

{ ------------------------------------------------------------------------------
  TMobilePayWorker
  ------------------------------------------------------------------------------ }

constructor TMobilePayWorker.Create(const APayment: TMobilePayPayment; const ACfg: TMobilePayConfig;
  APost: TMobilePayPostProc; AControl: TMobilePayControlFunc);
begin
  FPayment := APayment;
  FCfg := ACfg;
  FPost := APost;
  FControl := AControl;
  if FCfg.PollIntervalMs < 500 then
    FCfg.PollIntervalMs := 500;
  if FCfg.TimeoutSeconds < 10 then
    FCfg.TimeoutSeconds := 10;
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TMobilePayWorker.Post(AStatus: TMobilePayStatus; const AMessage: String);
begin
  FPayment.Status := AStatus;
  FPayment.Message := AMessage;
  FPost(FPayment);
end;

procedure TMobilePayWorker.RunSimulator;
var
  StartTick: QWord;
  Decision: Integer;
  Cancel: Boolean;
begin
  FPayment.QRPayload := MOBILEPAY_SIM_PREFIX + FPayment.Reference + ':' + IntToStr(FPayment.AmountOre);
  Post(mpsAwaitingCustomer, 'Simulator: scan QR eller godkend manuelt');
  StartTick := GetTickCount64;
  while not Terminated do
  begin
    FControl(FPayment.Reference, Decision, Cancel);
    if Cancel then
    begin
      Post(mpsCancelled, 'Annulleret ved kassen');
      Exit;
    end;
    if Decision = 2 then
    begin
      Post(mpsRejected, 'Simulator: kunden afviste');
      Exit;
    end;
    if (Decision = 1) or ((FCfg.SimulatorApproveSeconds > 0) and
       (GetTickCount64 - StartTick >= QWord(FCfg.SimulatorApproveSeconds) * 1000)) then
    begin
      FPayment.PspReference := 'SIM-' + FPayment.Reference;
      Post(mpsCaptured, 'Simulator: betaling gennemført');
      Exit;
    end;
    if GetTickCount64 - StartTick > QWord(FCfg.TimeoutSeconds) * 1000 then
    begin
      Post(mpsExpired, 'Betalingen udløb');
      Exit;
    end;
    Sleep(50);
  end;
end;

procedure TMobilePayWorker.RunOnline;
var
  Api: TMobilePayApi;
  R: TMobilePayApiResult;
  StartTick, LastPoll: QWord;
  Decision: Integer;
  Cancel: Boolean;
begin
  Api := TMobilePayApi.Create(FCfg.Api);
  try
    R := Api.CreatePayment(FPayment.Reference, FPayment.AmountOre, FPayment.Description);
    if not R.OK then
    begin
      Post(mpsFailed, R.Error);
      Exit;
    end;
    FPayment.RedirectURL := R.RedirectURL;
    FPayment.QRPayload := R.RedirectURL;
    Post(mpsAwaitingCustomer, 'Afventer godkendelse i MobilePay-appen');
    StartTick := GetTickCount64;
    LastPoll := 0;
    while not Terminated do
    begin
      FControl(FPayment.Reference, Decision, Cancel);
      if Cancel then
      begin
        Api.Cancel(FPayment.Reference);
        Post(mpsCancelled, 'Annulleret ved kassen');
        Exit;
      end;
      if GetTickCount64 - LastPoll >= QWord(FCfg.PollIntervalMs) then
      begin
        LastPoll := GetTickCount64;
        R := Api.GetPayment(FPayment.Reference);
        if R.OK then
        begin
          FPayment.PspReference := R.PspReference;
          if R.State = 'AUTHORIZED' then
          begin
            { Hæv det eksakte beløb — salget afsluttes først ved CAPTURED }
            R := Api.Capture(FPayment.Reference, FPayment.AmountOre);
            if R.OK then
              Post(mpsCaptured, 'Betaling hævet')
            else
              Post(mpsFailed, R.Error);
            Exit;
          end;
          if R.State = 'ABORTED' then
          begin
            Post(mpsRejected, 'Kunden afbrød betalingen');
            Exit;
          end;
          if (R.State = 'EXPIRED') or (R.State = 'TERMINATED') then
          begin
            Post(mpsExpired, 'Betalingen udløb');
            Exit;
          end;
        end;
      end;
      if GetTickCount64 - StartTick > QWord(FCfg.TimeoutSeconds) * 1000 then
      begin
        Api.Cancel(FPayment.Reference);
        Post(mpsExpired, 'Ingen godkendelse inden for tidsgrænsen');
        Exit;
      end;
      Sleep(100);
    end;
  finally
    Api.Free;
  end;
end;

procedure TMobilePayWorker.Execute;
begin
  try
    if FCfg.Mode = mpmOnline then
      RunOnline
    else
      RunSimulator;
  except
    on E: Exception do
      Post(mpsFailed, E.Message);
  end;
end;

end.

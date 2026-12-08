{ ==============================================================================
  uMobilePayAPI.pas — HTTPS-klient til Vipps MobilePay ePayment API (v1)
  SRS-POS-LZR-2026-V1.3 · [FR-PAY-001] · under-unit til uPaymentMobilePay ([ARK-MOD-001])

  Kaldes UDELUKKENDE fra MobilePay-arbejdstråde (aldrig fra hovedtråden), så
  netværksventetid aldrig blokerer kasse-GUI'en, og databasen aldrig berøres
  uden for hovedtråden ([ARK-SYS-004]). Implementerer:
    POST /accesstoken/get                         adgangstoken (cachet til udløb)
    POST /epayment/v1/payments                    opret betaling
         userFlow "QR" + qrFormat TEXT/TARGETURL  -> mål-URL til kassens egen QR
         userFlow "NATIVE_REDIRECT" (AppSwitch)   -> redirectUrl til MobilePay-app
    GET  /epayment/v1/payments/<reference>        status (CREATED/AUTHORIZED/...)
    POST /epayment/v1/payments/<reference>/capture  hæv det eksakte beløb
    POST /epayment/v1/payments/<reference>/cancel   annullér ventende betaling
  Beløb sendes som heltal i øre (DKK minor units) — ingen flydende tal.
  HTTPS via FPC's opensslsockets, som uOpenSSL3 har peget på OpenSSL 3.
  ============================================================================== }
unit uMobilePayAPI;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, fpjson, jsonparser, fphttpclient, opensslsockets;

type
  TMobilePayApiConfig = record
    BaseURL: String;               { https://apitest.vipps.no eller https://api.vipps.no }
    ClientID, ClientSecret: String;
    SubscriptionKey: String;       { Ocp-Apim-Subscription-Key }
    MerchantSerialNumber: String;
    SystemName, SystemVersion: String;
    UseAppSwitch: Boolean;         { False = QR på kassens skærm/kundedisplay }
    ReturnURL: String;             { påkrævet ved AppSwitch (NATIVE_REDIRECT) }
    TimeoutMs: Integer;
  end;

  TMobilePayApiResult = record
    OK: Boolean;
    HttpStatus: Integer;
    State: String;                 { CREATED, AUTHORIZED, ABORTED, EXPIRED, TERMINATED }
    RedirectURL: String;           { QR-mål-URL eller AppSwitch-URL }
    PspReference: String;
    Error: String;
  end;

  TMobilePayApi = class
  private
    FCfg: TMobilePayApiConfig;
    FToken: String;
    FTokenExpiry: TDateTime;
    function Send(const AMethod, APath, ABody, AIdempotencyKey: String; AWithToken: Boolean;
      out AStatus: Integer; out AResponse: String): Boolean;
    function EnsureToken(out AError: String): Boolean;
    function ParseJSON(const AText: String): TJSONObject;
  public
    constructor Create(const ACfg: TMobilePayApiConfig);
    function CreatePayment(const AReference: String; AAmountOre: Int64;
      const ADescription: String): TMobilePayApiResult;
    function GetPayment(const AReference: String): TMobilePayApiResult;
    function Capture(const AReference: String; AAmountOre: Int64): TMobilePayApiResult;
    function Cancel(const AReference: String): TMobilePayApiResult;
  end;

const
  MOBILEPAY_TEST_URL = 'https://apitest.vipps.no';
  MOBILEPAY_PROD_URL = 'https://api.vipps.no';

implementation

constructor TMobilePayApi.Create(const ACfg: TMobilePayApiConfig);
begin
  inherited Create;
  FCfg := ACfg;
  if FCfg.BaseURL = '' then
    FCfg.BaseURL := MOBILEPAY_TEST_URL;
  if FCfg.TimeoutMs <= 0 then
    FCfg.TimeoutMs := 10000;
  if FCfg.SystemName = '' then
    FCfg.SystemName := 'CashRegisterPOS';
  FToken := '';
  FTokenExpiry := 0;
end;

{ Udfører ét HTTPS-kald. Returnerer False ved netværksfejl (ikke ved HTTP-fejlkoder). }
function TMobilePayApi.Send(const AMethod, APath, ABody, AIdempotencyKey: String;
  AWithToken: Boolean; out AStatus: Integer; out AResponse: String): Boolean;
var
  Client: TFPHTTPClient;
  ReqBody, Resp: TStringStream;
begin
  AStatus := 0;
  AResponse := '';
  Client := TFPHTTPClient.Create(nil);
  ReqBody := TStringStream.Create(ABody);
  Resp := TStringStream.Create('');
  try
    Client.IOTimeout := FCfg.TimeoutMs;
    Client.ConnectTimeout := FCfg.TimeoutMs;
    Client.AddHeader('Ocp-Apim-Subscription-Key', FCfg.SubscriptionKey);
    Client.AddHeader('Merchant-Serial-Number', FCfg.MerchantSerialNumber);
    Client.AddHeader('Vipps-System-Name', FCfg.SystemName);
    Client.AddHeader('Vipps-System-Version', FCfg.SystemVersion);
    if AWithToken then
      Client.AddHeader('Authorization', 'Bearer ' + FToken)
    else
    begin
      Client.AddHeader('client_id', FCfg.ClientID);
      Client.AddHeader('client_secret', FCfg.ClientSecret);
    end;
    if AIdempotencyKey <> '' then
      Client.AddHeader('Idempotency-Key', AIdempotencyKey);
    if AMethod <> 'GET' then
    begin
      Client.AddHeader('Content-Type', 'application/json');
      Client.RequestBody := ReqBody;
    end;
    try
      Client.HTTPMethod(AMethod, FCfg.BaseURL + APath, Resp, []);
      AStatus := Client.ResponseStatusCode;
      AResponse := Resp.DataString;
      Result := True;
    except
      on E: Exception do
      begin
        AResponse := E.Message;
        Result := False;
      end;
    end;
  finally
    Client.RequestBody := nil;
    Resp.Free;
    ReqBody.Free;
    Client.Free;
  end;
end;

function TMobilePayApi.ParseJSON(const AText: String): TJSONObject;
var
  D: TJSONData;
begin
  Result := nil;
  try
    D := GetJSON(AText);
    if D is TJSONObject then
      Result := TJSONObject(D)
    else
      D.Free;
  except
    Result := nil;
  end;
end;

function TMobilePayApi.EnsureToken(out AError: String): Boolean;
var
  Status: Integer;
  Resp: String;
  J: TJSONObject;
begin
  AError := '';
  if (FToken <> '') and (Now < FTokenExpiry) then
    Exit(True);
  Result := False;
  if not Send('POST', '/accesstoken/get', '', '', False, Status, Resp) then
  begin
    AError := 'Netværksfejl ved adgangstoken: ' + Resp;
    Exit;
  end;
  J := ParseJSON(Resp);
  try
    if (Status <> 200) or (J = nil) or (J.Get('access_token', '') = '') then
    begin
      AError := Format('Adgangstoken afvist (HTTP %d)', [Status]);
      Exit;
    end;
    FToken := J.Get('access_token', '');
    { Udløb minus 60 sek. sikkerhedsmargin; expires_in leveres som tekst }
    FTokenExpiry := IncSecond(Now, StrToIntDef(J.Get('expires_in', '3600'), 3600) - 60);
    Result := True;
  finally
    J.Free;
  end;
end;

function ErrorResult(const AError: String; AStatus: Integer): TMobilePayApiResult;
begin
  Result := Default(TMobilePayApiResult);
  Result.HttpStatus := AStatus;
  Result.Error := AError;
end;

function TMobilePayApi.CreatePayment(const AReference: String; AAmountOre: Int64;
  const ADescription: String): TMobilePayApiResult;
var
  Body, J: TJSONObject;
  Err, Resp: String;
  Status: Integer;
begin
  if not EnsureToken(Err) then
    Exit(ErrorResult(Err, 0));
  Body := TJSONObject.Create;
  try
    Body.Add('amount', TJSONObject.Create(['currency', 'DKK', 'value', AAmountOre]));
    Body.Add('paymentMethod', TJSONObject.Create(['type', 'WALLET']));
    Body.Add('reference', AReference);
    Body.Add('paymentDescription', ADescription);
    if FCfg.UseAppSwitch then
    begin
      Body.Add('userFlow', 'NATIVE_REDIRECT');
      Body.Add('returnUrl', FCfg.ReturnURL);
    end
    else
    begin
      Body.Add('userFlow', 'QR');
      Body.Add('qrFormat', TJSONObject.Create(['format', 'TEXT/TARGETURL']));
    end;
    if not Send('POST', '/epayment/v1/payments', Body.AsJSON, AReference, True, Status, Resp) then
      Exit(ErrorResult('Netværksfejl: ' + Resp, 0));
  finally
    Body.Free;
  end;
  J := ParseJSON(Resp);
  try
    if ((Status = 200) or (Status = 201)) and (J <> nil) and (J.Get('redirectUrl', '') <> '') then
    begin
      Result := Default(TMobilePayApiResult);
      Result.OK := True;
      Result.HttpStatus := Status;
      Result.State := 'CREATED';
      Result.RedirectURL := J.Get('redirectUrl', '');
    end
    else
      Result := ErrorResult(Format('Oprettelse afvist (HTTP %d): %s', [Status, Copy(Resp, 1, 200)]), Status);
  finally
    J.Free;
  end;
end;

function TMobilePayApi.GetPayment(const AReference: String): TMobilePayApiResult;
var
  J: TJSONObject;
  Err, Resp: String;
  Status: Integer;
begin
  if not EnsureToken(Err) then
    Exit(ErrorResult(Err, 0));
  if not Send('GET', '/epayment/v1/payments/' + AReference, '', '', True, Status, Resp) then
    Exit(ErrorResult('Netværksfejl: ' + Resp, 0));
  J := ParseJSON(Resp);
  try
    if (Status = 200) and (J <> nil) then
    begin
      Result := Default(TMobilePayApiResult);
      Result.OK := True;
      Result.HttpStatus := Status;
      Result.State := UpperCase(J.Get('state', ''));
      Result.PspReference := J.Get('pspReference', '');
    end
    else
      Result := ErrorResult(Format('Statusopslag fejlede (HTTP %d)', [Status]), Status);
  finally
    J.Free;
  end;
end;

function TMobilePayApi.Capture(const AReference: String; AAmountOre: Int64): TMobilePayApiResult;
var
  Body: TJSONObject;
  Err, Resp: String;
  Status: Integer;
begin
  if not EnsureToken(Err) then
    Exit(ErrorResult(Err, 0));
  Body := TJSONObject.Create(['modificationAmount',
    TJSONObject.Create(['currency', 'DKK', 'value', AAmountOre])]);
  try
    if not Send('POST', '/epayment/v1/payments/' + AReference + '/capture', Body.AsJSON,
      AReference + '-capture', True, Status, Resp) then
      Exit(ErrorResult('Netværksfejl: ' + Resp, 0));
  finally
    Body.Free;
  end;
  Result := Default(TMobilePayApiResult);
  Result.HttpStatus := Status;
  Result.OK := (Status = 200) or (Status = 201);
  Result.State := 'CAPTURED';
  if not Result.OK then
    Result.Error := Format('Hævning afvist (HTTP %d): %s', [Status, Copy(Resp, 1, 200)]);
end;

function TMobilePayApi.Cancel(const AReference: String): TMobilePayApiResult;
var
  Err, Resp: String;
  Status: Integer;
begin
  if not EnsureToken(Err) then
    Exit(ErrorResult(Err, 0));
  if not Send('POST', '/epayment/v1/payments/' + AReference + '/cancel', '{}',
    AReference + '-cancel', True, Status, Resp) then
    Exit(ErrorResult('Netværksfejl: ' + Resp, 0));
  Result := Default(TMobilePayApiResult);
  Result.HttpStatus := Status;
  Result.OK := (Status = 200) or (Status = 201);
  Result.State := 'TERMINATED';
  if not Result.OK then
    Result.Error := Format('Annullering afvist (HTTP %d)', [Status]);
end;

end.

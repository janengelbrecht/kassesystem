{ ==============================================================================
  uScannerServer.pas — Lokal HTTP/HTTPS mobilscanner-server (TFPHttpServer)
  SRS-POS-LZR-2026-V1.3 · [FR-NET-001] [ARK-SYS-004] [SEC-QRB-001] [ST-14]

  - To lyttere i hver sin baggrundstråd: HTTP (standard 8080) og lokal HTTPS
    (standard 8443) med selvsigneret PKCS#12-certifikat (uOpenSSL3), så mobil-
    browsere (Safari/Chrome) tillader kameraadgang. Virker på lokalt Wi-Fi/
    hotspot uden internet. Hver forbindelse håndteres i egen tråd (Threaded).
  - Parring: NewPairingToken giver et engangstoken (gyldigt 10 min.), som indgår
    i parrings-QR'en sammen med lokal IP, port og Terminal-ID. POST /api/pair
    veksler det til et sessionstoken (32 bytes CSPRNG) og forbruger tokenet.
    Alle API-kald uden gyldigt "Authorization: Bearer <session>" afvises med
    HTTP 401.
  - Endpoints:  GET  /                indlejret HTML5/JS-klient (uScannerWebClient)
                POST /api/pair        (pairing_token, device) -> (session_token)
                POST /api/scan        (code)                  -> (queued)
                POST /api/scanimage   rå billedbytes (PNG/JPG/BMP) -> (code)
                GET  /api/status      -> (terminal_id, context)
  - [ARK-SYS-004] HTTP-tråde kalder aldrig TThread.Synchronize og rører aldrig
    databasen: gyldige scanninger lægges i en trådsikker TThreadList FIFO-kø og
    signaleres til hovedtråden med ikke-blokerende TThread.Queue. Hovedtråden
    (DrainQueue) afleverer til TBarcodeService.DispatchCode med ssMobileScanner,
    som ruter kontekstafhængigt (scPOS inkl. returstregkode, scCatalog,
    scInventory).
  - Server-side 1,5 sek. anti-dublet debounce pr. session (supplerer klientens).
  ============================================================================== }
unit uScannerServer;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, SyncObjs, DateUtils, fpjson, jsonparser, fphttpserver, httpdefs,
  uTypes, uHashUtils, uBarcodeImaging, uBarcodeDecoder, uScannerNet, uScannerWebClient;

type
  TScanQueueItem = class
    Code, Device: String;
  end;

  TScannerSession = class
    Token, Device, LastCode: String;
    LastTick: QWord;
  end;

  TScannerServer = class
  private
    FCfg: TScannerServerConfig;
    FService: TBarcodeService;
    FHttp, FHttps: THttpListenerThread;
    FNotify: TQueueNotifyThread;
    FLock: TCriticalSection;
    FPairToken: String;
    FPairExpires: TDateTime;
    FSessions: TList;
    FQueue: TThreadList;
    FLog: TStringList;
    FLastError: String;
    FAccepted, FRejected: Integer;
    procedure HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    function FindSession(const ARequest: TFPHTTPConnectionRequest): TScannerSession;
    procedure Reply(AResponse: TFPHTTPConnectionResponse; ACode: Integer; AJSON: TJSONObject);
    procedure DoPair(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse);
    procedure DoScan(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse;
      ASession: TScannerSession);
    procedure DoScanImage(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse;
      ASession: TScannerSession);
    function Enqueue(const ACode: String; ASession: TScannerSession): Boolean;
  public
    constructor Create(AService: TBarcodeService; const ACfg: TScannerServerConfig);
    destructor Destroy; override;
    function Start: Boolean;
    procedure Stop;
    function Running: Boolean;
    function HTTPSRunning: Boolean;
    function NewPairingToken: String;
    function PairingURL(AUseHTTPS: Boolean): String;
    procedure DrainQueue;
    procedure AddLog(const AText: String);
    procedure CopyLog(ATarget: TStrings);
    function SessionCount: Integer;
    property Config: TScannerServerConfig read FCfg;
    property LastError: String read FLastError;
    property AcceptedScans: Integer read FAccepted;
    property RejectedRequests: Integer read FRejected;
  end;

const
  SCAN_DEBOUNCE_MS = 1500;
  MAX_LOG_LINES = 200;

var
  GScannerServer: TScannerServer = nil;

implementation

const
  CONTEXT_NAMES: array[TScreenContext] of String = ('Kasse', 'Køkken', 'Varer', 'Lager',
    'Kasseafstemning', 'Regnskab', 'Bon-editor', 'Indstillinger', 'Tekniker');

{ ------------------------------------------------------------------------------
  TScannerServer
  ------------------------------------------------------------------------------ }

constructor TScannerServer.Create(AService: TBarcodeService; const ACfg: TScannerServerConfig);
begin
  inherited Create;
  FService := AService;
  FCfg := ACfg;
  if FCfg.PairingTTLSeconds <= 0 then
    FCfg.PairingTTLSeconds := 600;
  if FCfg.MaxImageBytes <= 0 then
    FCfg.MaxImageBytes := 10 * 1024 * 1024;
  FLock := TCriticalSection.Create;
  FSessions := TList.Create;
  FQueue := TThreadList.Create;
  FLog := TStringList.Create;
  FNotify := TQueueNotifyThread.Create(@DrainQueue);
end;

destructor TScannerServer.Destroy;
var
  I: Integer;
  L: TList;
begin
  Stop;
  FNotify.Free;   { stopper signaltråden; dens ventende Queue-kald fjernes }
  TThread.RemoveQueuedEvents(@DrainQueue);
  L := FQueue.LockList;
  try
    for I := 0 to L.Count - 1 do
      TScanQueueItem(L[I]).Free;
    L.Clear;
  finally
    FQueue.UnlockList;
  end;
  FQueue.Free;
  for I := 0 to FSessions.Count - 1 do
    TScannerSession(FSessions[I]).Free;
  FSessions.Free;
  FLog.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TScannerServer.AddLog(const AText: String);
begin
  FLock.Enter;
  try
    FLog.Add(FormatDateTime('hh:nn:ss', Now, DanishFormatSettings) + '  ' + AText);
    while FLog.Count > MAX_LOG_LINES do
      FLog.Delete(0);
  finally
    FLock.Leave;
  end;
end;

procedure TScannerServer.CopyLog(ATarget: TStrings);
begin
  FLock.Enter;
  try
    ATarget.Assign(FLog);
  finally
    FLock.Leave;
  end;
end;

function TScannerServer.SessionCount: Integer;
begin
  FLock.Enter;
  try
    Result := FSessions.Count;
  finally
    FLock.Leave;
  end;
end;

function TScannerServer.Start: Boolean;
var
  PFX: TBytes;
  Err: String;
begin
  Stop;
  FLastError := '';
  PFX := nil;
  // Ukrypteret HTTP-lytter (lokalt netværk)
  if FCfg.EnableHTTP then
  begin
    FHttp := StartHttpListener(FCfg.HttpPort, @HandleRequest, nil, '', Err);
    if FHttp = nil then
      FLastError := Err;
  end;
  // HTTPS-lytter med selvsigneret certifikat (kræves af mobilkamera-API'et)
  if FCfg.EnableHTTPS then
  begin
    if LoadOrCreateScannerCertificate(FCfg, PFX, Err) then
    begin
      FHttps := StartHttpListener(FCfg.HttpsPort, @HandleRequest, PFX, FCfg.CertPassword, Err);
      if FHttps = nil then
        FLastError := Trim(FLastError + ' ' + Err);
    end
    else
      FLastError := Trim(FLastError + ' ' + Err);
  end;
  Result := Running;
  if FHttp <> nil then
    AddLog(Format('HTTP lytter på %s:%d', [DetectLocalIPAddress, FCfg.HttpPort]));
  if FHttps <> nil then
    AddLog(Format('HTTPS lytter på %s:%d', [DetectLocalIPAddress, FCfg.HttpsPort]));
  if FLastError <> '' then
    AddLog('FEJL: ' + FLastError);
end;

procedure TScannerServer.Stop;
begin
  if FHttp <> nil then
  begin
    FHttp.StopListening;
    FreeAndNil(FHttp);
    AddLog('HTTP stoppet');
  end;
  if FHttps <> nil then
  begin
    FHttps.StopListening;
    FreeAndNil(FHttps);
    AddLog('HTTPS stoppet');
  end;
end;

function TScannerServer.Running: Boolean;
begin
  Result := (FHttp <> nil) or (FHttps <> nil);
end;

function TScannerServer.HTTPSRunning: Boolean;
begin
  Result := FHttps <> nil;
end;

function TScannerServer.NewPairingToken: String;
begin
  FLock.Enter;
  try
    FPairToken := SecureRandomHex(16);
    FPairExpires := IncSecond(Now, FCfg.PairingTTLSeconds);
    Result := FPairToken;
  finally
    FLock.Leave;
  end;
  AddLog('Nyt parringstoken udstedt');
end;

{ Indhold til parrings-QR: https://<ip>:<port>/?pair=<token>&term=<Terminal-ID> }
function TScannerServer.PairingURL(AUseHTTPS: Boolean): String;
var
  Host: String;
begin
  Host := FCfg.PublicHost;
  if Host = '' then
    Host := DetectLocalIPAddress;
  if FPairToken = '' then
    NewPairingToken;
  if AUseHTTPS then
    Result := Format('https://%s:%d/?pair=%s&term=%s', [Host, FCfg.HttpsPort, FPairToken, FCfg.TerminalID])
  else
    Result := Format('http://%s:%d/?pair=%s&term=%s', [Host, FCfg.HttpPort, FPairToken, FCfg.TerminalID]);
end;

procedure TScannerServer.Reply(AResponse: TFPHTTPConnectionResponse; ACode: Integer; AJSON: TJSONObject);
begin
  try
    AResponse.Code := ACode;
    AResponse.CodeText := GetStatusCode(ACode);
    AResponse.ContentType := 'application/json; charset=utf-8';
    AResponse.SetCustomHeader('Cache-Control', 'no-store');
    AResponse.Content := AJSON.AsJSON;
  finally
    AJSON.Free;
  end;
end;

function TScannerServer.FindSession(const ARequest: TFPHTTPConnectionRequest): TScannerSession;
var
  Auth, Token: String;
  I: Integer;
begin
  Result := nil;
  Auth := ARequest.Authorization;
  if not SameText(Copy(Auth, 1, 7), 'Bearer ') then
    Exit;
  Token := Trim(Copy(Auth, 8, MaxInt));
  if Length(Token) <> 64 then
    Exit;
  for I := 0 to FSessions.Count - 1 do
    if ConstantTimeEquals(TScannerSession(FSessions[I]).Token, Token) then
      Exit(TScannerSession(FSessions[I]));
end;

procedure TScannerServer.DoPair(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse);
var
  J: TJSONData;
  Token, Device: String;
  S: TScannerSession;
  OK: Boolean;
begin
  Token := '';
  Device := 'Mobil';
  try
    J := GetJSON(ARequest.Content);
    try
      if J is TJSONObject then
      begin
        Token := TJSONObject(J).Get('pairing_token', '');
        Device := Copy(TJSONObject(J).Get('device', 'Mobil'), 1, 60);
      end;
    finally
      J.Free;
    end;
  except
    Token := '';
  end;
  S := nil;
  FLock.Enter;
  try
    OK := (FPairToken <> '') and (Now <= FPairExpires) and ConstantTimeEquals(FPairToken, Token);
    if OK then
    begin
      FPairToken := '';   { engangstoken forbruges }
      S := TScannerSession.Create;
      S.Token := SecureRandomHex(32);
      S.Device := Device;
      FSessions.Add(S);
    end
    else
      Inc(FRejected);
  finally
    FLock.Leave;
  end;
  if OK then
  begin
    AddLog('Enhed parret: ' + Device + ' (' + ARequest.RemoteAddress + ')');
    Reply(AResponse, 200, TJSONObject.Create(['session_token', S.Token, 'terminal_id', FCfg.TerminalID]));
  end
  else
  begin
    AddLog('Parring afvist (HTTP 401) fra ' + ARequest.RemoteAddress);
    Reply(AResponse, 401, TJSONObject.Create(['error', 'Ugyldigt eller udløbet parringstoken']));
  end;
end;

{ Lægger koden i FIFO-køen (kaldt fra HTTP-tråd). False = dublet inden for 1,5 sek. }
function TScannerServer.Enqueue(const ACode: String; ASession: TScannerSession): Boolean;
var
  Item: TScanQueueItem;
begin
  FLock.Enter;
  try
    Result := not ((ASession.LastCode = ACode) and (GetTickCount64 - ASession.LastTick < SCAN_DEBOUNCE_MS));
    ASession.LastCode := ACode;
    ASession.LastTick := GetTickCount64;
    if Result then
      Inc(FAccepted);
  finally
    FLock.Leave;
  end;
  if not Result then
    Exit;
  Item := TScanQueueItem.Create;
  Item.Code := ACode;
  Item.Device := ASession.Device;
  FQueue.Add(Item);
  FNotify.Signal;   { signaltråden kalder TThread.Queue(@DrainQueue) }
end;

function CleanCode(const ACode: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(ACode) do
    if ACode[I] >= ' ' then
      Result := Result + ACode[I];
  Result := Trim(Copy(Result, 1, 512));
end;

procedure TScannerServer.DoScan(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse;
  ASession: TScannerSession);
var
  J: TJSONData;
  Code: String;
begin
  Code := '';
  try
    J := GetJSON(ARequest.Content);
    try
      if J is TJSONObject then
        Code := CleanCode(TJSONObject(J).Get('code', ''));
    finally
      J.Free;
    end;
  except
    Code := '';
  end;
  if Code = '' then
    Reply(AResponse, 400, TJSONObject.Create(['error', 'Feltet "code" mangler']))
  else
    Reply(AResponse, 200, TJSONObject.Create(['queued', Enqueue(Code, ASession)]));
end;

procedure TScannerServer.DoScanImage(ARequest: TFPHTTPConnectionRequest; AResponse: TFPHTTPConnectionResponse;
  ASession: TScannerSession);
var
  Stream: TStringStream;
  Code: String;
  Fmt: TBarcodeFormat;
begin
  if (Length(ARequest.Content) = 0) or (Length(ARequest.Content) > FCfg.MaxImageBytes) then
  begin
    Reply(AResponse, 413, TJSONObject.Create(['error', 'Billedet mangler eller er for stort']));
    Exit;
  end;
  Stream := TStringStream.Create(ARequest.Content);
  try
    if DecodeImageStream(Stream, Code, Fmt) then
    begin
      Enqueue(CleanCode(Code), ASession);
      Reply(AResponse, 200, TJSONObject.Create(['code', Code, 'format', BARCODE_FORMAT_NAMES[Fmt]]));
    end
    else
      Reply(AResponse, 422, TJSONObject.Create(['error', 'Ingen QR-kode eller stregkode fundet i fotoet']));
  finally
    Stream.Free;
  end;
end;

{ Kører i forbindelsestråden. Ingen databaseadgang og ingen Synchronize. }
procedure TScannerServer.HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  Path: String;
  P: Integer;
  Session: TScannerSession;
begin
  try
    Path := ARequest.URI;
    P := Pos('?', Path);
    if P > 0 then
      Path := Copy(Path, 1, P - 1);
    if (Path = '/') or (Path = '/index.html') then
    begin
      AResponse.Code := 200;
      AResponse.ContentType := 'text/html; charset=utf-8';
      AResponse.SetCustomHeader('Cache-Control', 'no-store');
      AResponse.Content := ScannerClientHTML;
      Exit;
    end;
    if Path = '/api/pair' then
    begin
      DoPair(ARequest, AResponse);
      Exit;
    end;
    if Copy(Path, 1, 5) <> '/api/' then
    begin
      Reply(AResponse, 404, TJSONObject.Create(['error', 'Ukendt adresse']));
      Exit;
    end;
    FLock.Enter;
    try
      Session := FindSession(ARequest);
      if Session = nil then
        Inc(FRejected);
    finally
      FLock.Leave;
    end;
    if Session = nil then
    begin
      AddLog('HTTP 401: ' + Path + ' fra ' + ARequest.RemoteAddress);
      Reply(AResponse, 401, TJSONObject.Create(['error', 'Ikke parret eller ugyldigt sessionstoken']));
    end
    else if Path = '/api/scan' then
      DoScan(ARequest, AResponse, Session)
    else if Path = '/api/scanimage' then
      DoScanImage(ARequest, AResponse, Session)
    else if Path = '/api/status' then
      Reply(AResponse, 200, TJSONObject.Create(['terminal_id', FCfg.TerminalID,
        'context', CONTEXT_NAMES[FService.ActiveContext]]))
    else
      Reply(AResponse, 404, TJSONObject.Create(['error', 'Ukendt endpoint']));
  except
    on E: Exception do
    begin
      AddLog('Serverfejl: ' + E.Message);
      AResponse.Code := 500;
      AResponse.Content := '{"error":"Intern fejl"}';
    end;
  end;
end;

{ Hovedtråd: tømmer FIFO-køen og ruter hver kode kontekstafhængigt. }
procedure TScannerServer.DrainQueue;
var
  L: TList;
  Items: array of TScanQueueItem;
  I: Integer;
  R: TScanResult;
begin
  Items := nil;
  L := FQueue.LockList;
  try
    SetLength(Items, L.Count);
    for I := 0 to L.Count - 1 do
      Items[I] := TScanQueueItem(L[I]);
    L.Clear;
  finally
    FQueue.UnlockList;
  end;
  for I := 0 to High(Items) do
  try
    R := FService.DispatchCode(Items[I].Code, ssMobileScanner);
    AddLog(Format('%s: %s -> %s', [Items[I].Device, R.Code, R.Message]));
  finally
    Items[I].Free;
  end;
end;

end.

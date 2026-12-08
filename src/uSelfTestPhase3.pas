{ ==============================================================================
  uSelfTestPhase3.pas — Fase 3-kontroller til --selftest (SRS-POS-LZR-2026-V1.3)
  [ST-13] QR (ISO 18004) og Code-128: generering -> rendering -> dekodning,
          Reed-Solomon fejlretning, PNG/BMP-filer og USB HID-scannerbuffer.
  [ST-14] Mobilscanner-server: HTTP 401 ved ugyldigt token, engangs-parring,
          POST /api/scan gennem TThreadList-køen (TThread.Queue), debounce,
          foto-upload og HTTPS med selvsigneret certifikat.
  [SEC-QRB-001] Kontekstafhængig routing inkl. returbon og POSAUTH-badge-login.
  [FR-PAY-001]  MobilePay gebyr/moms, delbetaling, simulator og Nød-MobilePay.

  Enheden kaldes fra CashRegisterPOS.lpr med programmets Check-procedure, så
  rapportformatet er ens for alle faser. Alt kører i en isoleret testdatabase.
  ============================================================================== }
unit uSelfTestPhase3;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, jsonparser, fphttpclient, opensslsockets, FPImage,
  FPWritePNG, FPWriteBMP,
  uTypes, uDatabase, uDatabaseOps, uAuthPrimitives, uSecurityAuth, uOpenSSL3,
  uReedSolomon, uQRCore, uQRCode, uQRDecode, uCode128, uBarcodeImaging, uBarcodeDecoder,
  uMobilePayWorker, uPaymentMobilePay, uScannerNet, uScannerServer;

type
  { Samme signatur som Check i hovedprogrammet }
  TSelfCheckProc = procedure(const ACode, ADescription: String; ACondition: Boolean;
    const ADetails: String);

{ Afvikler alle Fase 3-kontroller. ATmpDir skal ende med PathDelim. }
procedure RunPhase3SelfCheck(ACheck: TSelfCheckProc; const ATmpDir: String);

implementation

type
  { Opsamler koder fra HID-bufferen (OnCode kræver en metode) }
  TCodeCatcher = class
    Codes: TStringList;
    constructor Create;
    destructor Destroy; override;
    procedure Got(const ACode: String);
  end;

constructor TCodeCatcher.Create;
begin
  inherited Create;
  Codes := TStringList.Create;
end;

destructor TCodeCatcher.Destroy;
begin
  Codes.Free;
  inherited Destroy;
end;

procedure TCodeCatcher.Got(const ACode: String);
begin
  Codes.Add(ACode);
end;

{ Pumper hovedtrådens TThread.Queue-kø i op til AMs millisekunder. }
procedure PumpQueue(AMs: Integer);
var
  Deadline: QWord;
begin
  Deadline := GetTickCount64 + QWord(AMs);
  repeat
    CheckSynchronize(10);
  until GetTickCount64 >= Deadline;
end;

{ Udfører et HTTP(S)-kald; alle statuskoder accepteres (401 er et forventet svar). }
function HttpCall(const AMethod, AURL, ABody, AContentType, ABearer: String;
  out AStatus: Integer): String;
var
  C: TFPHTTPClient;
  Resp, Body: TStringStream;
begin
  AStatus := -1;
  C := TFPHTTPClient.Create(nil);
  Resp := TStringStream.Create('');
  Body := nil;
  try
    C.IOTimeout := 5000;
    if ABearer <> '' then
      C.AddHeader('Authorization', 'Bearer ' + ABearer);
    if ABody <> '' then
    begin
      Body := TStringStream.Create(ABody);
      C.RequestBody := Body;
      C.AddHeader('Content-Type', AContentType);
    end;
    try
      C.HTTPMethod(AMethod, AURL, Resp, []);
      AStatus := C.ResponseStatusCode;
    except
      on E: Exception do
        Resp.WriteString(E.ClassName + ': ' + E.Message);
    end;
    Result := Resp.DataString;
  finally
    C.RequestBody := nil;
    Body.Free;
    Resp.Free;
    C.Free;
  end;
end;

{ Læser et strengfelt fra et JSON-svar ('' ved fejl). }
function JsonField(const AJSON, AKey: String): String;
var
  J: TJSONData;
begin
  Result := '';
  try
    J := GetJSON(AJSON);
    try
      if (J is TJSONObject) and (TJSONObject(J).IndexOfName(AKey) >= 0) then
        Result := TJSONObject(J).Elements[AKey].AsString;
    finally
      J.Free;
    end;
  except
    Result := '';
  end;
end;

{ Gemmer et gråtonebillede som PNG eller BMP via FCL-image. }
procedure SaveGray(const AImg: TGrayImage; const AFileName: String; APNG: Boolean);
var
  FP: TFPMemoryImage;
  W: TFPCustomImageWriter;
begin
  FP := GrayToFPImage(AImg);
  try
    if APNG then
      W := TFPWriterPNG.Create
    else
      W := TFPWriterBMP.Create;
    try
      FP.SaveToFile(AFileName, W);
    finally
      W.Free;
    end;
  finally
    FP.Free;
  end;
end;

function FileToString(const AFileName: String): String;
var
  FS: TFileStream;
begin
  Result := '';
  FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then
      FS.ReadBuffer(Result[1], FS.Size);
  finally
    FS.Free;
  end;
end;

{ ---------------------------------------------------------------------------
  [ST-13] Symbologier uden database
  --------------------------------------------------------------------------- }
procedure CheckSymbologies(ACheck: TSelfCheckProc);
const
  TEXTS: array[0..4] of String = ('K1-0001', 'HTTPS://POS.LOCAL:8443/?PAIR=ABC123',
    'POSAUTH:1:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
    'MobilePay Kasse K1 — rød grød med fløde 12345678901234567890 æøå ÆØÅ',
    'Lang QR-test: Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do ' +
    'eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, ' +
    'quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.');
  C128: array[0..3] of String = ('K1-0042', '5701234567890', 'FADOEL-05', 'Kasse 1 / Bon 42');
var
  E: TQREcc;
  I, OK, Total, Corrected, R, Cnt: Integer;
  M: TQRMatrix;
  Txt, Fails: String;
  Data, Ecc, Cw, Orig: TBytes;
  Img, Flipped: TGrayImage;
  X, Y: Integer;
begin
  ACheck('ST-13', 'Code-128 symboltabel (107 mønstre, 11/13 moduler, unikke)', Code128TableValid, '');

  { QR: alle ECC-niveauer, version 1 til ca. 10, kodning -> rendering -> dekodning }
  OK := 0;
  Total := 0;
  Fails := '';
  for E := qeL to qeH do
    for I := 0 to High(TEXTS) do
    begin
      Inc(Total);
      M := QREncodeText(TEXTS[I], E);
      if QRDecodeGray(QRRenderGray(M, 4, 4), Txt) and (Txt = TEXTS[I]) then
        Inc(OK)
      else
        Fails := Fails + Format('[v%d/%d] ', [M.Version, Ord(E)]);
    end;
  ACheck('ST-13', Format('QR kodning/dekodning, ECC L/M/Q/H, %d/%d tekster', [OK, Total]),
    OK = Total, Fails);

  { Reed-Solomon: 5 bytefejl i 20 data + 10 ECC skal rettes }
  Data := nil;
  SetLength(Data, 20);
  for I := 0 to 19 do
    Data[I] := (I * 37 + 11) and $FF;
  Ecc := RSComputeRemainder(Data, RSComputeDivisor(10));
  Cw := nil;
  SetLength(Cw, 30);
  Move(Data[0], Cw[0], 20);
  Move(Ecc[0], Cw[20], 10);
  Orig := Copy(Cw, 0, 30);
  for I := 0 to 4 do
    Cw[I * 6] := Cw[I * 6] xor ($5A + I);
  ACheck('ST-13', 'Reed-Solomon GF(256): 5 bytefejl rettet (Berlekamp-Massey/Forney)',
    RSCorrect(Cw, 10, Corrected) and (Corrected = 5) and (CompareMem(@Cw[0], @Orig[0], 30)), '');

  { QR med beskadigede moduler: 2 kodeord i nederste højre hjørne vendes }
  M := QREncodeText(TEXTS[2], qeH);
  for R := 1 to 8 do
    for X := 1 to 2 do
      M.Modules[(M.Size - R) * M.Size + (M.Size - X)] := not M.Modules[(M.Size - R) * M.Size + (M.Size - X)];
  ACheck('ST-13', 'QR-dekoder retter beskadigede moduler (ECC H)',
    QRDecodeModules(M.Modules, M.Size, Txt, Corrected) and (Txt = TEXTS[2]) and (Corrected >= 1),
    Format('rettet=%d', [Corrected]));

  { Code-128: begge læseretninger }
  Cnt := 0;
  Fails := '';
  for I := 0 to High(C128) do
  begin
    Img := Code128RenderGray(C128[I], 2, 60);
    Flipped := Img;
    Flipped.Pix := Copy(Img.Pix, 0, Length(Img.Pix));
    for Y := 0 to Img.Height - 1 do
      for X := 0 to Img.Width - 1 do
        Flipped.Pix[Y * Img.Width + X] := Img.Pix[Y * Img.Width + (Img.Width - 1 - X)];
    if Code128DecodeGray(Img, Txt) and (Txt = C128[I]) and
       Code128DecodeGray(Flipped, Txt) and (Txt = C128[I]) then
      Inc(Cnt)
    else
      Fails := Fails + C128[I] + ' ';
  end;
  ACheck('ST-13', Format('Code-128 B/C kodning/dekodning begge retninger (%d/%d)', [Cnt, Length(C128)]),
    Cnt = Length(C128), Fails);
end;

{ USB HID-scanner: hurtige tastetryk = scanner, langsomme = menneskelig indtastning }
procedure CheckHIDBuffer(ACheck: TSelfCheckProc);
var
  H: THIDScannerBuffer;
  C: TCodeCatcher;
  I: Integer;
  T: QWord;
  Fast, Slow, Prefixed: Boolean;
const
  CODE = '5701234567890';
begin
  H := THIDScannerBuffer.Create;
  C := TCodeCatcher.Create;
  try
    H.OnCode := @C.Got;
    T := 1000;
    for I := 1 to Length(CODE) do
    begin
      H.FeedChar(CODE[I], T);
      Inc(T, 8);
    end;
    Fast := H.FeedEnter(T) and (C.Codes.Count = 1) and (C.Codes[0] = CODE);
    for I := 1 to Length(CODE) do
    begin
      H.FeedChar(CODE[I], T);
      Inc(T, 180);
    end;
    Slow := not H.FeedEnter(T) and (C.Codes.Count = 1);
    H.Prefix := '~';
    H.FeedChar('~', T);
    for I := 1 to 6 do
      H.FeedChar(CODE[I], T + QWord(I) * 500);
    Prefixed := H.FeedEnter(T + 4000) and (C.Codes.Count = 2) and (C.Codes[1] = Copy(CODE, 1, 6));
    ACheck('ST-13', 'USB HID-scanner: tastetiming (60 ms) og præfikstilstand',
      Fast and Slow and Prefixed, Format('%s %s %s', [BoolToStr(Fast, True),
      BoolToStr(Slow, True), BoolToStr(Prefixed, True)]));
  finally
    C.Free;
    H.Free;
  end;
end;

{ ---------------------------------------------------------------------------
  Routing, billedfiler og MobilePay (testdatabase)
  --------------------------------------------------------------------------- }
procedure CheckRoutingAndFiles(ACheck: TSelfCheckProc; Svc: TBarcodeService; Ops: TDatabaseOps;
  const ATmpDir, AReceiptNo: String);
var
  R1, R2, R3, R4, R5, R6: TScanResult;
  Code: String;
  Fmt, Fmt2: TBarcodeFormat;
  OK1, OK2: Boolean;
begin
  Svc.AutoBadgeLogin := True;
  Svc.ActiveContext := scPOS;
  R1 := Svc.DispatchCode(AReceiptNo, ssHIDScanner);
  R2 := Svc.DispatchCode('K1-9999', ssHIDScanner);
  R3 := Svc.DispatchCode('FADOEL-05', ssCamera);
  Svc.ActiveContext := scInventory;
  R4 := Svc.DispatchCode('FADOEL-05', ssMobileScanner);
  Svc.ActiveContext := scCatalog;
  R5 := Svc.DispatchCode('5709999000001', ssImageFile);
  Svc.ActiveContext := scKitchen;
  R6 := Svc.DispatchCode(GAuth.GenerateQRBadge(Ops.CurrentUserID), ssMobileScanner);
  Svc.ActiveContext := scPOS;
  ACheck('SEC-QRB', 'Kontekstrouting: returbon, ukendt bon, vare, lagertælling, katalog og badge-login',
    (R1.Action = saOpenReturn) and (R2.Action = saUnknownCode) and (R3.Action = saAddProduct) and
    (R3.ProductID > 0) and (R4.Action = saInventoryIncrement) and (R5.Action = saCatalogCode) and
    (R6.Action = saBadgeLogin) and (R6.LoginResult = lrSuccess),
    Format('%d %d %d %d %d %d', [Ord(R1.Action), Ord(R2.Action), Ord(R3.Action),
      Ord(R4.Action), Ord(R5.Action), Ord(R6.Action)]));

  SaveGray(QRRenderGray(QREncodeText(AReceiptNo), 6, 4), ATmpDir + 'selftest_qr.png', True);
  SaveGray(Code128RenderGray('FADOEL-05', 3, 80), ATmpDir + 'selftest_c128.bmp', False);
  OK1 := Svc.DecodeImageFile(ATmpDir + 'selftest_qr.png', Code, Fmt) and (Code = AReceiptNo);
  OK2 := Svc.DecodeImageFile(ATmpDir + 'selftest_c128.bmp', Code, Fmt2) and (Code = 'FADOEL-05');
  ACheck('ST-13', 'Billedfil-dekodning: QR i PNG og Code-128 i BMP',
    OK1 and OK2 and (Fmt = bfQRCode) and (Fmt2 = bfCode128), Code);
end;

function WaitPayment(Client: TMobilePayClient; const ARef: String; AStatus: TMobilePayStatus;
  out P: TMobilePayPayment): Boolean;
var
  Deadline: QWord;
begin
  Deadline := GetTickCount64 + 5000;
  repeat
    CheckSynchronize(10);
    Result := Client.GetPayment(ARef, P) and (P.Status = AStatus);
  until Result or (GetTickCount64 > Deadline);
end;

procedure CheckMobilePay(ACheck: TSelfCheckProc; DB: TDatabaseManager);
var
  Fee: TMobilePayFee;
  Sp, Bad: TSplitPayment;
  Client: TMobilePayClient;
  Cfg: TMobilePayConfig;
  Ref, Ref2: String;
  P, P2: TMobilePayPayment;
  Awaiting, Captured, Rejected, ShortNote, Denied, Approved, Confirmed: Boolean;
begin
  Fee := CalcMobilePayFee(12600, 100, 0);
  Sp := CalcSplitPayment(22600, 10000);
  Bad := CalcSplitPayment(10000, 10000);
  ACheck('FR-PAY', 'MobilePay-gebyr momsfrit adskilt (1 % af 126,00 = 1,26) og delbetaling 100,00 + 126,00',
    (Fee.FeeOre = 126) and (Fee.FeeVatOre = 0) and (Fee.NetSettlementOre = 12474) and
    Sp.Valid and (Sp.MobilePayOre = 12600) and not Bad.Valid, '');

  Client := TMobilePayClient.Create(DB);
  try
    Cfg := Client.Config;
    Cfg.Mode := mpmSimulator;
    Cfg.SimulatorApproveSeconds := 0;
    Cfg.TimeoutSeconds := 30;
    Cfg.EmergencyNumber := '';
    Client.Config := Cfg;

    { Simulator: dynamisk QR med præcist restbeløb, godkend og afvis }
    Ref := Client.StartPayment(12600, 'Selvtest delbetaling', 10000);
    Awaiting := WaitPayment(Client, Ref, mpsAwaitingCustomer, P) and
      (P.QRPayload = MOBILEPAY_SIM_PREFIX + Ref + ':12600') and P.IsSplit and (P.FeeOre = 126);
    Client.SimulateApprove(Ref);
    Captured := WaitPayment(Client, Ref, mpsCaptured, P);
    Ref2 := Client.StartPayment(5000, 'Selvtest afvisning');
    WaitPayment(Client, Ref2, mpsAwaitingCustomer, P2);
    Client.SimulateReject(Ref2);
    Rejected := WaitPayment(Client, Ref2, mpsRejected, P2);
    PumpQueue(50);
    ACheck('FR-PAY', 'MobilePay-simulator: QR for restbeløb, godkendelse, afvisning og audit-log',
      Awaiting and Captured and Rejected and
      (DB.QueryInt64('SELECT COUNT(*) FROM audit_log WHERE action = ''MOBILEPAY_CAPTURED''', []) = 1) and
      (DB.QueryInt64('SELECT COUNT(*) FROM audit_log WHERE action = ''MOBILEPAY_REJECTED''', []) = 1),
      P.QRPayload);

    { Nød-MobilePay: notat, nummer og administratorgodkendelse kræves }
    ShortNote := False;
    try
      Client.ActivateEmergency('admin', '1234', 'kort');
    except
      on E: EMobilePayError do ShortNote := True;
    end;
    Cfg.EmergencyNumber := '12345';
    Client.Config := Cfg;
    Denied := not Client.ActivateEmergency('bar1', '0000', 'Netværket er nede ved baren') and
      not Client.ActivateEmergency('admin', '9999', 'Netværket er nede ved baren');
    Approved := Client.ActivateEmergency('admin', '1234', 'Netværket er nede ved baren');
    Ref := Client.StartPayment(4600, 'Nødbetaling');
    Client.GetPayment(Ref, P);
    Confirmed := P.IsEmergency and (P.QRPayload = MOBILEPAY_EMERGENCY_PREFIX + '12345:4600') and
      Client.ConfirmEmergencyPayment(Ref, 'Kvittering set på kundens telefon') and
      Client.GetPayment(Ref, P) and (P.Status = mpsCaptured);
    Client.DeactivateEmergency('Netværket virker igen');
    ACheck('FR-PAY', 'Nød-MobilePay: notat påkrævet, frivillig/forkert PIN afvist, admin godkendt',
      ShortNote and Denied and Approved and Confirmed and not Client.EmergencyActive and
      (DB.QueryInt64('SELECT COUNT(*) FROM audit_log WHERE action = ''EMERGENCY_MOBILEPAY_ON''', []) = 1) and
      (DB.QueryInt64('SELECT COUNT(*) FROM audit_log WHERE action = ''EMERGENCY_MOBILEPAY_DENIED''', []) = 2),
      '');
  finally
    Client.Free;
  end;
end;

{ ---------------------------------------------------------------------------
  [ST-14] Mobilscanner-server over loopback
  --------------------------------------------------------------------------- }
{ Hver adresse er IPv4 uden loopback/link-local (tom liste = offline maskine, OK). }
function IPListOK(const AList: TStringArray): Boolean;
var
  S: String;
begin
  Result := True;
  for S in AList do
    if (Length(S.Split(['.'])) <> 4) or S.StartsWith('127.') or S.StartsWith('169.254.') then
      Exit(False);
end;

procedure CheckScannerServer(ACheck: TSelfCheckProc; Svc: TBarcodeService; const ATmpDir,
  AReceiptNo: String);
var
  Cfg: TScannerServerConfig;
  Srv: TScannerServer;
  Base, Body, Tok, Pair, Err: String;
  S1, S2, S3, S4, S5, S6, S7, S8: Integer;
  Before: Integer;
  Deadline: QWord;
  Routed, ImgOK, HttpsOK: Boolean;
begin
  Cfg := Default(TScannerServerConfig);
  Cfg.TerminalID := 'K1';
  Cfg.HttpPort := 20000 + Random(20000);
  Cfg.HttpsPort := Cfg.HttpPort + 1;
  Cfg.EnableHTTP := True;
  Cfg.EnableHTTPS := LoadOpenSSL3(Err);
  Cfg.CertFile := ATmpDir + 'selftest_scanner.p12';
  Cfg.CertPassword := 'selvtest-scanner';
  if FileExists(Cfg.CertFile) then
    DeleteFile(Cfg.CertFile);
  Srv := TScannerServer.Create(Svc, Cfg);
  try
    ACheck('ST-14', 'Scannerserver lytter (HTTP + HTTPS)', Srv.Start and
      (Srv.HTTPSRunning or not Cfg.EnableHTTPS), Srv.LastError);
    Base := Format('http://127.0.0.1:%d', [Cfg.HttpPort]);
    Svc.ActiveContext := scPOS;

    Body := HttpCall('GET', Base + '/', '', '', '', S1);
    HttpCall('POST', Base + '/api/scan', '{"code":"FADOEL-05"}', 'application/json', '', S2);
    HttpCall('POST', Base + '/api/scan', '{"code":"FADOEL-05"}', 'application/json',
      StringOfChar('a', 64), S3);
    HttpCall('POST', Base + '/api/pair', '{"pairing_token":"forkert"}', 'application/json', '', S4);
    Pair := Srv.NewPairingToken;
    Tok := JsonField(HttpCall('POST', Base + '/api/pair', '{"pairing_token":"' + Pair +
      '","device":"Selvtest"}', 'application/json', '', S5), 'session_token');
    HttpCall('POST', Base + '/api/pair', '{"pairing_token":"' + Pair + '"}', 'application/json', '', S6);
    ACheck('ST-14', 'HTTP 401 uden/ugyldigt token, engangs-parring og webklient',
      (S1 = 200) and (Pos('<html', LowerCase(Body)) > 0) and (S2 = 401) and (S3 = 401) and
      (S4 = 401) and (S5 = 200) and (Length(Tok) = 64) and (S6 = 401) and (Srv.SessionCount = 1),
      Format('%d %d %d %d %d %d', [S1, S2, S3, S4, S5, S6]));

    { POST /api/scan -> TThreadList -> TThread.Queue -> DispatchCode på hovedtråden }
    Before := Svc.ScanCount;
    Body := HttpCall('POST', Base + '/api/scan', '{"code":"FADOEL-05"}', 'application/json', Tok, S7);
    Pair := HttpCall('POST', Base + '/api/scan', '{"code":"FADOEL-05"}', 'application/json', Tok, S8);
    Deadline := GetTickCount64 + 3000;
    while (Svc.ScanCount = Before) and (GetTickCount64 < Deadline) do
      CheckSynchronize(10);
    PumpQueue(100);
    Routed := (S7 = 200) and (Pos('true', Body) > 0) and (Pos('false', Pair) > 0) and
      (Svc.ScanCount = Before + 1) and (Svc.LastResult.Source = ssMobileScanner) and
      (Svc.LastResult.Action = saAddProduct);
    ACheck('ST-14', 'POST /api/scan via trådsikker kø til kassen (1,5 sek. debounce)', Routed,
      Format('S7=%d scans=%d->%d src=%d act=%d %s', [S7, Before, Svc.ScanCount,
        Ord(Svc.LastResult.Source), Ord(Svc.LastResult.Action), Svc.LastResult.Message]));

    { Foto-upload dekodes på serveren og routes som returbon }
    SaveGray(QRRenderGray(QREncodeText(AReceiptNo), 5, 4), ATmpDir + 'selftest_upload.png', True);
    Before := Svc.ScanCount;
    Body := HttpCall('POST', Base + '/api/scanimage', FileToString(ATmpDir + 'selftest_upload.png'),
      'image/png', Tok, S1);
    Deadline := GetTickCount64 + 3000;
    while (Svc.ScanCount = Before) and (GetTickCount64 < Deadline) do
      CheckSynchronize(10);
    ImgOK := (S1 = 200) and (JsonField(Body, 'code') = AReceiptNo) and
      (Svc.LastResult.Action = saOpenReturn);
    ACheck('ST-14', 'POST /api/scanimage: foto dekodet og routet som returbon', ImgOK, Body);

    { HTTPS med selvsigneret certifikat (kræver OpenSSL 3) }
    if Cfg.EnableHTTPS then
    begin
      Body := HttpCall('GET', Format('https://127.0.0.1:%d/api/status', [Cfg.HttpsPort]), '', '', Tok, S2);
      HttpCall('GET', Format('https://127.0.0.1:%d/api/status', [Cfg.HttpsPort]), '', '', '', S3);
      HttpsOK := (S2 = 200) and (JsonField(Body, 'terminal_id') = 'K1') and (S3 = 401) and
        FileExists(Cfg.CertFile);
      ACheck('ST-14', 'HTTPS (selvsigneret PKCS#12) med 200/401', HttpsOK,
        Format('%d %d %s', [S2, S3, Body]));
    end
    else
      ACheck('ST-14', 'HTTPS sprunget over: OpenSSL 3 ikke fundet', True, Err);
    ACheck('ST-14', 'Parrings-URL indeholder Terminal-ID og token',
      Pos('term=K1', Srv.PairingURL(True)) > 0, Srv.PairingURL(True));
    { Kassens IP-liste: ingen loopback/link-local, og URL'en bruger den første. }
    ACheck('ST-14', 'Lokale IPv4-adresser til mobilparring (uden 127.x/169.254.x)',
      IPListOK(ListLocalIPv4Addresses), String.Join(', ', ListLocalIPv4Addresses));
  finally
    Srv.Free;
  end;
  PumpQueue(50);
end;

procedure RunPhase3SelfCheck(ACheck: TSelfCheckProc; const ATmpDir: String);
var
  TestPath, ReceiptNo: String;
  DB: TDatabaseManager;
  Ops: TDatabaseOps;
  Auth, SavedAuth: TSecurityAuth;
  Svc: TBarcodeService;
  Items: TCartItemArray;
begin
  Randomize;
  SavedAuth := GAuth;  { Teknikermenuen: den aktive kasses login genskabes bagefter }
  CheckSymbologies(ACheck);
  CheckHIDBuffer(ACheck);

  TestPath := ATmpDir + 'selftest_phase3.db';
  DeleteFile(TestPath);
  DeleteFile(TestPath + '-wal');
  DeleteFile(TestPath + '-shm');
  DB := TDatabaseManager.Create(TestPath, omProduction);
  Ops := nil;
  Auth := nil;
  Svc := nil;
  try
    DB.Connect;
    DB.InitializeSchema;
    Ops := TDatabaseOps.Create(DB);
    Ops.SeedInitialData;
    Ops.CurrentUserID := DB.QueryInt64('SELECT id FROM users WHERE username = ''admin''', []);
    Auth := TSecurityAuth.Create(Ops);
    GAuth := Auth;
    Auth.LoginWithPIN('admin', '1234');   { salg og badge-udstedelse kræver aktiv bruger }
    Items := nil;
    SetLength(Items, 1);
    Items[0] := Ops.LoadCartItem(Ops.FindProductID('FADOEL-05'), 2);
    ReceiptNo := Ops.CompleteSale(Items, EmptyBuyerInfo, pmCash, 10000, 0).ReceiptNo;
    Svc := TBarcodeService.Create(Ops);

    CheckRoutingAndFiles(ACheck, Svc, Ops, ATmpDir, ReceiptNo);
    CheckMobilePay(ACheck, DB);
    CheckScannerServer(ACheck, Svc, ATmpDir, ReceiptNo);
  finally
    GAuth := SavedAuth;
    Svc.Free;
    Auth.Free;
    Ops.Free;
    DB.Free;
  end;
end;

end.

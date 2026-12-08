{ ==============================================================================
  uScannerNet.pas — Netværksbyggesten til mobilscanner-serveren
  SRS-POS-LZR-2026-V1.3 · [FR-NET-001] [ARK-SYS-003] [ARK-SYS-004]
  Under-unit til uScannerServer ([ARK-MOD-001]).

  - TScannerServerConfig + LoadScannerConfig: porte (8080/8443), HTTP/HTTPS til/
    fra, offentligt værtsnavn, certifikatfil i certs/ og certifikatadgangskode
    (genereres med CSPRNG første gang og gemmes i app_settings).
  - DetectLocalIPAddress: lokal IPv4 via UDP-"connect" (sender ingen pakker);
    flere mål prøves, så hotspot uden internet også virker.
  - LoadOrCreateScannerCertificate: selvsigneret RSA-2048 PKCS#12 via OpenSSL 3
    (uOpenSSL3), 825 dages gyldighed, filbeskyttet med chmod 0600 / Windows-ACL.
  - THttpListenerThread: TFPHttpServer.Active := True blokerer i accept-løkken,
    så hver lytter (HTTP og HTTPS) kører i sin egen baggrundstråd. Selve
    forbindelserne håndteres i TFPHttpServer's egne tråde (Threaded = True).
  - TQueueNotifyThread: langlivet tråd der signalerer hovedtråden via TThread.Queue.
  ============================================================================== }
unit uScannerNet;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, SyncObjs, ctypes,
  { winsock2 før sockets, så sockets-unit'ens fpSocket/CloseSocket bevares. }
  {$IFDEF WINDOWS} winsock2, {$ELSE} Process, {$ENDIF}
  sockets, fphttpserver, opensslsockets,
  uTypes, uHashUtils, uDatabase, uOpenSSL3, uAuthPrimitives;

type
  TScannerServerConfig = record
    TerminalID: String;
    HttpPort, HttpsPort: Word;
    EnableHTTP, EnableHTTPS: Boolean;
    CertFile, CertPassword: String;
    PublicHost: String;            { tom = automatisk lokal IP }
    PairingTTLSeconds: Integer;
    MaxImageBytes: Integer;
  end;

  { Blokerende accept-løkke (TFPHttpServer.Active := True) i egen tråd. }
  THttpListenerThread = class(TThread)
  private
    FHttp: TFPHttpServer;
    FError: String;
  protected
    procedure Execute; override;
  public
    constructor Create(APort: Word; AHandler: THTTPServerRequestHandler; const APFX: TBytes;
      const APassword: String);
    destructor Destroy; override;
    procedure StopListening;
    function Listening: Boolean;
    property Error: String read FError;
  end;

  { [ARK-SYS-004] Langlivet signaltråd: HTTP-forbindelsestråde kalder Signal, og
    denne tråd udfører TThread.Queue mod hovedtråden. Nødvendigt fordi FPC 3.2.2
    sletter en tråds ventende Queue-kald (match på ThreadID), når den kortlivede
    forbindelsestråd (FreeOnTerminate) nedlægges — scanningen ville så gå tabt. }
  TQueueNotifyThread = class(TThread)
  private
    FEvent: TEvent;
    FMethod: TThreadMethod;
  protected
    procedure Execute; override;
  public
    constructor Create(AMethod: TThreadMethod);
    destructor Destroy; override;
    procedure Signal;
    procedure Shutdown;
  end;

function DetectLocalIPAddress: String;
{ Alle brugbare lokale IPv4-adresser (uden 127.x og 169.254.x); den foretrukne
  (DetectLocalIPAddress) står først. Bruges til at vise/vælge kassens adresse. }
function ListLocalIPv4Addresses: TStringArray;
function LoadScannerConfig(ADB: TDatabaseManager): TScannerServerConfig;
function LoadOrCreateScannerCertificate(const ACfg: TScannerServerConfig; out APFX: TBytes;
  out AError: String): Boolean;
{ Starter en lytter og venter til porten er bundet; nil + AError ved fejl. }
function StartHttpListener(APort: Word; AHandler: THTTPServerRequestHandler; const APFX: TBytes;
  const APassword: String; out AError: String): THttpListenerThread;

implementation

function DetectLocalIPAddress: String;
const
  TARGETS: array[0..2] of String = ('8.8.8.8', '192.168.255.255', '10.255.255.255');
var
  S: cint;
  Addr, Local: TInetSockAddr;
  Len: TSockLen;
  I: Integer;
begin
  Result := '';
  for I := 0 to High(TARGETS) do
  begin
    S := fpSocket(AF_INET, SOCK_DGRAM, 0);
    if S < 0 then
      Break;
    try
      FillChar(Addr, SizeOf(Addr), 0);
      Addr.sin_family := AF_INET;
      Addr.sin_port := htons(53);
      Addr.sin_addr := StrToNetAddr(TARGETS[I]);
      if fpConnect(S, @Addr, SizeOf(Addr)) = 0 then
      begin
        Len := SizeOf(Local);
        FillChar(Local, SizeOf(Local), 0);
        if fpGetSockName(S, @Local, @Len) = 0 then
          Result := NetAddrToStr(Local.sin_addr);
      end;
    finally
      CloseSocket(S);
    end;
    if (Result <> '') and (Result <> '0.0.0.0') then
      Exit;
  end;
  Result := '127.0.0.1';
end;

{ True for en IPv4-adresse, som en mobiltelefon på samme net kan nå. }
function IsUsableIPv4(const AIP: String): Boolean;
var
  Parts: TStringArray;
  I, N: Integer;
begin
  Result := False;
  Parts := AIP.Split(['.']);
  if Length(Parts) <> 4 then
    Exit;
  for I := 0 to 3 do
  begin
    N := StrToIntDef(Parts[I], -1);
    if (N < 0) or (N > 255) then
      Exit;
  end;
  Result := (Parts[0] <> '127') and (Parts[0] <> '0') and
    not ((Parts[0] = '169') and (Parts[1] = '254'));
end;

procedure AddUniqueIP(var AList: TStringArray; const AIP: String);
var
  S: String;
begin
  if not IsUsableIPv4(AIP) then
    Exit;
  for S in AList do
    if S = AIP then
      Exit;
  SetLength(AList, Length(AList) + 1);
  AList[High(AList)] := AIP;
end;

function ListLocalIPv4Addresses: TStringArray;
var
  {$IFDEF WINDOWS}
  HostName: array[0..255] of AnsiChar;
  HE: PHostEnt;
  P: ^PChar;
  B: PByte;
  {$ELSE}
  Output: String;
  Tok: String;
  {$ENDIF}
begin
  Result := nil;
  { Adressen med standardruten først — den vælges også automatisk i parrings-QR'en. }
  AddUniqueIP(Result, DetectLocalIPAddress);
  {$IFDEF WINDOWS}
  { Alle adaptere via værtsnavnet (WSAStartup er allerede kaldt af sockets-unit'en). }
  FillChar(HostName, SizeOf(HostName), 0);
  if winsock2.gethostname(@HostName[0], SizeOf(HostName) - 1) = 0 then
  begin
    HE := winsock2.gethostbyname(@HostName[0]);
    if (HE <> nil) and (HE^.h_addrtype = AF_INET) and (HE^.h_addr_list <> nil) then
    begin
      P := HE^.h_addr_list;
      while P^ <> nil do
      begin
        B := PByte(P^);
        AddUniqueIP(Result, Format('%d.%d.%d.%d', [B[0], B[1], B[2], B[3]]));
        Inc(P);
      end;
    end;
  end;
  {$ELSE}
  { Linux: hostname -I; macOS/BSD: ifconfig. Kun standardværktøjer. }
  Output := '';
  if not RunCommand('/bin/sh', ['-c', 'hostname -I 2>/dev/null || ' +
    'ifconfig 2>/dev/null | awk ''/inet /{print $2}'''], Output, [poNoConsole]) then
    Output := '';
  for Tok in Output.Split([' ', #9, #10, #13], TStringSplitOptions.ExcludeEmpty) do
    AddUniqueIP(Result, Tok);
  {$ENDIF}
end;

function LoadScannerConfig(ADB: TDatabaseManager): TScannerServerConfig;
begin
  Result := Default(TScannerServerConfig);
  Result.TerminalID := ADB.GetSetting('terminal_id', DEFAULT_TERMINAL_ID);
  Result.HttpPort := ADB.GetSettingInt('scanner_http_port', 8080);
  Result.HttpsPort := ADB.GetSettingInt('scanner_https_port', 8443);
  Result.EnableHTTP := ADB.GetSetting('scanner_enable_http', '1') = '1';
  Result.EnableHTTPS := ADB.GetSetting('scanner_enable_https', '1') = '1';
  Result.PublicHost := ADB.GetSetting('scanner_public_host', '');
  Result.CertPassword := ADB.GetSetting('scanner_cert_password', '');
  if Result.CertPassword = '' then
  begin
    Result.CertPassword := SecureRandomHex(16);
    ADB.SetSetting('scanner_cert_password', Result.CertPassword);
  end;
  Result.CertFile := GetCertDir + 'scanner_https_' + Result.TerminalID + '.p12';
  Result.PairingTTLSeconds := 600;
  Result.MaxImageBytes := 10 * 1024 * 1024;
end;

function LoadOrCreateScannerCertificate(const ACfg: TScannerServerConfig; out APFX: TBytes;
  out AError: String): Boolean;
var
  FS: TFileStream;
begin
  APFX := nil;
  AError := '';
  if FileExists(ACfg.CertFile) then
  begin
    FS := TFileStream.Create(ACfg.CertFile, fmOpenRead or fmShareDenyWrite);
    try
      SetLength(APFX, FS.Size);
      if FS.Size > 0 then
        FS.ReadBuffer(APFX[0], FS.Size);
    finally
      FS.Free;
    end;
    Exit(Length(APFX) > 0);
  end;
  if not LoadOpenSSL3(AError) then
  begin
    AError := 'HTTPS kræver OpenSSL 3: ' + AError;
    Exit(False);
  end;
  APFX := OSSLCreateSelfSignedPKCS12(ACfg.CertPassword, APP_NAME,
    'POS-' + ACfg.TerminalID + ' ' + DetectLocalIPAddress, 825);
  Result := Length(APFX) > 0;
  if not Result then
  begin
    AError := 'Kunne ikke generere HTTPS-certifikat: ' + OpenSSLLastErrorText;
    Exit;
  end;
  ForceDirectories(ExtractFilePath(ACfg.CertFile));
  FS := TFileStream.Create(ACfg.CertFile, fmCreate);
  try
    FS.WriteBuffer(APFX[0], Length(APFX));
  finally
    FS.Free;
  end;
  ProtectFile(ACfg.CertFile);
end;

{ ------------------------------------------------------------------------------
  THttpListenerThread
  ------------------------------------------------------------------------------ }

constructor THttpListenerThread.Create(APort: Word; AHandler: THTTPServerRequestHandler;
  const APFX: TBytes; const APassword: String);
begin
  FHttp := TFPHttpServer.Create(nil);
  FHttp.Port := APort;
  FHttp.Threaded := True;
  FHttp.QueueSize := 16;
  FHttp.AcceptIdleTimeout := 200;   { accept-løkken tjekker stopflaget hvert 200 ms }
  FHttp.OnRequest := AHandler;
  if Length(APFX) > 0 then
  begin
    FHttp.UseSSL := True;
    FHttp.CertificateData.PFX.Value := APFX;
    FHttp.CertificateData.KeyPassword := APassword;
  end;
  FreeOnTerminate := False;
  inherited Create(False);
end;

destructor THttpListenerThread.Destroy;
begin
  FHttp.Free;
  inherited Destroy;
end;

procedure THttpListenerThread.Execute;
begin
  try
    FHttp.Active := True;   { blokerer indtil StopListening }
  except
    on E: Exception do
      FError := E.Message;
  end;
end;

function THttpListenerThread.Listening: Boolean;
begin
  Result := not Finished and FHttp.Active;
end;

procedure THttpListenerThread.StopListening;
begin
  if not Finished and FHttp.Active then
    FHttp.Active := False;
  WaitFor;
end;

{ ------------------------------------------------------------------------------
  TQueueNotifyThread
  ------------------------------------------------------------------------------ }

constructor TQueueNotifyThread.Create(AMethod: TThreadMethod);
begin
  FMethod := AMethod;
  FEvent := TEvent.Create(nil, False, False, '');   { auto-reset }
  FreeOnTerminate := False;
  inherited Create(False);
end;

destructor TQueueNotifyThread.Destroy;
begin
  Shutdown;
  inherited Destroy;
  FEvent.Free;
end;

procedure TQueueNotifyThread.Execute;
begin
  while not Terminated do
    if (FEvent.WaitFor(250) = wrSignaled) and not Terminated then
      Queue(FMethod);   { ikke-blokerende; hovedtråden tømmer køen }
end;

procedure TQueueNotifyThread.Signal;
begin
  FEvent.SetEvent;
end;

procedure TQueueNotifyThread.Shutdown;
begin
  if not Finished then
  begin
    Terminate;
    FEvent.SetEvent;
    WaitFor;
  end;
end;

function StartHttpListener(APort: Word; AHandler: THTTPServerRequestHandler; const APFX: TBytes;
  const APassword: String; out AError: String): THttpListenerThread;
var
  Start: QWord;
begin
  AError := '';
  Result := THttpListenerThread.Create(APort, AHandler, APFX, APassword);
  Start := GetTickCount64;
  { Vent til lytteren er bundet (eller fejlede, fx fordi porten er optaget) }
  while not Result.Finished and not (Result.Listening and (GetTickCount64 - Start > 300)) and
        (GetTickCount64 - Start < 3000) do
    Sleep(20);
  if not Result.Listening then
  begin
    AError := Format('Port %d kunne ikke åbnes: %s', [APort, Result.Error]);
    Result.StopListening;
    FreeAndNil(Result);
  end;
end;

end.

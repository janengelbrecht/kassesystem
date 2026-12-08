{ ==============================================================================
  uOpenSSL3.pas — Krydsplatform runtime-loader til OpenSSL 3 (libcrypto)
  SRS-POS-LZR-2026-V1.3 · [LEG-CHN-001] · under-unit til uCryptoOCES ([ARK-MOD-001])

  FPC 3.2.2's openssl-unit kender kun OpenSSL 1.x-filnavne og mangler de
  EVP-/PKCS#12-funktioner, som OCES3-signeringen kræver. Denne unit:
  1. Søger libcrypto 3 i de platformspecifikke stier fra kravspecifikationen
     (Windows: programmappe + .\libs\; macOS: Contents/Frameworks/,
     /opt/homebrew/opt/openssl@3/lib/, /usr/local/opt/openssl@3/lib/;
     Linux: libcrypto.so.3), så macOS aldrig falder tilbage på LibreSSL.
  2. Verificerer at versionen er >= 3.0.0 (OpenSSL_version_num).
  3. Binder de nødvendige EVP/X509/PKCS12/BIGNUM-funktioner dynamisk (dynlibs).
  4. Peger FPC's egen openssl-unit på samme bibliotek, så fphttpserver/
     opensslsockets (HTTPS-mobilscanner, Fase 3) bruger OpenSSL 3.
  5. Leverer højniveau-hjælpere: PKCS#12-parsing, selvsigneret RSA-2048-
     testcertifikat, certifikatfelter samt EVP_DigestSign/Verify (SHA-256).
  ============================================================================== }
unit uOpenSSL3;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, ctypes, dynlibs, openssl;

type
  { Uigennemsigtige OpenSSL-håndtag. }
  PEVP_PKEY = Pointer;
  PEVP_PKEY_CTX = Pointer;
  PEVP_MD = Pointer;
  PEVP_MD_CTX = Pointer;
  PX509 = Pointer;
  PX509_NAME = Pointer;
  PASN1_INTEGER = Pointer;
  PASN1_TIME = Pointer;
  PBIGNUM = Pointer;
  PBIO = Pointer;
  PPKCS12 = Pointer;
  PSizeT = ^PtrUInt;

const
  OPENSSL3_MIN_VERSION = $30000000;
  EVP_PKEY_RSA_ID = 6;
  MBSTRING_UTF8_ID = $1000;   { X.509-navnefelter som UTF-8 (æøå i foreningsnavn) }

var
  { ---------- Version og fejl ---------- }
  OpenSSL_version: function(AType: Integer): PChar; cdecl = nil;
  OpenSSL_version_num: function: culong; cdecl = nil;
  ERR_get_error: function: culong; cdecl = nil;
  ERR_error_string_n: procedure(AErr: culong; ABuf: PChar; ALen: PtrUInt); cdecl = nil;
  CRYPTO_free: procedure(APtr: Pointer; AFile: PChar; ALine: Integer); cdecl = nil;

  { ---------- BIO og PKCS#12 ---------- }
  BIO_new_mem_buf: function(ABuf: Pointer; ALen: Integer): PBIO; cdecl = nil;
  BIO_free: function(ABio: PBIO): Integer; cdecl = nil;
  d2i_PKCS12_bio: function(ABio: PBIO; AP12: Pointer): PPKCS12; cdecl = nil;
  PKCS12_parse: function(AP12: PPKCS12; APass: PChar; out APKey: PEVP_PKEY;
    out ACert: PX509; ACA: Pointer): Integer; cdecl = nil;
  PKCS12_create: function(APass, AName: PChar; APKey: PEVP_PKEY; ACert: PX509; ACA: Pointer;
    ANidKey, ANidCert, AIter, AMacIter, AKeyType: Integer): PPKCS12; cdecl = nil;
  i2d_PKCS12: function(AP12: PPKCS12; AOut: PPByte): Integer; cdecl = nil;
  PKCS12_free: procedure(AP12: PPKCS12); cdecl = nil;

  { ---------- Nøgler og signering ---------- }
  EVP_sha256: function: PEVP_MD; cdecl = nil;
  EVP_MD_CTX_new: function: PEVP_MD_CTX; cdecl = nil;
  EVP_MD_CTX_free: procedure(ACtx: PEVP_MD_CTX); cdecl = nil;
  EVP_DigestSignInit: function(ACtx: PEVP_MD_CTX; APCtx: Pointer; AMD: PEVP_MD; AEngine: Pointer;
    APKey: PEVP_PKEY): Integer; cdecl = nil;
  EVP_DigestSign: function(ACtx: PEVP_MD_CTX; ASig: PByte; ASigLen: PSizeT; ATbs: PByte;
    ATbsLen: PtrUInt): Integer; cdecl = nil;
  EVP_DigestVerifyInit: function(ACtx: PEVP_MD_CTX; APCtx: Pointer; AMD: PEVP_MD; AEngine: Pointer;
    APKey: PEVP_PKEY): Integer; cdecl = nil;
  EVP_DigestVerify: function(ACtx: PEVP_MD_CTX; ASig: PByte; ASigLen: PtrUInt; ATbs: PByte;
    ATbsLen: PtrUInt): Integer; cdecl = nil;
  EVP_PKEY_free: procedure(APKey: PEVP_PKEY); cdecl = nil;
  EVP_PKEY_CTX_new_id: function(AId: Integer; AEngine: Pointer): PEVP_PKEY_CTX; cdecl = nil;
  EVP_PKEY_CTX_free: procedure(ACtx: PEVP_PKEY_CTX); cdecl = nil;
  EVP_PKEY_keygen_init: function(ACtx: PEVP_PKEY_CTX): Integer; cdecl = nil;
  EVP_PKEY_CTX_set_rsa_keygen_bits: function(ACtx: PEVP_PKEY_CTX; ABits: Integer): Integer; cdecl = nil;
  EVP_PKEY_keygen: function(ACtx: PEVP_PKEY_CTX; out APKey: PEVP_PKEY): Integer; cdecl = nil;

  { ---------- X.509 ---------- }
  X509_new: function: PX509; cdecl = nil;
  X509_free: procedure(ACert: PX509); cdecl = nil;
  X509_set_version: function(ACert: PX509; AVersion: clong): Integer; cdecl = nil;
  X509_get_serialNumber: function(ACert: PX509): PASN1_INTEGER; cdecl = nil;
  ASN1_INTEGER_set: function(AInt: PASN1_INTEGER; AValue: clong): Integer; cdecl = nil;
  X509_gmtime_adj: function(ATime: PASN1_TIME; AAdj: clong): PASN1_TIME; cdecl = nil;
  X509_getm_notBefore: function(ACert: PX509): PASN1_TIME; cdecl = nil;
  X509_getm_notAfter: function(ACert: PX509): PASN1_TIME; cdecl = nil;
  X509_set_pubkey: function(ACert: PX509; APKey: PEVP_PKEY): Integer; cdecl = nil;
  X509_get_pubkey: function(ACert: PX509): PEVP_PKEY; cdecl = nil;
  X509_get_subject_name: function(ACert: PX509): PX509_NAME; cdecl = nil;
  X509_get_issuer_name: function(ACert: PX509): PX509_NAME; cdecl = nil;
  X509_set_issuer_name: function(ACert: PX509; AName: PX509_NAME): Integer; cdecl = nil;
  X509_NAME_add_entry_by_txt: function(AName: PX509_NAME; AField: PChar; AType: Integer;
    ABytes: PChar; ALen, ALoc, ASet: Integer): Integer; cdecl = nil;
  X509_NAME_oneline: function(AName: PX509_NAME; ABuf: PChar; ASize: Integer): PChar; cdecl = nil;
  X509_sign: function(ACert: PX509; APKey: PEVP_PKEY; AMD: PEVP_MD): Integer; cdecl = nil;
  ASN1_TIME_diff: function(out ADays, ASecs: Integer; AFrom, ATo: PASN1_TIME): Integer; cdecl = nil;
  ASN1_INTEGER_to_BN: function(AInt: PASN1_INTEGER; ABN: PBIGNUM): PBIGNUM; cdecl = nil;
  BN_bn2hex: function(ABN: PBIGNUM): PChar; cdecl = nil;
  BN_free: procedure(ABN: PBIGNUM); cdecl = nil;

{ Indlæser OpenSSL 3. Returnerer True ved succes; ved fejl beskrives årsagen i
  AError (vises som advarsel i Fane 8 og Teknikermenuen). Idempotent. }
function LoadOpenSSL3(out AError: String): Boolean;
procedure UnloadOpenSSL3;
function OpenSSL3Loaded: Boolean;
function OpenSSL3LibraryPath: String;
function OpenSSL3VersionText: String;
{ Kandidatstier i søgerækkefølge for den aktuelle platform. }
function OpenSSL3CandidatePaths: TStringArray;
{ Seneste OpenSSL-fejl som tekst (tømmer fejlkøen). }
function OpenSSLLastErrorText: String;

{ ---------- Højniveau-hjælpere til OCES3/PKCS#12 (bruges af uCryptoOCES) ---------- }
{ Parser en DER-kodet PKCS#12; kalderen ejer og frigiver AKey/ACert. }
function OSSLParsePKCS12(const AData: TBytes; const APassword: String;
  out AKey: PEVP_PKEY; out ACert: PX509): Boolean;
{ Genererer RSA-2048-nøgle + selvsigneret X.509 v3 (SHA-256) og returnerer
  DER-kodet PKCS#12 (tom ved fejl). }
function OSSLCreateSelfSignedPKCS12(const APassword, AOrganization, ACommonName: String;
  AValidDays: Integer): TBytes;
function OSSLCertSerialHex(ACert: PX509): String;
function OSSLCertSubject(ACert: PX509): String;
function OSSLCertIssuer(ACert: PX509): String;
function OSSLCertDaysUntilExpiry(ACert: PX509): Integer;
{ SHA256withRSA/ECDSA via EVP_DigestSign; tom ved fejl. }
function OSSLSignSHA256(AKey: PEVP_PKEY; const AData: String): TBytes;
function OSSLVerifySHA256(ACert: PX509; const AData, ASignature: String): Boolean;

implementation

uses
  uHashUtils;

var
  GCryptoHandle: TLibHandle = NilHandle;
  GLoadedPath: String = '';

function ExeDir: String;
begin
  Result := IncludeTrailingPathDelimiter(ExtractFilePath(ExpandFileName(ParamStr(0))));
end;

function OpenSSL3CandidatePaths: TStringArray;
begin
  Result := nil;
  {$IFDEF WINDOWS}
    {$IFDEF CPU64}
    Result := [ExeDir + 'libcrypto-3-x64.dll', ExeDir + 'libs' + PathDelim + 'libcrypto-3-x64.dll',
      'libcrypto-3-x64.dll'];
    {$ELSE}
    Result := [ExeDir + 'libcrypto-3.dll', ExeDir + 'libs' + PathDelim + 'libcrypto-3.dll',
      'libcrypto-3.dll'];
    {$ENDIF}
  {$ENDIF}
  {$IFDEF DARWIN}
  Result := [ExeDir + '..' + PathDelim + 'Frameworks' + PathDelim + 'libcrypto.3.dylib',
    '/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib',
    '/usr/local/opt/openssl@3/lib/libcrypto.3.dylib',
    ExeDir + 'libs' + PathDelim + 'libcrypto.3.dylib'];
  {$ENDIF}
  {$IFDEF LINUX}
  Result := [ExeDir + 'libs' + PathDelim + 'libcrypto.so.3', 'libcrypto.so.3',
    '/usr/lib/x86_64-linux-gnu/libcrypto.so.3', '/usr/lib64/libcrypto.so.3'];
  {$ENDIF}
end;

{ Peger FPC's openssl-unit (bruges af opensslsockets/fphttpserver) på det
  fundne OpenSSL 3-bibliotek, så HTTPS ikke forsøger 1.x-filnavne. }
procedure ConfigureFPCOpenSSLUnit(const ACryptoPath: String);
var
  Dir: String;
begin
  Dir := ExtractFilePath(ACryptoPath);
  {$IFDEF WINDOWS}
  openssl.DLLUtilName := ACryptoPath;
  {$IFDEF CPU64}
  openssl.DLLSSLName := Dir + 'libssl-3-x64.dll';
  {$ELSE}
  openssl.DLLSSLName := Dir + 'libssl-3.dll';
  {$ENDIF}
  {$ELSE}
  { LoadLibHack sammensætter <navn>.so<version> (Linux) / <navn><version>.dylib
    (macOS); version '.3' sættes først i søgelisten. }
  openssl.DLLVersions[1] := '.3';
  openssl.DLLVersions[2] := '.3';
  openssl.DLLUtilName := Dir + 'libcrypto';
  openssl.DLLSSLName := Dir + 'libssl';
  {$ENDIF}
end;

function BindSymbols(out AMissing: String): Boolean;

  procedure Bind(var AProc; const AName: String);
  begin
    Pointer(AProc) := GetProcedureAddress(GCryptoHandle, AName);
    if Pointer(AProc) = nil then
    begin
      if AMissing <> '' then
        AMissing := AMissing + ', ';
      AMissing := AMissing + AName;
    end;
  end;

begin
  AMissing := '';
  Bind(OpenSSL_version, 'OpenSSL_version');
  Bind(OpenSSL_version_num, 'OpenSSL_version_num');
  Bind(ERR_get_error, 'ERR_get_error');
  Bind(ERR_error_string_n, 'ERR_error_string_n');
  Bind(CRYPTO_free, 'CRYPTO_free');
  Bind(BIO_new_mem_buf, 'BIO_new_mem_buf');
  Bind(BIO_free, 'BIO_free');
  Bind(d2i_PKCS12_bio, 'd2i_PKCS12_bio');
  Bind(PKCS12_parse, 'PKCS12_parse');
  Bind(PKCS12_create, 'PKCS12_create');
  Bind(i2d_PKCS12, 'i2d_PKCS12');
  Bind(PKCS12_free, 'PKCS12_free');
  Bind(EVP_sha256, 'EVP_sha256');
  Bind(EVP_MD_CTX_new, 'EVP_MD_CTX_new');
  Bind(EVP_MD_CTX_free, 'EVP_MD_CTX_free');
  Bind(EVP_DigestSignInit, 'EVP_DigestSignInit');
  Bind(EVP_DigestSign, 'EVP_DigestSign');
  Bind(EVP_DigestVerifyInit, 'EVP_DigestVerifyInit');
  Bind(EVP_DigestVerify, 'EVP_DigestVerify');
  Bind(EVP_PKEY_free, 'EVP_PKEY_free');
  Bind(EVP_PKEY_CTX_new_id, 'EVP_PKEY_CTX_new_id');
  Bind(EVP_PKEY_CTX_free, 'EVP_PKEY_CTX_free');
  Bind(EVP_PKEY_keygen_init, 'EVP_PKEY_keygen_init');
  Bind(EVP_PKEY_CTX_set_rsa_keygen_bits, 'EVP_PKEY_CTX_set_rsa_keygen_bits');
  Bind(EVP_PKEY_keygen, 'EVP_PKEY_keygen');
  Bind(X509_new, 'X509_new');
  Bind(X509_free, 'X509_free');
  Bind(X509_set_version, 'X509_set_version');
  Bind(X509_get_serialNumber, 'X509_get_serialNumber');
  Bind(ASN1_INTEGER_set, 'ASN1_INTEGER_set');
  Bind(X509_gmtime_adj, 'X509_gmtime_adj');
  Bind(X509_getm_notBefore, 'X509_getm_notBefore');
  Bind(X509_getm_notAfter, 'X509_getm_notAfter');
  Bind(X509_set_pubkey, 'X509_set_pubkey');
  Bind(X509_get_pubkey, 'X509_get_pubkey');
  Bind(X509_get_subject_name, 'X509_get_subject_name');
  Bind(X509_get_issuer_name, 'X509_get_issuer_name');
  Bind(X509_set_issuer_name, 'X509_set_issuer_name');
  Bind(X509_NAME_add_entry_by_txt, 'X509_NAME_add_entry_by_txt');
  Bind(X509_NAME_oneline, 'X509_NAME_oneline');
  Bind(X509_sign, 'X509_sign');
  Bind(ASN1_TIME_diff, 'ASN1_TIME_diff');
  Bind(ASN1_INTEGER_to_BN, 'ASN1_INTEGER_to_BN');
  Bind(BN_bn2hex, 'BN_bn2hex');
  Bind(BN_free, 'BN_free');
  Result := AMissing = '';
end;

function LoadOpenSSL3(out AError: String): Boolean;
var
  Candidates: TStringArray;
  Path, Missing: String;
  Version: culong;
begin
  AError := '';
  if GCryptoHandle <> NilHandle then
    Exit(True);
  Result := False;
  Candidates := OpenSSL3CandidatePaths;
  for Path in Candidates do
  begin
    { Absolutte stier prøves kun, hvis filen findes; bare navne overlades til
      OS'ets egen søgning (PATH / ld.so). }
    if (ExtractFilePath(Path) <> '') and not FileExists(Path) then
      Continue;
    GCryptoHandle := LoadLibrary(Path);
    if GCryptoHandle <> NilHandle then
    begin
      GLoadedPath := Path;
      Break;
    end;
  end;
  if GCryptoHandle = NilHandle then
  begin
    AError := 'OpenSSL 3 (libcrypto) blev ikke fundet. Søgt i: ' + String.Join('; ', Candidates);
    Exit;
  end;
  if not BindSymbols(Missing) then
  begin
    AError := 'Biblioteket ' + GLoadedPath + ' mangler OpenSSL 3-funktioner: ' + Missing;
    UnloadOpenSSL3;
    Exit;
  end;
  Version := OpenSSL_version_num();
  if Version < OPENSSL3_MIN_VERSION then
  begin
    AError := Format('Biblioteket %s er version %s — OpenSSL 3.0 eller nyere kræves ' +
      '(LibreSSL/1.x afvises).', [GLoadedPath, String(OpenSSL_version(0))]);
    UnloadOpenSSL3;
    Exit;
  end;
  ConfigureFPCOpenSSLUnit(GLoadedPath);
  Result := True;
end;

procedure UnloadOpenSSL3;
begin
  if GCryptoHandle <> NilHandle then
    FreeLibrary(GCryptoHandle);
  GCryptoHandle := NilHandle;
  GLoadedPath := '';
  OpenSSL_version_num := nil;
end;

function OpenSSL3Loaded: Boolean;
begin
  Result := GCryptoHandle <> NilHandle;
end;

function OpenSSL3LibraryPath: String;
begin
  Result := GLoadedPath;
end;

function OpenSSL3VersionText: String;
begin
  if OpenSSL3Loaded then
    Result := String(OpenSSL_version(0))
  else
    Result := '(ikke indlæst)';
end;

function OpenSSLLastErrorText: String;
var
  Err: culong;
  Buf: array[0..255] of Char;
begin
  Result := '';
  if not OpenSSL3Loaded then
    Exit('OpenSSL 3 er ikke indlæst');
  repeat
    Err := ERR_get_error();
    if Err <> 0 then
    begin
      FillChar(Buf, SizeOf(Buf), 0);
      ERR_error_string_n(Err, @Buf[0], SizeOf(Buf));
      if Result <> '' then
        Result := Result + ' | ';
      Result := Result + String(PChar(@Buf[0]));
    end;
  until Err = 0;
  if Result = '' then
    Result := 'ukendt OpenSSL-fejl';
end;


{ ------------------------------------------------------------------------------
  Højniveau-hjælpere: PKCS#12, selvsigneret testcertifikat, certifikatfelter,
  signering og verifikation. Alle forudsætter OpenSSL3Loaded = True.
  ------------------------------------------------------------------------------ }

function OSSLParsePKCS12(const AData: TBytes; const APassword: String;
  out AKey: PEVP_PKEY; out ACert: PX509): Boolean;
var
  Bio: PBIO;
  P12: PPKCS12;
begin
  Result := False;
  AKey := nil;
  ACert := nil;
  if not OpenSSL3Loaded or (Length(AData) = 0) then
    Exit;
  Bio := BIO_new_mem_buf(@AData[0], Length(AData));
  if Bio = nil then
    Exit;
  try
    P12 := d2i_PKCS12_bio(Bio, nil);
    if P12 = nil then
      Exit;
    try
      Result := (PKCS12_parse(P12, PChar(APassword), AKey, ACert, nil) = 1) and
        (AKey <> nil) and (ACert <> nil);
      if not Result then
      begin
        if AKey <> nil then EVP_PKEY_free(AKey);
        if ACert <> nil then X509_free(ACert);
        AKey := nil;
        ACert := nil;
      end;
    finally
      PKCS12_free(P12);
    end;
  finally
    BIO_free(Bio);
  end;
end;

function OSSLCreateSelfSignedPKCS12(const APassword, AOrganization, ACommonName: String;
  AValidDays: Integer): TBytes;
var
  Ctx: PEVP_PKEY_CTX;
  Key: PEVP_PKEY;
  Cert: PX509;
  Name: PX509_NAME;
  P12: PPKCS12;
  Len: Integer;
  P: PByte;
  Rnd: TBytes;
begin
  Result := nil;
  if not OpenSSL3Loaded then
    Exit;
  Key := nil;
  Cert := nil;
  P12 := nil;
  Ctx := EVP_PKEY_CTX_new_id(EVP_PKEY_RSA_ID, nil);
  try
    if (Ctx = nil) or (EVP_PKEY_keygen_init(Ctx) <= 0) or
       (EVP_PKEY_CTX_set_rsa_keygen_bits(Ctx, 2048) <= 0) or (EVP_PKEY_keygen(Ctx, Key) <= 0) then
      Exit;
    Cert := X509_new();
    X509_set_version(Cert, 2);                                  { X.509 v3 }
    Rnd := SecureRandomBytes(4);                                { tilfældig 30-bit serie }
    ASN1_INTEGER_set(X509_get_serialNumber(Cert), clong(1 + ((Rnd[0] and $3F) shl 24) +
      (Rnd[1] shl 16) + (Rnd[2] shl 8) + Rnd[3]));
    X509_gmtime_adj(X509_getm_notBefore(Cert), 0);
    X509_gmtime_adj(X509_getm_notAfter(Cert), clong(AValidDays) * 86400);
    X509_set_pubkey(Cert, Key);
    Name := X509_get_subject_name(Cert);
    X509_NAME_add_entry_by_txt(Name, 'C', MBSTRING_UTF8_ID, 'DK', -1, -1, 0);
    X509_NAME_add_entry_by_txt(Name, 'O', MBSTRING_UTF8_ID, PChar(AOrganization), -1, -1, 0);
    X509_NAME_add_entry_by_txt(Name, 'CN', MBSTRING_UTF8_ID, PChar(ACommonName), -1, -1, 0);
    X509_set_issuer_name(Cert, Name);                           { selvsigneret }
    if X509_sign(Cert, Key, EVP_sha256()) <= 0 then
      Exit;
    P12 := PKCS12_create(PChar(APassword), PChar(ACommonName), Key, Cert, nil, 0, 0, 0, 0, 0);
    if P12 = nil then
      Exit;
    Len := i2d_PKCS12(P12, nil);
    if Len <= 0 then
      Exit;
    SetLength(Result, Len);
    P := @Result[0];
    i2d_PKCS12(P12, @P);
  finally
    if P12 <> nil then PKCS12_free(P12);
    if Cert <> nil then X509_free(Cert);
    if Key <> nil then EVP_PKEY_free(Key);
    if Ctx <> nil then EVP_PKEY_CTX_free(Ctx);
  end;
end;

function OSSLCertSerialHex(ACert: PX509): String;
var
  BN: PBIGNUM;
  Hex: PChar;
begin
  Result := '';
  BN := ASN1_INTEGER_to_BN(X509_get_serialNumber(ACert), nil);
  if BN = nil then
    Exit;
  Hex := BN_bn2hex(BN);
  if Hex <> nil then
  begin
    Result := String(Hex);
    CRYPTO_free(Hex, nil, 0);
  end;
  BN_free(BN);
end;

function NameToText(AName: PX509_NAME): String;
var
  Buf: array[0..511] of Char;
begin
  FillChar(Buf, SizeOf(Buf), 0);
  Result := String(X509_NAME_oneline(AName, @Buf[0], SizeOf(Buf)));
end;

function OSSLCertSubject(ACert: PX509): String;
begin
  Result := NameToText(X509_get_subject_name(ACert));
end;

function OSSLCertIssuer(ACert: PX509): String;
begin
  Result := NameToText(X509_get_issuer_name(ACert));
end;

function OSSLCertDaysUntilExpiry(ACert: PX509): Integer;
var
  Days, Secs: Integer;
begin
  if ASN1_TIME_diff(Days, Secs, nil, X509_getm_notAfter(ACert)) = 1 then
    Result := Days
  else
    Result := -1;
end;

function OSSLSignSHA256(AKey: PEVP_PKEY; const AData: String): TBytes;
var
  Ctx: PEVP_MD_CTX;
  SigLen: PtrUInt;
begin
  Result := nil;
  if (AKey = nil) or not OpenSSL3Loaded or (AData = '') then
    Exit;
  Ctx := EVP_MD_CTX_new();
  try
    SigLen := 0;
    if (EVP_DigestSignInit(Ctx, nil, EVP_sha256(), nil, AKey) <> 1) or
       (EVP_DigestSign(Ctx, nil, @SigLen, PByte(PChar(AData)), Length(AData)) <> 1) then
      Exit;
    SetLength(Result, SigLen);
    if EVP_DigestSign(Ctx, @Result[0], @SigLen, PByte(PChar(AData)), Length(AData)) <> 1 then
      Result := nil
    else
      SetLength(Result, SigLen);
  finally
    EVP_MD_CTX_free(Ctx);
  end;
end;

function OSSLVerifySHA256(ACert: PX509; const AData, ASignature: String): Boolean;
var
  Ctx: PEVP_MD_CTX;
  PubKey: PEVP_PKEY;
begin
  Result := False;
  if (ACert = nil) or not OpenSSL3Loaded or (ASignature = '') then
    Exit;
  PubKey := X509_get_pubkey(ACert);
  if PubKey = nil then
    Exit;
  Ctx := EVP_MD_CTX_new();
  try
    Result := (EVP_DigestVerifyInit(Ctx, nil, EVP_sha256(), nil, PubKey) = 1) and
      (EVP_DigestVerify(Ctx, PByte(PChar(ASignature)), Length(ASignature), PByte(PChar(AData)),
       Length(AData)) = 1);
  finally
    EVP_MD_CTX_free(Ctx);
    EVP_PKEY_free(PubKey);
  end;
end;

finalization
  UnloadOpenSSL3;

end.

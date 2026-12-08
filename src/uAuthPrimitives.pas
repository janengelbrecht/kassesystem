{ ==============================================================================
  uAuthPrimitives.pas — RBAC-tabeller, TOTP (RFC 6238), Base32, QR-badge-format,
  adgangskode-/PIN-regler og platformtilpasset filbeskyttelse
  SRS-POS-LZR-2026-V1.3 · [SEC-AUT-001] [SEC-ROL-001] [SEC-QRB-001] [ARK-SYS-003]

  Under-unit til uSecurityAuth ([ARK-MOD-001]). Indeholder de tilstandsløse
  byggesten, som både brugerstyringen (TSecurityAuth), GUI'en (Fase 5) og
  selvtesten kalder direkte:
  - TPermission/RolePermissions/RoleCanAccessScreen: rollernes faneadgang.
  - HMAC-SHA1 (FPC sha1-unit), Base32 (RFC 4648) og TOTP (RFC 6238, 6 cifre,
    30 sek.) med tidstrin-retur, så kalderen kan afvise genbrug (replay).
  - POSAUTH:<user_id>:<64 hex>-format til medarbejder-QR-badges.
  - ProtectFile: chmod 0600 på POSIX, icacls (kun aktuel bruger) på Windows.
  ============================================================================== }
unit uAuthPrimitives;

{$mode objfpc}{$H+}
{$Q-}{$R-}  { HMAC/TOTP-bitoperationer uden overløbskontrol }

interface

uses
  Classes, SysUtils, DateUtils, sha1, Process,
  {$IFDEF UNIX} BaseUnix, {$ENDIF}
  uTypes, uHashUtils;

type
  ESecurityError = class(Exception);

  { Fintmaskede rettigheder, som GUI og forretningslag spørger på. }
  TPermission = (permSell, permKitchen, permRefund, permXReport, permZReport,
    permCashInOut, permRegisterExpense, permManageCatalog, permManageStock,
    permAccountingExport, permSAFTExport, permEditReceipt, permSettings,
    permManageUsers, permManageCertificates, permEmergencyMobilePay, permTechnicianMenu);
  TPermissions = set of TPermission;

  TLoginMethod = (lmPassword, lmPIN, lmQRBadge);
  TLoginResult = (lrSuccess, lrUnknownUser, lrWrongSecret, lrTOTPRequired,
    lrWrongTOTP, lrInactive, lrLockedOut, lrInvalidQR);

const
  MAX_LOGIN_FAILURES = 5;
  LOCKOUT_SECONDS = 60;
  TOTP_DIGITS = 6;
  TOTP_STEP_SECONDS = 30;
  QR_BADGE_PREFIX = 'POSAUTH:';
  LOGIN_RESULT_TEXT: array[TLoginResult] of String = ('Logget ind',
    'Ukendt bruger', 'Forkert adgangskode eller PIN', 'Engangskode (2FA) påkrævet',
    'Forkert engangskode (2FA)', 'Brugeren er deaktiveret',
    'For mange fejlforsøg — prøv igen om 60 sekunder', 'Ugyldigt eller tilbagekaldt QR-badge');

{ ---------- RBAC-tabeller ---------- }
function RolePermissions(ARole: TUserRole): TPermissions;
function RoleCanAccessScreen(ARole: TUserRole; AContext: TScreenContext): Boolean;

{ ---------- RFC 6238 / RFC 4648 ---------- }
function HMACSHA1Bytes(const AKey, AData: TBytes): TBytes;
function Base32Encode(const AData: TBytes): String;
function Base32Decode(const AText: String): TBytes;
function ComputeTOTP(const ASecret: TBytes; AUnixTime: Int64; ADigits: Integer = TOTP_DIGITS;
  AStep: Integer = TOTP_STEP_SECONDS): String;
function MatchTOTPStep(const ASecretBase32, ACode: String; AUnixTime: Int64; out AStep: Int64;
  AWindow: Integer = 1): Boolean;
function CurrentUnixTimeUTC: Int64;

{ ---------- QR-badge-format ---------- }
function BuildQRBadgePayload(AUserID: Int64; const ATokenHex: String): String;
function ParseQRBadgePayload(const APayload: String; out AUserID: Int64; out ATokenHex: String): Boolean;

{ ---------- Filbeskyttelse (chmod 0600 / Windows ACL) ---------- }
function ProtectFile(const AFileName: String): Boolean;

{ ---------- Regler for hemmeligheder (rejser ESecurityError) ---------- }
procedure ValidatePassword(const APassword: String);
procedure ValidatePIN(const APIN: String);

implementation

const
  BASE32_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

{ ------------------------------------------------------------------------------
  RBAC
  ------------------------------------------------------------------------------ }

function RolePermissions(ARole: TUserRole): TPermissions;
begin
  Result := [permSell, permKitchen];
  if ARole in [rvManager, rvAdmin, rvTechnician] then
    Result := Result + [permRefund, permXReport, permZReport, permCashInOut,
      permRegisterExpense, permManageCatalog, permManageStock];
  if ARole in [rvAdmin, rvTechnician] then
    Result := Result + [permAccountingExport, permSAFTExport, permEditReceipt, permSettings,
      permManageUsers, permManageCertificates, permEmergencyMobilePay];
  if ARole = rvTechnician then
    Include(Result, permTechnicianMenu);
end;

function RoleCanAccessScreen(ARole: TUserRole; AContext: TScreenContext): Boolean;
begin
  case ARole of
    rvVolunteer: Result := AContext in [scPOS, scKitchen];
    rvManager: Result := AContext in [scPOS, scKitchen, scCatalog, scInventory, scReconciliation];
    rvAdmin: Result := AContext <> scTechnician;
  else
    Result := True;  { rvTechnician: alle 8 faner + Teknikermenu }
  end;
end;

{ ------------------------------------------------------------------------------
  HMAC-SHA1, Base32 og TOTP
  ------------------------------------------------------------------------------ }

function SHA1OfBytes(const AData: TBytes): TBytes;
var
  Ctx: TSHA1Context;
  D: TSHA1Digest;
begin
  SHA1Init(Ctx);
  if Length(AData) > 0 then
    SHA1Update(Ctx, AData[0], Length(AData));
  SHA1Final(Ctx, D);
  Result := nil;
  SetLength(Result, SizeOf(D));
  Move(D[0], Result[0], SizeOf(D));
end;

function HMACSHA1Bytes(const AKey, AData: TBytes): TBytes;
var
  K, Inner, Outer: TBytes;
  I: Integer;
begin
  K := AKey;
  if Length(K) > 64 then
    K := SHA1OfBytes(K);
  SetLength(K, 64);  { nul-udfyldes til blokstørrelsen }
  Inner := nil;
  Outer := nil;
  SetLength(Inner, 64 + Length(AData));
  SetLength(Outer, 64 + 20);
  for I := 0 to 63 do
  begin
    Inner[I] := K[I] xor $36;
    Outer[I] := K[I] xor $5C;
  end;
  if Length(AData) > 0 then
    Move(AData[0], Inner[64], Length(AData));
  Move(SHA1OfBytes(Inner)[0], Outer[64], 20);
  Result := SHA1OfBytes(Outer);
end;

function Base32Encode(const AData: TBytes): String;
var
  Buffer, Bits, I: Integer;
begin
  Result := '';
  Buffer := 0;
  Bits := 0;
  for I := 0 to High(AData) do
  begin
    Buffer := (Buffer shl 8) or AData[I];
    Inc(Bits, 8);
    while Bits >= 5 do
    begin
      Result := Result + BASE32_ALPHABET[((Buffer shr (Bits - 5)) and 31) + 1];
      Dec(Bits, 5);
    end;
  end;
  if Bits > 0 then
    Result := Result + BASE32_ALPHABET[((Buffer shl (5 - Bits)) and 31) + 1];
end;

function Base32Decode(const AText: String): TBytes;
var
  Buffer, Bits, I, V: Integer;
  C: Char;
begin
  Result := nil;
  Buffer := 0;
  Bits := 0;
  for I := 1 to Length(AText) do
  begin
    C := UpCase(AText[I]);
    if C in [' ', '-', '='] then
      Continue;
    V := Pos(C, BASE32_ALPHABET) - 1;
    if V < 0 then
      raise ESecurityError.CreateFmt('Ugyldigt Base32-tegn "%s" i TOTP-hemmelighed.', [C]);
    Buffer := ((Buffer shl 5) or V) and $FFFF;
    Inc(Bits, 5);
    if Bits >= 8 then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Byte(Buffer shr (Bits - 8));
      Dec(Bits, 8);
    end;
  end;
end;

function ComputeTOTP(const ASecret: TBytes; AUnixTime: Int64; ADigits, AStep: Integer): String;
var
  Counter: QWord;
  Msg, H: TBytes;
  I, Off: Integer;
  Bin, Modulus: LongWord;
begin
  Counter := QWord(AUnixTime div AStep);
  Msg := nil;
  SetLength(Msg, 8);
  for I := 7 downto 0 do
  begin
    Msg[I] := Byte(Counter and $FF);  { 8 bytes big-endian tæller }
    Counter := Counter shr 8;
  end;
  H := HMACSHA1Bytes(ASecret, Msg);
  Off := H[19] and $0F;               { dynamisk trunkering (RFC 4226 §5.3) }
  Bin := (LongWord(H[Off] and $7F) shl 24) or (LongWord(H[Off + 1]) shl 16) or
    (LongWord(H[Off + 2]) shl 8) or LongWord(H[Off + 3]);
  Modulus := 1;
  for I := 1 to ADigits do
    Modulus := Modulus * 10;
  Result := IntToStr(Bin mod Modulus);
  while Length(Result) < ADigits do
    Result := '0' + Result;
end;

function MatchTOTPStep(const ASecretBase32, ACode: String; AUnixTime: Int64; out AStep: Int64;
  AWindow: Integer): Boolean;
var
  Secret: TBytes;
  D: Integer;
begin
  Result := False;
  AStep := -1;
  if (Length(Trim(ACode)) <> TOTP_DIGITS) or (ASecretBase32 = '') then
    Exit;
  Secret := Base32Decode(ASecretBase32);
  for D := -AWindow to AWindow do
    if ConstantTimeEquals(ComputeTOTP(Secret, AUnixTime + D * TOTP_STEP_SECONDS), Trim(ACode)) then
    begin
      AStep := (AUnixTime div TOTP_STEP_SECONDS) + D;
      Exit(True);
    end;
end;

function CurrentUnixTimeUTC: Int64;
begin
  { TOTP bruger ægte UTC — ikke dansk normaltid. }
  Result := DateTimeToUnix(LocalTimeToUniversal(Now));
end;

{ ------------------------------------------------------------------------------
  QR-badge-format og filbeskyttelse
  ------------------------------------------------------------------------------ }

function BuildQRBadgePayload(AUserID: Int64; const ATokenHex: String): String;
begin
  Result := QR_BADGE_PREFIX + IntToStr(AUserID) + ':' + LowerCase(ATokenHex);
end;

function ParseQRBadgePayload(const APayload: String; out AUserID: Int64; out ATokenHex: String): Boolean;
var
  Rest: String;
  P, I: Integer;
begin
  Result := False;
  AUserID := 0;
  ATokenHex := '';
  if Copy(Trim(APayload), 1, Length(QR_BADGE_PREFIX)) <> QR_BADGE_PREFIX then
    Exit;
  Rest := Copy(Trim(APayload), Length(QR_BADGE_PREFIX) + 1, MaxInt);
  P := Pos(':', Rest);
  if (P < 2) or not TryStrToInt64(Copy(Rest, 1, P - 1), AUserID) or (AUserID <= 0) then
    Exit;
  ATokenHex := LowerCase(Copy(Rest, P + 1, MaxInt));
  if Length(ATokenHex) <> 64 then
    Exit;
  for I := 1 to 64 do
    if not (ATokenHex[I] in ['0'..'9', 'a'..'f']) then
      Exit;
  Result := True;
end;

function ProtectFile(const AFileName: String): Boolean;
{$IFDEF WINDOWS}
var
  P: TProcess;
{$ENDIF}
begin
  Result := False;
  if not FileExists(AFileName) then
    Exit;
  {$IFDEF UNIX}
  Result := fpChmod(AFileName, &600) = 0;   { kun ejeren må læse/skrive }
  {$ENDIF}
  {$IFDEF WINDOWS}
  { Fjern nedarvede ACL'er og giv kun den aktuelle bruger fuld adgang. }
  P := TProcess.Create(nil);
  try
    P.Executable := 'icacls';
    P.Parameters.Add(AFileName);
    P.Parameters.Add('/inheritance:r');
    P.Parameters.Add('/grant:r');
    P.Parameters.Add(GetEnvironmentVariable('USERNAME') + ':F');
    P.Options := [poWaitOnExit, poNoConsole];
    P.ShowWindow := swoHide;
    try
      P.Execute;
      Result := P.ExitStatus = 0;
    except
      Result := False;
    end;
  finally
    P.Free;
  end;
  {$ENDIF}
end;

procedure ValidatePassword(const APassword: String);
begin
  if Length(APassword) < 8 then
    raise ESecurityError.Create('Adgangskoden skal være mindst 8 tegn.');
end;

procedure ValidatePIN(const APIN: String);
var
  C: Char;
begin
  if (Length(APIN) < 4) or (Length(APIN) > 8) then
    raise ESecurityError.Create('PIN skal være 4–8 cifre.');
  for C in APIN do
    if not (C in ['0'..'9']) then
      raise ESecurityError.Create('PIN må kun indeholde cifre.');
end;

end.

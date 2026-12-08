{ ==============================================================================
  uSecurityAuth.pas — Brugerstyring, login, TOTP 2FA, QR-badges, RBAC, filrettigheder
  SRS-POS-LZR-2026-V1.3 · [SEC-AUT-001] [SEC-ROL-001] [SEC-QRB-001] [ARK-SYS-003]

  - Adgangskoder og PIN hashes med PBKDF2-HMAC-SHA256 (10.000 iterationer,
    16 bytes salt) via uHashUtils.HashSecret/VerifySecret.
  - Valgfri RFC 6238 TOTP (6 cifre, 30 sek., HMAC-SHA1, ±1 tidsvindue) for
    rvManager, rvAdmin og rvTechnician. Samme tidstrin kan ikke genbruges.
  - QR-badge: POSAUTH:<user_id>:<64 hex-tegn = 32 bytes token>. Kun SHA-256 af
    tokenet gemmes i users.login_qr_token_hash; tilbagekaldelse sætter NULL.
  - Brute force-værn: 5 fejlforsøg pr. brugernavn => 60 sekunders spærring.
  - RBAC: Frivillig = Fane 1–2, Kasseansvarlig = Fane 1–5 + udlæg,
    Administrator = Fane 1–8, Tekniker = Fane 1–8 + skjult Teknikermenu.
  - Platformtilpasset filbeskyttelse: chmod 0600 (POSIX) / icacls (Windows).
  Alle login-hændelser skrives i audit_log. De tilstandsløse byggesten (TOTP,
  Base32, RBAC-tabeller, PIN-regler, ProtectFile) ligger i under-unit
  uAuthPrimitives ([ARK-MOD-001]); kaldere bruger begge units.
  ============================================================================== }
unit uSecurityAuth;

{$mode objfpc}{$H+}
{$Q-}{$R-}

interface

uses
  Classes, SysUtils, DateUtils,
  sqldb, uTypes, uMoneyTime, uHashUtils, uDatabase, uDatabaseOps, uAuthPrimitives;

type

  { Den aktuelt indloggede bruger (ingen hemmeligheder). }
  TAuthUser = record
    ID: Int64;
    Username, FullName: String;
    Role: TUserRole;
    TOTPEnabled, IsActive: Boolean;
  end;

  { Intern række inkl. hash-værdier. }
  TUserSecrets = record
    User: TAuthUser;
    PasswordHash, Salt, PinHash, TOTPSecret, QRTokenHash: String;
  end;

  TSecurityAuth = class
  private
    FOps: TDatabaseOps;
    FDB: TDatabaseManager;
    FCurrent: TAuthUser;
    FFailures: TStringList;   { brugernavn=antal;tick-for-spærring }
    FUsedSteps: TStringList;  { user_id=seneste brugte TOTP-tidstrin }
    function LoadUser(const AWhere: String; const AArgs: array of const;
      out ASecrets: TUserSecrets): Boolean;
    function IsLockedOut(const AUsername: String): Boolean;
    procedure RegisterFailure(const AUsername, AReason: String);
    procedure CompleteLogin(const AUser: TAuthUser; AMethod: TLoginMethod);
    function CheckTOTP(const S: TUserSecrets; const ACode: String; out AResult: TLoginResult): Boolean;
    function SecretLogin(const AUsername, ASecret, ATOTPCode: String; AMethod: TLoginMethod): TLoginResult;
    procedure RequireNotLastAdmin(AUserID: Int64);
  public
    constructor Create(AOps: TDatabaseOps);
    destructor Destroy; override;

    { ---------- Login/logout [SEC-AUT-001] ---------- }
    function Login(const AUsername, APassword: String; const ATOTPCode: String = ''): TLoginResult;
    function LoginWithPIN(const AUsername, APIN: String; const ATOTPCode: String = ''): TLoginResult;
    function LoginWithQR(const APayload: String): TLoginResult;
    procedure Logout;
    function IsLoggedIn: Boolean;
    function UserRequiresTOTP(const AUsername: String): Boolean;

    { ---------- Brugeradministration (kræver permManageUsers) ---------- }
    function CreateUser(const AUsername, AFullName: String; ARole: TUserRole;
      const APassword, APIN: String): Int64;
    procedure SetPassword(AUserID: Int64; const ANewPassword: String);
    procedure SetPIN(AUserID: Int64; const ANewPIN: String);
    procedure SetUserActive(AUserID: Int64; AActive: Boolean);
    procedure SetUserRole(AUserID: Int64; ARole: TUserRole);

    { ---------- TOTP 2FA (RFC 6238) ---------- }
    function BeginTOTPEnrollment(AUserID: Int64): String;
    function ConfirmTOTPEnrollment(AUserID: Int64; const ACode: String): Boolean;
    procedure DisableTOTP(AUserID: Int64);
    function TOTPProvisioningURI(AUserID: Int64): String;

    { ---------- QR-badge [SEC-QRB-001] ---------- }
    function GenerateQRBadge(AUserID: Int64): String;
    procedure RevokeQRBadge(AUserID: Int64);

    { ---------- RBAC [SEC-ROL-001] ---------- }
    function HasPermission(APerm: TPermission): Boolean;
    procedure RequirePermission(APerm: TPermission);
    function CanAccessScreen(AContext: TScreenContext): Boolean;

    property CurrentUser: TAuthUser read FCurrent;
  end;

var
  GAuth: TSecurityAuth = nil;

implementation

{ ------------------------------------------------------------------------------
  TSecurityAuth
  ------------------------------------------------------------------------------ }

constructor TSecurityAuth.Create(AOps: TDatabaseOps);
begin
  inherited Create;
  FOps := AOps;
  FDB := AOps.DB;
  FCurrent := Default(TAuthUser);
  FFailures := TStringList.Create;
  FUsedSteps := TStringList.Create;
end;

destructor TSecurityAuth.Destroy;
begin
  FFailures.Free;
  FUsedSteps.Free;
  inherited Destroy;
end;

function TSecurityAuth.LoadUser(const AWhere: String; const AArgs: array of const;
  out ASecrets: TUserSecrets): Boolean;
var
  Q: TSQLQuery;
begin
  ASecrets := Default(TUserSecrets);
  Q := FDB.OpenQuery('SELECT id, username, full_name, role, password_hash, password_salt, ' +
    'COALESCE(pin_hash, ''''), COALESCE(totp_secret, ''''), totp_enabled, ' +
    'COALESCE(login_qr_token_hash, ''''), is_active FROM users WHERE ' + AWhere, AArgs);
  try
    Result := not Q.EOF;
    if not Result then
      Exit;
    ASecrets.User.ID := Q.Fields[0].AsLargeInt;
    ASecrets.User.Username := Q.Fields[1].AsString;
    ASecrets.User.FullName := Q.Fields[2].AsString;
    ASecrets.User.Role := StrToUserRole(Q.Fields[3].AsString);
    ASecrets.PasswordHash := Q.Fields[4].AsString;
    ASecrets.Salt := Q.Fields[5].AsString;
    ASecrets.PinHash := Q.Fields[6].AsString;
    ASecrets.TOTPSecret := Q.Fields[7].AsString;
    ASecrets.User.TOTPEnabled := Q.Fields[8].AsInteger = 1;
    ASecrets.QRTokenHash := Q.Fields[9].AsString;
    ASecrets.User.IsActive := Q.Fields[10].AsInteger = 1;
  finally
    Q.Free;
  end;
end;

function TSecurityAuth.IsLockedOut(const AUsername: String): Boolean;
var
  V: String;
  Until_: QWord;
begin
  V := FFailures.Values[LowerCase(AUsername)];
  Until_ := StrToQWordDef(Copy(V, Pos(';', V) + 1, MaxInt), 0);
  Result := (Pos(';', V) > 0) and (Until_ > GetTickCount64);
end;

procedure TSecurityAuth.RegisterFailure(const AUsername, AReason: String);
var
  Key, V: String;
  Count: Integer;
  Until_: QWord;
begin
  Key := LowerCase(AUsername);
  V := FFailures.Values[Key];
  Count := StrToIntDef(Copy(V, 1, Pos(';', V + ';') - 1), 0) + 1;
  Until_ := 0;
  if Count >= MAX_LOGIN_FAILURES then
  begin
    Until_ := GetTickCount64 + LOCKOUT_SECONDS * 1000;
    Count := 0;
    FDB.WriteAuditLog(0, 'LOGIN_LOCKOUT', Format('Bruger "%s" spærret i %d sek.', [AUsername, LOCKOUT_SECONDS]));
  end;
  FFailures.Values[Key] := IntToStr(Count) + ';' + IntToStr(Until_);
  FDB.WriteAuditLog(0, 'LOGIN_FAIL', Format('Bruger "%s": %s', [AUsername, AReason]));
end;

procedure TSecurityAuth.CompleteLogin(const AUser: TAuthUser; AMethod: TLoginMethod);
const
  METHOD_TEXT: array[TLoginMethod] of String = ('adgangskode', 'PIN', 'QR-badge');
begin
  FFailures.Values[LowerCase(AUser.Username)] := '';
  FCurrent := AUser;
  FOps.CurrentUserID := AUser.ID;
  if AMethod = lmQRBadge then
    FDB.WriteAuditLog(AUser.ID, 'QR_LOGIN', AUser.Username + ' logget ind med QR-badge')
  else
    FDB.WriteAuditLog(AUser.ID, 'LOGIN_OK', AUser.Username + ' logget ind med ' + METHOD_TEXT[AMethod]);
end;

function TSecurityAuth.CheckTOTP(const S: TUserSecrets; const ACode: String;
  out AResult: TLoginResult): Boolean;
var
  Step: Int64;
  Key: String;
begin
  Result := True;
  AResult := lrSuccess;
  if not S.User.TOTPEnabled then
    Exit;
  if Trim(ACode) = '' then
  begin
    AResult := lrTOTPRequired;
    Exit(False);
  end;
  Key := IntToStr(S.User.ID);
  { Gyldig kode i ±1 tidsvindue, men et allerede brugt tidstrin afvises (replay). }
  if not MatchTOTPStep(S.TOTPSecret, ACode, CurrentUnixTimeUTC, Step) or
     (Step <= StrToInt64Def(FUsedSteps.Values[Key], -1)) then
  begin
    AResult := lrWrongTOTP;
    Exit(False);
  end;
  FUsedSteps.Values[Key] := IntToStr(Step);
end;

function TSecurityAuth.SecretLogin(const AUsername, ASecret, ATOTPCode: String;
  AMethod: TLoginMethod): TLoginResult;
var
  S: TUserSecrets;
  Stored: String;
begin
  if IsLockedOut(AUsername) then
    Exit(lrLockedOut);
  if not LoadUser('username = :p1 COLLATE NOCASE', [Trim(AUsername)], S) then
  begin
    RegisterFailure(AUsername, 'ukendt bruger');
    Exit(lrUnknownUser);
  end;
  if not S.User.IsActive then
  begin
    RegisterFailure(AUsername, 'deaktiveret bruger');
    Exit(lrInactive);
  end;
  if AMethod = lmPIN then
    Stored := S.PinHash
  else
    Stored := S.PasswordHash;
  if (Stored = '') or not VerifySecret(ASecret, S.Salt, Stored) then
  begin
    RegisterFailure(AUsername, 'forkert hemmelighed');
    Exit(lrWrongSecret);
  end;
  if not CheckTOTP(S, ATOTPCode, Result) then
  begin
    if Result = lrWrongTOTP then
      RegisterFailure(AUsername, 'forkert 2FA-kode');
    Exit;
  end;
  CompleteLogin(S.User, AMethod);
  Result := lrSuccess;
end;

function TSecurityAuth.Login(const AUsername, APassword, ATOTPCode: String): TLoginResult;
begin
  Result := SecretLogin(AUsername, APassword, ATOTPCode, lmPassword);
end;

function TSecurityAuth.LoginWithPIN(const AUsername, APIN, ATOTPCode: String): TLoginResult;
begin
  Result := SecretLogin(AUsername, APIN, ATOTPCode, lmPIN);
end;

function TSecurityAuth.LoginWithQR(const APayload: String): TLoginResult;
var
  UserID: Int64;
  Token: String;
  S: TUserSecrets;
begin
  if not ParseQRBadgePayload(APayload, UserID, Token) or
     not LoadUser('id = :p1', [UserID], S) or (S.QRTokenHash = '') or
     not ConstantTimeEquals(SHA256Hex(Token), S.QRTokenHash) then
  begin
    FDB.WriteAuditLog(0, 'LOGIN_FAIL', 'Ugyldigt eller tilbagekaldt QR-badge');
    Exit(lrInvalidQR);
  end;
  if not S.User.IsActive then
    Exit(lrInactive);
  CompleteLogin(S.User, lmQRBadge);
  Result := lrSuccess;
end;

procedure TSecurityAuth.Logout;
begin
  if FCurrent.ID > 0 then
    FDB.WriteAuditLog(FCurrent.ID, 'LOGOUT', FCurrent.Username + ' logget ud');
  FCurrent := Default(TAuthUser);
  FOps.CurrentUserID := 0;
end;

function TSecurityAuth.IsLoggedIn: Boolean;
begin
  Result := FCurrent.ID > 0;
end;

function TSecurityAuth.UserRequiresTOTP(const AUsername: String): Boolean;
var
  S: TUserSecrets;
begin
  Result := LoadUser('username = :p1 COLLATE NOCASE', [Trim(AUsername)], S) and S.User.TOTPEnabled;
end;

function TSecurityAuth.CreateUser(const AUsername, AFullName: String; ARole: TUserRole;
  const APassword, APIN: String): Int64;
var
  Salt: String;
begin
  RequirePermission(permManageUsers);
  if Trim(AUsername) = '' then
    raise ESecurityError.Create('Brugernavn skal udfyldes.');
  if (ARole = rvTechnician) and (FCurrent.Role <> rvTechnician) then
    raise ESecurityError.Create('Kun en tekniker kan oprette tekniker-brugere.');
  ValidatePassword(APassword);
  ValidatePIN(APIN);
  if FDB.QueryInt64('SELECT COUNT(*) FROM users WHERE username = :p1 COLLATE NOCASE', [Trim(AUsername)]) > 0 then
    raise ESecurityError.CreateFmt('Brugernavnet "%s" findes allerede.', [AUsername]);
  Salt := SecureRandomHex(16);
  FDB.ExecSQL('INSERT INTO users (username, full_name, role, password_hash, password_salt, ' +
    'pin_hash, created_at) VALUES (:p1, :p2, :p3, :p4, :p5, :p6, :p7)',
    [Trim(AUsername), AFullName, UserRoleToStr(ARole), HashSecret(APassword, Salt, PBKDF2_ITERATIONS),
     Salt, HashSecret(APIN, Salt, PBKDF2_ITERATIONS), CETNowStr]);
  Result := FDB.LastInsertID;
  FDB.WriteAuditLog(FCurrent.ID, 'USER_CREATED', Format('%s (%s)', [AUsername, UserRoleToStr(ARole)]));
end;

procedure TSecurityAuth.SetPassword(AUserID: Int64; const ANewPassword: String);
var
  S: TUserSecrets;
begin
  if AUserID <> FCurrent.ID then
    RequirePermission(permManageUsers);
  ValidatePassword(ANewPassword);
  if not LoadUser('id = :p1', [AUserID], S) then
    raise ESecurityError.Create('Brugeren findes ikke.');
  FDB.ExecSQL('UPDATE users SET password_hash = :p1 WHERE id = :p2',
    [HashSecret(ANewPassword, S.Salt, PBKDF2_ITERATIONS), AUserID]);
  FDB.WriteAuditLog(FCurrent.ID, 'PASSWORD_CHANGED', S.User.Username);
end;

procedure TSecurityAuth.SetPIN(AUserID: Int64; const ANewPIN: String);
var
  S: TUserSecrets;
begin
  if AUserID <> FCurrent.ID then
    RequirePermission(permManageUsers);
  ValidatePIN(ANewPIN);
  if not LoadUser('id = :p1', [AUserID], S) then
    raise ESecurityError.Create('Brugeren findes ikke.');
  FDB.ExecSQL('UPDATE users SET pin_hash = :p1 WHERE id = :p2',
    [HashSecret(ANewPIN, S.Salt, PBKDF2_ITERATIONS), AUserID]);
  FDB.WriteAuditLog(FCurrent.ID, 'PIN_CHANGED', S.User.Username);
end;

{ Systemet må aldrig stå uden en aktiv administrator/tekniker. }
procedure TSecurityAuth.RequireNotLastAdmin(AUserID: Int64);
begin
  if FDB.QueryInt64('SELECT COUNT(*) FROM users WHERE is_active = 1 AND id <> :p1 AND ' +
    'role IN (''rvAdmin'', ''rvTechnician'')', [AUserID]) = 0 then
    raise ESecurityError.Create('Den sidste aktive administrator kan ikke deaktiveres eller nedgraderes.');
end;

procedure TSecurityAuth.SetUserActive(AUserID: Int64; AActive: Boolean);
begin
  RequirePermission(permManageUsers);
  if not AActive then
    RequireNotLastAdmin(AUserID);
  FDB.ExecSQL('UPDATE users SET is_active = :p1 WHERE id = :p2', [Ord(AActive), AUserID]);
  if AActive then
    FDB.WriteAuditLog(FCurrent.ID, 'USER_ACTIVATED', IntToStr(AUserID))
  else
    FDB.WriteAuditLog(FCurrent.ID, 'USER_DEACTIVATED', IntToStr(AUserID));
end;

procedure TSecurityAuth.SetUserRole(AUserID: Int64; ARole: TUserRole);
begin
  RequirePermission(permManageUsers);
  if (ARole = rvTechnician) and (FCurrent.Role <> rvTechnician) then
    raise ESecurityError.Create('Kun en tekniker kan tildele tekniker-rollen.');
  if not (ARole in [rvAdmin, rvTechnician]) then
    RequireNotLastAdmin(AUserID);
  FDB.ExecSQL('UPDATE users SET role = :p1 WHERE id = :p2', [UserRoleToStr(ARole), AUserID]);
  if not (ARole in [rvManager, rvAdmin, rvTechnician]) then
    FDB.ExecSQL('UPDATE users SET totp_enabled = 0, totp_secret = NULL WHERE id = :p1', [AUserID]);
  FDB.WriteAuditLog(FCurrent.ID, 'USER_ROLE_CHANGED', Format('%d -> %s', [AUserID, UserRoleToStr(ARole)]));
end;

{ ------------------------------------------------------------------------------
  TOTP-tilmelding: hemmelighed gemmes deaktiveret, aktiveres først når brugeren
  har bevist, at autentifikator-appen viser korrekt kode.
  ------------------------------------------------------------------------------ }

function TSecurityAuth.BeginTOTPEnrollment(AUserID: Int64): String;
var
  S: TUserSecrets;
begin
  if AUserID <> FCurrent.ID then
    RequirePermission(permManageUsers);
  if not LoadUser('id = :p1', [AUserID], S) then
    raise ESecurityError.Create('Brugeren findes ikke.');
  if not (S.User.Role in [rvManager, rvAdmin, rvTechnician]) then
    raise ESecurityError.Create('2FA understøttes kun for kasseansvarlig, administrator og tekniker.');
  Result := Base32Encode(SecureRandomBytes(20));   { 160 bit som anbefalet i RFC 4226 }
  FDB.ExecSQL('UPDATE users SET totp_secret = :p1, totp_enabled = 0 WHERE id = :p2', [Result, AUserID]);
end;

function TSecurityAuth.ConfirmTOTPEnrollment(AUserID: Int64; const ACode: String): Boolean;
var
  S: TUserSecrets;
  Step: Int64;
begin
  Result := LoadUser('id = :p1', [AUserID], S) and
    MatchTOTPStep(S.TOTPSecret, ACode, CurrentUnixTimeUTC, Step);
  if not Result then
    Exit;
  FDB.ExecSQL('UPDATE users SET totp_enabled = 1 WHERE id = :p1', [AUserID]);
  FUsedSteps.Values[IntToStr(AUserID)] := IntToStr(Step);
  FDB.WriteAuditLog(FCurrent.ID, 'TOTP_ENABLED', S.User.Username);
end;

procedure TSecurityAuth.DisableTOTP(AUserID: Int64);
begin
  if AUserID <> FCurrent.ID then
    RequirePermission(permManageUsers);
  FDB.ExecSQL('UPDATE users SET totp_enabled = 0, totp_secret = NULL WHERE id = :p1', [AUserID]);
  FDB.WriteAuditLog(FCurrent.ID, 'TOTP_DISABLED', IntToStr(AUserID));
end;

function TSecurityAuth.TOTPProvisioningURI(AUserID: Int64): String;
var
  S: TUserSecrets;
  Issuer: String;
begin
  if not LoadUser('id = :p1', [AUserID], S) or (S.TOTPSecret = '') then
    raise ESecurityError.Create('Brugeren har ingen TOTP-hemmelighed. Start tilmelding først.');
  Issuer := StringReplace(FDB.GetSetting('company_name', APP_NAME), ' ', '%20', [rfReplaceAll]);
  Result := Format('otpauth://totp/%s:%s?secret=%s&issuer=%s&algorithm=SHA1&digits=%d&period=%d',
    [Issuer, S.User.Username, S.TOTPSecret, Issuer, TOTP_DIGITS, TOTP_STEP_SECONDS]);
end;

{ ------------------------------------------------------------------------------
  QR-badge
  ------------------------------------------------------------------------------ }

function TSecurityAuth.GenerateQRBadge(AUserID: Int64): String;
var
  Token: String;
  S: TUserSecrets;
begin
  RequirePermission(permManageUsers);
  if not LoadUser('id = :p1', [AUserID], S) then
    raise ESecurityError.Create('Brugeren findes ikke.');
  Token := SecureRandomHex(32);                    { 32 bytes = 64 hex-tegn }
  FDB.ExecSQL('UPDATE users SET login_qr_token_hash = :p1 WHERE id = :p2', [SHA256Hex(Token), AUserID]);
  FDB.WriteAuditLog(FCurrent.ID, 'QR_BADGE_ISSUED', S.User.Username);
  Result := BuildQRBadgePayload(AUserID, Token);
end;

procedure TSecurityAuth.RevokeQRBadge(AUserID: Int64);
begin
  RequirePermission(permManageUsers);
  FDB.ExecSQL('UPDATE users SET login_qr_token_hash = NULL WHERE id = :p1', [AUserID]);
  FDB.WriteAuditLog(FCurrent.ID, 'QR_BADGE_REVOKED', IntToStr(AUserID));
end;

{ ------------------------------------------------------------------------------
  RBAC for den aktuelle bruger
  ------------------------------------------------------------------------------ }

function TSecurityAuth.HasPermission(APerm: TPermission): Boolean;
begin
  Result := IsLoggedIn and (APerm in RolePermissions(FCurrent.Role));
end;

procedure TSecurityAuth.RequirePermission(APerm: TPermission);
begin
  if not IsLoggedIn then
    raise ESecurityError.Create('Ingen aktiv, autentificeret bruger.');
  if not HasPermission(APerm) then
    raise ESecurityError.CreateFmt('Rollen %s har ikke adgang til denne funktion.',
      [ROLE_DISPLAY_NAMES[FCurrent.Role]]);
end;

function TSecurityAuth.CanAccessScreen(AContext: TScreenContext): Boolean;
begin
  Result := IsLoggedIn and RoleCanAccessScreen(FCurrent.Role, AContext);
end;

end.

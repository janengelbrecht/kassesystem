{ ==============================================================================
  uSettingsUsers.pas — Fane 8 / Brugere: roller, adgangskode/PIN, TOTP 2FA, QR-badges
  SRS-POS-LZR-2026-V1.3 · [SEC-AUT-001] [SEC-ROL-001] [SEC-QRB-001] [UI-TCH-001]

  Under-unit til uTabSettingsTech ([ARK-MOD-001]). TUsersPanel er en ren GUI
  ovenpå TSecurityAuth, som selv håndhæver permManageUsers, PIN-/adgangskode-
  regler, "sidste administrator kan ikke fjernes" og audit_log:
  - Opret bruger (rolle: Frivillig/Kasseansvarlig/Administrator/Tekniker),
    sæt adgangskode/PIN, aktivér/deaktivér og skift rolle.
  - RFC 6238 TOTP: tilmelding viser otpauth://-URI som QR-kode, der scannes i
    en authenticator-app; bekræftes med første 6-cifrede kode.
  - QR-login-badge (POSAUTH:<id>:<token>) vises som QR til udskrift/laminering;
    kun SHA-256 af tokenet gemmes, og badget kan tilbagekaldes.
  ============================================================================== }
unit uSettingsUsers;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, sqldb,
  uTypes, uDatabaseOps, uAuthPrimitives, uSecurityAuth, uBarcodeDecoder, uTouchControls,
  uTouchHelpers;

type
  TUsersPanel = class(TComponent)
  private
    FGrid: TTouchGrid;
    FRole: TComboBox;
    FQRBox: TPaintBox;
    FQRText, FQRCaption: String;
    FQRLabel: TLabel;
    function SelectedUser: Int64;
    procedure ShowQR(const APayload, ACaption: String);
    procedure QRPaint(Sender: TObject);
    procedure Run(const AAction: String; AProc: TNotifyEvent);
    procedure NewUserClick(Sender: TObject);
    procedure PasswordClick(Sender: TObject);
    procedure PinClick(Sender: TObject);
    procedure ActiveClick(Sender: TObject);
    procedure RoleClick(Sender: TObject);
    procedure TOTPBeginClick(Sender: TObject);
    procedure TOTPConfirmClick(Sender: TObject);
    procedure TOTPOffClick(Sender: TObject);
    procedure BadgeClick(Sender: TObject);
    procedure RevokeClick(Sender: TObject);
  public
    constructor CreatePanel(AOwner: TComponent; AParent: TWinControl);
    procedure Refresh;
  end;

implementation

constructor TUsersPanel.CreatePanel(AOwner: TComponent; AParent: TWinControl);
var
  Right, Btns: TPanel;
  R: TUserRole;
begin
  inherited Create(AOwner);
  Right := NewPanel(Self, AParent, alRight);
  Right.Width := S96(420);
  FRole := NewLabeledCombo(Self, Right, 'Rolle', []);
  for R := Low(TUserRole) to High(TUserRole) do
    FRole.Items.Add(ROLE_DISPLAY_NAMES[R]);
  FRole.ItemIndex := 0;
  Btns := NewGridPanel(Self, Right, 2, alTop);
  NewButton(Self, Btns, 'Ny bruger', tbkSuccess, @NewUserClick);
  NewButton(Self, Btns, 'Skift rolle', tbkNormal, @RoleClick);
  NewButton(Self, Btns, 'Adgangskode', tbkAction, @PasswordClick);
  NewButton(Self, Btns, 'PIN', tbkAction, @PinClick);
  NewButton(Self, Btns, 'Aktivér/deaktivér', tbkAction, @ActiveClick);
  NewButton(Self, Btns, 'QR-login-badge', tbkNormal, @BadgeClick);
  NewButton(Self, Btns, 'Tilbagekald badge', tbkDanger, @RevokeClick);
  NewButton(Self, Btns, '2FA: tilmeld', tbkNormal, @TOTPBeginClick);
  NewButton(Self, Btns, '2FA: bekræft kode', tbkSuccess, @TOTPConfirmClick);
  NewButton(Self, Btns, '2FA: slå fra', tbkDanger, @TOTPOffClick);
  FQRLabel := NewLabel(Self, Right, '', alTop, True);
  FQRBox := TPaintBox.Create(Self);
  FQRBox.Align := alClient;
  FQRBox.BorderSpacing.Around := S96(8);
  FQRBox.OnPaint := @QRPaint;
  FQRBox.Parent := Right;
  FGrid := NewGrid(Self, AParent, ['ID', 'Brugernavn', 'Navn', 'Rolle', '2FA', 'Aktiv']);
end;

procedure TUsersPanel.Refresh;
var
  Q: TSQLQuery;
  Keep: Int64;
begin
  if GOps = nil then
    Exit;
  Keep := FGrid.SelectedID;
  FGrid.ClearRows;
  Q := GOps.DB.OpenQuery('SELECT id, username, full_name, role, totp_enabled, is_active, ' +
    'login_qr_token_hash IS NOT NULL FROM users ORDER BY id', []);
  try
    while not Q.EOF do
    begin
      FGrid.AddRow([Q.Fields[0].AsString, Q.Fields[1].AsString, Q.Fields[2].AsString,
        ROLE_DISPLAY_NAMES[StrToUserRole(Q.Fields[3].AsString)],
        IfThen(Q.Fields[4].AsInteger <> 0, 'Ja', 'Nej'),
        IfThen(Q.Fields[5].AsInteger <> 0, 'Ja', 'Nej') + IfThen(Q.Fields[6].AsInteger <> 0, ' (badge)', '')],
        Q.Fields[0].AsLargeInt, IfThen(Q.Fields[5].AsInteger <> 0, clNone, clSilver));
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  FGrid.FitColumns;
  if Keep > 0 then
    FGrid.SelectByID(Keep);
  ShowQR('', '');
end;

function TUsersPanel.SelectedUser: Int64;
begin
  Result := FGrid.SelectedID;
  if Result <= 0 then
    ShowError('Vælg en bruger i listen.');
end;

procedure TUsersPanel.ShowQR(const APayload, ACaption: String);
begin
  FQRText := APayload;
  FQRCaption := ACaption;
  FQRLabel.Caption := ACaption;
  FQRBox.Invalidate;
end;

procedure TUsersPanel.QRPaint(Sender: TObject);
var
  R: TRect;
  Side: Integer;
begin
  R := FQRBox.ClientRect;
  FQRBox.Canvas.Brush.Color := clWhite;
  FQRBox.Canvas.FillRect(R);
  if FQRText = '' then
    Exit;
  Side := Min(R.Right, R.Bottom);
  DrawQRText(FQRBox.Canvas, Rect((R.Right - Side) div 2, 0, (R.Right + Side) div 2, Side), FQRText);
end;

{ Fælles fejlhåndtering: TSecurityAuth rejser ESecurityError ved regelbrud. }
procedure TUsersPanel.Run(const AAction: String; AProc: TNotifyEvent);
begin
  try
    AProc(Self);
  except
    on E: Exception do
      ShowError(AAction + ': ' + E.Message);
  end;
  Refresh;
end;

procedure TUsersPanel.NewUserClick(Sender: TObject);
var
  UserName, FullName, Pw, Pin: String;
begin
  if Sender <> Self then
  begin
    Run('Opret bruger', @NewUserClick);
    Exit;
  end;
  UserName := '';
  FullName := '';
  Pw := '';
  Pin := '';
  if TouchInputText('Ny bruger', 'Brugernavn:', UserName) and
    TouchInputText('Ny bruger', 'Fulde navn:', FullName) and
    TouchInputText('Ny bruger', 'Adgangskode:', Pw, True) and
    TouchInputText('Ny bruger', 'PIN (4–8 cifre):', Pin, True, True) then
  begin
    GAuth.CreateUser(UserName, FullName, TUserRole(Max(0, FRole.ItemIndex)), Pw, Pin);
    ShowInfo('Brugeren ' + UserName + ' er oprettet som ' + FRole.Text + '.');
  end;
end;

procedure TUsersPanel.PasswordClick(Sender: TObject);
var
  ID: Int64;
  Pw: String;
begin
  if Sender <> Self then
  begin
    Run('Adgangskode', @PasswordClick);
    Exit;
  end;
  ID := SelectedUser;
  Pw := '';
  if (ID > 0) and TouchInputText('Adgangskode', 'Ny adgangskode:', Pw, True) then
    GAuth.SetPassword(ID, Pw);
end;

procedure TUsersPanel.PinClick(Sender: TObject);
var
  ID: Int64;
  Pin: String;
begin
  if Sender <> Self then
  begin
    Run('PIN', @PinClick);
    Exit;
  end;
  ID := SelectedUser;
  Pin := '';
  if (ID > 0) and TouchInputText('PIN', 'Ny PIN (4–8 cifre):', Pin, True, True) then
    GAuth.SetPIN(ID, Pin);
end;

procedure TUsersPanel.ActiveClick(Sender: TObject);
var
  ID: Int64;
begin
  if Sender <> Self then
  begin
    Run('Aktivering', @ActiveClick);
    Exit;
  end;
  ID := SelectedUser;
  if ID > 0 then
    GAuth.SetUserActive(ID, FGrid.SelectedText(5) <> 'Ja');
end;

procedure TUsersPanel.RoleClick(Sender: TObject);
var
  ID: Int64;
begin
  if Sender <> Self then
  begin
    Run('Rolle', @RoleClick);
    Exit;
  end;
  ID := SelectedUser;
  if (ID > 0) and AskConfirm('Giv brugeren rollen "' + FRole.Text + '"?') then
    GAuth.SetUserRole(ID, TUserRole(Max(0, FRole.ItemIndex)));
end;

{ [SEC-AUT-001] RFC 6238: hemmeligheden vises som otpauth://-QR. }
procedure TUsersPanel.TOTPBeginClick(Sender: TObject);
var
  ID: Int64;
begin
  ID := SelectedUser;
  if ID <= 0 then
    Exit;
  try
    GAuth.BeginTOTPEnrollment(ID);
    ShowQR(GAuth.TOTPProvisioningURI(ID), 'Scan med authenticator-appen og bekræft koden');
  except
    on E: Exception do
      ShowError('2FA: ' + E.Message);
  end;
end;

procedure TUsersPanel.TOTPConfirmClick(Sender: TObject);
var
  ID: Int64;
  Code: String;
begin
  ID := SelectedUser;
  Code := '';
  if (ID <= 0) or not TouchInputText('2FA', '6-cifret kode fra appen:', Code, False, True) then
    Exit;
  try
    if GAuth.ConfirmTOTPEnrollment(ID, Code) then
      ShowInfo('2FA er aktiveret for brugeren.')
    else
      ShowError('Koden er forkert eller udløbet. Prøv igen.');
  except
    on E: Exception do
      ShowError('2FA: ' + E.Message);
  end;
  Refresh;
end;

procedure TUsersPanel.TOTPOffClick(Sender: TObject);
var
  ID: Int64;
begin
  if Sender <> Self then
  begin
    Run('2FA', @TOTPOffClick);
    Exit;
  end;
  ID := SelectedUser;
  if (ID > 0) and AskConfirm('Slå 2FA fra for brugeren?') then
    GAuth.DisableTOTP(ID);
end;

{ [SEC-QRB-001] Nyt badge erstatter (og ugyldiggør) et eventuelt tidligere. }
procedure TUsersPanel.BadgeClick(Sender: TObject);
var
  ID: Int64;
  Payload: String;
begin
  ID := SelectedUser;
  if ID <= 0 then
    Exit;
  try
    Payload := GAuth.GenerateQRBadge(ID);
    Refresh;
    FGrid.SelectByID(ID);
    ShowQR(Payload, 'QR-login-badge for ' + FGrid.SelectedText(2) +
      ' — udskriv/laminer. Vises kun nu.');
  except
    on E: Exception do
      ShowError('QR-badge: ' + E.Message);
  end;
end;

procedure TUsersPanel.RevokeClick(Sender: TObject);
var
  ID: Int64;
begin
  if Sender <> Self then
  begin
    Run('Tilbagekald badge', @RevokeClick);
    Exit;
  end;
  ID := SelectedUser;
  if (ID > 0) and AskConfirm('Tilbagekald brugerens QR-badge?') then
    GAuth.RevokeQRBadge(ID);
end;

end.

{ ==============================================================================
  uMainForm.pas — Hovedvindue: login, topbjælke, 8 faner, scanning og genveje
  SRS-POS-LZR-2026-V1.3 · [UI-ARC-001] [UI-MOD-001] [UI-TCH-001] [FR-DEM-001]
                          [FR-TEC-002] [LEG-CLK-001] [LEG-TRN-001] [SEC-ROL-001]

  uMainForm.lfm indeholder KUN "object MainForm: TMainForm / end"; GUI'en bygges i
  BuildUI (fra FormCreate) med Create(Self) + Parent og kun Align/BorderSpacing.
  - Login: PIN + touch-numpad, valgfri TOTP 2FA og QR-badge (HID, kamera, mobil).
  - Topbjælke: Terminal-ID, bruger, CET-ur, Demo-/træningsbanner, 1-klik demo og
    visningsskift Ren kasse / Træning / Fuld administration; Ctrl/Cmd+Shift+T.
  - Faner efter rolle (CanAccessScreen) styrer GBarcode.ActiveContext; urkontrol
    hvert 60. sek. (CheckClock -> TIME_ADJUST).
  ============================================================================== }
unit uMainForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, ComCtrls,
  LCLType, LCLIntf, sqldb, uTypes, uMoneyTime, uDatabaseOps, uAuthPrimitives, uSecurityAuth,
  uCryptoOCES, uBarcodeDecoder, uAppServices, uTouchControls, uTouchHelpers, uTabPOS,
  uTabKitchenCatalog, uTabStockZReport, uTabAccountingEdit, uTabReceiptEditor, uTabSettingsTech,
  uTechnicianMenu;

type
  TViewMode = (vmCashier, vmTraining, vmFullAdmin);

  TMainForm = class(TForm)
  private
    FTopBar, FBanner, FLoginPanel: TPanel;
    FTitleLabel, FUserLabel, FClockLabel, FStatusLabel: TLabel;
    FViewButtons: array[TViewMode] of TTouchButton;
    FDemoBtn, FDemoResetBtn, FTechBtn, FLogoutBtn: TTouchButton;
    FPages: TPageControl;
    FSheets: array[TScreenContext] of TTabSheet;
    FUserGrid: TTouchGrid;
    FPinEdit: TEdit;
    FClock: TTimer;
    FClockTicks: Integer;
    FView: TViewMode;
    FPOS: TPOSTab;
    FKitchen: TKitchenTab;
    FCatalog: TCatalogTab;
    FStock: TStockTab;
    FZReport: TZReportTab;
    FAccounting: TAccountingTab;
    FReceiptEditor: TReceiptEditorTab;
    FSettings: TSettingsTab;
    procedure BuildUI;
    procedure BuildTopBar;
    procedure BuildLogin;
    procedure BuildTabs;
    function NewSheet(AContext: TScreenContext; const ACaption: String): TTabSheet;
    procedure LoadLoginUsers;
    procedure LoginClick(Sender: TObject);
    procedure LogoutClick(Sender: TObject);
    procedure AfterLogin;
    procedure ApplyLoginState;
    procedure ApplyView(AView: TViewMode);
    procedure ViewClick(Sender: TObject);
    procedure DemoClick(Sender: TObject);
    procedure DemoResetClick(Sender: TObject);
    procedure CameraBadgeClick(Sender: TObject);
    procedure TechMenuClick(Sender: TObject);
    procedure ModeChanged(Sender: TObject);
    procedure UpdateBanner;
    procedure RefreshActiveTab(Sender: TObject);
    procedure ClockTick(Sender: TObject);
    procedure HandleScan(Sender: TObject; const AResult: TScanResult);
    procedure HookServices;
  protected
    procedure DoCreate; override;
  public
    procedure FormCreate(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormKeyPress(Sender: TObject; var Key: Char);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
  end;

var
  MainForm: TMainForm;

implementation

{$R *.lfm}

const
  TAB_CONTEXTS: array[0..7] of TScreenContext = (scPOS, scKitchen, scCatalog, scInventory,
    scReconciliation, scAccounting, scReceiptEditor, scSettings);
  VIEW_CAPTIONS: array[TViewMode] of String = ('Ren kasse', 'Træning', 'Fuld administration');

procedure TMainForm.DoCreate;
begin
  FormCreate(Self);
  inherited DoCreate;
end;

procedure TMainForm.FormCreate(Sender: TObject);
begin
  Caption := APP_NAME + ' ' + APP_VERSION;
  WindowState := wsMaximized;
  KeyPreview := True;
  OnKeyDown := @FormKeyDown;
  OnKeyPress := @FormKeyPress;
  OnClose := @FormClose;
  Color := CLR_LIGHT;
  Font.Size := 11;
  BuildUI;
  HookServices;
  OpenCustomerDisplay;
  ApplyLoginState;
end;

procedure TMainForm.BuildUI;
begin
  BuildTopBar;
  FBanner := NewPanel(Self, Self, alTop, CLR_YELLOW);
  FBanner.Height := S96(36);
  FBanner.Font.Size := 13;
  FBanner.Font.Style := [fsBold];
  FDemoResetBtn := NewButton(Self, FBanner, 'Nulstil demo', tbkDanger, @DemoResetClick, alRight);
  BuildLogin;
  BuildTabs;
  FClock := TTimer.Create(Self);
  FClock.Interval := 1000;
  FClock.OnTimer := @ClockTick;
  FClock.Enabled := True;
end;

procedure TMainForm.BuildTopBar;
var
  V: TViewMode;
  Views: TPanel;
begin
  FTopBar := NewPanel(Self, Self, alTop, CLR_DARK);
  FTopBar.AutoSize := True;
  FTopBar.Font.Color := clWhite;
  FClockLabel := NewLabel(Self, FTopBar, '', alRight, True, 14);
  FClockLabel.Layout := tlCenter;
  FLogoutBtn := NewButton(Self, FTopBar, 'Log ud', tbkDanger, @LogoutClick, alRight);
  FTechBtn := NewButton(Self, FTopBar, 'Teknik', tbkAction, @TechMenuClick, alRight);
  FDemoBtn := NewButton(Self, FTopBar, 'Demo-start', tbkAction, @DemoClick, alRight);
  Views := NewFlowPanel(Self, FTopBar, alRight);
  for V := Low(TViewMode) to High(TViewMode) do
  begin
    FViewButtons[V] := NewButton(Self, Views, VIEW_CAPTIONS[V], tbkNormal, @ViewClick);
    FViewButtons[V].Data := Ord(V);
  end;
  FTitleLabel := NewLabel(Self, FTopBar, '', alTop, True, 15);
  FUserLabel := NewLabel(Self, FTopBar, '', alTop, False, 11);
  FStatusLabel := NewLabel(Self, FTopBar, '', alTop, False, 10);
  FStatusLabel.Font.Color := CLR_YELLOW;
end;

procedure TMainForm.BuildLogin;
var
  Right, Bar: TPanel;
  Pad: TTouchNumpad;
begin
  FLoginPanel := NewPanel(Self, Self, alClient, CLR_LIGHT);
  NewLabel(Self, FLoginPanel, 'Log ind: vælg dig selv, tast PIN og tryk OK — eller scan dit ' +
    'QR-badge med scanner, kamera eller mobilscanner.', alTop, True, 14);
  Right := NewPanel(Self, FLoginPanel, alRight);
  Right.Width := S96(380);
  FPinEdit := NewEdit(Self, Right, 'PIN', alTop);
  FPinEdit.PasswordChar := '*';
  FPinEdit.Font.Size := 22;
  Bar := NewGridPanel(Self, Right, 2, alBottom);
  NewButton(Self, Bar, 'Scan badge (kamera)', tbkAction, @CameraBadgeClick);
  NewButton(Self, Bar, 'Log ind', tbkSuccess, @LoginClick);
  Pad := TTouchNumpad.Create(Self);
  Pad.Align := alClient;
  Pad.AllowComma := False;
  Pad.Target := FPinEdit;
  Pad.OnOK := @LoginClick;
  Pad.BorderSpacing.Around := S96(8);
  Pad.Parent := Right;
  FUserGrid := NewGrid(Self, FLoginPanel, ['Bruger', 'Navn', 'Rolle']);
  FUserGrid.Font.Size := 16;
  FUserGrid.DefaultRowHeight := S96(56);
end;

function TMainForm.NewSheet(AContext: TScreenContext; const ACaption: String): TTabSheet;
begin
  Result := TTabSheet.Create(Self);
  Result.Caption := ACaption;
  Result.PageControl := FPages;
  FSheets[AContext] := Result;
end;

procedure TMainForm.BuildTabs;
begin
  FPages := TPageControl.Create(Self);
  FPages.Align := alClient;
  FPages.Font.Size := 13;
  FPages.OnChange := @RefreshActiveTab;
  FPages.Parent := Self;
  FPOS := TPOSTab.CreateTab(Self, NewSheet(scPOS, '1 Kasse'));
  FPOS.OnStateChanged := @ModeChanged;
  FKitchen := TKitchenTab.CreateTab(Self, NewSheet(scKitchen, '2 Køkken'));
  FCatalog := TCatalogTab.CreateTab(Self, NewSheet(scCatalog, '3 Varer'));
  FStock := TStockTab.CreateTab(Self, NewSheet(scInventory, '4 Lager'));
  FZReport := TZReportTab.CreateTab(Self, NewSheet(scReconciliation, '5 X/Z-rapport'));
  FAccounting := TAccountingTab.CreateTab(Self, NewSheet(scAccounting, '6 Regnskab'));
  FReceiptEditor := TReceiptEditorTab.CreateTab(Self, NewSheet(scReceiptEditor, '7 Bon-editor'));
  FSettings := TSettingsTab.CreateTab(Self, NewSheet(scSettings, '8 Indstillinger'));
end;

{ Globale tjenester kan være genskabt (demo-skift): kobl hændelser på igen. }
procedure TMainForm.HookServices;
begin
  if GBarcode <> nil then GBarcode.OnScan := @HandleScan;
  GOnOperatingModeChanged := @ModeChanged;
end;

procedure TMainForm.LoadLoginUsers;
var
  Q: TSQLQuery;
begin
  FUserGrid.ClearRows;
  Q := GDatabase.OpenQuery('SELECT id, username, full_name, role FROM users WHERE is_active = 1 ' +
    'ORDER BY role, full_name', []);
  try
    while not Q.EOF do
    begin
      FUserGrid.AddRow([Q.Fields[1].AsString, Q.Fields[2].AsString,
        ROLE_DISPLAY_NAMES[StrToUserRole(Q.Fields[3].AsString)]], Q.Fields[0].AsLargeInt);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  FUserGrid.FitColumns;
  if FUserGrid.RowCount > 1 then FUserGrid.Row := 1;
end;

procedure TMainForm.LoginClick(Sender: TObject);
var
  UserName, Code: String;
  R: TLoginResult;
begin
  UserName := FUserGrid.SelectedText(0);
  if UserName = '' then Exit;
  R := GAuth.LoginWithPIN(UserName, FPinEdit.Text);
  if R = lrTOTPRequired then
  begin
    Code := '';
    if TouchInputText('2FA', 'Engangskode fra authenticator-appen:', Code, False, True) then
      R := GAuth.LoginWithPIN(UserName, FPinEdit.Text, Code);
  end;
  FPinEdit.Text := '';
  if R = lrSuccess then
    AfterLogin
  else
    ShowError(LOGIN_RESULT_TEXT[R]);
end;

procedure TMainForm.LogoutClick(Sender: TObject);
begin
  GAuth.Logout;
  ApplyLoginState;
end;

procedure TMainForm.AfterLogin;
begin
  { Frivillige starter altid i Ren kasse; øvrige i Fuld administration. }
  if GAuth.CurrentUser.Role = rvVolunteer then
    FView := vmCashier
  else
    FView := vmFullAdmin;
  if (GOps <> nil) and GOps.TrainingMode then
    FView := vmTraining;
  ApplyLoginState;
end;

procedure TMainForm.ApplyLoginState;
var
  LoggedIn: Boolean;
begin
  LoggedIn := (GAuth <> nil) and GAuth.IsLoggedIn;
  FLoginPanel.Visible := not LoggedIn;
  FPages.Visible := LoggedIn;
  FLogoutBtn.Visible := LoggedIn;
  FTechBtn.Visible := LoggedIn and GAuth.HasPermission(permTechnicianMenu);
  FViewButtons[vmFullAdmin].Visible := LoggedIn and (GAuth.CurrentUser.Role <> rvVolunteer);
  FViewButtons[vmCashier].Visible := LoggedIn;
  FViewButtons[vmTraining].Visible := LoggedIn and (GAppMode <> omDemo);
  if LoggedIn then
  begin
    FUserLabel.Caption := Format('%s (%s)', [GAuth.CurrentUser.FullName,
      ROLE_DISPLAY_NAMES[GAuth.CurrentUser.Role]]);
    ApplyView(FView);
  end
  else
  begin
    FUserLabel.Caption := 'Ikke logget ind';
    LoadLoginUsers;
    GBarcode.ActiveContext := scPOS;
    { Før formen vises kan der ikke fokuseres: brug ActiveControl i stedet. }
    if Showing and FPinEdit.CanFocus then FPinEdit.SetFocus else ActiveControl := FPinEdit;
  end;
  UpdateBanner;
end;

{ Ren kasse = kun Kasse + Køkken; Træning = Ren kasse med TRAINING_SALE;
  Fuld administration = alle faner, rollen giver adgang til. }
procedure TMainForm.ApplyView(AView: TViewMode);
var
  I: Integer;
  Ctx: TScreenContext;
  V: TViewMode;
  First: TTabSheet;
begin
  FView := AView;
  if GAppMode <> omDemo then
    GOps.TrainingMode := AView = vmTraining;
  SyncCustomerDisplayMode;
  First := nil;
  for I := 0 to High(TAB_CONTEXTS) do
  begin
    Ctx := TAB_CONTEXTS[I];
    FSheets[Ctx].TabVisible := GAuth.CanAccessScreen(Ctx) and
      ((AView = vmFullAdmin) or (Ctx in [scPOS, scKitchen]));
    if FSheets[Ctx].TabVisible and (First = nil) then
      First := FSheets[Ctx];
  end;
  for V := Low(TViewMode) to High(TViewMode) do
    FViewButtons[V].Checked := V = AView;
  if (FPages.ActivePage = nil) or not FPages.ActivePage.TabVisible then
    FPages.ActivePage := First;
  FPOS.UpdateModeState;
  UpdateBanner;
  RefreshActiveTab(nil);
end;

procedure TMainForm.ViewClick(Sender: TObject);
begin
  ApplyView(TViewMode(TTouchButton(Sender).Data));
end;

procedure TMainForm.UpdateBanner;
begin
  FTitleLabel.Caption := Format('%s  ·  Terminal %s', [ShopName, TerminalID]);
  FBanner.Caption := OperatingModeCaption(EffectiveMode);
  FBanner.Visible := EffectiveMode <> omProduction;
  if EffectiveMode = omTraining then
    FBanner.Color := CLR_TRAINING
  else
    FBanner.Color := CLR_YELLOW;
  FDemoResetBtn.Visible := GAppMode = omDemo;
  if GAppMode = omDemo then
    FDemoBtn.Caption := 'Afslut demo'
  else
    FDemoBtn.Caption := 'Demo-start';
end;

{ [FR-DEM-001] 1-klik: produktion <-> frisk, isoleret demodatabase. }
procedure TMainForm.DemoClick(Sender: TObject);
begin
  if GAppMode = omDemo then
  begin
    if not AskConfirm('Afslut Demo-mode og vend tilbage til produktionsdatabasen?') then
      Exit;
    SwitchOperatingMode(omProduction);
  end
  else
  begin
    if not AskConfirm('Start Demo-mode? Kassen skifter til en isoleret demodatabase ' +
      '(log ind som admin/1234, bar1/0000 eller tech/9999).') then
      Exit;
    SwitchOperatingMode(omDemo);
  end;
  ModeChanged(nil);
end;

procedure TMainForm.DemoResetClick(Sender: TObject);
begin
  if not AskConfirm('Nulstil demodatabasen til udgangspunktet?') then
    Exit;
  SwitchOperatingMode(omDemo);
  ModeChanged(nil);
end;

{ [SEC-QRB-001] QR-badge via OS-kamera (ffmpeg/fswebcam/imagesnap). }
procedure TMainForm.CameraBadgeClick(Sender: TObject);
begin
  ScanCameraInteractive;
end;

{ Teknikermenu (knap eller Ctrl/Cmd+Shift+T); kræver permTechnicianMenu. }
procedure TMainForm.TechMenuClick(Sender: TObject);
begin
  ShowTechnicianMenu;
end;

{ Efter demo-skift/nulstilling eller ændret træningstilstand. }
procedure TMainForm.ModeChanged(Sender: TObject);
begin
  HookServices;
  if GOps.TrainingMode then
    FView := vmTraining
  else if FView = vmTraining then
    FView := vmCashier;
  ApplyLoginState;
end;

{ Aktiv fane bestemmer scanningskonteksten og genindlæses fra databasen. }
procedure TMainForm.RefreshActiveTab(Sender: TObject);
var
  Ctx: TScreenContext;
begin
  if (FPages.ActivePage = nil) or (GOps = nil) then
    Exit;
  for Ctx := Low(TScreenContext) to High(TScreenContext) do
    if FSheets[Ctx] = FPages.ActivePage then
    begin
      GBarcode.ActiveContext := Ctx;
      case Ctx of
        scPOS: FPOS.Refresh;
        scKitchen: FKitchen.Refresh;
        scCatalog: FCatalog.Refresh;
        scInventory: FStock.Refresh;
        scReconciliation: FZReport.Refresh;
        scAccounting: FAccounting.Refresh;
        scReceiptEditor: FReceiptEditor.Refresh;
        scSettings: FSettings.Refresh;
      end;
    end;
end;

{ [LEG-CLK-001] Ur i dansk normaltid + urkontrol hvert 60. sekund. }
procedure TMainForm.ClockTick(Sender: TObject);
begin
  FClockLabel.Caption := FormatDateTime('dd-mm-yyyy  hh:nn:ss', GetDanishNormalTime,
    DanishFormatSettings) + ' CET';
  Inc(FClockTicks);
  if (FClockTicks mod (CLOCK_CHECK_INTERVAL_MS div 1000) = 0) and (GCrypto <> nil) then
    if GCrypto.CheckClock in [ccBackward, ccForwardJump] then
      FStatusLabel.Caption := 'Urafvigelse > 5 min. registreret som TIME_ADJUST ' + CETNowStr;
end;

{ Kontekstafhængig scanning fra USB HID, kamera, billedfil og mobilscanner. }
procedure TMainForm.HandleScan(Sender: TObject; const AResult: TScanResult);
begin
  FStatusLabel.Caption := Format('%s: %s — %s', [SCAN_SOURCE_TEXT[AResult.Source],
    AResult.Code, AResult.Message]);
  if not GAuth.IsLoggedIn and (AResult.Action <> saBadgeLogin) then
    Exit;
  case AResult.Action of
    saBadgeLogin:
      if AResult.LoginResult = lrSuccess then
        AfterLogin
      else
        ShowError(LOGIN_RESULT_TEXT[AResult.LoginResult]);
    saAddProduct: FPOS.AddProduct(AResult.ProductID);
    saOpenReturn: FPOS.OpenReturn(AResult.Code);
    saCatalogCode: FCatalog.SetScannedCode(AResult.Code);
    saInventoryIncrement: FStock.IncrementScanned(AResult.ProductID);
  end;
end;

procedure TMainForm.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  { Ctrl+Shift+T (Windows/Linux) eller Cmd+Shift+T (macOS) = Teknikermenu. }
  if (Key = VK_T) and (ssShift in Shift) and (Shift * [ssCtrl, ssMeta] <> []) then
  begin
    Key := 0;
    TechMenuClick(nil);
    Exit;
  end;
  if (Key = VK_RETURN) and GBarcode.HID.FeedEnter(GetTickCount64) then
  begin
    Key := 0;  { komplet USB-scanning afleveret via OnScan }
    Exit;
  end;
  if GAuth.IsLoggedIn and (FPages.ActivePage = FSheets[scPOS]) and FPOS.HandleShortcut(Key, Shift) then
    Key := 0;
end;

procedure TMainForm.FormKeyPress(Sender: TObject; var Key: Char);
begin
  { USB HID-scanner: hurtige tegn opfanges, så de ikke lander i et tekstfelt. }
  if GBarcode.HID.FeedChar(Key, GetTickCount64) then Key := #0;
end;

procedure TMainForm.FormClose(Sender: TObject; var CloseAction: TCloseAction);
begin
  FClock.Enabled := False;
  if (GAuth <> nil) and GAuth.IsLoggedIn then
    GAuth.Logout;
  CloseCustomerDisplay;
  CloseAction := caFree;
end;

end.

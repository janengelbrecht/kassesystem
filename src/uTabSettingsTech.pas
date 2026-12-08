{ ==============================================================================
  uTabSettingsTech.pas — Fane 8: Indstillinger (firma, printer/skuffe, kundedisplay,
  mobilscanner, OCES3/backup, MobilePay) + adgang til den skjulte Teknikermenu
  SRS-POS-LZR-2026-V1.3 · [UI-MOD-001] [FR-RPT-002] [FR-RPT-003] [FR-RPT-004]
                          [FR-NET-001] [FR-PAY-001] [LEG-CHN-001] [SEC-BKP-001]

  TSettingsTab bygger en indre TPageControl i kode. Hver side gemmer direkte i
  app_settings via de eksisterende Save*-funktioner og genstarter den berørte
  tjeneste (ReloadPrinterServices, OpenCustomerDisplay, ny TScannerServer).
  Under-units ([ARK-MOD-001]): uSettingsUsers (Brugere/2FA/QR-badges) og
  uTechnicianMenu (skjult Teknikermenu, [FR-TEC-002]).
  Alle ændringer kræver permSettings (Administrator/Tekniker).
  ============================================================================== }
unit uTabSettingsTech;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Controls, Graphics, Forms, StdCtrls, ExtCtrls, ComCtrls, Dialogs,
  uTypes, uMoneyTime, uDatabaseOps, uAuthPrimitives, uSecurityAuth, uCryptoOCES,
  uBarcodeDecoder, uMobilePayWorker, uPaymentMobilePay, uScannerNet, uScannerServer,
  uReceiptPrinter, uDisplayVFD, uCustomerDisplay, uAppServices, uTouchControls, uTouchHelpers,
  uSettingsUsers, uTechnicianMenu;

type
  TSettingsTab = class(TComponent)
  private
    FPages: TPageControl;
    FUsers: TUsersPanel;
    { Generelt }
    FCompany, FAddress, FCVR, FTerminal: TEdit;
    { Printer }
    FPrnMode, FDrawerMode: TComboBox;
    FPrnName, FPrnBaud, FDrawerPort: TEdit;
    { Kundedisplay }
    FCDMode, FCDProtocol: TComboBox;
    FCDPort, FCDBaud, FCDMonitor, FCDIdle1, FCDIdle2: TEdit;
    FCDShowQR: TCheckBox;
    FCDInfo: TLabel;
    { Mobilscanner }
    FScanStatus, FScanAddr: TLabel;
    FScanQR: TPaintBox;
    FScanURL: String;
    FScanHost: TComboBox;      { valgt IP-adresse (index 0 = automatisk) }
    FScanURLEdit: TEdit;       { fuld parrings-adresse, kan markeres/kopieres }
    FHttpPort, FHttpsPort: TEdit;
    FEnableHttp, FEnableHttps: TCheckBox;
    { OCES3 / backup }
    FCryptoMemo: TMemo;
    { MobilePay }
    FMPMode: TComboBox;
    FMPMerchant, FMPClient, FMPSecret, FMPSubKey, FMPFeeBP, FMPFeeFixed, FMPEmergency, FMPSim: TEdit;
    function Page(const ACaption: String): TScrollBox;
    function Allowed: Boolean;
    procedure SaveGeneral(Sender: TObject);
    procedure SavePrinter(Sender: TObject);
    procedure TestPrint(Sender: TObject);
    procedure TestDrawer(Sender: TObject);
    procedure SaveDisplay(Sender: TObject);
    procedure TestDisplay(Sender: TObject);
    procedure ToggleScanner(Sender: TObject);
    procedure NewPairing(Sender: TObject);
    procedure SaveScanner(Sender: TObject);
    procedure ScanQRPaint(Sender: TObject);
    procedure UpdateScannerStatus;
    procedure FillScannerHosts(const APublicHost: String);
    procedure InstallCert(Sender: TObject);
    procedure SetPassphrase(Sender: TObject);
    procedure BackupNow(Sender: TObject);
    procedure SaveMobilePay(Sender: TObject);
    procedure TechMenuClick(Sender: TObject);
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    procedure Refresh;
  end;

implementation

constructor TSettingsTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  P: TScrollBox;
  Row: TPanel;
  Tab: TTabSheet;
begin
  inherited Create(AOwner);
  NewButton(Self, AParent, 'Teknikermenu (Ctrl/Cmd+Shift+T)', tbkAction, @TechMenuClick, alBottom);
  FPages := TPageControl.Create(Self);
  FPages.Align := alClient;
  FPages.Font.Size := 12;
  FPages.Parent := AParent;

  P := Page('Generelt');
  FCompany := NewLabeledEdit(Self, P, 'Foreningens navn');
  FAddress := NewLabeledEdit(Self, P, 'Adresse');
  FCVR := NewLabeledEdit(Self, P, 'CVR-nummer');
  FTerminal := NewLabeledEdit(Self, P, 'Terminal-ID (f.eks. K1)');
  NewButton(Self, P, 'Gem', tbkSuccess, @SaveGeneral, alTop);

  P := Page('Printer & skuffe');
  FPrnMode := NewLabeledCombo(Self, P, 'Printertype', ['Termo 58 mm (ESC/POS)', 'Termo 80 mm (ESC/POS)',
    'A4 (OS-printer)', 'Kun digital kvittering']);
  FPrnName := NewLabeledEdit(Self, P, 'Printer (navn, COMx, /dev/…, file:)');
  FPrnBaud := NewLabeledEdit(Self, P, 'Baudrate (seriel)');
  FDrawerMode := NewLabeledCombo(Self, P, 'Pengeskuffe', ['Ingen', 'Via printerens RJ11', 'Direkte USB/seriel']);
  FDrawerPort := NewLabeledEdit(Self, P, 'Skuffeport (direkte)');
  Row := NewGridPanel(Self, P, 3, alTop);
  NewButton(Self, Row, 'Gem', tbkSuccess, @SavePrinter);
  NewButton(Self, Row, 'Testudskrift', tbkAction, @TestPrint);
  NewButton(Self, Row, 'Test skuffe', tbkAction, @TestDrawer);

  P := Page('Kundedisplay');
  FCDMode := NewLabeledCombo(Self, P, 'Type', ['Intet', '2x20 VFD/LCD (seriel/USB)', 'Sekundær skærm']);
  FCDProtocol := NewLabeledCombo(Self, P, 'Protokol', ['ESC/POS Epson DM-D110', 'CD5220']);
  FCDPort := NewLabeledEdit(Self, P, 'Port (COM3, /dev/ttyUSB0, /dev/cu.…)');
  FCDBaud := NewLabeledEdit(Self, P, 'Baudrate');
  FCDMonitor := NewLabeledEdit(Self, P, 'Skærmnummer (0 = primær)');
  FCDInfo := NewLabel(Self, P, '', alTop);
  FCDIdle1 := NewLabeledEdit(Self, P, 'Velkomst linje 1');
  FCDIdle2 := NewLabeledEdit(Self, P, 'Velkomst linje 2');
  FCDShowQR := NewCheck(Self, P, 'Vis MobilePay-/kvitterings-QR');
  Row := NewGridPanel(Self, P, 2, alTop);
  NewButton(Self, Row, 'Gem og genstart display', tbkSuccess, @SaveDisplay);
  NewButton(Self, Row, 'Send testtekst', tbkAction, @TestDisplay);

  P := Page('Mobilscanner');
  { Kassens adresse vises stort øverst, så mobilen kan kobles på manuelt. }
  FScanAddr := NewLabel(Self, P, '', alTop, True, 16);
  FScanAddr.WordWrap := True;
  FScanStatus := NewLabel(Self, P, '', alTop, True);
  FScanHost := NewLabeledCombo(Self, P, 'IP-adresse til mobiler', []);
  FScanHost.Style := csDropDown;  { kan også tastes manuelt (f.eks. værtsnavn) }
  FEnableHttp := NewCheck(Self, P, 'HTTP aktiv');
  FHttpPort := NewLabeledEdit(Self, P, 'HTTP-port');
  FEnableHttps := NewCheck(Self, P, 'HTTPS aktiv (kræves for kamera i Safari/Chrome)');
  FHttpsPort := NewLabeledEdit(Self, P, 'HTTPS-port');
  Row := NewGridPanel(Self, P, 3, alTop);
  NewButton(Self, Row, 'Start/stop server', tbkNormal, @ToggleScanner);
  NewButton(Self, Row, 'Ny parrings-QR', tbkAction, @NewPairing);
  NewButton(Self, Row, 'Gem indstillinger', tbkSuccess, @SaveScanner);
  FScanURLEdit := NewLabeledEdit(Self, P, 'Parrings-adresse');
  FScanURLEdit.ReadOnly := True;
  FScanQR := TPaintBox.Create(Self);
  FScanQR.Align := alTop;
  FScanQR.Height := S96(300);
  FScanQR.OnPaint := @ScanQRPaint;
  FScanQR.Parent := P;

  P := Page('OCES3 & backup');
  Row := NewGridPanel(Self, P, 3, alTop);
  NewButton(Self, Row, 'Installér .p12/.pfx', tbkNormal, @InstallCert);
  NewButton(Self, Row, 'Backup-adgangsfrase', tbkAction, @SetPassphrase);
  NewButton(Self, Row, 'Krypteret backup nu', tbkSuccess, @BackupNow);
  FCryptoMemo := NewMemo(Self, P, alTop);
  FCryptoMemo.Height := S96(220);

  P := Page('MobilePay');
  FMPMode := NewLabeledCombo(Self, P, 'Tilstand', ['Offline-simulator', 'Online (Vipps MobilePay ePayment)']);
  FMPMerchant := NewLabeledEdit(Self, P, 'Merchant Serial Number');
  FMPClient := NewLabeledEdit(Self, P, 'Client ID');
  FMPSecret := NewLabeledEdit(Self, P, 'Client Secret');
  FMPSecret.PasswordChar := '*';
  FMPSubKey := NewLabeledEdit(Self, P, 'Subscription Key');
  FMPSubKey.PasswordChar := '*';
  FMPFeeBP := NewLabeledEdit(Self, P, 'Gebyr (basispoint, 100 = 1 %)');
  FMPFeeFixed := NewLabeledEdit(Self, P, 'Fast gebyr pr. betaling (kr.)');
  FMPEmergency := NewLabeledEdit(Self, P, 'Nød-MobilePay nummer');
  FMPSim := NewLabeledEdit(Self, P, 'Simulator auto-godkend (sek., 0 = manuel)');
  NewButton(Self, P, 'Gem', tbkSuccess, @SaveMobilePay, alTop);

  Tab := TTabSheet.Create(Self);
  Tab.Caption := 'Brugere / 2FA / QR-badges';
  Tab.PageControl := FPages;
  FUsers := TUsersPanel.CreatePanel(Self, Tab);
end;

function TSettingsTab.Page(const ACaption: String): TScrollBox;
var
  Tab: TTabSheet;
begin
  Tab := TTabSheet.Create(Self);
  Tab.Caption := ACaption;
  Tab.PageControl := FPages;
  Result := NewScrollBox(Self, Tab, alClient);
  Result.ChildSizing.LeftRightSpacing := S96(8);
end;

function TSettingsTab.Allowed: Boolean;
begin
  Result := (GAuth <> nil) and GAuth.HasPermission(permSettings);
  if not Result then
    ShowError('Indstillinger kræver en administrator.');
end;

procedure TSettingsTab.Refresh;
var
  Prn: TPrinterSettings;
  CD: TCustomerDisplayConfig;
  MP: TMobilePayConfig;
  SC: TScannerServerConfig;
begin
  if GDatabase = nil then
    Exit;
  FCompany.Text := GDatabase.GetSetting('company_name', '');
  FAddress.Text := GDatabase.GetSetting('company_address', '');
  FCVR.Text := GDatabase.GetSetting('company_cvr', '');
  FTerminal.Text := TerminalID;
  Prn := LoadPrinterSettings(GDatabase);
  FPrnMode.ItemIndex := Ord(Prn.Mode);
  FPrnName.Text := Prn.PrinterName;
  FPrnBaud.Text := IntToStr(Prn.BaudRate);
  FDrawerMode.ItemIndex := Ord(Prn.DrawerMode);
  FDrawerPort.Text := Prn.DrawerPort;
  CD := LoadCustomerDisplayConfig(GDatabase);
  FCDMode.ItemIndex := Ord(CD.Mode);
  FCDProtocol.ItemIndex := Ord(CD.Protocol);
  FCDPort.Text := CD.PortName;
  FCDBaud.Text := IntToStr(CD.BaudRate);
  FCDMonitor.Text := IntToStr(CD.MonitorIndex);
  FCDIdle1.Text := CD.IdleLine1;
  FCDIdle2.Text := CD.IdleLine2;
  FCDShowQR.Checked := CD.ShowQRCode;
  FCDInfo.Caption := Format('Tilsluttede skærme: %d', [Screen.MonitorCount]);
  SC := LoadScannerConfig(GDatabase);
  FEnableHttp.Checked := SC.EnableHTTP;
  FEnableHttps.Checked := SC.EnableHTTPS;
  FHttpPort.Text := IntToStr(SC.HttpPort);
  FHttpsPort.Text := IntToStr(SC.HttpsPort);
  FillScannerHosts(SC.PublicHost);
  UpdateScannerStatus;
  FCryptoMemo.Text := GCrypto.StatusText + LineEnding + 'Backupmappe: ' + GetBackupDir;
  MP := LoadMobilePayConfig(GDatabase);
  FMPMode.ItemIndex := Ord(MP.Mode);
  FMPMerchant.Text := MP.Api.MerchantSerialNumber;
  FMPClient.Text := MP.Api.ClientID;
  FMPSecret.Text := MP.Api.ClientSecret;
  FMPSubKey.Text := MP.Api.SubscriptionKey;
  FMPFeeBP.Text := IntToStr(MP.FeeBasisPoints);
  FMPFeeFixed.Text := FormatOre(MP.FeeFixedOre);
  FMPEmergency.Text := MP.EmergencyNumber;
  FMPSim.Text := IntToStr(MP.SimulatorApproveSeconds);
  FUsers.Refresh;
end;

procedure TSettingsTab.SaveGeneral(Sender: TObject);
begin
  if not Allowed then
    Exit;
  if Trim(FTerminal.Text) = '' then
  begin
    ShowError('Terminal-ID må ikke være tomt.');
    Exit;
  end;
  GDatabase.SetSetting('company_name', Trim(FCompany.Text));
  GDatabase.SetSetting('company_address', Trim(FAddress.Text));
  GDatabase.SetSetting('company_cvr', Trim(FCVR.Text));
  if Trim(FTerminal.Text) <> TerminalID then
  begin
    GDatabase.SetSetting('terminal_id', UpperCase(Trim(FTerminal.Text)));
    GDatabase.WriteAuditLog(GAuth.CurrentUser.ID, 'TERMINAL_ID_CHANGED', UpperCase(Trim(FTerminal.Text)));
  end;
  ShowInfo('Gemt.');
end;

procedure TSettingsTab.SavePrinter(Sender: TObject);
var
  S: TPrinterSettings;
begin
  if not Allowed then
    Exit;
  S.Mode := TPrinterMode(Max(0, FPrnMode.ItemIndex));
  S.PrinterName := Trim(FPrnName.Text);
  S.BaudRate := StrToIntDef(FPrnBaud.Text, 9600);
  S.DrawerMode := TCashDrawerMode(Max(0, FDrawerMode.ItemIndex));
  S.DrawerPort := Trim(FDrawerPort.Text);
  SavePrinterSettings(GDatabase, S);
  ReloadPrinterServices;
  ShowInfo('Printerindstillinger gemt.');
end;

procedure TSettingsTab.TestPrint(Sender: TObject);
begin
  if (GPrinter <> nil) and not GPrinter.PrintTestPage then
    ShowError('Testudskrift fejlede: ' + GPrinter.LastError);
end;

procedure TSettingsTab.TestDrawer(Sender: TObject);
begin
  if (GPrinter <> nil) and not GPrinter.OpenDrawerLogged(GOps, 'Skuffetest fra Fane 8') then
    ShowError('Skuffeimpuls fejlede: ' + GPrinter.LastError);
end;

procedure TSettingsTab.SaveDisplay(Sender: TObject);
var
  C: TCustomerDisplayConfig;
begin
  if not Allowed then
    Exit;
  C := DefaultCustomerDisplayConfig;
  C.Mode := TCustomerDisplayMode(Max(0, FCDMode.ItemIndex));
  C.Protocol := TCustomerDisplayProtocol(Max(0, FCDProtocol.ItemIndex));
  C.PortName := Trim(FCDPort.Text);
  C.BaudRate := StrToIntDef(FCDBaud.Text, 9600);
  C.MonitorIndex := StrToIntDef(FCDMonitor.Text, 1);
  C.IdleLine1 := FCDIdle1.Text;
  C.IdleLine2 := FCDIdle2.Text;
  C.ShowQRCode := FCDShowQR.Checked;
  SaveCustomerDisplayConfig(GDatabase, C);
  OpenCustomerDisplay;
  if (GCustomerDisplay <> nil) and (GCustomerDisplay.Warnings.Count > 0) then
    ShowError(GCustomerDisplay.Warnings.Text);
end;

procedure TSettingsTab.TestDisplay(Sender: TObject);
begin
  if GCustomerDisplay = nil then
    ShowError('Kundedisplay er ikke aktiveret.')
  else
    GCustomerDisplay.ShowText('Test ÆØÅ æøå', FormatDisplayLine('Total', '123,45'));
end;

procedure TSettingsTab.UpdateScannerStatus;
var
  Cfg: TScannerServerConfig;
  Host, Txt: String;
  All: TStringArray;
begin
  if GScannerServer = nil then
    Exit;
  if GScannerServer.Running then
    FScanStatus.Caption := Format('Kører (HTTPS: %s) — %d enheder parret, %d scanninger, %d afvist',
      [BoolToStr(GScannerServer.HTTPSRunning, 'ja', 'nej'), GScannerServer.SessionCount,
       GScannerServer.AcceptedScans, GScannerServer.RejectedRequests])
  else
    FScanStatus.Caption := 'Stoppet. ' + GScannerServer.LastError;
  Cfg := GScannerServer.Config;
  Host := Cfg.PublicHost;
  if Host = '' then
    Host := DetectLocalIPAddress;
  { [FR-NET-001] Fuld adresse, som mobilen skal bruge på samme net/Wi-Fi. }
  Txt := 'Kassens IP-adresse: ' + Host;
  if Cfg.EnableHTTP then
    Txt := Txt + LineEnding + Format('HTTP:  http://%s:%d', [Host, Cfg.HttpPort]);
  if Cfg.EnableHTTPS then
    Txt := Txt + LineEnding + Format('HTTPS: https://%s:%d', [Host, Cfg.HttpsPort]);
  All := ListLocalIPv4Addresses;
  if Length(All) > 1 then
    Txt := Txt + LineEnding + 'Øvrige adresser på denne maskine: ' + String.Join(', ', All);
  FScanAddr.Caption := Txt;
  if FScanURL <> '' then
    FScanURLEdit.Text := FScanURL
  else
    FScanURLEdit.Text := 'Start serveren for at få en parrings-adresse med engangskode';
  FScanQR.Invalidate;
end;

{ Udfylder IP-valget: "Automatisk (<ip>)" + alle lokale IPv4-adresser. }
procedure TSettingsTab.FillScannerHosts(const APublicHost: String);
var
  IP: String;
begin
  FScanHost.Items.Clear;
  FScanHost.Items.Add('Automatisk (' + DetectLocalIPAddress + ')');
  for IP in ListLocalIPv4Addresses do
    FScanHost.Items.Add(IP);
  if APublicHost = '' then
    FScanHost.ItemIndex := 0
  else
    FScanHost.Text := APublicHost;
end;

procedure TSettingsTab.ToggleScanner(Sender: TObject);
begin
  if not Allowed then
    Exit;
  if GScannerServer.Running then
  begin
    GScannerServer.Stop;
    FScanURL := '';
  end
  else if GScannerServer.Start then
    NewPairing(Sender)
  else
    ShowError('Serveren kunne ikke starte: ' + GScannerServer.LastError);
  UpdateScannerStatus;
end;

{ [FR-NET-001] Engangstoken (10 min.) i parrings-QR'en. }
procedure TSettingsTab.NewPairing(Sender: TObject);
begin
  if not GScannerServer.Running then
    Exit;
  GScannerServer.NewPairingToken;
  FScanURL := GScannerServer.PairingURL(GScannerServer.HTTPSRunning);
  UpdateScannerStatus;
end;

procedure TSettingsTab.SaveScanner(Sender: TObject);
begin
  if not Allowed then
    Exit;
  GDatabase.SetSetting('scanner_http_port', IntToStr(StrToIntDef(FHttpPort.Text, 8080)));
  GDatabase.SetSetting('scanner_https_port', IntToStr(StrToIntDef(FHttpsPort.Text, 8443)));
  GDatabase.SetSetting('scanner_enable_http', BoolToStr(FEnableHttp.Checked, '1', '0'));
  GDatabase.SetSetting('scanner_enable_https', BoolToStr(FEnableHttps.Checked, '1', '0'));
  { Index 0 = automatisk (tom indstilling); ellers den valgte/tastede adresse. }
  if (FScanHost.ItemIndex = 0) or (Trim(FScanHost.Text) = '') or
    (FScanHost.Text = FScanHost.Items[0]) then
    GDatabase.SetSetting('scanner_public_host', '')
  else
    GDatabase.SetSetting('scanner_public_host', Trim(FScanHost.Text));
  { Ny serverinstans med de nye porte (stoppes først). }
  FreeAndNil(GScannerServer);
  GScannerServer := TScannerServer.Create(GBarcode, LoadScannerConfig(GDatabase));
  FScanURL := '';
  UpdateScannerStatus;
end;

procedure TSettingsTab.ScanQRPaint(Sender: TObject);
var
  R: TRect;
  Side: Integer;
begin
  R := FScanQR.ClientRect;
  FScanQR.Canvas.Brush.Color := clWhite;
  FScanQR.Canvas.FillRect(R);
  if FScanURL = '' then
    Exit;
  Side := Min(R.Right, R.Bottom);
  DrawQRText(FScanQR.Canvas, Rect(0, 0, Side, Side), FScanURL);
end;

procedure TSettingsTab.InstallCert(Sender: TObject);
var
  D: TOpenDialog;
  Pw: String;
begin
  if (GAuth = nil) or not GAuth.HasPermission(permManageCertificates) then
  begin
    ShowError('Certifikater kræver en administrator.');
    Exit;
  end;
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'OCES3 PKCS#12 (*.p12;*.pfx)|*.p12;*.pfx';
    Pw := '';
    if D.Execute and TouchInputText('OCES3-certifikat', 'Certifikatets adgangskode:', Pw, True) then
    begin
      if GCrypto.InstallProductionCertificate(D.FileName, Pw) then
      begin
        GCrypto.AttachToJournal;
        ShowInfo('OCES3-certifikatet er installeret og signerer nu journalen.');
      end
      else
        ShowError('Certifikatet kunne ikke installeres: ' + GCrypto.OpenSSLError);
    end;
  finally
    D.Free;
  end;
  FCryptoMemo.Text := GCrypto.StatusText;
end;

procedure TSettingsTab.SetPassphrase(Sender: TObject);
var
  P: String;
begin
  if not Allowed then
    Exit;
  P := '';
  if TouchInputText('Backup', 'Ny adgangsfrase til krypteret backup (mindst 12 tegn):', P, True) then
    if Length(P) < 12 then
      ShowError('Adgangsfrasen skal være mindst 12 tegn.')
    else
    begin
      GCrypto.SetBackupPassphrase(P);
      ShowInfo('Adgangsfrasen er gemt. Opbevar den sikkert — uden den kan backup ikke gendannes.');
    end;
end;

procedure TSettingsTab.BackupNow(Sender: TObject);
begin
  if not Allowed then
    Exit;
  Screen.Cursor := crHourGlass;
  try
    try
      FCryptoMemo.Lines.Add('Backup: ' + GCrypto.CreateEncryptedBackup('', 'MANUAL'));
    except
      on E: Exception do
        ShowError('Backup fejlede: ' + E.Message);
    end;
  finally
    Screen.Cursor := crDefault;
  end;
end;

procedure TSettingsTab.SaveMobilePay(Sender: TObject);
var
  C: TMobilePayConfig;
  Fixed: Int64;
begin
  if not Allowed then
    Exit;
  C := LoadMobilePayConfig(GDatabase);
  C.Mode := TMobilePayMode(Max(0, FMPMode.ItemIndex));
  C.Api.MerchantSerialNumber := Trim(FMPMerchant.Text);
  C.Api.ClientID := Trim(FMPClient.Text);
  C.Api.ClientSecret := Trim(FMPSecret.Text);
  C.Api.SubscriptionKey := Trim(FMPSubKey.Text);
  C.FeeBasisPoints := StrToIntDef(FMPFeeBP.Text, 100);
  if ParseOre(FMPFeeFixed.Text, Fixed) then
    C.FeeFixedOre := Fixed;
  C.EmergencyNumber := Trim(FMPEmergency.Text);
  C.SimulatorApproveSeconds := StrToIntDef(FMPSim.Text, 0);
  SaveMobilePayConfig(GDatabase, C);
  GMobilePay.LoadConfig;
  ShowInfo('MobilePay-indstillinger gemt.');
end;

procedure TSettingsTab.TechMenuClick(Sender: TObject);
begin
  ShowTechnicianMenu;
end;

end.

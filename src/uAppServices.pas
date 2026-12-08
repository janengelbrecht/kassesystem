{ ==============================================================================
  uAppServices.pas — Opstart/nedlukning af kassens tjenester og driftstilstand
  SRS-POS-LZR-2026-V1.3 · [FR-DEM-001] [LEG-TRN-001] [LEG-CHN-001] [FR-RPT-002]
                          [FR-RPT-004] [ARK-MOD-001]

  Samler de globale tjenester, som både .lpr og GUI'en (Fase 5) bruger, så
  hovedvinduet kan skifte driftstilstand uden genstart ("1-klik Demo-start"):
    GDatabase/GOps (uDatabaseOps), GCrypto, GAuth, GBarcode, GMobilePay,
    GScannerServer (Fase 2–3) samt GDesigner/GPrinter og GCustomerDisplay
    (Fase 4).
  SwitchOperatingMode lukker alt ned i omvendt rækkefølge, åbner den rigtige
  database (pos_prod.db eller en frisk, isoleret pos_demo.db) og starter
  tjenesterne igen. Træningstilstand bruger produktionsdatabasen med
  GOps.TrainingMode = True (TRAINING_SALE, ingen lager/omsætning).
  ============================================================================== }
unit uAppServices;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, Dialogs, sqldb, uTypes, uMoneyTime, uDatabase, uDatabaseOps, uAuthPrimitives,
  uSecurityAuth, uCryptoOCES, uBarcodeDecoder, uPaymentMobilePay, uScannerNet, uScannerServer,
  uReceiptData, uReceiptDesigner, uReceiptPrinter, uCustomerDisplay, uDisplayVFD;

var
  { Delt bonmotor og printer (Fane 1, 5, 7 og Teknikermenu). }
  GDesigner: TReceiptDesigner = nil;
  GPrinter: TReceiptPrinter = nil;
  { Aktuel driftstilstand (omProduction, omTraining, omDemo). }
  GAppMode: TOperatingMode = omProduction;

{ Åbner database og alle tjenester for den valgte tilstand (kaldes fra .lpr). }
procedure StartApplicationServices(AMode: TOperatingMode);
{ Lukker alle tjenester og databasen (omvendt rækkefølge). }
procedure StopApplicationServices;
{ 1-klik skift: Produktion / Træning / Demo (Demo nulstilles altid). }
procedure SwitchOperatingMode(AMode: TOperatingMode);
{ Genindlæser printer- og bonskabelon efter ændringer i Fane 7/8. }
procedure ReloadPrinterServices;
{ Åbner/lukker kundedisplayet efter cd_*-indstillingerne (kræver kørende LCL). }
procedure OpenCustomerDisplay;
procedure CloseCustomerDisplay;
{ Trænings-/demo-markering videregives til kundedisplayet. }
procedure SyncCustomerDisplayMode;

{ ---------- Små opslag til GUI ---------- }
function ShopName: String;
function TerminalID: String;
function EffectiveMode: TOperatingMode;
function OperatingModeCaption(AMode: TOperatingMode): String;
{ Bondata fra journalen med kasserernavn og demo-markering udfyldt. }
function LoadReceiptData(const AReceiptNo: String): TReceiptData;
{ Udskriver bon (eller digital HTML) og returnerer fejltekst ('' = OK). }
function PrintJournalReceipt(const AReceiptNo: String): String;

{ ---------- Fælles scanning og opslag til fanerne ---------- }
{ OS-kamera (ffmpeg/fswebcam/imagesnap) -> DispatchCode i aktiv kontekst. }
procedure ScanCameraInteractive;
{ Filvælger (PNG/JPG/BMP) -> dekodning -> DispatchCode i aktiv kontekst. }
procedure ScanImageInteractive;
{ Fylder en combobox fra SQL (kolonne 0 = id i Objects, kolonne 1 = tekst). }
procedure FillComboFromQuery(ACombo: TComboBox; const ASQL: String; const AArgs: array of const);

implementation

{ [LEG-CHN-001] [LEG-CLK-001] [SEC-AUT-001] Samme rækkefølge som Fase 2–3:
  OpenSSL 3 -> certifikat -> journal-signer -> urkontrol -> brugerstyring ->
  stregkoder -> MobilePay -> mobilscanner (startes først fra Fane 8). }
procedure InitializeSecurityServices;
begin
  GCrypto := TOCESCryptoManager.Create(GOps);
  if GCrypto.InitializeOpenSSL then
    GCrypto.EnsureSigningCertificate;
  GCrypto.AttachToJournal;
  GCrypto.CheckClock;
  GAuth := TSecurityAuth.Create(GOps);
  ProtectFile(GDatabase.DbPath);
  GBarcode := TBarcodeService.Create(GOps);
  GBarcode.AutoBadgeLogin := True;
  GMobilePay := TMobilePayClient.Create(GDatabase);
  GScannerServer := TScannerServer.Create(GBarcode, LoadScannerConfig(GDatabase));
end;

procedure FinalizeSecurityServices;
begin
  FreeAndNil(GScannerServer);
  FreeAndNil(GMobilePay);
  FreeAndNil(GBarcode);
  if GCrypto <> nil then
    GCrypto.DetachFromJournal;
  FreeAndNil(GAuth);
  FreeAndNil(GCrypto);
end;

procedure ReloadPrinterServices;
begin
  FreeAndNil(GPrinter);
  if GDesigner = nil then
    GDesigner := TReceiptDesigner.Create;
  GDesigner.LoadTemplate(GDatabase);
  GPrinter := TReceiptPrinter.Create(GDesigner, LoadPrinterSettings(GDatabase));
  { Bonmotoren skal kende papirbredden (384/576 dots) fra printerindstillingen. }
  if GPrinter.Settings.Mode in [pmThermal58mm, pmThermal80mm] then
    GDesigner.PrinterMode := GPrinter.Settings.Mode
  else
    GDesigner.PrinterMode := pmThermal80mm;
end;

procedure StartApplicationServices(AMode: TOperatingMode);
begin
  EnsureDataDirectories;
  OpenApplicationDatabase(AMode);
  GAppMode := AMode;
  InitializeSecurityServices;
  ReloadPrinterServices;
end;

procedure StopApplicationServices;
begin
  { Mobilscanner-serveren stoppes før databasen lukkes (ingen hængende tråde). }
  if (GScannerServer <> nil) and GScannerServer.Running then
    GScannerServer.Stop;
  CloseCustomerDisplay;
  FreeAndNil(GPrinter);
  FreeAndNil(GDesigner);
  FinalizeSecurityServices;
  CloseApplicationDatabase;
end;

procedure SwitchOperatingMode(AMode: TOperatingMode);
var
  HadDisplay: Boolean;
begin
  HadDisplay := GCustomerDisplay <> nil;
  if GAuth <> nil then
    GAuth.Logout;
  StopApplicationServices;
  { [FR-DEM-001] omDemo genskaber altid pos_demo.db fra bunden; prod røres ikke. }
  StartApplicationServices(AMode);
  if HadDisplay then
    OpenCustomerDisplay;
end;

procedure OpenCustomerDisplay;
var
  Cfg: TCustomerDisplayConfig;
begin
  CloseCustomerDisplay;
  if GDatabase = nil then
    Exit;
  Cfg := LoadCustomerDisplayConfig(GDatabase);
  if Cfg.Mode = cdmNone then
    Exit;
  GCustomerDisplay := TCustomerDisplayManager.Create(Cfg, EffectiveMode, ShopName, GDatabase);
  GCustomerDisplay.Open(True);
end;

procedure CloseCustomerDisplay;
begin
  FreeAndNil(GCustomerDisplay);
end;

procedure SyncCustomerDisplayMode;
begin
  if GCustomerDisplay = nil then
    Exit;
  GCustomerDisplay.OperatingMode := EffectiveMode;
  if GCustomerDisplay.Form <> nil then
    case EffectiveMode of
      omTraining: GCustomerDisplay.Form.SetBanner(MARKER_TRAINING);
      omDemo: GCustomerDisplay.Form.SetBanner(MARKER_DEMO);
    else
      GCustomerDisplay.Form.SetBanner('');
    end;
  GCustomerDisplay.ShowIdle;
end;

function ShopName: String;
begin
  if GDatabase = nil then
    Exit(APP_NAME);
  Result := GDatabase.GetSetting('company_name', APP_NAME);
end;

function TerminalID: String;
begin
  if GDatabase = nil then
    Exit(DEFAULT_TERMINAL_ID);
  Result := GDatabase.GetSetting('terminal_id', DEFAULT_TERMINAL_ID);
end;

function EffectiveMode: TOperatingMode;
begin
  { Træningsknappen i Fane 1 kan slå træning til i produktionsdrift. }
  if GAppMode = omDemo then
    Result := omDemo
  else if (GOps <> nil) and GOps.TrainingMode then
    Result := omTraining
  else
    Result := omProduction;
end;

function OperatingModeCaption(AMode: TOperatingMode): String;
begin
  case AMode of
    omTraining: Result := 'TRÆNINGSTILSTAND — salg tæller ikke';
    omDemo: Result := 'DEMO-TILSTAND — isoleret demodatabase';
  else
    Result := 'Produktion';
  end;
end;

function LoadReceiptData(const AReceiptNo: String): TReceiptData;
begin
  Result := ReceiptDataFromJournal(GDatabase, AReceiptNo);
  Result.IsDemo := GAppMode = omDemo;
  if (GAuth <> nil) and (Result.CashierName = '') then
    Result.CashierName := GAuth.CurrentUser.FullName;
end;

function PrintJournalReceipt(const AReceiptNo: String): String;
begin
  Result := '';
  if (GPrinter = nil) or (AReceiptNo = '') then
    Exit('Ingen printer konfigureret.');
  try
    if not GPrinter.PrintReceipt(LoadReceiptData(AReceiptNo)) then
      Result := GPrinter.LastError;
  except
    on E: Exception do
      Result := E.Message;
  end;
end;


procedure ScanCameraInteractive;
var
  R: TScanResult;
  Err: String;
begin
  Screen.Cursor := crHourGlass;
  try
    if not GBarcode.ScanFromCamera(R, Err) then
      MessageDlg(APP_NAME, 'Kamerascanning: ' + Err, mtError, [mbOK], 0);
  finally
    Screen.Cursor := crDefault;
  end;
end;

procedure ScanImageInteractive;
var
  D: TOpenDialog;
  R: TScanResult;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'Billeder (*.png;*.jpg;*.jpeg;*.bmp)|*.png;*.jpg;*.jpeg;*.bmp';
    if D.Execute and not GBarcode.ScanImageFile(D.FileName, R) then
      MessageDlg(APP_NAME, 'Ingen QR-kode eller Code-128 fundet i billedet.', mtError, [mbOK], 0);
  finally
    D.Free;
  end;
end;

procedure FillComboFromQuery(ACombo: TComboBox; const ASQL: String; const AArgs: array of const);
var
  Q: TSQLQuery;
begin
  ACombo.Items.Clear;
  Q := GDatabase.OpenQuery(ASQL, AArgs);
  try
    while not Q.EOF do
    begin
      ACombo.Items.AddObject(Q.Fields[1].AsString, TObject(PtrInt(Q.Fields[0].AsLargeInt)));
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

end.

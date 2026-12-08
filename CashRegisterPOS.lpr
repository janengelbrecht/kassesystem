{ ==============================================================================
  CashRegisterPOS.lpr — Hovedprogram (SRS-POS-LZR-2026-V1.3)
  [ARK-SYS-001] [ARK-SYS-003] [UI-ARC-001] [FR-DEM-001] [FR-TEC-001]

  Kommandolinje:
    CashRegisterPOS               Produktionsdrift (data/pos_prod.db)
    CashRegisterPOS --demo        Frisk, isoleret demodatabase (data/pos_demo.db)
    CashRegisterPOS --training    Træningstilstand på produktionsdatabasen
    CashRegisterPOS --selftest    Headless systemtjek; exit-kode 0 = bestået, 1 = fejl

  Fase-status: Fase 1–4 leverer datalag, sikkerhed, stregkoder, MobilePay,
  mobilscanner-server, Bon-editor, ESC/POS-printer, kundedisplay og eksport.
  Fase 5 leverer den 100 % kodebaserede LCL-GUI (uMainForm + 8 fane-builders).
  Tjenesterne startes/stoppes af uAppServices, så GUI'en kan skifte mellem
  produktion, træning og demo uden genstart (1-klik Demo-start).
  --selftest afvikler TSystemSelfTest (uSystemSelfTest) med alle 15 delsystemer
  [ST-01..ST-15] i isolerede temp-databaser og skriver rapporten til exports/.
  ============================================================================== }
program CashRegisterPOS;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  Interfaces, Forms, Classes, SysUtils,
  uTypes, uMoneyTime, uHashUtils, uDatabase, uJournal, uOpsCatalog, uOpsSales,
  uDatabaseOps, uDemoSeed, uAES256, uOpenSSL3, uAuthPrimitives, uSecurityAuth,
  uCryptoOCES, uReedSolomon, uQRCore, uQRCode, uQRDecode, uCode128, uBarcodeImaging,
  uBarcodeDecoder, uMobilePayAPI, uMobilePayWorker, uPaymentMobilePay, uScannerWebClient,
  uScannerNet, uScannerServer, uSelfTestPhase3, uCustomerDisplay, uReceiptDesigner,
  uDisplayVFD, uReceiptData, uDitherImaging, uReceiptRender, uPrinterPorts, uReceiptPrinter,
  uAccountingVouchers, uExportAccounting, uEInvoiceUBL, uExportReports, uSelfTestCore,
  uSelfTestPhase4, uSystemSelfTest, uTouchControls, uTouchHelpers, uAppServices, uPOSDialogs,
  uPOSReturnPark, uPOSCart, uTabPOS, uTabKitchenCatalog, uTabStockZReport, uTabAccountingEdit,
  uTabReceiptEditor, uTechnicianMenu, uSettingsUsers, uTabSettingsTech, uMainForm;

{$R *.res}

var
  ConsoleReady: Boolean = False;

{ Gør konsoludskrift mulig fra en GUI-applikation (Windows: forælderens konsol). }
procedure InitConsoleOutput;
begin
  {$IFDEF WINDOWS}
  if AttachConsole(DWORD(-1)) then
  begin
    AssignFile(Output, 'CONOUT$');
    Rewrite(Output);
    ConsoleReady := True;
  end;
  {$ELSE}
  ConsoleReady := True;
  {$ENDIF}
end;

{ Skriver én linje til konsollen, hvis der er en (fejl ignoreres). }
procedure ConsoleLine(const AText: String);
begin
  if ConsoleReady then
  try
    WriteLn(AText);
  except
    ConsoleReady := False;
  end;
end;

{ Live-fremdrift fra TSystemSelfTest: én linje pr. kontrol. }
procedure PrintProgress(const AItem: TSelfTestItemResult);
const
  MARK: array[Boolean] of String = ('[FAIL]', '[PASS]');
begin
  ConsoleLine(Format('%s %s  %s', [MARK[AItem.Passed], AItem.TestCode, AItem.Description]));
  if (not AItem.Passed) and (AItem.Details <> '') then
    ConsoleLine('       ' + AItem.Details);
end;

function HasParam(const AName: String): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if SameText(ParamStr(I), AName) then
      Exit(True);
end;

{ [FR-TEC-001] Headless systemtjek af ST-01..ST-15: exit-kode 0 ved 100 % bestået,
  ellers 1. Kører i egen funktion, så alle midlertidige objekter frigives før Halt. }
function RunSelfTestMode: Integer;
var
  Test: TSystemSelfTest;
  Summary: TStringList;
  I: Integer;
begin
  InitConsoleOutput;
  ConsoleLine(APP_NAME + ' ' + APP_VERSION + ' — systemtjek ST-01..ST-15 ' + CETNowStr);
  Test := TSystemSelfTest.Create(DefaultSelfTestDir);
  Summary := TStringList.Create;
  try
    Test.ProgressProc := @PrintProgress;
    Test.Run;
    EnsureDataDirectories;
    Test.SaveReport(GetExportDir + 'selftest_report.txt');
    { Delsystemoversigt og slutresultat (de sidste linjer i rapporten). }
    Test.WriteReport(Summary);
    for I := 0 to Summary.Count - 1 do
      if (Pos('Delsystemer:', Summary[I]) = 1) or (Pos('  ST-', Summary[I]) = 1) or
        (Pos('Resultat:', Summary[I]) = 1) then
        ConsoleLine(Summary[I]);
    if (Test.FailureCount = 0) and (Test.PassedSubsystemCount = Length(SELFTEST_SUBSYSTEMS)) then
      Result := 0
    else
      Result := 1;
  finally
    Summary.Free;
    Test.Free;
  end;
end;

begin
  if HasParam('--selftest') then
    Halt(RunSelfTestMode);

  { [UI-ARC-001] High-DPI/Retina: LCL skalerer efter skærmens DPI. }
  RequireDerivedFormResource := True;
  Application.Title := APP_NAME;
  Application.Scaled := True;
  Application.Initialize;

  { [ARK-SYS-003] Datarod (portabel ./data/ eller OS-konfigurationsmappe) og
    tjenester: database, OpenSSL 3/OCES3, brugerstyring, stregkoder, MobilePay,
    mobilscanner-server, bonmotor og printer (uAppServices). }
  if HasParam('--demo') then
    StartApplicationServices(omDemo)
  else if HasParam('--training') then
    StartApplicationServices(omTraining)
  else
    StartApplicationServices(omProduction);
  try
    { [UI-ARC-001] Hovedvinduet bygges 100 % i kode (uMainForm.BuildUI). }
    Application.CreateForm(TMainForm, MainForm);
    Application.Run;
  finally
    StopApplicationServices;
  end;
end.

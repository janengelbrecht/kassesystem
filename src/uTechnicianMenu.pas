{ ==============================================================================
  uTechnicianMenu.pas — Skjult Teknikermenu (Ctrl/Cmd+Shift+T)
  SRS-POS-LZR-2026-V1.3 · [FR-TEC-002] [FR-TEC-001] [FR-RPT-002..004] [FR-NET-001]
                          [FR-DEM-001] [LEG-CHN-001] [SEC-ROL-001]

  Under-unit til uTabSettingsTech ([ARK-MOD-001]). Kun for rvTechnician
  (permTechnicianMenu). Kodebaseret TTechnicianForm med faner:
  1. Systemtjek: 1-klik TSystemSelfTest (ST-01..ST-15) med live fremdrift,
     grøn/rød delsystemoversigt og rapport (gemmes i exports/).
  2. Hardware: ESC/POS-testside, skuffetest (DRAWER_OPEN), "Send testtekst til
     kundedisplay" (CP865 + 2x20) med visning af de rå bytes.
  3. OpenSSL-inspektør: bibliotek, version, søgestier, certifikat og datarod.
  4. Read-only SQLite-konsol: kun én SELECT/PRAGMA/EXPLAIN/WITH-sætning, og
     forbindelsen sættes i PRAGMA query_only = ON under kørslen.
  5. Serverlog (mobilscanner) og seneste audit_log.
  6. Demo-nulstilling (genskaber pos_demo.db) / skift til demo.
  ============================================================================== }
unit uTechnicianMenu;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, ComCtrls,
  sqldb, DB, uTypes, uMoneyTime, uDatabaseOps, uAuthPrimitives, uSecurityAuth, uOpenSSL3,
  uCryptoOCES, uScannerServer, uDisplayVFD, uCustomerDisplay, uSystemSelfTest, uAppServices,
  uTouchControls, uTouchHelpers;

var
  { Kaldes efter demo-nulstilling, så hovedvinduet kan genindlæse alle faner. }
  GOnOperatingModeChanged: TNotifyEvent = nil;

{ Åbner Teknikermenuen modalt (kræver permTechnicianMenu). }
procedure ShowTechnicianMenu;

implementation

type
  TTechnicianForm = class(TForm)
  private
    FPages: TPageControl;
    FSubsystems, FSQLGrid: TTouchGrid;
    FReport, FInspector, FSQL, FLog: TMemo;
    FLine1, FLine2: TEdit;
    FBytes: TLabel;
    FTest: TSystemSelfTest;
    function NewPage(const ACaption: String): TTabSheet;
    procedure SelfTestProgress(Sender: TObject; const AItem: TSelfTestItemResult);
    procedure RunSelfTest(Sender: TObject);
    procedure PrintTest(Sender: TObject);
    procedure DrawerTest(Sender: TObject);
    procedure DisplayTest(Sender: TObject);
    procedure LoadInspector;
    procedure RunSQL(Sender: TObject);
    procedure LoadLogs(Sender: TObject);
    procedure DemoReset(Sender: TObject);
  public
    constructor CreateMenu;
  end;

function TTechnicianForm.NewPage(const ACaption: String): TTabSheet;
begin
  Result := TTabSheet.Create(Self);
  Result.Caption := ACaption;
  Result.PageControl := FPages;
end;

constructor TTechnicianForm.CreateMenu;
var
  P: TTabSheet;
  Row: TPanel;
  I: Integer;
begin
  inherited CreateNew(nil);
  Caption := 'Teknikermenu — ' + APP_NAME + ' ' + APP_VERSION;
  Position := poScreenCenter;
  Width := S96(1100);
  Height := S96(760);
  NewButton(Self, Self, 'Luk', tbkAction, nil, alBottom).ModalResult := mrClose;
  FPages := TPageControl.Create(Self);
  FPages.Align := alClient;
  FPages.Font.Size := 12;
  FPages.Parent := Self;

  P := NewPage('Systemtjek');
  NewButton(Self, P, 'Kør systemtjek (ST-01..ST-15)', tbkPayment, @RunSelfTest, alTop);
  FSubsystems := NewGrid(Self, P, ['Delsystem', 'Modul', 'Beskrivelse', 'Kontroller', 'Status'], alLeft);
  FSubsystems.Width := S96(620);
  for I := Low(SELFTEST_SUBSYSTEMS) to High(SELFTEST_SUBSYSTEMS) do
    FSubsystems.AddRow([SELFTEST_SUBSYSTEMS[I].Code, SELFTEST_SUBSYSTEMS[I].Module,
      SELFTEST_SUBSYSTEMS[I].Title, '0', 'Ikke kørt'], I);
  FSubsystems.FitColumns;
  FReport := NewMemo(Self, P, alClient);

  P := NewPage('Hardware');
  Row := NewGridPanel(Self, P, 2, alTop);
  NewButton(Self, Row, 'ESC/POS testudskrift', tbkNormal, @PrintTest);
  NewButton(Self, Row, 'Skuffetest (RJ11-impuls)', tbkNormal, @DrawerTest);
  FLine1 := NewLabeledEdit(Self, P, 'Kundedisplay linje 1', 'Test ÆØÅ æøå');
  FLine2 := NewLabeledEdit(Self, P, 'Kundedisplay linje 2', FormatDisplayLine('Total', '1.234,50'));
  NewButton(Self, P, 'Send testtekst til kundedisplay', tbkSuccess, @DisplayTest, alTop);
  FBytes := NewLabel(Self, P, '', alTop);
  FBytes.Font.Name := 'Courier New';

  P := NewPage('OpenSSL-inspektør');
  FInspector := NewMemo(Self, P, alClient);

  P := NewPage('SQLite-konsol (read-only)');
  FSQL := NewMemo(Self, P, alTop, False);
  FSQL.Height := S96(90);
  FSQL.Text := 'SELECT entry_id, receipt_no, event_type, total_incl_vat_ore, timestamp ' +
    'FROM electronic_journal ORDER BY entry_id DESC LIMIT 50';
  NewButton(Self, P, 'Kør forespørgsel', tbkNormal, @RunSQL, alTop);
  FSQLGrid := NewGrid(Self, P, ['Resultat']);

  P := NewPage('Serverlog & audit');
  NewButton(Self, P, 'Opdatér', tbkNormal, @LoadLogs, alTop);
  FLog := NewMemo(Self, P, alClient);

  P := NewPage('Demo');
  NewLabel(Self, P, 'Demo-mode bruger en isoleret pos_demo.db med historiske salg, retur, ' +
    'delbetaling, køkkenordrer, udlæg og Z-rapport. Produktionsdatabasen røres aldrig.', alTop);
  NewButton(Self, P, 'Nulstil / start demo-database', tbkDanger, @DemoReset, alTop);

  LoadInspector;
  LoadLogs(nil);
end;

procedure TTechnicianForm.SelfTestProgress(Sender: TObject; const AItem: TSelfTestItemResult);
begin
  FReport.Lines.Add(Format('%s %s  %s %s', [IfThen(AItem.Passed, '[PASS]', '[FAIL]'),
    AItem.TestCode, AItem.Description, IfThen(AItem.Passed, '', '— ' + AItem.Details)]));
  Application.ProcessMessages;
end;

{ [FR-TEC-001] 1-klik systemtjek i isolerede temp-databaser. }
procedure TTechnicianForm.RunSelfTest(Sender: TObject);
var
  I: Integer;
  Code: String;
  OK: Boolean;
begin
  FReport.Clear;
  FTest := TSystemSelfTest.Create(DefaultSelfTestDir);
  Screen.Cursor := crHourGlass;
  try
    FTest.OnProgress := @SelfTestProgress;
    FTest.Run;
    for I := 1 to FSubsystems.RowCount - 1 do
    begin
      Code := FSubsystems.Cells[0, I];
      OK := FTest.SubsystemPassed(Code);
      FSubsystems.Cells[3, I] := IntToStr(FTest.CheckCount(Code));
      FSubsystems.Cells[4, I] := IfThen(OK, 'BESTÅET', 'FEJL');
      FSubsystems.RowColor[I] := IfThen(OK, CLR_GREEN, CLR_RED);
    end;
    FSubsystems.Invalidate;
    FReport.Clear;
    FTest.WriteReport(FReport.Lines);
    FTest.SaveReport(GetExportDir + 'selftest_report.txt');
    FReport.Lines.Add('Rapport gemt: ' + GetExportDir + 'selftest_report.txt');
  finally
    Screen.Cursor := crDefault;
    FreeAndNil(FTest);
  end;
end;

procedure TTechnicianForm.PrintTest(Sender: TObject);
begin
  if (GPrinter <> nil) and not GPrinter.PrintTestPage then
    ShowError('ESC/POS-test fejlede: ' + GPrinter.LastError);
end;

procedure TTechnicianForm.DrawerTest(Sender: TObject);
begin
  if (GPrinter <> nil) and not GPrinter.OpenDrawerLogged(GOps, 'Skuffetest fra Teknikermenu') then
    ShowError('Skuffeimpuls fejlede: ' + GPrinter.LastError);
end;

procedure TTechnicianForm.DisplayTest(Sender: TObject);
var
  Raw: RawByteString;
  Hex: String;
  I: Integer;
begin
  if GCustomerDisplay <> nil then
  begin
    GCustomerDisplay.ShowText(FLine1.Text, FLine2.Text);
    Raw := GCustomerDisplay.LastBytes;
    if GCustomerDisplay.Warnings.Count > 0 then
      ShowError(GCustomerDisplay.Warnings.Text);
  end
  else
    Raw := BuildVFDFrame(cdpEscPosEpson, FLine1.Text, FLine2.Text, True);
  Hex := '';
  for I := 1 to Min(Length(Raw), 64) do
    Hex := Hex + IntToHex(Ord(Raw[I]), 2) + ' ';
  FBytes.Caption := Format('[%s] [%s]  CP865-bytes: %s', [FitDisplayText(FLine1.Text),
    FitDisplayText(FLine2.Text), Hex]);
end;

procedure TTechnicianForm.LoadInspector;
var
  S: TStrings;
  Path: String;
begin
  S := FInspector.Lines;
  S.Clear;
  S.Add('OpenSSL 3 indlæst: ' + BoolToStr(OpenSSL3Loaded, 'ja', 'nej'));
  S.Add('Bibliotek: ' + OpenSSL3LibraryPath);
  S.Add('Version: ' + OpenSSL3VersionText);
  S.Add('Søgestier:');
  for Path in OpenSSL3CandidatePaths do
    S.Add('  ' + Path + IfThen(FileExists(Path), '  (findes)', ''));
  S.Add('');
  S.Add(GCrypto.StatusText);
  if GCrypto.OpenSSLError <> '' then
    S.Add('Seneste fejl: ' + GCrypto.OpenSSLError);
  S.Add('Certifikatfil: ' + GCrypto.Certificate.FilePath);
  S.Add('Udsteder: ' + GCrypto.Certificate.Issuer);
  S.Add('');
  S.Add('Dansk normaltid (CET): ' + CETNowStr);
  S.Add('Datarod: ' + GetDataRootDir + IfThen(IsPortableMode, '  (portabel)', '  (OS-konfigurationsmappe)'));
  S.Add('Database: ' + GDatabase.DbPath + Format('  (%d bytes, journal_mode=%s)',
    [GDatabase.DatabaseFileSize, GDatabase.GetPragma('journal_mode')]));
  S.Add('Journalposter: ' + IntToStr(GOps.Journal.EntryCount));
end;

{ Read-only: én sætning, whitelist af nøgleord og PRAGMA query_only = ON. }
procedure TTechnicianForm.RunSQL(Sender: TObject);
var
  SQL, First: String;
  Q: TSQLQuery;
  I, N: Integer;
begin
  SQL := Trim(FSQL.Text);
  while (SQL <> '') and (SQL[Length(SQL)] = ';') do
    Delete(SQL, Length(SQL), 1);
  First := UpperCase(Copy(SQL, 1, Max(0, Pos(' ', SQL + ' ') - 1)));
  if (Pos(';', SQL) > 0) or not AnsiMatchStr(First, ['SELECT', 'PRAGMA', 'EXPLAIN', 'WITH']) or
    ((First = 'PRAGMA') and (Pos('=', SQL) > 0)) then
  begin
    ShowError('Konsollen er read-only: kun én SELECT, PRAGMA (uden =), EXPLAIN eller WITH.');
    Exit;
  end;
  FSQLGrid.ClearRows;
  GDatabase.ExecSQL('PRAGMA query_only = ON', []);
  try
    try
      Q := GDatabase.OpenQuery(SQL, []);
      try
        FSQLGrid.ColCount := Max(1, Q.FieldCount);
        for I := 0 to Q.FieldCount - 1 do
          FSQLGrid.Cells[I, 0] := Q.Fields[I].FieldName;
        N := 0;
        while (not Q.EOF) and (N < 1000) do
        begin
          FSQLGrid.RowCount := FSQLGrid.RowCount + 1;
          for I := 0 to Q.FieldCount - 1 do
            FSQLGrid.Cells[I, FSQLGrid.RowCount - 1] := Q.Fields[I].AsString;
          Inc(N);
          Q.Next;
        end;
      finally
        Q.Free;
      end;
      FSQLGrid.FitColumns;
    except
      on E: Exception do
        ShowError('SQL-fejl: ' + E.Message);
    end;
  finally
    GDatabase.ExecSQL('PRAGMA query_only = OFF', []);
  end;
  GDatabase.WriteAuditLog(GAuth.CurrentUser.ID, 'TECH_SQL_CONSOLE', Copy(SQL, 1, 200));
end;

procedure TTechnicianForm.LoadLogs(Sender: TObject);
var
  Q: TSQLQuery;
begin
  FLog.Lines.BeginUpdate;
  try
    FLog.Clear;
    FLog.Lines.Add('=== Mobilscanner-server ===');
    if GScannerServer <> nil then
      GScannerServer.CopyLog(FLog.Lines);
    FLog.Lines.Add('');
    FLog.Lines.Add('=== audit_log (seneste 200) ===');
    Q := GDatabase.OpenQuery('SELECT created_at, COALESCE(user_id, 0), action, details ' +
      'FROM audit_log ORDER BY id DESC LIMIT 200', []);
    try
      while not Q.EOF do
      begin
        FLog.Lines.Add(Format('%s  u%s  %-24s %s', [Q.Fields[0].AsString, Q.Fields[1].AsString,
          Q.Fields[2].AsString, Q.Fields[3].AsString]));
        Q.Next;
      end;
    finally
      Q.Free;
    end;
  finally
    FLog.Lines.EndUpdate;
  end;
end;

{ [FR-DEM-001] Genskaber pos_demo.db og skifter kassen til Demo-mode. }
procedure TTechnicianForm.DemoReset(Sender: TObject);
begin
  if not AskConfirm('Genskab demodatabasen og skift til Demo-mode? Du logges ud.') then
    Exit;
  SwitchOperatingMode(omDemo);
  if Assigned(GOnOperatingModeChanged) then
    GOnOperatingModeChanged(nil);
  ModalResult := mrClose;
end;

procedure ShowTechnicianMenu;
var
  F: TTechnicianForm;
begin
  if (GAuth = nil) or not GAuth.HasPermission(permTechnicianMenu) then
  begin
    ShowError('Teknikermenuen kræver login som Tekniker.');
    Exit;
  end;
  GDatabase.WriteAuditLog(GAuth.CurrentUser.ID, 'TECH_MENU_OPEN', 'Teknikermenu åbnet');
  F := TTechnicianForm.CreateMenu;
  try
    F.ShowModal;
  finally
    F.Free;
  end;
end;

end.

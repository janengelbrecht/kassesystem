{ ==============================================================================
  uTabAccountingEdit.pas — Fane 6 (Regnskab, udlæg, journal, bilagsarkiv, SAF-T)
  SRS-POS-LZR-2026-V1.3 · [UI-MOD-001] [FR-ACC-002] [FR-ACC-003] [FR-ACC-004]
                          [LEG-SAFT-001] [LEG-CHN-001] [LEG-RET-001] [SEC-ROL-001]

  TAccountingTab bygger Fane 6 i kode:
  - Periode (DD-MM-ÅÅÅÅ) -> 5-faneblades Excel med =SUM() (TExportReports.
    ExportExcelWorkbook), SAF-T Cash Register XML (<registerID> = Terminal-ID),
    CSV til Dinero/Billy/e-conomic/Numina/WebFinance/Dynaccount og udlægs-CSV.
  - Frivillig-udlæg med foto-/PDF-bilag (filvælger eller OS-kamera) ->
    TDatabaseOps.AddExpense (SHA-256 + regnskabsår i attachments).
  - Journal-kædetjek: TJournalWriter.VerifyChain + OCES3-signaturkontrol.
  - 5-års bilagsarkiv med låsestatus (TDatabaseManager.IsRetentionLocked).
  - OIOUBL 2.1 / Peppol BIS 3.0: e-faktura fra B2B-bon og import som udlæg.
  Fane 7 (Visuel Bon-editor) ligger i under-unit uTabReceiptEditor ([ARK-MOD-001]).
  ============================================================================== }
unit uTabAccountingEdit;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, DateUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls,
  Dialogs, LCLIntf, sqldb, uTypes, uMoneyTime, uDatabase, uOpsCatalog, uDatabaseOps,
  uAuthPrimitives, uSecurityAuth, uCryptoOCES, uBarcodeImaging, uBarcodeDecoder,
  uExportAccounting, uEInvoiceUBL, uExportReports, uAppServices, uTouchControls, uTouchHelpers;

type
  TAccountingTab = class(TComponent)
  private
    FFrom, FTo, FPaidBy, FDesc, FAmount, FVat, FAccount, FReceiptNo: TEdit;
    FTarget, FProfile: TComboBox;
    FAttachLabel: TLabel;
    FAttachFile: String;
    FArchive: TTouchGrid;
    FMemo: TMemo;
    function Period(out AFrom, ATo: String): Boolean;
    function Allowed(APerm: TPermission): Boolean;
    procedure ExcelClick(Sender: TObject);
    procedure SAFTClick(Sender: TObject);
    procedure CSVClick(Sender: TObject);
    procedure ExpenseCSVClick(Sender: TObject);
    procedure ChainClick(Sender: TObject);
    procedure VatClick(Sender: TObject);
    procedure AttachFileClick(Sender: TObject);
    procedure AttachCameraClick(Sender: TObject);
    procedure RegisterExpenseClick(Sender: TObject);
    procedure UBLExportClick(Sender: TObject);
    procedure UBLImportClick(Sender: TObject);
    procedure OpenAttachmentClick(Sender: TObject);
    procedure LoadArchive;
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    procedure Refresh;
  end;

implementation

constructor TAccountingTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  Left, Row: TPanel;
  Scroll: TScrollBox;
  G: TGroupBox;
  T: TAccountingTarget;
  ArchiveBox: TGroupBox;
begin
  inherited Create(AOwner);
  Left := NewPanel(Self, AParent, alLeft);
  Left.Width := S96(560);
  Scroll := NewScrollBox(Self, Left, alClient);

  G := NewGroup(Self, Scroll, 'Periode og eksport');
  FFrom := NewLabeledEdit(Self, G, 'Fra (DD-MM-ÅÅÅÅ)');
  FTo := NewLabeledEdit(Self, G, 'Til (DD-MM-ÅÅÅÅ)');
  FTarget := NewLabeledCombo(Self, G, 'Regnskabssystem', []);
  for T := Low(TAccountingTarget) to High(TAccountingTarget) do
    FTarget.Items.Add(ACCOUNTING_TARGET_NAMES[T]);
  Row := NewGridPanel(Self, G, 2, alTop);
  NewButton(Self, Row, '5-faneblades Excel', tbkNormal, @ExcelClick);
  NewButton(Self, Row, 'SAF-T XML', tbkNormal, @SAFTClick);
  NewButton(Self, Row, 'CSV til regnskab', tbkNormal, @CSVClick);
  NewButton(Self, Row, 'Udlæg som CSV', tbkAction, @ExpenseCSVClick);
  NewButton(Self, G, 'Kontrollér journalkæde og signaturer', tbkAction, @ChainClick, alTop);

  G := NewGroup(Self, Scroll, 'Frivillig-udlæg med bilag');
  FPaidBy := NewLabeledEdit(Self, G, 'Udlagt af');
  FDesc := NewLabeledEdit(Self, G, 'Beskrivelse');
  FAmount := NewLabeledEdit(Self, G, 'Beløb inkl. moms (kr.)', '0,00');
  FVat := NewLabeledEdit(Self, G, 'Heraf moms (kr.)', '0,00');
  FAccount := NewLabeledEdit(Self, G, 'Udgiftskonto', '2800');
  FAttachLabel := NewLabel(Self, G, 'Intet bilag valgt', alTop);
  Row := NewGridPanel(Self, G, 3, alTop);
  NewButton(Self, Row, 'Moms 25 %', tbkAction, @VatClick);
  NewButton(Self, Row, 'Vælg foto/PDF', tbkAction, @AttachFileClick);
  NewButton(Self, Row, 'Tag foto', tbkAction, @AttachCameraClick);
  NewButton(Self, G, 'Registrér udlæg', tbkSuccess, @RegisterExpenseClick, alTop);

  G := NewGroup(Self, Scroll, 'OIOUBL 2.1 / Peppol BIS 3.0');
  FReceiptNo := NewLabeledEdit(Self, G, 'B2B-bonnummer');
  FProfile := NewLabeledCombo(Self, G, 'Profil', ['OIOUBL 2.1', 'Peppol BIS 3.0']);
  Row := NewGridPanel(Self, G, 2, alTop);
  NewButton(Self, Row, 'Eksportér e-faktura', tbkNormal, @UBLExportClick);
  NewButton(Self, Row, 'Importér faktura som udlæg', tbkAction, @UBLImportClick);

  ArchiveBox := NewGroup(Self, AParent, '5-års bilagsarkiv', alBottom);
  ArchiveBox.AutoSize := False;
  ArchiveBox.Height := S96(260);
  NewButton(Self, ArchiveBox, 'Åbn valgte bilag', tbkAction, @OpenAttachmentClick, alBottom);
  FArchive := NewGrid(Self, ArchiveBox, ['ID', 'Type', 'Reference', 'År', 'Låst til', 'Fil']);
  FMemo := NewMemo(Self, AParent, alClient);
end;

procedure TAccountingTab.Refresh;
var
  Today: TDateTime;
begin
  if GDatabase = nil then
    Exit;
  Today := GetDanishNormalTime;
  if FFrom.Text = '' then
    FFrom.Text := FormatDateTime('dd-mm-yyyy', StartOfTheYear(Today));
  FTo.Text := FormatDateTime('dd-mm-yyyy', Today);
  FTarget.ItemIndex := StrToEnumDef(TypeInfo(TAccountingTarget),
    GDatabase.GetSetting('accounting_target', 'atDineroPro'), 0);
  if (GAuth <> nil) and (FPaidBy.Text = '') then
    FPaidBy.Text := GAuth.CurrentUser.FullName;
  LoadArchive;
end;

function TAccountingTab.Allowed(APerm: TPermission): Boolean;
begin
  Result := (GAuth <> nil) and GAuth.HasPermission(APerm);
  if not Result then
    ShowError('Du har ikke rettighed til denne funktion.');
end;

function TAccountingTab.Period(out AFrom, ATo: String): Boolean;
begin
  Result := DanishDateToIso(FFrom.Text, AFrom) and DanishDateToIso(FTo.Text, ATo) and (AFrom <= ATo);
  if not Result then
    ShowError('Angiv en gyldig periode som DD-MM-ÅÅÅÅ.');
end;

procedure TAccountingTab.ExcelClick(Sender: TObject);
var
  A, B: String;
begin
  if not Allowed(permAccountingExport) or not Period(A, B) then
    Exit;
  with TExportReports.Create(GOps) do
  try
    FMemo.Lines.Add('Excel-regnskab: ' + ExportExcelWorkbook(A, B, ''));
  finally
    Free;
  end;
end;

{ [LEG-SAFT-001] SAF-T Cash Register med alle journalrækker i perioden. }
procedure TAccountingTab.SAFTClick(Sender: TObject);
var
  A, B: String;
  D1, D2: TDateTime;
begin
  if not Allowed(permSAFTExport) or not Period(A, B) then
    Exit;
  D1 := ScanDateTime('yyyy-mm-dd', A);
  D2 := ScanDateTime('yyyy-mm-dd', B);
  with TExportReports.Create(GOps) do
  try
    try
      FMemo.Lines.Add('SAF-T XML: ' + ExportSAFTXML(D1, D2, GetExportDir +
        Format('SAF-T_%s_%s_%s.xml', [TerminalID, A, B])));
    except
      on E: Exception do
        ShowError('SAF-T-eksport fejlede: ' + E.Message);
    end;
  finally
    Free;
  end;
end;

procedure TAccountingTab.CSVClick(Sender: TObject);
var
  A, B: String;
  T: TAccountingTarget;
begin
  if not Allowed(permAccountingExport) or not Period(A, B) then
    Exit;
  T := TAccountingTarget(Max(0, FTarget.ItemIndex));
  with TAccountingExporter.Create(GOps) do
  try
    try
      FMemo.Lines.Add(ACCOUNTING_TARGET_NAMES[T] + ' CSV: ' + ExportCSV(T, A, B, '', True));
      GDatabase.SetSetting('accounting_target', EnumToStr(TypeInfo(TAccountingTarget), Ord(T)));
    except
      on E: Exception do
        ShowError('CSV-eksport fejlede: ' + E.Message);
    end;
  finally
    Free;
  end;
end;

procedure TAccountingTab.ExpenseCSVClick(Sender: TObject);
var
  A, B: String;
begin
  if not Allowed(permAccountingExport) or not Period(A, B) then
    Exit;
  with TAccountingExporter.Create(GOps) do
  try
    FMemo.Lines.Add('Udlæg CSV: ' + ExportExpensesCSV(TAccountingTarget(Max(0, FTarget.ItemIndex)),
      A, B, ''));
  finally
    Free;
  end;
end;

{ [LEG-CHN-001] Kæde (prev_entry_hash/payload_hash) og signaturer verificeres. }
procedure TAccountingTab.ChainClick(Sender: TObject);
var
  Broken: Int64;
  Msg: String;
  Checked, Failed: Integer;
begin
  Screen.Cursor := crHourGlass;
  try
    if GOps.Journal.VerifyChain(Broken, Msg) then
      FMemo.Lines.Add(Format('Journalkæde OK: %d poster. %s', [GOps.Journal.EntryCount, Msg]))
    else
      FMemo.Lines.Add(Format('JOURNALKÆDE BRUDT ved post %d: %s', [Broken, Msg]));
    if GCrypto.VerifyJournalSignatures(Checked, Failed, Msg) then
      FMemo.Lines.Add(Format('Signaturer OK: %d kontrolleret. %s', [Checked, Msg]))
    else
      FMemo.Lines.Add(Format('SIGNATURFEJL: %d af %d. %s', [Failed, Checked, Msg]));
  finally
    Screen.Cursor := crDefault;
  end;
end;

procedure TAccountingTab.VatClick(Sender: TObject);
var
  Amount: Int64;
begin
  if ParseOre(FAmount.Text, Amount) then
    FVat.Text := FormatOre(CalcVatFromInclOre(Amount, 2500));
end;

procedure TAccountingTab.AttachFileClick(Sender: TObject);
var
  D: TOpenDialog;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'Bilag (*.jpg;*.jpeg;*.png;*.pdf)|*.jpg;*.jpeg;*.png;*.pdf|Alle filer|*.*';
    if D.Execute then
    begin
      FAttachFile := D.FileName;
      FAttachLabel.Caption := 'Bilag: ' + ExtractFileName(FAttachFile);
    end;
  finally
    D.Free;
  end;
end;

procedure TAccountingTab.AttachCameraClick(Sender: TObject);
var
  F, Err: String;
begin
  F := GetExportDir + 'udlaeg_foto_' + FormatDateTime('yyyymmdd_hhnnss', GetDanishNormalTime) + '.jpg';
  Screen.Cursor := crHourGlass;
  try
    if CaptureCameraStill(GBarcode.CameraDevice, F, Err) then
    begin
      FAttachFile := F;
      FAttachLabel.Caption := 'Bilag (foto): ' + ExtractFileName(F);
    end
    else
      ShowError('Kamera: ' + Err);
  finally
    Screen.Cursor := crDefault;
  end;
end;

{ [FR-ACC-004] Udlæg + bilag (SHA-256, regnskabsår -> 5-års arkiv). }
procedure TAccountingTab.RegisterExpenseClick(Sender: TObject);
var
  Amount, Vat: Int64;
  ID: Int64;
begin
  if not Allowed(permRegisterExpense) then
    Exit;
  if (Trim(FPaidBy.Text) = '') or (Trim(FDesc.Text) = '') or not ParseOre(FAmount.Text, Amount)
    or not ParseOre(FVat.Text, Vat) or (Amount <= 0) or (Vat > Amount) then
  begin
    ShowError('Udfyld "udlagt af", beskrivelse og gyldige beløb.');
    Exit;
  end;
  if (FAttachFile = '') and not AskConfirm('Der er intet bilag. Registrér alligevel?') then
    Exit;
  try
    ID := GOps.AddExpense(Trim(FPaidBy.Text), Trim(FDesc.Text), Amount, Vat,
      StrToIntDef(FAccount.Text, 2800), FAttachFile);
    FMemo.Lines.Add(Format('Udlæg nr. %d registreret: %s %s', [ID, FDesc.Text, FormatOreKr(Amount)]));
    FDesc.Text := '';
    FAmount.Text := '0,00';
    FVat.Text := '0,00';
    FAttachFile := '';
    FAttachLabel.Caption := 'Intet bilag valgt';
    LoadArchive;
  except
    on E: Exception do
      ShowError('Udlægget blev ikke registreret: ' + E.Message);
  end;
end;

procedure TAccountingTab.UBLExportClick(Sender: TObject);
var
  P: TUBLProfile;
begin
  if not Allowed(permAccountingExport) or (Trim(FReceiptNo.Text) = '') then
    Exit;
  P := TUBLProfile(Max(0, FProfile.ItemIndex));
  with TExportReports.Create(GOps) do
  try
    try
      FMemo.Lines.Add('E-faktura: ' + ExportInvoiceUBL(Trim(FReceiptNo.Text), P, ''));
    except
      on E: Exception do
        ShowError('E-faktura fejlede: ' + E.Message);
    end;
  finally
    Free;
  end;
end;

procedure TAccountingTab.UBLImportClick(Sender: TObject);
var
  D: TOpenDialog;
  Info: TUBLInvoiceInfo;
  ID: Int64;
begin
  if not Allowed(permRegisterExpense) then
    Exit;
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'OIOUBL/Peppol (*.xml)|*.xml';
    if not D.Execute then
      Exit;
    with TExportReports.Create(GOps) do
    try
      try
        Info := ImportInvoiceUBL(D.FileName);
        if not AskConfirm(Format('Faktura %s fra %s (CVR %s): %s inkl. moms %s. Bogfør som udlæg?',
          [Info.InvoiceID, Info.SupplierName, Info.SupplierCVR, FormatOreKr(Info.PayableOre),
           FormatOreKr(Info.TaxOre)])) then
          Exit;
        ID := RegisterInvoiceAsExpense(Info, D.FileName, StrToIntDef(FAccount.Text, 2800));
        FMemo.Lines.Add(Format('Faktura %s bogført som udlæg nr. %d.', [Info.InvoiceID, ID]));
        LoadArchive;
      except
        on E: Exception do
          ShowError('Import fejlede: ' + E.Message);
      end;
    finally
      Free;
    end;
  finally
    D.Free;
  end;
end;

{ [LEG-RET-001] Bilag vises med låsestatus; sletning er spærret i 5 år. }
procedure TAccountingTab.LoadArchive;
var
  Q: TSQLQuery;
  Year: Integer;
  LockText: String;
begin
  FArchive.ClearRows;
  Q := GDatabase.OpenQuery('SELECT id, ref_type, ref_id, fiscal_year, file_path FROM attachments ' +
    'ORDER BY id DESC LIMIT 500', []);
  try
    while not Q.EOF do
    begin
      Year := Q.Fields[3].AsInteger;
      if GDatabase.IsRetentionLocked(Year) then
        LockText := FormatDateTime('dd-mm-yyyy', TDatabaseManager.RetentionExpiryDate(Year))
      else
        LockText := 'udløbet';
      FArchive.AddRow([Q.Fields[0].AsString, Q.Fields[1].AsString, Q.Fields[2].AsString,
        IntToStr(Year), LockText, Q.Fields[4].AsString], Q.Fields[0].AsLargeInt);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  FArchive.FitColumns;
end;

procedure TAccountingTab.OpenAttachmentClick(Sender: TObject);
var
  F: String;
begin
  F := FArchive.SelectedText(5);
  if (F <> '') and FileExists(F) then
    OpenDocument(F)
  else if F <> '' then
    ShowError('Bilagsfilen findes ikke: ' + F);
end;

end.

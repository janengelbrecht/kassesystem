{ ==============================================================================
  uTabStockZReport.pas — Fane 4 (Lager) og Fane 5 (X-/Z-rapport og kasseafstemning)
  SRS-POS-LZR-2026-V1.3 · [UI-MOD-001] [FR-INV-001] [FR-ACC-001] [FR-ACC-002]
                          [FR-RPT-003] [SEC-ROL-001]

  - TStockTab: lagerførte varer med genbestillingsadvarsel, varetilgang, spild,
    personaleforbrug og optælling (TOpsCatalog.RegisterStockMovement /
    SetCountedStock). Scanning i scInventory lægger +1 til det valgte antal.
  - TZReportTab: X-rapport (nulstiller intet), CASH_IN/CASH_OUT, manuel
    skuffeåbning (DRAWER_OPEN) og 3-trins Z-rapport:
      1. Byttepengebeholdning ved åbning
      2. Touch-mønttæller (1000 kr. … 50 øre) med løbende sum
      3. Forventet vs. optalt kasse; kassedifference kræver forklaring
    Derefter TDatabaseOps.CloseZReport (+ automatisk AES-256-backup i
    produktion) og CSV/"Tast-selv"-eksport til det valgte regnskabssystem.
  ============================================================================== }
unit uTabStockZReport;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, sqldb,
  uTypes, uMoneyTime, uOpsCatalog, uDatabaseOps, uAuthPrimitives, uSecurityAuth,
  uExportAccounting, uAppServices, uTouchControls, uTouchHelpers;

type
  TStockTab = class(TComponent)
  private
    FGrid: TTouchGrid;
    FWarning: TLabel;
    FQty, FNote: TEdit;
    procedure Movement(Sender: TObject);
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    procedure Refresh;
    { scInventory: vælg varen og læg 1 til antalsfeltet. }
    procedure IncrementScanned(AProductID: Int64);
  end;

  TZReportTab = class(TComponent)
  private
    FMemo: TMemo;
    FStep: Integer;
    FStepLabel, FSummary: TLabel;
    FStepPanels: array[1..3] of TPanel;
    FFloat, FDiffNote: TEdit;
    FCounts: array of TEdit;
    FCountTotal: TLabel;
    FTarget: TComboBox;
    FLastZ: String;
    procedure ShowStep(AStep: Integer);
    function CountedCash: Int64;
    procedure CountChanged(Sender: TObject);
    procedure CountStep(Sender: TObject);
    procedure NextClick(Sender: TObject);
    procedure BackClick(Sender: TObject);
    procedure CloseZClick(Sender: TObject);
    procedure XReportClick(Sender: TObject);
    procedure CashInClick(Sender: TObject);
    procedure CashOutClick(Sender: TObject);
    procedure DrawerClick(Sender: TObject);
    procedure ExportClick(Sender: TObject);
    procedure TastSelvClick(Sender: TObject);
    function Allowed(APerm: TPermission): Boolean;
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    procedure Refresh;
  end;

const
  { Danske sedler og mønter i øre (mønttælleren). }
  DENOMINATIONS: array[0..10] of Int64 = (100000, 50000, 20000, 10000, 5000, 2000, 1000,
    500, 200, 100, 50);

implementation

{ ------------------------------------------------------------------------------
  Fane 4: Lager [FR-INV-001]
  ------------------------------------------------------------------------------ }

constructor TStockTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  Right, Btns: TPanel;
  Pad: TTouchNumpad;
begin
  inherited Create(AOwner);
  FWarning := NewLabel(Self, AParent, '', alTop, True, 13);
  FWarning.Font.Color := CLR_RED;
  Right := NewPanel(Self, AParent, alRight);
  Right.Width := S96(360);
  NewLabel(Self, Right, 'Antal:', alTop, True);
  FQty := NewEdit(Self, Right, 'Antal', alTop);
  FQty.Text := '1';
  FNote := NewEdit(Self, Right, 'Note (f.eks. leverandør eller årsag)', alTop);
  Btns := NewGridPanel(Self, Right, 2, alBottom);
  NewButton(Self, Btns, 'Varetilgang (+)', tbkSuccess, @Movement).Data := Ord(mtRestock);
  NewButton(Self, Btns, 'Spild (−)', tbkDanger, @Movement).Data := Ord(mtWaste);
  NewButton(Self, Btns, 'Personale (−)', tbkAction, @Movement).Data := Ord(mtStaff);
  NewButton(Self, Btns, 'Optælling (=)', tbkNormal, @Movement).Data := Ord(mtCountAdjustment);
  Pad := TTouchNumpad.Create(Self);
  Pad.Align := alClient;
  Pad.Target := FQty;
  Pad.BorderSpacing.Around := S96(6);
  Pad.Parent := Right;
  FGrid := NewGrid(Self, AParent, ['Vare', 'Kategori', 'Lager', 'Genbestil ved', 'Status']);
end;

procedure TStockTab.Refresh;
var
  Q: TSQLQuery;
  Low: Boolean;
  KeepID: Int64;
begin
  if GOps = nil then
    Exit;
  KeepID := FGrid.SelectedID;
  FGrid.ClearRows;
  Q := GOps.DB.OpenQuery('SELECT id, name, category, stock_qty, reorder_threshold FROM products ' +
    'WHERE product_type = ''stocked'' AND is_active = 1 ORDER BY category, name', []);
  try
    while not Q.EOF do
    begin
      Low := (Q.Fields[4].AsFloat > 0) and (Q.Fields[3].AsFloat <= Q.Fields[4].AsFloat);
      FGrid.AddRow([Q.Fields[1].AsString, Q.Fields[2].AsString, FormatQty(Q.Fields[3].AsFloat),
        FormatQty(Q.Fields[4].AsFloat), IfThen(Low, 'GENBESTIL', 'OK')], Q.Fields[0].AsLargeInt,
        IfThen(Low, CLR_ORANGE, clNone));
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  FGrid.FitColumns;
  if KeepID > 0 then
    FGrid.SelectByID(KeepID);
  if GOps.LowStockCount > 0 then
    FWarning.Caption := Format('Genbestillingsadvarsel: %d varer er på eller under minimum.',
      [GOps.LowStockCount])
  else
    FWarning.Caption := 'Alle varer er over genbestillingsgrænsen.';
end;

procedure TStockTab.Movement(Sender: TObject);
var
  M: TMovementType;
  Qty: Double;
  ID: Int64;
begin
  if (GAuth = nil) or not GAuth.HasPermission(permManageStock) then
  begin
    ShowError('Lagerregistrering kræver en kasseansvarlig.');
    Exit;
  end;
  ID := FGrid.SelectedID;
  if (ID <= 0) or not ParseQty(FQty.Text, Qty) or (Qty < 0) then
  begin
    ShowError('Vælg en vare og et gyldigt antal.');
    Exit;
  end;
  M := TMovementType(TTouchButton(Sender).Data);
  try
    case M of
      mtRestock: GOps.RegisterStockMovement(ID, mtRestock, Qty, FNote.Text);
      mtWaste, mtStaff: GOps.RegisterStockMovement(ID, M, -Qty, FNote.Text);
      mtCountAdjustment: GOps.SetCountedStock(ID, Qty, FNote.Text);
    end;
    FQty.Text := '1';
    FNote.Text := '';
    Refresh;
  except
    on E: Exception do
      ShowError(E.Message);
  end;
end;

procedure TStockTab.IncrementScanned(AProductID: Int64);
var
  Q: Double;
begin
  if not FGrid.SelectByID(AProductID) then
    Exit;
  if not ParseQty(FQty.Text, Q) then
    Q := 0;
  { Første scanning efter et valg starter forfra på 1. }
  FQty.Text := FormatQty(Q + 1);
end;

{ ------------------------------------------------------------------------------
  Fane 5: X-rapport, kassebevægelser og 3-trins Z-rapport [FR-ACC-001]
  ------------------------------------------------------------------------------ }

constructor TZReportTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  Left, Nav, Row, ExpRow: TPanel;
  Scroll: TScrollBox;
  Pad: TTouchNumpad;
  I: Integer;
  E: TEdit;
  B: TTouchButton;
  T: TAccountingTarget;
begin
  inherited Create(AOwner);
  Left := NewPanel(Self, AParent, alLeft);
  Left.Width := S96(520);
  Row := NewGridPanel(Self, Left, 4, alTop);
  NewButton(Self, Row, 'X-rapport', tbkNormal, @XReportClick);
  NewButton(Self, Row, 'Indskud' + LineEnding + '(CASH_IN)', tbkAction, @CashInClick);
  NewButton(Self, Row, 'Udtag' + LineEnding + '(CASH_OUT)', tbkAction, @CashOutClick);
  NewButton(Self, Row, 'Åbn skuffe', tbkAction, @DrawerClick);
  FStepLabel := NewLabel(Self, Left, '', alTop, True, 14);
  Nav := NewGridPanel(Self, Left, 2, alBottom);
  NewButton(Self, Nav, '< Tilbage', tbkAction, @BackClick);
  NewButton(Self, Nav, 'Næste >', tbkNormal, @NextClick);
  { Trin 1: byttepenge }
  FStepPanels[1] := NewPanel(Self, Left, alClient);
  NewLabel(Self, FStepPanels[1], 'Byttepengebeholdning da kassen blev åbnet (kr.):', alTop);
  FFloat := NewEdit(Self, FStepPanels[1], '0,00', alTop);
  Pad := TTouchNumpad.Create(Self);
  Pad.Align := alClient;
  Pad.Target := FFloat;
  Pad.OnOK := @NextClick;
  Pad.Parent := FStepPanels[1];
  { Trin 2: touch-mønttæller }
  FStepPanels[2] := NewPanel(Self, Left, alClient);
  FCountTotal := NewLabel(Self, FStepPanels[2], '', alBottom, True, 16);
  Scroll := NewScrollBox(Self, FStepPanels[2], alClient);
  SetLength(FCounts, Length(DENOMINATIONS));
  for I := 0 to High(DENOMINATIONS) do
  begin
    Row := NewPanel(Self, Scroll, alTop);
    Row.AutoSize := True;
    NewLabel(Self, Row, FormatOreKr(DENOMINATIONS[I]), alLeft, True, 13).Constraints.MinWidth := S96(140);
    B := NewButton(Self, Row, '+', tbkKey, @CountStep, alRight);
    B.Data := I + 1;
    B := NewButton(Self, Row, '−', tbkKey, @CountStep, alRight);
    B.Data := -(I + 1);
    E := NewEdit(Self, Row, '0', alClient);
    E.Text := '0';
    E.OnChange := @CountChanged;
    FCounts[I] := E;
  end;
  { Trin 3: afstemning og afslutning }
  FStepPanels[3] := NewPanel(Self, Left, alClient);
  FSummary := NewLabel(Self, FStepPanels[3], '', alTop, True, 13);
  FDiffNote := NewEdit(Self, FStepPanels[3], 'Forklaring på kassedifference (påkrævet ved difference)', alTop);
  NewButton(Self, FStepPanels[3], 'Afslut Z-rapport', tbkPayment, @CloseZClick, alTop);
  ExpRow := NewGridPanel(Self, FStepPanels[3], 2, alTop);
  FTarget := TComboBox.Create(Self);
  FTarget.Style := csDropDownList;
  FTarget.Font.Size := 13;
  for T := Low(TAccountingTarget) to High(TAccountingTarget) do
    FTarget.Items.Add(ACCOUNTING_TARGET_NAMES[T]);
  FTarget.Parent := ExpRow;
  NewLabel(Self, ExpRow, '', alNone);
  NewButton(Self, ExpRow, 'Eksportér CSV', tbkNormal, @ExportClick);
  NewButton(Self, ExpRow, '"Tast-selv" oversigt', tbkAction, @TastSelvClick);
  FMemo := NewMemo(Self, AParent, alClient);
  ShowStep(1);
end;

procedure TZReportTab.Refresh;
begin
  if GDatabase = nil then
    Exit;
  FTarget.ItemIndex := StrToEnumDef(TypeInfo(TAccountingTarget),
    GDatabase.GetSetting('accounting_target', 'atDineroPro'), 0);
  FFloat.Text := FormatOre(GDatabase.GetSettingInt('opening_float_ore', 0));
  CountChanged(nil);
end;

function TZReportTab.Allowed(APerm: TPermission): Boolean;
begin
  Result := (GAuth <> nil) and GAuth.HasPermission(APerm);
  if not Result then
    ShowError('Funktionen kræver en kasseansvarlig eller administrator.');
end;

procedure TZReportTab.ShowStep(AStep: Integer);
const
  TITLES: array[1..3] of String = ('Z-rapport trin 1/3: Byttepenge',
    'Z-rapport trin 2/3: Optælling af kassen', 'Z-rapport trin 3/3: Afstemning');
var
  I: Integer;
begin
  FStep := EnsureRange(AStep, 1, 3);
  for I := 1 to 3 do
    FStepPanels[I].Visible := I = FStep;
  FStepLabel.Caption := TITLES[FStep];
end;

function TZReportTab.CountedCash: Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(FCounts) do
    Inc(Result, StrToIntDef(FCounts[I].Text, 0) * DENOMINATIONS[I]);
end;

procedure TZReportTab.CountChanged(Sender: TObject);
begin
  FCountTotal.Caption := 'Optalt i alt: ' + FormatOreKr(CountedCash);
end;

procedure TZReportTab.CountStep(Sender: TObject);
var
  Idx, Delta: Integer;
begin
  Idx := Abs(TTouchButton(Sender).Data) - 1;
  Delta := Sign(TTouchButton(Sender).Data);
  FCounts[Idx].Text := IntToStr(Max(0, StrToIntDef(FCounts[Idx].Text, 0) + Delta));
end;

procedure TZReportTab.NextClick(Sender: TObject);
var
  Float, Expected, Counted: Int64;
  T: TZReportTotals;
begin
  if not ParseOre(FFloat.Text, Float) then
  begin
    ShowError('Ugyldig byttepengebeholdning.');
    ShowStep(1);
    Exit;
  end;
  if FStep = 2 then
  begin
    { Samme formel som TDatabaseOps.CloseZReport. }
    T := GOps.CalculateZTotals;
    Expected := Float + T.SalesCashOre + T.CashInOre - T.CashOutOre;
    Counted := CountedCash;
    FSummary.Caption := Format('Byttepenge: %s' + LineEnding + 'Kontantsalg: %s' + LineEnding +
      'Indskud: %s   Udtag: %s' + LineEnding + 'Forventet kasse: %s' + LineEnding +
      'Optalt kasse: %s' + LineEnding + 'KASSEDIFFERENCE: %s',
      [FormatOreKr(Float), FormatOreKr(T.SalesCashOre), FormatOreKr(T.CashInOre),
       FormatOreKr(T.CashOutOre), FormatOreKr(Expected), FormatOreKr(Counted),
       FormatOreKr(Counted - Expected)]);
    if Counted <> Expected then
      FSummary.Font.Color := CLR_RED
    else
      FSummary.Font.Color := CLR_GREEN;
  end;
  ShowStep(FStep + 1);
end;

procedure TZReportTab.BackClick(Sender: TObject);
begin
  ShowStep(FStep - 1);
end;

procedure TZReportTab.CloseZClick(Sender: TObject);
var
  Float: Int64;
  I: Integer;
begin
  if not Allowed(permZReport) then
    Exit;
  if not ParseOre(FFloat.Text, Float) then
    Exit;
  if not AskConfirm('Afslut Z-rapport nu? Perioden låses og kan ikke genåbnes.') then
    Exit;
  try
    FLastZ := GOps.CloseZReport(Float, CountedCash, Trim(FDiffNote.Text));
  except
    on E: Exception do
    begin
      ShowError('Z-rapporten blev ikke afsluttet: ' + E.Message);
      Exit;
    end;
  end;
  with TAccountingExporter.Create(GOps) do
  try
    FMemo.Text := ZReportText(FLastZ);
  finally
    Free;
  end;
  GDatabase.SetSetting('opening_float_ore', IntToStr(Float));
  for I := 0 to High(FCounts) do
    FCounts[I].Text := '0';
  FDiffNote.Text := '';
  ShowInfo('Z-rapport ' + FLastZ + ' er afsluttet og signeret. Eksportér nu til regnskab.');
end;

procedure TZReportTab.XReportClick(Sender: TObject);
var
  Txt: String;
begin
  if not Allowed(permXReport) then
    Exit;
  with TAccountingExporter.Create(GOps) do
  try
    CreateXReport(Txt);
    FMemo.Text := Txt;
  finally
    Free;
  end;
end;

procedure TZReportTab.CashInClick(Sender: TObject);
var
  Amount: Int64;
  Note: String;
begin
  if not Allowed(permCashInOut) then
    Exit;
  Amount := 0;
  Note := '';
  if TouchInputAmount('Indskud (CASH_IN)', 'Beløb lagt i kassen (kr.):', Amount) and (Amount > 0)
    and TouchInputText('Indskud', 'Begrundelse:', Note) then
    FMemo.Lines.Add('Indskud bogført: ' + GOps.LogJournalEvent(jetCashIn, Amount, Note) + ' ' +
      FormatOreKr(Amount));
end;

procedure TZReportTab.CashOutClick(Sender: TObject);
var
  Amount: Int64;
  Note: String;
begin
  if not Allowed(permCashInOut) then
    Exit;
  Amount := 0;
  Note := '';
  if TouchInputAmount('Udtag (CASH_OUT)', 'Beløb taget ud af kassen (kr.):', Amount) and (Amount > 0)
    and TouchInputText('Udtag', 'Begrundelse (f.eks. bankindsættelse):', Note) then
    FMemo.Lines.Add('Udtag bogført: ' + GOps.LogJournalEvent(jetCashOut, Amount, Note) + ' ' +
      FormatOreKr(Amount));
end;

{ [FR-RPT-003] Manuel skuffeåbning logges altid som DRAWER_OPEN. }
procedure TZReportTab.DrawerClick(Sender: TObject);
begin
  if not Allowed(permCashInOut) or (GPrinter = nil) then
    Exit;
  if not GPrinter.OpenDrawerLogged(GOps, 'Manuel åbning fra Fane 5') then
    ShowError('Skuffeimpulsen fejlede: ' + GPrinter.LastError + ' (åbningen er logget).');
end;

procedure TZReportTab.ExportClick(Sender: TObject);
var
  Day, Path: String;
  T: TAccountingTarget;
begin
  if not Allowed(permAccountingExport) then
    Exit;
  T := TAccountingTarget(Max(0, FTarget.ItemIndex));
  Day := FormatDateTime('yyyy-mm-dd', GetDanishNormalTime);
  Path := GetExportDir + Format('%s_%s_%s.csv', [IfThen(FLastZ <> '', FLastZ, TerminalID), Day,
    StringReplace(ACCOUNTING_TARGET_NAMES[T], ' ', '', [rfReplaceAll])]);
  with TAccountingExporter.Create(GOps) do
  try
    try
      ShowInfo('CSV gemt: ' + ExportCSV(T, Day, Day, Path));
      GDatabase.SetSetting('accounting_target', EnumToStr(TypeInfo(TAccountingTarget), Ord(T)));
    except
      on E: Exception do
        ShowError('Eksport fejlede: ' + E.Message);
    end;
  finally
    Free;
  end;
end;

procedure TZReportTab.TastSelvClick(Sender: TObject);
var
  Day, Path: String;
  T: TAccountingTarget;
begin
  if not Allowed(permAccountingExport) then
    Exit;
  T := TAccountingTarget(Max(0, FTarget.ItemIndex));
  Day := FormatDateTime('yyyy-mm-dd', GetDanishNormalTime);
  Path := GetExportDir + Format('TastSelv_%s_%s.txt', [TerminalID, Day]);
  with TAccountingExporter.Create(GOps) do
  try
    try
      Path := ExportTastSelv(T, Day, Day, Path);
      FMemo.Lines.LoadFromFile(Path);
    except
      on E: Exception do
        ShowError('"Tast-selv" fejlede: ' + E.Message);
    end;
  finally
    Free;
  end;
end;

end.

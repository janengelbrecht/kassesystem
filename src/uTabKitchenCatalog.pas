{ ==============================================================================
  uTabKitchenCatalog.pas — Fane 2 (Køkken & Udlevering) og Fane 3 (Varer/Opskrifter)
  SRS-POS-LZR-2026-V1.3 · [UI-MOD-001] [FR-KIT-001] [FR-INV-001] [FR-ACC-004]
                          [FR-POS-001] [SEC-ROL-001]

  - TKitchenTab: live køkkenkø (kitchen_orders) med touch-statusknapper
    Modtaget -> I gang -> Klar -> Udleveret (TOpsSales.UpdateKitchenStatus) og en
    stor "Klar til afhentning"-tavle. Opdateres hvert 5. sekund.
  - TCatalogTab: varekartotek (stocked/recipe/combo), opskrift-/combo-
    komponenter (TOpsCatalog.AddRecipeComponent), events (aktivér/klon,
    [FR-ACC-004]), CSV-vareimport (TAccountingExporter.ImportProductsCSV) og
    stregkodefelt der udfyldes fra scanner, kamera eller billedfil (scCatalog).
  Redigering kræver permManageCatalog (Kasseansvarlig og op).
  ============================================================================== }
unit uTabKitchenCatalog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, Dialogs,
  sqldb, uTypes, uMoneyTime, uOpsCatalog, uDatabaseOps, uAuthPrimitives, uSecurityAuth,
  uBarcodeDecoder, uExportAccounting, uAppServices, uTouchControls, uTouchHelpers;

type
  TKitchenTab = class(TComponent)
  private
    FParent: TWinControl;
    FGrid: TTouchGrid;
    FReadyBoard: TLabel;
    FShowDelivered: TCheckBox;
    FTimer: TTimer;
    procedure SetStatus(AStatus: TKitchenStatus);
    procedure StatusClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure FilterClick(Sender: TObject);
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    procedure Refresh;
  end;

  TCatalogTab = class(TComponent)
  private
    FGrid: TTouchGrid;
    FEditID: Int64;
    FSKU, FBarcode, FName, FCategory, FPrice, FVat, FDeposit, FAccount, FMinStock,
      FColor, FFKey, FStartStock, FCompQty: TEdit;
    FType, FEvents, FComponents: TComboBox;
    FKitchen, FActive: TCheckBox;
    FRecipeInfo: TLabel;
    procedure LoadEvents;
    procedure LoadComponents;
    procedure GridSelect(Sender: TObject);
    procedure LoadProduct(AID: Int64);
    procedure NewClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure AddComponentClick(Sender: TObject);
    procedure ImportClick(Sender: TObject);
    procedure ActivateEventClick(Sender: TObject);
    procedure CloneEventClick(Sender: TObject);
    procedure CameraClick(Sender: TObject);
    procedure ImageClick(Sender: TObject);
    function RequireCatalog: Boolean;
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    procedure Refresh;
    { scCatalog: scannet kode indsættes i stregkodefeltet (eksisterende vare vælges). }
    procedure SetScannedCode(const ACode: String);
  end;

implementation

{ ------------------------------------------------------------------------------
  Fane 2: Køkken & Udlevering [FR-KIT-001]
  ------------------------------------------------------------------------------ }

constructor TKitchenTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  Bar, Board: TPanel;
begin
  inherited Create(AOwner);
  FParent := AParent;
  Board := NewPanel(Self, AParent, alRight, CLR_GREEN);
  Board.Width := S96(320);
  NewLabel(Self, Board, 'KLAR TIL AFHENTNING', alTop, True, 16).Font.Color := clWhite;
  FReadyBoard := NewLabel(Self, Board, '', alClient, True, 28);
  FReadyBoard.Font.Color := clWhite;
  Bar := NewGridPanel(Self, AParent, 3, alBottom);
  { Knappens Data = den nye TKitchenStatus. }
  with NewButton(Self, Bar, 'I gang', tbkAction, @StatusClick) do
  begin
    FaceColor := CLR_ORANGE;
    Data := Ord(ksPreparing);
  end;
  NewButton(Self, Bar, 'Klar', tbkPayment, @StatusClick).Data := Ord(ksReady);
  NewButton(Self, Bar, 'Udleveret', tbkNormal, @StatusClick).Data := Ord(ksDelivered);
  FShowDelivered := NewCheck(Self, AParent, 'Vis også udleverede ordrer (seneste 50)', alBottom);
  FShowDelivered.OnClick := @FilterClick;
  FGrid := NewGrid(Self, AParent, ['Ordre', 'Bon', 'Tid', 'Varer', 'Status']);
  FGrid.Font.Size := 14;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 5000;
  FTimer.OnTimer := @TimerTick;
end;

procedure TKitchenTab.Refresh;
var
  Q: TSQLQuery;
  St: TKitchenStatus;
  C: TColor;
  Ready, SQL: String;
  KeepID: Int64;
begin
  if GOps = nil then
    Exit;
  KeepID := FGrid.SelectedID;
  FGrid.ClearRows;
  Ready := '';
  SQL := 'SELECT id, order_no, receipt_no, substr(created_at, 12, 5), items_summary, status ' +
    'FROM kitchen_orders WHERE status <> ''DELIVERED'' ORDER BY id';
  if FShowDelivered.Checked then
    SQL := 'SELECT * FROM (SELECT id, order_no, receipt_no, substr(created_at, 12, 5), ' +
      'items_summary, status FROM kitchen_orders ORDER BY id DESC LIMIT 50) ORDER BY id';
  Q := GOps.DB.OpenQuery(SQL, []);
  try
    while not Q.EOF do
    begin
      St := StrToKitchenStatus(Q.Fields[5].AsString);
      case St of
        ksReady: C := CLR_GREEN;
        ksPreparing: C := CLR_ORANGE;
        ksDelivered: C := clSilver;
      else
        C := clNone;
      end;
      if (St = ksReceived) and IsTrainingOrderNo(Q.Fields[1].AsString) then
        C := CLR_TRAINING;  { træningsordre (K1-T#…) = lyserød }
      FGrid.AddRow([Q.Fields[1].AsString, Q.Fields[2].AsString, Q.Fields[3].AsString,
        Q.Fields[4].AsString, KITCHEN_STATUS_DB[St]], Q.Fields[0].AsLargeInt, C);
      if St = ksReady then
        Ready := Ready + Q.Fields[1].AsString + LineEnding;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  FGrid.FitColumns;
  FReadyBoard.Caption := Ready;
  if KeepID > 0 then
    FGrid.SelectByID(KeepID);
  FTimer.Enabled := True;
end;

procedure TKitchenTab.SetStatus(AStatus: TKitchenStatus);
var
  ID: Int64;
begin
  ID := FGrid.SelectedID;
  if ID <= 0 then
    Exit;
  if (GAuth = nil) or not GAuth.HasPermission(permKitchen) then
  begin
    ShowError('Du har ikke adgang til køkkenet.');
    Exit;
  end;
  try
    GOps.UpdateKitchenStatus(ID, AStatus);
  except
    on E: Exception do
      ShowError(E.Message);
  end;
  Refresh;
end;

procedure TKitchenTab.StatusClick(Sender: TObject);
begin
  SetStatus(TKitchenStatus(TTouchButton(Sender).Data));
end;

procedure TKitchenTab.TimerTick(Sender: TObject);
begin
  if FParent.IsVisible then
    Refresh;
end;

procedure TKitchenTab.FilterClick(Sender: TObject);
begin
  Refresh;
end;

{ ------------------------------------------------------------------------------
  Fane 3: Varer, opskrifter, events og CSV-import
  ------------------------------------------------------------------------------ }

constructor TCatalogTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  EvRow, Right, Bar, ScanRow: TPanel;
  Scroll: TScrollBox;
  G: TGroupBox;
begin
  inherited Create(AOwner);
  EvRow := NewFlowPanel(Self, AParent, alTop);
  NewLabel(Self, EvRow, 'Event:', alNone, True).Layout := tlCenter;
  FEvents := TComboBox.Create(Self);
  FEvents.Style := csDropDownList;
  FEvents.Font.Size := 13;
  FEvents.Constraints.MinWidth := S96(280);
  FEvents.Parent := EvRow;
  NewButton(Self, EvRow, 'Aktivér event', tbkNormal, @ActivateEventClick);
  NewButton(Self, EvRow, 'Klon event', tbkAction, @CloneEventClick);
  NewButton(Self, EvRow, 'CSV-vareimport', tbkAction, @ImportClick);

  Right := NewPanel(Self, AParent, alRight);
  Right.Width := S96(470);
  Bar := NewGridPanel(Self, Right, 2, alBottom);
  NewButton(Self, Bar, 'Ny vare', tbkAction, @NewClick);
  NewButton(Self, Bar, 'Gem vare', tbkSuccess, @SaveClick);
  Scroll := NewScrollBox(Self, Right, alClient);
  G := NewGroup(Self, Scroll, 'Vare');
  FSKU := NewLabeledEdit(Self, G, 'SKU / varenr.');
  FBarcode := NewLabeledEdit(Self, G, 'Stregkode');
  ScanRow := NewGridPanel(Self, G, 2, alTop);
  NewButton(Self, ScanRow, 'Scan med kamera', tbkAction, @CameraClick);
  NewButton(Self, ScanRow, 'Scan fra billede', tbkAction, @ImageClick);
  FName := NewLabeledEdit(Self, G, 'Navn');
  FCategory := NewLabeledEdit(Self, G, 'Kategori');
  FType := NewLabeledCombo(Self, G, 'Type', ['Lagerført (stocked)', 'Opskrift (recipe)', 'Combo']);
  FPrice := NewLabeledEdit(Self, G, 'Pris inkl. moms (kr.)', '0,00');
  FVat := NewLabeledEdit(Self, G, 'Moms %', '25');
  FDeposit := NewLabeledEdit(Self, G, 'Pant inkl. moms (kr.)', '0,00');
  FAccount := NewLabeledEdit(Self, G, 'Konto', '1000');
  FStartStock := NewLabeledEdit(Self, G, 'Startbeholdning (ny vare)', '0');
  FMinStock := NewLabeledEdit(Self, G, 'Genbestil ved', '0');
  FColor := NewLabeledEdit(Self, G, 'Knapfarve (#RRGGBB)', '#2563EB');
  FFKey := NewLabeledEdit(Self, G, 'Genvej F-tast (0–12)', '0');
  FKitchen := NewCheck(Self, G, 'Kræver køkken (køkkenordre)');
  FActive := NewCheck(Self, G, 'Aktiv');
  FActive.Checked := True;
  G := NewGroup(Self, Scroll, 'Opskrift / combo-komponenter');
  FRecipeInfo := NewLabel(Self, G, '(vælg en opskrift- eller combo-vare)', alTop);
  FComponents := NewLabeledCombo(Self, G, 'Komponent', []);
  FCompQty := NewLabeledEdit(Self, G, 'Mængde pr. stk.', '1');
  NewButton(Self, G, 'Tilføj komponent', tbkNormal, @AddComponentClick, alTop);

  FGrid := NewGrid(Self, AParent, ['SKU', 'Navn', 'Kategori', 'Type', 'Pris', 'Lager', 'Aktiv']);
  FGrid.OnClick := @GridSelect;
end;

function TCatalogTab.RequireCatalog: Boolean;
begin
  Result := (GAuth <> nil) and GAuth.HasPermission(permManageCatalog);
  if not Result then
    ShowError('Varekartoteket kræver en kasseansvarlig eller administrator.');
end;

procedure TCatalogTab.LoadEvents;
var
  Q: TSQLQuery;
begin
  FEvents.Items.Clear;
  Q := GOps.DB.OpenQuery('SELECT id, name, event_date, is_active FROM events ORDER BY id', []);
  try
    while not Q.EOF do
    begin
      FEvents.Items.AddObject(Q.Fields[1].AsString + ' (' + Q.Fields[2].AsString + ')' +
        IfThen(Q.Fields[3].AsInteger <> 0, '  [AKTIV]', ''), TObject(PtrInt(Q.Fields[0].AsLargeInt)));
      if Q.Fields[3].AsInteger <> 0 then
        FEvents.ItemIndex := FEvents.Items.Count - 1;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

procedure TCatalogTab.LoadComponents;
begin
  FillComboFromQuery(FComponents, 'SELECT id, name FROM products WHERE product_type = ''stocked'' ' +
    'AND is_active = 1 ORDER BY name', []);
end;

procedure TCatalogTab.Refresh;
var
  Q: TSQLQuery;
  KeepID: Int64;
begin
  if GOps = nil then
    Exit;
  KeepID := FGrid.SelectedID;
  LoadEvents;
  LoadComponents;
  FGrid.ClearRows;
  Q := GOps.DB.OpenQuery('SELECT id, sku, name, category, product_type, price_incl_vat, ' +
    'stock_qty, is_active FROM products ORDER BY category, name', []);
  try
    while not Q.EOF do
    begin
      FGrid.AddRow([Q.Fields[1].AsString, Q.Fields[2].AsString, Q.Fields[3].AsString,
        Q.Fields[4].AsString, FormatOre(Q.Fields[5].AsLargeInt), FormatQty(Q.Fields[6].AsFloat),
        IfThen(Q.Fields[7].AsInteger <> 0, 'Ja', 'Nej')], Q.Fields[0].AsLargeInt,
        IfThen(Q.Fields[7].AsInteger <> 0, clNone, clSilver));
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  FGrid.FitColumns;
  if (KeepID > 0) and FGrid.SelectByID(KeepID) then
    LoadProduct(KeepID);
end;

procedure TCatalogTab.GridSelect(Sender: TObject);
begin
  if FGrid.SelectedID > 0 then
    LoadProduct(FGrid.SelectedID);
end;

procedure TCatalogTab.LoadProduct(AID: Int64);
var
  Q: TSQLQuery;
  Info: String;
begin
  Q := GOps.DB.OpenQuery('SELECT sku, COALESCE(barcode_raw, ''''), name, category, product_type, ' +
    'requires_kitchen, price_incl_vat, vat_rate, deposit_amount_incl_vat, accounting_account_no, ' +
    'reorder_threshold, button_color, shortcut_f_key, is_active FROM products WHERE id = :p1', [AID]);
  try
    if Q.EOF then
      Exit;
    FEditID := AID;
    FSKU.Text := Q.Fields[0].AsString;
    FBarcode.Text := Q.Fields[1].AsString;
    FName.Text := Q.Fields[2].AsString;
    FCategory.Text := Q.Fields[3].AsString;
    FType.ItemIndex := Ord(StrToProductType(Q.Fields[4].AsString));
    FKitchen.Checked := Q.Fields[5].AsInteger <> 0;
    FPrice.Text := FormatOre(Q.Fields[6].AsLargeInt);
    FVat.Text := FormatQty(Q.Fields[7].AsFloat * 100);
    FDeposit.Text := FormatOre(Q.Fields[8].AsLargeInt);
    FAccount.Text := Q.Fields[9].AsString;
    FMinStock.Text := FormatQty(Q.Fields[10].AsFloat);
    FColor.Text := Q.Fields[11].AsString;
    FFKey.Text := Q.Fields[12].AsString;
    FActive.Checked := Q.Fields[13].AsInteger <> 0;
    FStartStock.Enabled := False;
  finally
    Q.Free;
  end;
  Info := '';
  Q := GOps.DB.OpenQuery('SELECT c.name, r.quantity_required FROM product_recipes r ' +
    'JOIN products c ON c.id = r.component_product_id WHERE r.parent_product_id = :p1', [AID]);
  try
    while not Q.EOF do
    begin
      Info := Info + FormatQty(Q.Fields[1].AsFloat) + ' x ' + Q.Fields[0].AsString + LineEnding;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  if Info = '' then
    Info := '(ingen komponenter)';
  FRecipeInfo.Caption := Info;
end;

procedure TCatalogTab.NewClick(Sender: TObject);
begin
  FEditID := 0;
  FSKU.Text := '';
  FBarcode.Text := '';
  FName.Text := '';
  FPrice.Text := '0,00';
  FDeposit.Text := '0,00';
  FStartStock.Text := '0';
  FStartStock.Enabled := True;
  FActive.Checked := True;
  FRecipeInfo.Caption := '(gem varen før komponenter tilføjes)';
  FSKU.SetFocus;
end;

{ Opretter (TOpsCatalog.AddProduct + event-tilknytning) eller opdaterer varen. }
procedure TCatalogTab.SaveClick(Sender: TObject);
var
  D: TProductDef;
  Vat: Double;
  EvID: Int64;
begin
  if not RequireCatalog then
    Exit;
  D := Default(TProductDef);
  D.SKU := Trim(FSKU.Text);
  D.BarcodeRaw := Trim(FBarcode.Text);
  D.Name := Trim(FName.Text);
  D.Category := Trim(FCategory.Text);
  D.ProductType := TProductType(Max(0, FType.ItemIndex));
  D.RequiresKitchen := FKitchen.Checked;
  D.ButtonColor := ColorToHex(HexToColor(FColor.Text, CLR_BLUE));
  D.ShortcutFKey := EnsureRange(StrToIntDef(FFKey.Text, 0), 0, 12);
  D.AccountNo := StrToIntDef(FAccount.Text, 1000);
  if (D.SKU = '') or (D.Name = '') or (D.Category = '') or not ParseOre(FPrice.Text, D.PriceInclVatOre)
    or not ParseOre(FDeposit.Text, D.DepositOre) or not ParseQty(FVat.Text, Vat)
    or not ParseQty(FMinStock.Text, D.ReorderThreshold) or not ParseQty(FStartStock.Text, D.StockQty) then
  begin
    ShowError('Udfyld SKU, navn, kategori og gyldige beløb/antal (decimalkomma).');
    Exit;
  end;
  D.VatRate := Vat / 100;
  EvID := GOps.ActiveEventID;
  try
    if FEditID = 0 then
    begin
      FEditID := GOps.AddProduct(D);
      if EvID > 0 then
        GOps.AssignProductToEvent(EvID, FEditID, D.ButtonColor, D.ShortcutFKey, 999);
    end
    else
    begin
      GOps.DB.ExecSQL('UPDATE products SET sku = :p1, barcode_raw = NULLIF(:p2, ''''), name = :p3, ' +
        'category = :p4, product_type = :p5, requires_kitchen = :p6, price_incl_vat = :p7, ' +
        'vat_rate = :p8, deposit_amount_incl_vat = :p9, accounting_account_no = :p10, ' +
        'reorder_threshold = :p11, button_color = :p12, shortcut_f_key = :p13, is_active = :p14 ' +
        'WHERE id = :p15', [D.SKU, D.BarcodeRaw, D.Name, D.Category, PRODUCT_TYPE_DB[D.ProductType],
        D.RequiresKitchen, D.PriceInclVatOre, D.VatRate, D.DepositOre, D.AccountNo,
        D.ReorderThreshold, D.ButtonColor, D.ShortcutFKey, FActive.Checked, FEditID]);
      GOps.DB.ExecSQL('UPDATE event_products SET button_color = :p1, shortcut_key = :p2 ' +
        'WHERE product_id = :p3 AND event_id = :p4', [D.ButtonColor, D.ShortcutFKey, FEditID, EvID]);
    end;
    GOps.DB.WriteAuditLog(GOps.CurrentUserID, 'PRODUCT_SAVED', D.SKU + ' ' + D.Name);
    Refresh;
    FGrid.SelectByID(FEditID);
    ShowInfo('Varen "' + D.Name + '" er gemt.');
  except
    on E: Exception do
      ShowError('Varen kunne ikke gemmes: ' + E.Message);
  end;
end;

procedure TCatalogTab.AddComponentClick(Sender: TObject);
var
  Qty: Double;
  CompID: Int64;
begin
  if not RequireCatalog then
    Exit;
  if (FEditID = 0) or (FType.ItemIndex = 0) then
  begin
    ShowError('Vælg og gem først en vare af typen opskrift eller combo.');
    Exit;
  end;
  if (FComponents.ItemIndex < 0) or not ParseQty(FCompQty.Text, Qty) or (Qty <= 0) then
  begin
    ShowError('Vælg en komponent og en mængde større end 0.');
    Exit;
  end;
  CompID := PtrInt(FComponents.Items.Objects[FComponents.ItemIndex]);
  try
    GOps.AddRecipeComponent(FEditID, CompID, Qty);
    LoadProduct(FEditID);
  except
    on E: Exception do
      ShowError(E.Message);
  end;
end;

procedure TCatalogTab.ImportClick(Sender: TObject);
var
  D: TOpenDialog;
  Exp: TAccountingExporter;
  Errors: TStringList;
  N: Integer;
begin
  if not RequireCatalog then
    Exit;
  D := TOpenDialog.Create(nil);
  Errors := TStringList.Create;
  try
    D.Filter := 'CSV-filer (*.csv)|*.csv|Alle filer|*.*';
    if not D.Execute then
      Exit;
    Exp := TAccountingExporter.Create(GOps);
    try
      N := Exp.ImportProductsCSV(D.FileName, Errors);
    finally
      Exp.Free;
    end;
    Refresh;
    if Errors.Count > 0 then
      ShowError(Format('%d varer importeret. %d linjer afvist:', [N, Errors.Count]) + LineEnding +
        Copy(Errors.Text, 1, 1500))
    else
      ShowInfo(Format('%d varer importeret/opdateret.', [N]));
  finally
    Errors.Free;
    D.Free;
  end;
end;

procedure TCatalogTab.ActivateEventClick(Sender: TObject);
begin
  if (FEvents.ItemIndex < 0) or not RequireCatalog then
    Exit;
  GOps.SetActiveEvent(PtrInt(FEvents.Items.Objects[FEvents.ItemIndex]));
  Refresh;
end;

{ [FR-ACC-004] Kloner varer, farver og genveje til et nyt event. }
procedure TCatalogTab.CloneEventClick(Sender: TObject);
var
  NewName, NewDate: String;
begin
  if (FEvents.ItemIndex < 0) or not RequireCatalog then
    Exit;
  NewName := 'Kopi af ' + FEvents.Text;
  NewDate := FormatDateTime('yyyy-mm-dd', GetDanishNormalTime);
  if not TouchInputText('Klon event', 'Navn på det nye event:', NewName) then
    Exit;
  if not TouchInputText('Klon event', 'Dato (ÅÅÅÅ-MM-DD):', NewDate) then
    Exit;
  try
    GOps.CloneEvent(PtrInt(FEvents.Items.Objects[FEvents.ItemIndex]), NewName, NewDate);
    Refresh;
  except
    on E: Exception do
      ShowError(E.Message);
  end;
end;

procedure TCatalogTab.SetScannedCode(const ACode: String);
var
  ID: Int64;
begin
  ID := GOps.FindProductID(ACode);
  if (ID > 0) and FGrid.SelectByID(ID) then
    LoadProduct(ID)
  else
    FBarcode.Text := ACode;
end;

procedure TCatalogTab.CameraClick(Sender: TObject);
begin
  ScanCameraInteractive;
end;

procedure TCatalogTab.ImageClick(Sender: TObject);
begin
  ScanImageInteractive;
end;

end.

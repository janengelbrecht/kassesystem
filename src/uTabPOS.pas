{ ==============================================================================
  uTabPOS.pas — Fane 1: Kasse (one-tap vareknapper, kurv, betaling og køkkenkø)
  SRS-POS-LZR-2026-V1.3 · [UI-MOD-001] [UI-TCH-001] [FR-POS-001..004] [FR-PAY-001]
                          [FR-KIT-001] [FR-RPT-004] [LEG-TRN-001]

  TPOSTab bygger hele kassefanen i kode (ingen .lfm) i den TTabSheet, som
  hovedvinduet leverer:
  - Kategorilinje + one-tap vareknapper (farve/genvej fra event_products for
    det aktive event), F1–F12 = varens genvejstast, Ctrl/Cmd+1..9 = de første
    ni vareknapper i den viste kategori.
  - Tilvalg (product_modifiers), antal via touch-numpad, Parker/Hent bon,
    B2B / Køber-CVR (påmindelse ved >= 5.000 kr.), hel/delvis retur,
    mellemregning (PROFORMA_PRINT) og træningstilstand (TRAINING_SALE).
  - Betaling: Kontant / MobilePay / Delbetaling (uPOSDialogs) -> TOpsSales.
    CompleteSale, bonudskrift, automatisk skuffeimpuls ved kontant og
    byttepenge på kundedisplayet.
  - Split-screen køkkenkø (ikke-udleverede ordrer, KLAR markeret grønt).
  - Live opdatering af TCustomerDisplayManager ved hver kurvændring.
  ============================================================================== }
unit uTabPOS;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, Dialogs,
  LCLType, sqldb, uTypes, uMoneyTime, uOpsCatalog, uDatabaseOps, uAuthPrimitives, uSecurityAuth,
  uBarcodeDecoder, uReceiptData, uCustomerDisplay, uAppServices, uTouchControls, uTouchHelpers,
  uPOSDialogs, uPOSReturnPark, uPOSCart;

type
  TPOSProduct = record
    ID: Int64;
    Name, Category: String;
    PriceOre: Int64;
    Color: TColor;
    FKey: Integer;
  end;

  { Kurv/betaling arves fra TPOSCartBase (uPOSCart); her bygges layoutet. }
  TPOSTab = class(TPOSCartBase)
  private
    FParent: TWinControl;
    FProducts: array of TPOSProduct;
    FCategory: String;
    FCategoryBar, FProductPanel: TPanel;
    FProductScroll: TScrollBox;
    FCodeEdit: TEdit;
    FTrainingBtn: TTouchButton;
    FKitchenTimer: TTimer;
    FOnStateChanged: TNotifyEvent;
    procedure BuildLeft(AParent: TWinControl);
    procedure BuildCart(AParent: TWinControl);
    procedure BuildKitchen(AParent: TWinControl);
    procedure LoadProducts;
    procedure ShowCategory(const ACategory: String);
    procedure CategoryClick(Sender: TObject);
    procedure ProductClick(Sender: TObject);
    procedure KitchenTimer(Sender: TObject);
    procedure CodeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure CodeEnter(Sender: TObject);
    procedure ReturnClick(Sender: TObject);
    procedure TrainingClick(Sender: TObject);
    procedure CameraClick(Sender: TObject);
    procedure ImageClick(Sender: TObject);
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    { Genindlæser varer/kategorier (efter login, faneskift og demo-skift). }
    procedure Refresh;
    procedure UpdateModeState;
    { F1–F12 og Ctrl/Cmd+1..9. True = tasten blev brugt. }
    function HandleShortcut(AKey: Word; AShift: TShiftState): Boolean;
    property OnStateChanged: TNotifyEvent read FOnStateChanged write FOnStateChanged;
  end;

implementation

constructor TPOSTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  Left, Right: TPanel;
begin
  inherited Create(AOwner);
  FParent := AParent;
  FBuyer := EmptyBuyerInfo;
  { Højre: kurv + betaling; yderst højre: køkkenkø; venstre: vareknapper. }
  FKitchen := nil;
  Right := NewPanel(Self, AParent, alRight);
  Right.Width := S96(440);
  BuildKitchen(AParent);
  Left := NewPanel(Self, AParent, alClient);
  BuildCart(Right);
  BuildLeft(Left);
  FKitchenTimer := TTimer.Create(Self);
  FKitchenTimer.Interval := 5000;
  FKitchenTimer.OnTimer := @KitchenTimer;
end;

procedure TPOSTab.BuildLeft(AParent: TWinControl);
var
  CodeRow, Tools: TPanel;
begin
  FCategoryBar := NewFlowPanel(Self, AParent, alTop);
  CodeRow := NewPanel(Self, AParent, alBottom);
  CodeRow.AutoSize := True;
  NewButton(Self, CodeRow, 'Billede', tbkAction, @ImageClick, alRight);
  NewButton(Self, CodeRow, 'Kamera', tbkAction, @CameraClick, alRight);
  NewButton(Self, CodeRow, 'Tilføj', tbkNormal, @CodeEnter, alRight);
  FCodeEdit := NewEdit(Self, CodeRow, 'Stregkode / SKU / bonnr. (Enter)', alClient);
  FCodeEdit.OnKeyDown := @CodeKeyDown;
  Tools := NewGridPanel(Self, AParent, 5, alBottom);
  NewButton(Self, Tools, 'Parker bon', tbkAction, @ParkClick);
  NewButton(Self, Tools, 'Hent parkeret', tbkAction, @ResumeClick);
  FB2BBtn := NewButton(Self, Tools, 'B2B / CVR', tbkAction, @B2BClick);
  NewButton(Self, Tools, 'Retur', tbkAction, @ReturnClick);
  NewButton(Self, Tools, 'Mellem' + LineEnding + 'regning', tbkAction, @ProformaClick);
  FProductScroll := NewScrollBox(Self, AParent, alClient);
  FProductPanel := NewGridPanel(Self, FProductScroll, 4, alTop);
end;

procedure TPOSTab.BuildCart(AParent: TWinControl);
var
  Ops, PayBar: TPanel;
begin
  FInfoLabel := NewLabel(Self, AParent, '', alTop, True, 11);
  FTrainingBtn := NewButton(Self, AParent, 'Træningstilstand: FRA', tbkAction, @TrainingClick, alTop);
  PayBar := NewGridPanel(Self, AParent, 3, alBottom);
  NewButton(Self, PayBar, 'Kontant', tbkPayment, @CashClick);
  NewButton(Self, PayBar, 'MobilePay', tbkPayment, @MobilePayClick).FaceColor := CLR_BLUE;
  NewButton(Self, PayBar, 'Delbetaling', tbkPayment, @SplitClick).FaceColor := CLR_DARKBLUE;
  FTotalLabel := NewLabel(Self, AParent, 'I alt: 0,00 kr.', alBottom, True, 22);
  FTotalLabel.Alignment := taRightJustify;
  Ops := NewGridPanel(Self, AParent, 5, alBottom);
  NewButton(Self, Ops, '+1', tbkKey, @PlusClick);
  NewButton(Self, Ops, '−1', tbkKey, @MinusClick);
  NewButton(Self, Ops, 'Antal', tbkNormal, @QtyClick);
  NewButton(Self, Ops, 'Slet', tbkDanger, @DeleteClick);
  NewButton(Self, Ops, 'Ryd', tbkDanger, @ClearClick);
  FCart := NewGrid(Self, AParent, ['Vare', 'Antal', 'Á pris', 'I alt']);
end;

procedure TPOSTab.BuildKitchen(AParent: TWinControl);
var
  P: TPanel;
begin
  P := NewPanel(Self, AParent, alRight, CLR_LIGHT);
  P.Width := S96(250);
  NewLabel(Self, P, 'Køkkenkø', alTop, True, 13);
  FKitchen := NewGrid(Self, P, ['Ordre', 'Status']);
end;

{ Aktivt events varer (farve/genvej fra event_products); uden event: alle aktive. }
procedure TPOSTab.LoadProducts;
var
  Q: TSQLQuery;
  EvID: Int64;
  N: Integer;
begin
  FProducts := nil;
  EvID := GOps.ActiveEventID;
  Q := GOps.DB.OpenQuery('SELECT p.id, p.name, p.category, p.price_incl_vat, ' +
    'COALESCE(ep.button_color, p.button_color), ' +
    'CASE WHEN COALESCE(ep.shortcut_key, 0) > 0 THEN ep.shortcut_key ELSE p.shortcut_f_key END ' +
    'FROM products p LEFT JOIN event_products ep ON ep.product_id = p.id AND ep.event_id = :p1 ' +
    'WHERE p.is_active = 1 AND (ep.event_id IS NOT NULL OR NOT EXISTS ' +
    '(SELECT 1 FROM event_products x WHERE x.event_id = :p1)) ' +
    'ORDER BY p.category, COALESCE(ep.sort_order, 999), p.name', [EvID]);
  try
    while not Q.EOF do
    begin
      N := Length(FProducts);
      SetLength(FProducts, N + 1);
      FProducts[N].ID := Q.Fields[0].AsLargeInt;
      FProducts[N].Name := Q.Fields[1].AsString;
      FProducts[N].Category := Q.Fields[2].AsString;
      FProducts[N].PriceOre := Q.Fields[3].AsLargeInt;
      FProducts[N].Color := HexToColor(Q.Fields[4].AsString, CLR_BLUE);
      FProducts[N].FKey := Q.Fields[5].AsInteger;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

procedure TPOSTab.Refresh;
var
  I: Integer;
  B: TTouchButton;
  Cats: TStringList;
begin
  LoadProducts;
  Cats := TStringList.Create;
  try
    Cats.Duplicates := dupIgnore;
    Cats.Sorted := True;
    for I := 0 to High(FProducts) do
      Cats.Add(FProducts[I].Category);
    while FCategoryBar.ControlCount > 0 do
      FCategoryBar.Controls[0].Free;
    B := NewButton(Self, FCategoryBar, 'Alle', tbkNormal, @CategoryClick);
    B.Toggle := False;
    for I := 0 to Cats.Count - 1 do
      NewButton(Self, FCategoryBar, Cats[I], tbkNormal, @CategoryClick);
    if Cats.IndexOf(FCategory) < 0 then
      FCategory := '';
  finally
    Cats.Free;
  end;
  ShowCategory(FCategory);
  RefreshCart;
  RefreshKitchen;
  UpdateModeState;
  FKitchenTimer.Enabled := True;
end;

procedure TPOSTab.ShowCategory(const ACategory: String);
var
  I: Integer;
  B: TTouchButton;
begin
  FCategory := ACategory;
  for I := 0 to FCategoryBar.ControlCount - 1 do
    if FCategoryBar.Controls[I] is TTouchButton then
    begin
      B := TTouchButton(FCategoryBar.Controls[I]);
      B.Checked := SameText(B.Caption, ACategory) or ((ACategory = '') and (B.Caption = 'Alle'));
    end;
  FProductPanel.DisableAlign;
  try
    while FProductPanel.ControlCount > 0 do
      FProductPanel.Controls[0].Free;
    for I := 0 to High(FProducts) do
      if (ACategory = '') or SameText(FProducts[I].Category, ACategory) then
      begin
        B := NewButton(Self, FProductPanel, FProducts[I].Name, tbkProduct, @ProductClick);
        B.FaceColor := FProducts[I].Color;
        B.Data := FProducts[I].ID;
        B.SubCaption := FormatOreKr(FProducts[I].PriceOre) +
          IfThen(FProducts[I].FKey > 0, '  [F' + IntToStr(FProducts[I].FKey) + ']', '');
        B.TabStop := False;
      end;
  finally
    FProductPanel.EnableAlign;
  end;
end;

procedure TPOSTab.CategoryClick(Sender: TObject);
begin
  if TTouchButton(Sender).Caption = 'Alle' then
    ShowCategory('')
  else
    ShowCategory(TTouchButton(Sender).Caption);
end;

procedure TPOSTab.ProductClick(Sender: TObject);
begin
  AddProduct(TTouchButton(Sender).Data);
end;

{ Tilføjer én vare (med evt. tilvalg); identiske linjer lægges sammen. }
procedure TPOSTab.KitchenTimer(Sender: TObject);
begin
  if FParent.IsVisible then
    RefreshKitchen;
end;

procedure TPOSTab.CodeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    Key := 0;
    CodeEnter(Sender);
  end;
end;

procedure TPOSTab.CodeEnter(Sender: TObject);
var
  Code: String;
begin
  Code := Trim(FCodeEdit.Text);
  FCodeEdit.Text := '';
  if Code = '' then
    Exit;
  if GBarcode.DispatchCode(Code, ssManual).Action = saUnknownCode then
    ShowError('Ukendt kode: ' + Code);
end;

procedure TPOSTab.ReturnClick(Sender: TObject);
begin
  OpenReturn('');
end;

procedure TPOSTab.TrainingClick(Sender: TObject);
begin
  if Length(FItems) > 0 then
  begin
    ShowError('Afslut eller ryd den aktuelle bon før skift af træningstilstand.');
    Exit;
  end;
  GOps.TrainingMode := not GOps.TrainingMode;
  GOps.DB.WriteAuditLog(GOps.CurrentUserID, IfThen(GOps.TrainingMode, 'TRAINING_ON', 'TRAINING_OFF'),
    'Træningstilstand skiftet i Fane 1');
  SyncCustomerDisplayMode;
  UpdateModeState;
  if Assigned(FOnStateChanged) then
    FOnStateChanged(Self);
end;

procedure TPOSTab.UpdateModeState;
begin
  if GOps = nil then
    Exit;
  FTrainingBtn.Checked := GOps.TrainingMode;
  FTrainingBtn.Caption := 'Træningstilstand: ' + IfThen(GOps.TrainingMode, 'TIL', 'FRA');
  if GOps.TrainingMode then
    FTrainingBtn.FaceColor := CLR_TRAINING
  else
    FTrainingBtn.FaceColor := CLR_GREY;
  FTrainingBtn.Enabled := GAppMode <> omDemo;
end;

procedure TPOSTab.CameraClick(Sender: TObject);
begin
  ScanCameraInteractive;
end;

procedure TPOSTab.ImageClick(Sender: TObject);
begin
  ScanImageInteractive;
end;

function TPOSTab.HandleShortcut(AKey: Word; AShift: TShiftState): Boolean;
var
  I, N, Want: Integer;
begin
  Result := False;
  if (AKey >= VK_F1) and (AKey <= VK_F12) and (AShift * [ssCtrl, ssAlt, ssMeta] = []) then
  begin
    for I := 0 to High(FProducts) do
      if FProducts[I].FKey = AKey - VK_F1 + 1 then
      begin
        AddProduct(FProducts[I].ID);
        Exit(True);
      end;
  end
  else if (AShift * [ssCtrl, ssMeta] <> []) and (AKey >= VK_1) and (AKey <= VK_9) then
  begin
    { Ctrl/Cmd+1..9 = n'te vareknap i den viste kategori. }
    Want := AKey - VK_1;
    N := 0;
    for I := 0 to High(FProducts) do
      if (FCategory = '') or SameText(FProducts[I].Category, FCategory) then
      begin
        if N = Want then
        begin
          AddProduct(FProducts[I].ID);
          Exit(True);
        end;
        Inc(N);
      end;
  end;
end;

end.

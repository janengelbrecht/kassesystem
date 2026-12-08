{ ==============================================================================
  uPOSCart.pas — Kassens kurv, betaling, retur, parkering og køkkenkø (basisklasse)
  SRS-POS-LZR-2026-V1.3 · [FR-POS-001..004] [FR-PAY-001] [FR-KIT-001] [FR-RPT-004]
                          [LEG-TRN-001] [ARK-MOD-001]

  Under-unit til uTabPOS. TPOSCartBase indeholder kassefanens tilstand og
  forretningsforløb, mens TPOSTab (uTabPOS) bygger layoutet, vareknapperne og
  genvejstasterne ovenpå:
  - Kurv (TCartItemArray i øre) med sammenlægning af identiske linjer, tilvalg,
    +1/−1/antal via touch-numpad, slet og ryd.
  - Betaling -> TOpsSales.CompleteSale (atomisk, signeret journal), bonudskrift,
    automatisk skuffeimpuls ved kontant og byttepenge + kvitterings-QR på
    kundedisplayet. B2B-påmindelse ved >= 5.000 kr. ([FR-POS-003]).
  - Parker/hent bon, hel/delvis retur (permRefund) og mellemregning.
  - Køkkenkø til split-screen visning (KLAR = grøn, I GANG = orange).
  - Live opdatering af GCustomerDisplay ved hver kurvændring ([FR-RPT-004]).
  ============================================================================== }
unit uPOSCart;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls,
  sqldb, uTypes, uMoneyTime, uOpsCatalog, uDatabaseOps, uAuthPrimitives, uSecurityAuth,
  uReceiptData, uCustomerDisplay, uAppServices, uTouchControls, uTouchHelpers,
  uPOSDialogs, uPOSReturnPark;

type
  TPOSCartBase = class(TComponent)
  protected
    FItems: TCartItemArray;
    FBuyer: TBuyerB2BInfo;
    FCart, FKitchen: TTouchGrid;
    FTotalLabel, FInfoLabel: TLabel;
    FB2BBtn: TTouchButton;
    procedure RefreshCart(ALastIndex: Integer = -1);
    procedure RefreshKitchen;
    function CartTotal: Int64;
    function SelectedLine: Integer;
    procedure Pay(AKind: TPaymentKind);
    procedure PlusClick(Sender: TObject);
    procedure MinusClick(Sender: TObject);
    procedure QtyClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    procedure ParkClick(Sender: TObject);
    procedure ResumeClick(Sender: TObject);
    procedure B2BClick(Sender: TObject);
    procedure ProformaClick(Sender: TObject);
    procedure CashClick(Sender: TObject);
    procedure MobilePayClick(Sender: TObject);
    procedure SplitClick(Sender: TObject);
  public
    { Tilføjer én vare (med evt. tilvalg); identiske linjer lægges sammen. }
    procedure AddProduct(AProductID: Int64);
    { [FR-POS-004] Returdialog for bonnummer ('' = spørg/seneste salg). }
    procedure OpenReturn(const AReceiptNo: String);
  end;

implementation

procedure TPOSCartBase.AddProduct(AProductID: Int64);
var
  Item: TCartItem;
  ModText: String;
  ModOre: Int64;
  I: Integer;
begin
  if (GAuth = nil) or not GAuth.HasPermission(permSell) then
  begin
    ShowError('Log ind med en bruger der må ekspedere.');
    Exit;
  end;
  try
    Item := GOps.LoadCartItem(AProductID, 1);
  except
    on E: Exception do
    begin
      ShowError(E.Message);
      Exit;
    end;
  end;
  if not ChooseModifiers(Item.Category, ModText, ModOre) then
    Exit;
  Item.ModifiersText := ModText;
  Item.ModifierPriceOre := ModOre;
  for I := 0 to High(FItems) do
    if (FItems[I].ProductID = Item.ProductID) and (FItems[I].ModifiersText = ModText) then
    begin
      FItems[I].Qty := FItems[I].Qty + 1;
      RefreshCart(I);
      Exit;
    end;
  SetLength(FItems, Length(FItems) + 1);
  FItems[High(FItems)] := Item;
  RefreshCart(High(FItems));
end;

procedure TPOSCartBase.RefreshCart(ALastIndex: Integer);
var
  I: Integer;
  Total, Vat, Dep: Int64;
  LineText: String;
begin
  FCart.ClearRows;
  for I := 0 to High(FItems) do
  begin
    LineText := FItems[I].Name;
    if FItems[I].ModifiersText <> '' then
      LineText := LineText + ' (' + FItems[I].ModifiersText + ')';
    if FItems[I].DepositOre > 0 then
      LineText := LineText + ' +pant';
    FCart.AddRow([LineText, FormatQty(FItems[I].Qty),
      FormatOre(FItems[I].UnitPriceOre + FItems[I].ModifierPriceOre),
      FormatOre(CartItemLineOre(FItems[I]) + CartItemDepositOre(FItems[I]))], I);
  end;
  FCart.FitColumns;
  if ALastIndex >= 0 then
    FCart.Row := ALastIndex + 1;
  CalcCartTotals(FItems, Total, Vat, Dep);
  FTotalLabel.Caption := Format('I alt: %s  (moms %s)', [FormatOreKr(Total), FormatOre(Vat)]);
  FB2BBtn.Checked := FBuyer.IsB2B;
  if FBuyer.IsB2B then
    FInfoLabel.Caption := 'B2B: ' + FBuyer.CompanyName + ', CVR ' + FBuyer.CVR
  else
    FInfoLabel.Caption := Format('Parkerede bonner: %d', [ParkedCartCount]);
  { [FR-RPT-004] Live kundedisplay. }
  if GCustomerDisplay <> nil then
  begin
    if Length(FItems) = 0 then
      GCustomerDisplay.ShowIdle
    else
      GCustomerDisplay.ShowCart(FItems, IfThen(ALastIndex >= 0, ALastIndex, High(FItems)));
  end;
end;

procedure TPOSCartBase.RefreshKitchen;
var
  Q: TSQLQuery;
  St: TKitchenStatus;
  C: TColor;
begin
  if (FKitchen = nil) or (GOps = nil) then
    Exit;
  FKitchen.ClearRows;
  Q := GOps.DB.OpenQuery('SELECT id, order_no, status FROM kitchen_orders ' +
    'WHERE status <> ''DELIVERED'' ORDER BY id', []);
  try
    while not Q.EOF do
    begin
      St := StrToKitchenStatus(Q.Fields[2].AsString);
      case St of
        ksReady: C := CLR_GREEN;
        ksPreparing: C := CLR_ORANGE;
      else
        C := clNone;
      end;
      { Træningsordre: lyserød + [TRÆNING]-mærke i split-screen køkkenkøen. }
      if IsTrainingOrderNo(Q.Fields[1].AsString) then
      begin
        if St = ksReceived then
          C := CLR_TRAINING;
        FKitchen.AddRow([Q.Fields[1].AsString + ' ' + Trim(KITCHEN_TRAINING_MARKER),
          KITCHEN_STATUS_DB[St]], Q.Fields[0].AsLargeInt, C);
      end
      else
        FKitchen.AddRow([Q.Fields[1].AsString, KITCHEN_STATUS_DB[St]], Q.Fields[0].AsLargeInt, C);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TPOSCartBase.CartTotal: Int64;
var
  Vat, Dep: Int64;
begin
  CalcCartTotals(FItems, Result, Vat, Dep);
end;

function TPOSCartBase.SelectedLine: Integer;
begin
  if (FCart.Row >= 1) and (FCart.Row <= Length(FItems)) then
    Result := FCart.RowID[FCart.Row]
  else
    Result := -1;
end;

{ [FR-PAY-001] Betaling -> atomisk salg -> bon -> skuffe -> byttepenge. }
procedure TPOSCartBase.Pay(AKind: TPaymentKind);
var
  Method: TPaymentMethod;
  Cash, Fee: Int64;
  Res: TSaleResult;
  Err, Msg: String;
  Data: TReceiptData;
begin
  if Length(FItems) = 0 then
    Exit;
  if (GAuth = nil) or not GAuth.HasPermission(permSell) then
  begin
    ShowError('Du har ikke adgang til at ekspedere.');
    Exit;
  end;
  { [FR-POS-003] Påmindelse om købers CVR ved større beløb. }
  if (not FBuyer.IsB2B) and (CartTotal >= B2B_REMINDER_THRESHOLD_ORE) and
    AskConfirm('Beløbet er ' + FormatOreKr(CartTotal) + '. Skal købers firmanavn og CVR på bonen?') then
    EditBuyerInfo(FBuyer);
  if not RunPaymentDialog(CartTotal, AKind, ShopName + ' ' + TerminalID, Method, Cash, Fee) then
  begin
    RefreshCart;
    Exit;
  end;
  try
    Res := GOps.CompleteSale(FItems, FBuyer, Method, Cash, Fee);
  except
    on E: Exception do
    begin
      ShowError('Salget kunne ikke gennemføres: ' + E.Message);
      Exit;
    end;
  end;
  Err := PrintJournalReceipt(Res.ReceiptNo);
  if (Res.CashAppliedOre > 0) and (GPrinter <> nil) then
    GPrinter.OpenDrawer;
  FItems := nil;
  FBuyer := EmptyBuyerInfo;
  RefreshCart;
  RefreshKitchen;
  { Byttepenge + kvitterings-QR på kundedisplayet (vender selv tilbage efter 8 sek.). }
  if GCustomerDisplay <> nil then
  begin
    Data := LoadReceiptData(Res.ReceiptNo);
    GCustomerDisplay.ShowChange(Res.CashReceivedOre, Res.ChangeOre, Data.ReceiptQRPayload);
  end;
  Msg := Format('Bon %s gennemført.', [Res.ReceiptNo]);
  if Res.OrderNo <> '' then
    Msg := Msg + LineEnding + 'Ordrenummer: ' + Res.OrderNo;
  if Res.ChangeOre > 0 then
    Msg := Msg + LineEnding + LineEnding + 'BYTTEPENGE: ' + FormatOreKr(Res.ChangeOre);
  if Err <> '' then
    Msg := Msg + LineEnding + LineEnding + 'Bonprinter: ' + Err;
  ShowInfo(Msg);
end;

procedure TPOSCartBase.PlusClick(Sender: TObject);
var
  I: Integer;
begin
  I := SelectedLine;
  if I < 0 then
    Exit;
  FItems[I].Qty := FItems[I].Qty + 1;
  RefreshCart(I);
end;

procedure TPOSCartBase.MinusClick(Sender: TObject);
var
  I: Integer;
begin
  I := SelectedLine;
  if I < 0 then
    Exit;
  if FItems[I].Qty > 1 + QTY_EPSILON then
  begin
    FItems[I].Qty := FItems[I].Qty - 1;
    RefreshCart(I);
  end
  else
    DeleteClick(Sender);
end;

procedure TPOSCartBase.QtyClick(Sender: TObject);
var
  I: Integer;
  Q: Double;
begin
  I := SelectedLine;
  if I < 0 then
    Exit;
  Q := FItems[I].Qty;
  if TouchInputQty('Antal', 'Antal af ' + FItems[I].Name + ':', Q) and (Q > 0) then
  begin
    FItems[I].Qty := Q;
    RefreshCart(I);
  end;
end;

procedure TPOSCartBase.DeleteClick(Sender: TObject);
var
  I: Integer;
begin
  I := SelectedLine;
  if I < 0 then
    Exit;
  Delete(FItems, I, 1);
  RefreshCart(Min(I, High(FItems)));
end;

procedure TPOSCartBase.ClearClick(Sender: TObject);
begin
  if (Length(FItems) > 0) and AskConfirm('Ryd hele bonen?') then
  begin
    FItems := nil;
    FBuyer := EmptyBuyerInfo;
    RefreshCart;
  end;
end;

procedure TPOSCartBase.ParkClick(Sender: TObject);
var
  Note: String;
begin
  if Length(FItems) = 0 then
    Exit;
  Note := '';
  if not TouchInputText('Parker bon', 'Note (f.eks. bordnummer eller kundens navn):', Note) then
    Exit;
  try
    ParkCart(FItems, FBuyer, Note);
    FItems := nil;
    FBuyer := EmptyBuyerInfo;
    RefreshCart;
  except
    on E: Exception do
      ShowError(E.Message);
  end;
end;

procedure TPOSCartBase.ResumeClick(Sender: TObject);
var
  C: TParkedCart;
begin
  if (Length(FItems) > 0) and not AskConfirm('Den aktuelle bon ryddes. Fortsæt?') then
    Exit;
  if ResumeParkedCart(C) then
  begin
    FItems := Copy(C.Items);
    FBuyer := C.BuyerInfo;
    RefreshCart(High(FItems));
  end;
end;

procedure TPOSCartBase.B2BClick(Sender: TObject);
begin
  EditBuyerInfo(FBuyer);
  RefreshCart;
end;

procedure TPOSCartBase.OpenReturn(const AReceiptNo: String);
var
  No, Err: String;
begin
  if (GAuth = nil) or not GAuth.HasPermission(permRefund) then
  begin
    ShowError('Retur kræver en kasseansvarlig (log ind med rettighed til retur).');
    Exit;
  end;
  No := RunReturnDialog(AReceiptNo);
  if No = '' then
    Exit;
  Err := PrintJournalReceipt(No);
  if Err <> '' then
    ShowError('Returbon ' + No + ' er bogført, men kunne ikke udskrives: ' + Err);
end;

procedure TPOSCartBase.ProformaClick(Sender: TObject);
var
  No, Err: String;
begin
  if Length(FItems) = 0 then
    Exit;
  try
    No := GOps.LogProformaPrint(FItems);
    Err := PrintJournalReceipt(No);
    if Err <> '' then
      ShowError('Mellemregning ' + No + ' kunne ikke udskrives: ' + Err);
  except
    on E: Exception do
      ShowError(E.Message);
  end;
end;

{ [LEG-TRN-001] Træningstilstand: TRAINING_SALE uden lager og omsætning. }
procedure TPOSCartBase.CashClick(Sender: TObject);
begin
  Pay(pkCash);
end;

procedure TPOSCartBase.MobilePayClick(Sender: TObject);
begin
  Pay(pkMobilePay);
end;

procedure TPOSCartBase.SplitClick(Sender: TObject);
begin
  Pay(pkSplit);
end;

end.

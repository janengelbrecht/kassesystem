{ ==============================================================================
  uPOSReturnPark.pas — Hel/delvis returnering og parkerede bonner
  SRS-POS-LZR-2026-V1.3 · [FR-POS-002] [FR-POS-004] [UI-TCH-001] [ARK-MOD-001]

  Under-unit til uTabPOS.
  - RunReturnDialog: åbner en original bon (scannet returstregkode, tastet nr.
    eller seneste salg), viser de varer der stadig kan returneres
    (TOpsSales.GetRefundableItems — overretur er umulig), lader ekspedienten
    vælge hel eller delvis retur pr. linje og udfører TOpsSales.CreateRefund
    (signeret REFUND-post med negativt fortegn og lager-tilbageførsel).
  - Parkerede bonner: TParkedCart gemmes som JSON i app_settings
    ('parked_carts_<TerminalID>'), så en parkeret bon overlever genstart.
    Parkering påvirker hverken journal, lager eller omsætning.
  ============================================================================== }
unit uPOSReturnPark;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, fpjson, jsonparser,
  uTypes, uMoneyTime, uOpsCatalog, uDatabaseOps, uAppServices, uTouchControls, uTouchHelpers;

type
  TParkedCartArray = array of TParkedCart;

{ [FR-POS-004] Returnerer det nye returbonnummer ('' = afbrudt). }
function RunReturnDialog(const AReceiptNo: String): String;

{ [FR-POS-002] Parkerede bonner. }
function LoadParkedCarts: TParkedCartArray;
procedure SaveParkedCarts(const ACarts: TParkedCartArray);
procedure ParkCart(const AItems: TCartItemArray; const ABuyer: TBuyerB2BInfo; const ANote: String);
{ Viser listen; den valgte bon fjernes fra listen og returneres. }
function ResumeParkedCart(out ACart: TParkedCart): Boolean;
function ParkedCartCount: Integer;

implementation

type
  { Hjælpeobjekt til returdialogens knapper (metoder kræver et objekt). }
  TReturnDialogLogic = class
    Grid: TTouchGrid;
    Items: TCartItemArray;
    ReturnQty: array of Double;
    procedure Refresh;
    procedure ToggleRow(Sender: TObject);
    procedure SetQty(Sender: TObject);
    procedure SelectAll(Sender: TObject);
  end;

procedure TReturnDialogLogic.Refresh;
var
  I, KeepRow: Integer;
begin
  KeepRow := Grid.Row;
  Grid.ClearRows;
  for I := 0 to High(Items) do
    Grid.AddRow([Items[I].Name + IfThen(Items[I].ModifiersText <> '', ' (' + Items[I].ModifiersText + ')', ''),
      FormatQty(Items[I].Qty), FormatQty(ReturnQty[I]),
      FormatOreKr(Round((Items[I].UnitPriceOre + Items[I].ModifierPriceOre) * ReturnQty[I]))],
      I, IfThen(ReturnQty[I] > 0, CLR_YELLOW, clNone));
  Grid.FitColumns;
  if (KeepRow >= 1) and (KeepRow < Grid.RowCount) then
    Grid.Row := KeepRow;
end;

procedure TReturnDialogLogic.ToggleRow(Sender: TObject);
var
  I: Integer;
begin
  if Grid.Row < 1 then
    Exit;
  I := Grid.RowID[Grid.Row];
  if ReturnQty[I] > 0 then
    ReturnQty[I] := 0
  else
    ReturnQty[I] := Items[I].Qty;
  Refresh;
end;

procedure TReturnDialogLogic.SetQty(Sender: TObject);
var
  I: Integer;
  Q: Double;
begin
  if Grid.Row < 1 then
    Exit;
  I := Grid.RowID[Grid.Row];
  Q := ReturnQty[I];
  if not TouchInputQty('Delvis retur', 'Antal der returneres af "' + Items[I].Name +
    '" (højst ' + FormatQty(Items[I].Qty) + '):', Q) then
    Exit;
  if (Q < 0) or (Q > Items[I].Qty + QTY_EPSILON) then
  begin
    ShowError('Antallet skal være mellem 0 og ' + FormatQty(Items[I].Qty) + '.');
    Exit;
  end;
  ReturnQty[I] := Q;
  Refresh;
end;

procedure TReturnDialogLogic.SelectAll(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to High(Items) do
    ReturnQty[I] := Items[I].Qty;
  Refresh;
end;

function RunReturnDialog(const AReceiptNo: String): String;
var
  ReceiptNo: String;
  F: TForm;
  Logic: TReturnDialogLogic;
  Bar, Tools: TPanel;
  MethodBox: TComboBox;
  B: TTouchButton;
  Ret: TCartItemArray;
  I: Integer;
  Res: TSaleResult;
begin
  Result := '';
  ReceiptNo := Trim(AReceiptNo);
  if ReceiptNo = '' then
  begin
    ReceiptNo := GOps.LastSaleReceiptNo;
    if not TouchInputText('Retur', 'Original bonnummer (scan returstregkoden eller tast):', ReceiptNo) then
      Exit;
  end;
  Logic := TReturnDialogLogic.Create;
  F := TForm.CreateNew(nil);
  try
    try
      Logic.Items := GOps.GetRefundableItems(ReceiptNo);
    except
      on E: Exception do
      begin
        ShowError('Bon ' + ReceiptNo + ' kan ikke returneres: ' + E.Message);
        Exit;
      end;
    end;
    if Length(Logic.Items) = 0 then
    begin
      ShowError('Bon ' + ReceiptNo + ' findes ikke eller er allerede returneret fuldt ud.');
      Exit;
    end;
    SetLength(Logic.ReturnQty, Length(Logic.Items));
    F.Caption := 'Hel/delvis retur af ' + ReceiptNo;
    F.Position := poScreenCenter;
    F.BorderStyle := bsDialog;
    F.Width := S96(760);
    F.Height := S96(620);
    NewLabel(F, F, 'Tryk på en linje og vælg "Marker/fjern" eller "Ret antal". ' +
      'Kun varer der endnu ikke er returneret vises.', alTop);
    Bar := NewGridPanel(F, F, 2, alBottom);
    MethodBox := NewLabeledCombo(F, F, 'Tilbagebetaling:', ['Kontant', 'MobilePay']);
    MethodBox.Parent.Align := alBottom;
    Tools := NewGridPanel(F, F, 3, alBottom);
    Logic.Grid := NewGrid(F, F, ['Vare', 'Kan returneres', 'Returneres', 'Beløb']);
    NewButton(F, Tools, 'Marker/fjern', tbkAction, @Logic.ToggleRow);
    NewButton(F, Tools, 'Ret antal', tbkAction, @Logic.SetQty);
    NewButton(F, Tools, 'Hel retur', tbkNormal, @Logic.SelectAll);
    B := NewButton(F, Bar, 'Annuller', tbkDanger, nil);
    B.ModalResult := mrCancel;
    B := NewButton(F, Bar, 'Udfør retur', tbkPayment, nil);
    B.ModalResult := mrOK;
    Logic.Refresh;
    while F.ShowModal = mrOK do
    begin
      Ret := nil;
      for I := 0 to High(Logic.Items) do
        if Logic.ReturnQty[I] > QTY_EPSILON then
        begin
          SetLength(Ret, Length(Ret) + 1);
          Ret[High(Ret)] := Logic.Items[I];
          Ret[High(Ret)].Qty := Logic.ReturnQty[I];
          Ret[High(Ret)].SelectedForReturn := True;
        end;
      if Length(Ret) = 0 then
      begin
        ShowError('Vælg mindst én vare der skal returneres.');
        Continue;
      end;
      try
        if MethodBox.ItemIndex = 1 then
          Res := GOps.CreateRefund(ReceiptNo, Ret, pmMobilePay)
        else
          Res := GOps.CreateRefund(ReceiptNo, Ret, pmCash);
        Result := Res.ReceiptNo;
        ShowInfo(Format('Retur %s gennemført. Udbetal %s %s.', [Res.ReceiptNo,
          FormatOreKr(Abs(Res.TotalOre)), LowerCase(MethodBox.Text)]));
        Break;
      except
        on E: Exception do
          ShowError('Returnering fejlede: ' + E.Message);
      end;
    end;
  finally
    F.Free;
    Logic.Free;
  end;
end;

{ ------------------------------------------------------------------------------
  Parkerede bonner [FR-POS-002]
  ------------------------------------------------------------------------------ }

function ParkKey: String;
begin
  Result := 'parked_carts_' + TerminalID;
end;

function ItemToJSON(const AItem: TCartItem): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('product_id', AItem.ProductID);
  Result.Add('sku', AItem.SKU);
  Result.Add('name', AItem.Name);
  Result.Add('category', AItem.Category);
  Result.Add('qty', AItem.Qty);
  Result.Add('unit_price_ore', AItem.UnitPriceOre);
  Result.Add('deposit_ore', AItem.DepositOre);
  Result.Add('vat_rate', AItem.VatRate);
  Result.Add('account_no', AItem.AccountNo);
  Result.Add('requires_kitchen', AItem.RequiresKitchen);
  Result.Add('modifiers_text', AItem.ModifiersText);
  Result.Add('modifier_price_ore', AItem.ModifierPriceOre);
end;

function ItemFromJSON(AObj: TJSONObject): TCartItem;
begin
  Result := Default(TCartItem);
  Result.ProductID := AObj.Get('product_id', Int64(0));
  Result.SKU := AObj.Get('sku', '');
  Result.Name := AObj.Get('name', '');
  Result.Category := AObj.Get('category', '');
  Result.Qty := AObj.Get('qty', 1.0);
  Result.UnitPriceOre := AObj.Get('unit_price_ore', Int64(0));
  Result.DepositOre := AObj.Get('deposit_ore', Int64(0));
  Result.VatRate := AObj.Get('vat_rate', 0.25);
  Result.AccountNo := AObj.Get('account_no', 1000);
  Result.RequiresKitchen := AObj.Get('requires_kitchen', False);
  Result.ModifiersText := AObj.Get('modifiers_text', '');
  Result.ModifierPriceOre := AObj.Get('modifier_price_ore', Int64(0));
end;

function LoadParkedCarts: TParkedCartArray;
var
  Data: TJSONData;
  Arr, ItemsArr: TJSONArray;
  Obj: TJSONObject;
  I, J: Integer;
begin
  Result := nil;
  Data := nil;
  try
    Data := GetJSON(GOps.DB.GetSetting(ParkKey, '[]'));
  except
    Exit;  { beskadiget værdi behandles som tom liste }
  end;
  try
    if not (Data is TJSONArray) then
      Exit;
    Arr := TJSONArray(Data);
    SetLength(Result, Arr.Count);
    for I := 0 to Arr.Count - 1 do
    begin
      Obj := Arr.Objects[I];
      Result[I].ParkID := Obj.Get('park_id', '');
      Result[I].ParkedAt := Obj.Get('parked_at', '');
      Result[I].Note := Obj.Get('note', '');
      Result[I].BuyerInfo := EmptyBuyerInfo;
      Result[I].BuyerInfo.IsB2B := Obj.Get('b2b', False);
      Result[I].BuyerInfo.CompanyName := Obj.Get('company', '');
      Result[I].BuyerInfo.CVR := Obj.Get('cvr', '');
      ItemsArr := Obj.Arrays['items'];
      SetLength(Result[I].Items, ItemsArr.Count);
      for J := 0 to ItemsArr.Count - 1 do
        Result[I].Items[J] := ItemFromJSON(ItemsArr.Objects[J]);
    end;
  finally
    Data.Free;
  end;
end;

procedure SaveParkedCarts(const ACarts: TParkedCartArray);
var
  Arr, ItemsArr: TJSONArray;
  Obj: TJSONObject;
  I, J: Integer;
begin
  Arr := TJSONArray.Create;
  try
    for I := 0 to High(ACarts) do
    begin
      Obj := TJSONObject.Create;
      Obj.Add('park_id', ACarts[I].ParkID);
      Obj.Add('parked_at', ACarts[I].ParkedAt);
      Obj.Add('note', ACarts[I].Note);
      Obj.Add('b2b', ACarts[I].BuyerInfo.IsB2B);
      Obj.Add('company', ACarts[I].BuyerInfo.CompanyName);
      Obj.Add('cvr', ACarts[I].BuyerInfo.CVR);
      ItemsArr := TJSONArray.Create;
      for J := 0 to High(ACarts[I].Items) do
        ItemsArr.Add(ItemToJSON(ACarts[I].Items[J]));
      Obj.Add('items', ItemsArr);
      Arr.Add(Obj);
    end;
    GOps.DB.SetSetting(ParkKey, Arr.AsJSON);
  finally
    Arr.Free;
  end;
end;

procedure ParkCart(const AItems: TCartItemArray; const ABuyer: TBuyerB2BInfo; const ANote: String);
var
  Carts: TParkedCartArray;
  C: TParkedCart;
  Seq: Int64;
begin
  if Length(AItems) = 0 then
    raise Exception.Create('Der er ingen varer at parkere.');
  Carts := LoadParkedCarts;
  Seq := GOps.DB.GetSettingInt('parked_cart_seq', 0) + 1;
  GOps.DB.SetSetting('parked_cart_seq', IntToStr(Seq));
  C := Default(TParkedCart);
  C.ParkID := Format('%s-P%.3d', [TerminalID, Seq]);
  C.ParkedAt := CETNowStr;
  C.Note := ANote;
  C.Items := Copy(AItems);
  C.BuyerInfo := ABuyer;
  SetLength(Carts, Length(Carts) + 1);
  Carts[High(Carts)] := C;
  SaveParkedCarts(Carts);
  GOps.DB.WriteAuditLog(GOps.CurrentUserID, 'CART_PARKED', C.ParkID + ' ' + ANote);
end;

function ParkedCartCount: Integer;
begin
  Result := Length(LoadParkedCarts);
end;

function ResumeParkedCart(out ACart: TParkedCart): Boolean;
var
  Carts: TParkedCartArray;
  F: TForm;
  Grid: TTouchGrid;
  Bar: TPanel;
  B: TTouchButton;
  I, Idx: Integer;
  Total, Vat, Dep: Int64;
begin
  Result := False;
  ACart := Default(TParkedCart);
  Carts := LoadParkedCarts;
  if Length(Carts) = 0 then
  begin
    ShowInfo('Der er ingen parkerede bonner.');
    Exit;
  end;
  F := TForm.CreateNew(nil);
  try
    F.Caption := 'Parkerede bonner';
    F.Position := poScreenCenter;
    F.BorderStyle := bsDialog;
    F.Width := S96(720);
    F.Height := S96(520);
    Bar := NewGridPanel(F, F, 2, alBottom);
    Grid := NewGrid(F, F, ['Nr.', 'Parkeret', 'Note', 'Varer', 'Total']);
    for I := 0 to High(Carts) do
    begin
      CalcCartTotals(Carts[I].Items, Total, Vat, Dep);
      Grid.AddRow([Carts[I].ParkID, Carts[I].ParkedAt, Carts[I].Note,
        IntToStr(Length(Carts[I].Items)), FormatOreKr(Total)], I);
    end;
    Grid.FitColumns;
    Grid.Row := 1;
    B := NewButton(F, Bar, 'Annuller', tbkDanger, nil);
    B.ModalResult := mrCancel;
    B := NewButton(F, Bar, 'Genoptag valgte', tbkSuccess, nil);
    B.ModalResult := mrOK;
    if (F.ShowModal <> mrOK) or (Grid.Row < 1) then
      Exit;
    Idx := Grid.RowID[Grid.Row];
    ACart := Carts[Idx];
    Delete(Carts, Idx, 1);
    SaveParkedCarts(Carts);
    GOps.DB.WriteAuditLog(GOps.CurrentUserID, 'CART_RESUMED', ACart.ParkID);
    Result := True;
  finally
    F.Free;
  end;
end;

end.

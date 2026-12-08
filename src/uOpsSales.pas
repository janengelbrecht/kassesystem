{ ==============================================================================
  uOpsSales.pas — Salg, delbetaling, retur, køkkenkø og øvrige journalhændelser
  SRS-POS-LZR-2026-V1.3 · [FR-PAY-001] [FR-POS-003] [FR-POS-004] [FR-KIT-001]
                          [FR-INV-001] [LEG-TRN-001]

  Under-unit ([ARK-MOD-001]) i arvekæden TOpsCatalog -> TOpsSales -> TOpsSales.
  Hvert salg/retur udføres atomisk i én SQL-transaktion: fortløbende bonnummer
  med Terminal-ID, signeret journalpost, lagertræk (rekursivt for opskrift og
  combo) og køkkenordre. Træningssalg og mellemregning rører aldrig lager eller
  omsætning.
  ============================================================================== }
unit uOpsSales;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, sqldb, uTypes, uMoneyTime, uDatabase, uJournal, uOpsCatalog;

type
  TOpsSales = class(TOpsCatalog)
  private
    function RefundedQty(const AReceiptNo: String; AProductID: Int64; const AModifiers: String): Double;
  public
    { [FR-PAY-001] Kontant, MobilePay eller delbetaling (kontant + MobilePay-rest). }
    function CompleteSale(const AItems: TCartItemArray; const ABuyer: TBuyerB2BInfo;
      AMethod: TPaymentMethod; ACashReceivedOre, AMobilePayFeeOre: Int64): TSaleResult;
    function GetReceiptItems(const AReceiptNo: String): TCartItemArray;
    function GetRefundableItems(const AReceiptNo: String): TCartItemArray;
    function LastSaleReceiptNo: String;
    { [FR-POS-004] Hel eller delvis returnering med lager-tilbageførsel. }
    function CreateRefund(const AOriginalReceiptNo: String; const AReturnItems: TCartItemArray;
      AMethod: TPaymentMethod): TSaleResult;

    procedure UpdateKitchenStatus(AOrderID: Int64; AStatus: TKitchenStatus);
    { X_REPORT, CASH_IN, CASH_OUT, DRAWER_OPEN, TIME_ADJUST, VOID, PROFORMA_PRINT. }
    function LogJournalEvent(AType: TJournalEventType; AAmountOre: Int64; const ANote: String;
      AExtra: TJSONObject = nil): String;
    function LogProformaPrint(const AItems: TCartItemArray): String;
  end;

implementation

{ ---------------- Salg ---------------- }

function TOpsSales.CompleteSale(const AItems: TCartItemArray; const ABuyer: TBuyerB2BInfo;
  AMethod: TPaymentMethod; ACashReceivedOre, AMobilePayFeeOre: Int64): TSaleResult;
var
  Entry: TJournalEntryData;
  Payload, PayObj: TJSONObject;
  Summary: String;
  I: Integer;
begin
  RequireUser;
  if Length(AItems) = 0 then
    raise EPOSOperationError.Create('Kurven er tom.');
  Result := Default(TSaleResult);
  CalcCartTotals(AItems, Result.TotalOre, Result.VatOre, Result.DepositOre);
  if Result.TotalOre <= 0 then
    raise EPOSOperationError.Create('Salgets total skal være større end 0,00 kr.');

  { [FR-PAY-001] Betalingsfordeling i eksakt øre-aritmetik. }
  case AMethod of
    pmCash:
      begin
        if ACashReceivedOre < Result.TotalOre then
          raise EPOSOperationError.Create('Modtaget kontantbeløb er mindre end totalen.');
        Result.CashReceivedOre := ACashReceivedOre;
        Result.CashAppliedOre := Result.TotalOre;
        Result.ChangeOre := ACashReceivedOre - Result.TotalOre;
      end;
    pmMobilePay:
      Result.MobilePayOre := Result.TotalOre;
    pmSplitCashMobilePay:
      begin
        if (ACashReceivedOre <= 0) or (ACashReceivedOre >= Result.TotalOre) then
          raise EPOSOperationError.Create('Delbetaling kræver et kontantbeløb mellem 0 og totalen.');
        Result.CashReceivedOre := ACashReceivedOre;
        Result.CashAppliedOre := ACashReceivedOre;
        Result.MobilePayOre := Result.TotalOre - ACashReceivedOre;
      end;
  end;
  if Result.MobilePayOre > 0 then
    Result.MobilePayFeeOre := AMobilePayFeeOre;
  Result.IsTraining := FTrainingMode;

  FDB.BeginTransaction;
  try
    if FTrainingMode then
    begin
      Result.ReceiptNo := FJournal.NextDocumentNo(dkTraining);
      { Træningsordrer får egen serie (K1-T#001), så den rigtige K1-#-serie er uberørt. }
      if KitchenSummary(AItems) <> '' then
        Result.OrderNo := FJournal.NextDocumentNo(dkTrainingOrder);
    end
    else
    begin
      Result.ReceiptNo := FJournal.NextDocumentNo(dkReceipt);
      Result.OrderNo := FJournal.NextDocumentNo(dkOrder);
    end;

    Payload := TJSONObject.Create;
    try
      Payload.Add('receipt_no', Result.ReceiptNo);
      Payload.Add('order_no', Result.OrderNo);
      Payload.Add('mode', ModeText);
      Payload.Add('items', ItemsToJSON(AItems, 1));
      PayObj := TJSONObject.Create;
      PayObj.Add('method', PAYMENT_METHOD_DB[AMethod]);
      PayObj.Add('cash_received_ore', Result.CashReceivedOre);
      PayObj.Add('cash_applied_ore', Result.CashAppliedOre);
      PayObj.Add('change_ore', Result.ChangeOre);
      PayObj.Add('mobilepay_ore', Result.MobilePayOre);
      PayObj.Add('mobilepay_fee_ore', Result.MobilePayFeeOre);
      Payload.Add('payment', PayObj);
      if ABuyer.IsB2B then
        Payload.Add('buyer', TJSONObject.Create(['company_name', ABuyer.CompanyName, 'cvr', ABuyer.CVR]));

      Entry := Default(TJournalEntryData);
      if FTrainingMode then
        Entry.EventType := jetTrainingSale
      else
        Entry.EventType := jetSale;
      Entry.IsTraining := FTrainingMode;
      Entry.ReceiptNo := Result.ReceiptNo;
      if ABuyer.IsB2B then
        Entry.Buyer := ABuyer;
      Entry.PaymentMethod := PAYMENT_METHOD_DB[AMethod];
      Entry.TotalInclVatOre := Result.TotalOre;
      Entry.TotalVatOre := Result.VatOre;
      Entry.TotalDepositOre := Result.DepositOre;
      Entry.CashPaidOre := Result.CashAppliedOre;
      Entry.MobilePayPaidOre := Result.MobilePayOre;
      Entry.MobilePayFeeOre := Result.MobilePayFeeOre;
      Entry.EventID := ActiveEventID;
      Entry.UserID := FCurrentUserID;
      Entry.Payload := Payload;
      Result.EntryID := FJournal.AppendEntry(Entry);
    finally
      Payload.Free;
    end;

    { [LEG-TRN-001] Træningssalg rører aldrig lager. }
    if not FTrainingMode then
      for I := 0 to High(AItems) do
        if AItems[I].ProductID > 0 then
          ApplyStock(AItems[I].ProductID, -AItems[I].Qty, mtSale, Result.ReceiptNo, '', 0);
    { [FR-KIT-001] Kun requires_kitchen-varer sendes til køkkenet. Træningsordrer
      kommer også i køkkenkøen, så køkkenpersonalet kan øve, men de mærkes
      [TRÆNING] og nummereres i den separate K1-T#-serie. }
    Summary := KitchenSummary(AItems);
    if Summary <> '' then
    begin
      if FTrainingMode then
        Summary := KITCHEN_TRAINING_MARKER + Summary;
      FDB.ExecSQL('INSERT INTO kitchen_orders (terminal_id, order_no, receipt_no, items_summary, ' +
        'status, created_at, updated_at) VALUES (:p1, :p2, :p3, :p4, ''RECEIVED'', :p5, :p5)',
        [FJournal.TerminalID, Result.OrderNo, Result.ReceiptNo, Summary, FJournal.CurrentTimestamp]);
      Result.KitchenOrderID := FDB.LastInsertID;
    end;
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

{ ---------------- Returnering [FR-POS-004] ---------------- }

function TOpsSales.GetReceiptItems(const AReceiptNo: String): TCartItemArray;
begin
  Result := ReceiptItemsFromPayload(FDB.QueryString('SELECT payload_json FROM electronic_journal ' +
    'WHERE receipt_no = :p1 AND event_type = ''SALE''', [AReceiptNo]));
end;

function TOpsSales.RefundedQty(const AReceiptNo: String; AProductID: Int64;
  const AModifiers: String): Double;
var
  Q: TSQLQuery;
  Items: TCartItemArray;
  I: Integer;
begin
  Result := 0;
  Q := FDB.OpenQuery('SELECT payload_json FROM electronic_journal WHERE event_type = ''REFUND'' ' +
    'AND refund_of_receipt_no = :p1', [AReceiptNo]);
  try
    while not Q.EOF do
    begin
      Items := ReceiptItemsFromPayload(Q.Fields[0].AsString);
      for I := 0 to High(Items) do
        if (Items[I].ProductID = AProductID) and (Items[I].ModifiersText = AModifiers) then
          Result := Result + Items[I].Qty;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TOpsSales.GetRefundableItems(const AReceiptNo: String): TCartItemArray;
var
  Orig: TCartItemArray;
  I, N: Integer;
  Remaining: Double;
begin
  Orig := GetReceiptItems(AReceiptNo);
  Result := nil;
  SetLength(Result, Length(Orig));
  N := 0;
  for I := 0 to High(Orig) do
  begin
    Remaining := Orig[I].Qty - RefundedQty(AReceiptNo, Orig[I].ProductID, Orig[I].ModifiersText);
    if Remaining > QTY_EPSILON then
    begin
      Result[N] := Orig[I];
      Result[N].Qty := Remaining;
      Result[N].SelectedForReturn := True;
      Inc(N);
    end;
  end;
  SetLength(Result, N);
end;

function TOpsSales.LastSaleReceiptNo: String;
begin
  Result := FDB.QueryString('SELECT receipt_no FROM electronic_journal WHERE event_type = ''SALE'' ' +
    'ORDER BY entry_id DESC LIMIT 1', []);
end;

function TOpsSales.CreateRefund(const AOriginalReceiptNo: String; const AReturnItems: TCartItemArray;
  AMethod: TPaymentMethod): TSaleResult;
var
  Refundable, RefItems: TCartItemArray;
  I, J, N: Integer;
  Found: Boolean;
  Entry: TJournalEntryData;
  Payload: TJSONObject;
  Buyer: TBuyerB2BInfo;
begin
  RequireUser;
  if FTrainingMode then
    raise EPOSOperationError.Create('Returnering kan ikke udføres i træningstilstand.');
  if AMethod = pmSplitCashMobilePay then
    raise EPOSOperationError.Create('Vælg kontant eller MobilePay som tilbagebetalingsmiddel.');
  Refundable := GetRefundableItems(AOriginalReceiptNo);
  if Length(Refundable) = 0 then
    raise EPOSOperationError.CreateFmt('Bon %s findes ikke eller er allerede fuldt returneret.', [AOriginalReceiptNo]);

  { Validér hver returlinje mod resterende antal; priser hentes fra originalen. }
  SetLength(RefItems, 0);
  for I := 0 to High(AReturnItems) do
  begin
    if AReturnItems[I].Qty <= QTY_EPSILON then
      Continue;
    Found := False;
    for J := 0 to High(Refundable) do
      if (Refundable[J].ProductID = AReturnItems[I].ProductID)
        and (Refundable[J].ModifiersText = AReturnItems[I].ModifiersText) then
      begin
        if AReturnItems[I].Qty > Refundable[J].Qty + QTY_EPSILON then
          raise EPOSOperationError.CreateFmt('Der kan højst returneres %s stk. af %s.',
            [FormatFloat('0.##', Refundable[J].Qty, DanishFormatSettings), Refundable[J].Name]);
        N := Length(RefItems);
        SetLength(RefItems, N + 1);
        RefItems[N] := Refundable[J];
        RefItems[N].Qty := AReturnItems[I].Qty;
        Found := True;
        Break;
      end;
    if not Found then
      raise EPOSOperationError.CreateFmt('Varen "%s" findes ikke på bon %s.',
        [AReturnItems[I].Name, AOriginalReceiptNo]);
  end;
  if Length(RefItems) = 0 then
    raise EPOSOperationError.Create('Ingen varer er valgt til returnering.');

  Result := Default(TSaleResult);
  CalcCartTotals(RefItems, Result.TotalOre, Result.VatOre, Result.DepositOre);
  Result.TotalOre := -Result.TotalOre;
  Result.VatOre := -Result.VatOre;
  Result.DepositOre := -Result.DepositOre;
  if AMethod = pmCash then
    Result.CashAppliedOre := Result.TotalOre
  else
    Result.MobilePayOre := Result.TotalOre;
  Buyer := EmptyBuyerInfo;
  Buyer.CompanyName := FDB.QueryString('SELECT COALESCE(buyer_company_name, '''') FROM ' +
    'electronic_journal WHERE receipt_no = :p1', [AOriginalReceiptNo]);
  Buyer.CVR := FDB.QueryString('SELECT COALESCE(buyer_cvr, '''') FROM electronic_journal ' +
    'WHERE receipt_no = :p1', [AOriginalReceiptNo]);

  FDB.BeginTransaction;
  try
    Result.ReceiptNo := FJournal.NextDocumentNo(dkReceipt);
    Payload := TJSONObject.Create;
    try
      Payload.Add('receipt_no', Result.ReceiptNo);
      Payload.Add('refund_of_receipt_no', AOriginalReceiptNo);
      Payload.Add('mode', ModeText);
      Payload.Add('items', ItemsToJSON(RefItems, -1));
      Payload.Add('payment', TJSONObject.Create(['method', PAYMENT_METHOD_DB[AMethod],
        'cash_applied_ore', Result.CashAppliedOre, 'mobilepay_ore', Result.MobilePayOre]));
      Entry := Default(TJournalEntryData);
      Entry.EventType := jetRefund;
      Entry.ReceiptNo := Result.ReceiptNo;
      Entry.RefundOfReceiptNo := AOriginalReceiptNo;
      Entry.Buyer := Buyer;
      Entry.PaymentMethod := PAYMENT_METHOD_DB[AMethod];
      Entry.TotalInclVatOre := Result.TotalOre;
      Entry.TotalVatOre := Result.VatOre;
      Entry.TotalDepositOre := Result.DepositOre;
      Entry.CashPaidOre := Result.CashAppliedOre;
      Entry.MobilePayPaidOre := Result.MobilePayOre;
      Entry.EventID := ActiveEventID;
      Entry.UserID := FCurrentUserID;
      Entry.Payload := Payload;
      Result.EntryID := FJournal.AppendEntry(Entry);
    finally
      Payload.Free;
    end;
    { Lager-tilbageførsel af de returnerede varer (inkl. opskrift-komponenter). }
    for I := 0 to High(RefItems) do
      if RefItems[I].ProductID > 0 then
        ApplyStock(RefItems[I].ProductID, RefItems[I].Qty, mtSale, Result.ReceiptNo,
          'Retur af ' + AOriginalReceiptNo, 0);
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

{ ---------------- Køkken og øvrige journalhændelser ---------------- }

procedure TOpsSales.UpdateKitchenStatus(AOrderID: Int64; AStatus: TKitchenStatus);
begin
  FDB.ExecSQL('UPDATE kitchen_orders SET status = :p1, updated_at = :p2 WHERE id = :p3',
    [KITCHEN_STATUS_DB[AStatus], FJournal.CurrentTimestamp, AOrderID]);
end;

function TOpsSales.LogJournalEvent(AType: TJournalEventType; AAmountOre: Int64;
  const ANote: String; AExtra: TJSONObject): String;
var
  Kind: TDocumentKind;
  Entry: TJournalEntryData;
  Payload: TJSONObject;
  I: Integer;
begin
  RequireUser;
  case AType of
    jetXReport: Kind := dkXReport;
    jetCashIn: Kind := dkCashIn;
    jetCashOut: Kind := dkCashOut;
    jetDrawerOpen: Kind := dkDrawer;
    jetTimeAdjust: Kind := dkTimeAdjust;
    jetVoid: Kind := dkVoid;
    jetProformaPrint: Kind := dkProforma;
  else
    raise EPOSOperationError.Create('Salg, retur, træningssalg og Z-rapport har dedikerede metoder.');
  end;
  FDB.BeginTransaction;
  try
    Result := FJournal.NextDocumentNo(Kind);
    Payload := TJSONObject.Create;
    try
      if AExtra <> nil then
        for I := 0 to AExtra.Count - 1 do
          Payload.Add(AExtra.Names[I], AExtra.Items[I].Clone);
      Payload.Add('receipt_no', Result);
      Payload.Add('amount_ore', AAmountOre);
      Payload.Add('note', ANote);
      Payload.Add('mode', ModeText);
      Entry := Default(TJournalEntryData);
      Entry.EventType := AType;
      Entry.IsTraining := FTrainingMode;
      Entry.ReceiptNo := Result;
      if AType in [jetCashIn, jetCashOut] then
        Entry.CashPaidOre := Abs(AAmountOre);
      Entry.EventID := ActiveEventID;
      Entry.UserID := FCurrentUserID;
      Entry.Payload := Payload;
      FJournal.AppendEntry(Entry);
    finally
      Payload.Free;
    end;
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

function TOpsSales.LogProformaPrint(const AItems: TCartItemArray): String;
var
  Extra: TJSONObject;
  Total, Vat, Dep: Int64;
begin
  { [LEG-TRN-001] Mellemregning: logges uden lagertræk og uden omsætning. }
  CalcCartTotals(AItems, Total, Vat, Dep);
  Extra := TJSONObject.Create;
  try
    Extra.Add('items', ItemsToJSON(AItems, 1));
    Extra.Add('proforma_total_ore', Total);
    Result := LogJournalEvent(jetProformaPrint, 0, 'MELLEMREGNING - IKKE BETALT', Extra);
  finally
    Extra.Free;
  end;
end;

end.

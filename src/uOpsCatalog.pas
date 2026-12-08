{ ==============================================================================
  uOpsCatalog.pas — Basislag for TDatabaseOps: brugere, events, varer og lager
  SRS-POS-LZR-2026-V1.3 · [FR-INV-001] [FR-ACC-004] (event-kloning) [DB-TAB-002..005]

  Under-unit ([ARK-MOD-001]). TDatabaseOps er opbygget som en arvekæde:
    TOpsCatalog (denne unit) -> TOpsSales (uOpsSales) -> TDatabaseOps (uDatabaseOps)
  TOpsCatalog indeholder fælles tilstand (database, journal, aktiv bruger,
  træningstilstand), JSON-hjælpere til varelinjer samt den rekursive
  opskrift/combo-lageropløsning, som både salg og retur bruger.
  ============================================================================== }
unit uOpsCatalog;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, jsonparser, sqldb, uTypes, uMoneyTime, uHashUtils, uDatabase, uJournal;

type
  EPOSOperationError = class(Exception);

  TOpsCatalog = class
  protected
    FDB: TDatabaseManager;
    FJournal: TJournalWriter;
    FCurrentUserID: Int64;
    FTrainingMode: Boolean;
    procedure RequireUser;
    function ModeText: String;
    function ItemsToJSON(const AItems: TCartItemArray; ASign: Integer): TJSONArray;
    function ItemsFromJSON(AArr: TJSONArray): TCartItemArray;
    function ReceiptItemsFromPayload(const APayload: String): TCartItemArray;
    { Rekursiv lagerbevægelse: lagerførte varer direkte, opskrift/combo via komponenter. }
    procedure ApplyStock(AProductID: Int64; AQtyChange: Double; AMovement: TMovementType;
      const ARef, ANote: String; ADepth: Integer);
    function KitchenSummary(const AItems: TCartItemArray): String;
  public
    constructor Create(ADB: TDatabaseManager);
    destructor Destroy; override;

    function ActiveEventID: Int64;
    function CreateUser(const AUsername, AFullName: String; ARole: TUserRole; const APin: String): Int64;
    function CreateEvent(const AName, AEventDate, ALocation: String): Int64;
    procedure SetActiveEvent(AEventID: Int64);
    procedure AssignProductToEvent(AEventID, AProductID: Int64; const AColor: String; AShortcut, ASortOrder: Integer);
    function CloneEvent(ASourceEventID: Int64; const ANewName, ANewDate: String): Int64;

    function AddProduct(const ADef: TProductDef): Int64;
    procedure AddRecipeComponent(AParentID, AComponentID: Int64; AQty: Double);
    function AddModifier(const ACategory, ALabel: String; AExtraOre: Int64): Int64;
    function FindProductID(const ACode: String): Int64;
    function LoadCartItem(AProductID: Int64; AQty: Double): TCartItem;
    function LowStockCount: Integer;

    procedure RegisterStockMovement(AProductID: Int64; AMovement: TMovementType;
      AQtyChange: Double; const ANote: String);
    procedure SetCountedStock(AProductID: Int64; ACountedQty: Double; const ANote: String);

    property DB: TDatabaseManager read FDB;
    property Journal: TJournalWriter read FJournal;
    property CurrentUserID: Int64 read FCurrentUserID write FCurrentUserID;
    property TrainingMode: Boolean read FTrainingMode write FTrainingMode;
  end;

const
  QTY_EPSILON = 0.000001;

implementation

constructor TOpsCatalog.Create(ADB: TDatabaseManager);
begin
  inherited Create;
  FDB := ADB;
  FJournal := TJournalWriter.Create(ADB);
  FCurrentUserID := 0;
  FTrainingMode := False;
end;

destructor TOpsCatalog.Destroy;
begin
  FJournal.Free;
  inherited Destroy;
end;

procedure TOpsCatalog.RequireUser;
begin
  if FCurrentUserID <= 0 then
    raise EPOSOperationError.Create('Ingen ekspedition uden aktiv, autentificeret bruger.');
end;

function TOpsCatalog.ModeText: String;
begin
  if FDB.OperatingMode = omDemo then
    Result := OperatingModeToStr(omDemo)
  else if FTrainingMode then
    Result := OperatingModeToStr(omTraining)
  else
    Result := OperatingModeToStr(omProduction);
end;

{ ---------------- Brugere og events ---------------- }

function TOpsCatalog.ActiveEventID: Int64;
begin
  Result := FDB.QueryInt64('SELECT id FROM events WHERE is_active = 1 ORDER BY id DESC LIMIT 1', []);
end;

function TOpsCatalog.CreateUser(const AUsername, AFullName: String; ARole: TUserRole;
  const APin: String): Int64;
var
  Salt, Hash: String;
begin
  Salt := SecureRandomHex(16);
  Hash := HashSecret(APin, Salt, PBKDF2_ITERATIONS);
  FDB.ExecSQL('INSERT INTO users (username, full_name, role, password_hash, password_salt, ' +
    'pin_hash, created_at) VALUES (:p1, :p2, :p3, :p4, :p5, :p6, :p7)',
    [AUsername, AFullName, UserRoleToStr(ARole), Hash, Salt, Hash, CETNowStr]);
  Result := FDB.LastInsertID;
end;

function TOpsCatalog.CreateEvent(const AName, AEventDate, ALocation: String): Int64;
begin
  FDB.ExecSQL('INSERT INTO events (name, event_date, location, is_active, created_at) ' +
    'VALUES (:p1, :p2, NULLIF(:p3, ''''), 0, :p4)', [AName, AEventDate, ALocation, CETNowStr]);
  Result := FDB.LastInsertID;
end;

procedure TOpsCatalog.SetActiveEvent(AEventID: Int64);
begin
  FDB.BeginTransaction;
  try
    FDB.ExecSQL('UPDATE events SET is_active = CASE WHEN id = :p1 THEN 1 ELSE 0 END', [AEventID]);
    FDB.SetSetting('active_event_id', IntToStr(AEventID));
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

procedure TOpsCatalog.AssignProductToEvent(AEventID, AProductID: Int64; const AColor: String;
  AShortcut, ASortOrder: Integer);
begin
  FDB.ExecSQL('INSERT OR REPLACE INTO event_products (event_id, product_id, button_color, ' +
    'shortcut_key, sort_order) VALUES (:p1, :p2, :p3, :p4, :p5)',
    [AEventID, AProductID, AColor, AShortcut, ASortOrder]);
end;

function TOpsCatalog.CloneEvent(ASourceEventID: Int64; const ANewName, ANewDate: String): Int64;
begin
  { [FR-ACC-004] 1-klik kloning: nyt event med samme varesortiment og knapopsætning. }
  FDB.BeginTransaction;
  try
    Result := CreateEvent(ANewName, ANewDate,
      FDB.QueryString('SELECT location FROM events WHERE id = :p1', [ASourceEventID]));
    FDB.ExecSQL('INSERT INTO event_products (event_id, product_id, button_color, shortcut_key, ' +
      'sort_order) SELECT :p1, product_id, button_color, shortcut_key, sort_order ' +
      'FROM event_products WHERE event_id = :p2', [Result, ASourceEventID]);
    FDB.WriteAuditLog(FCurrentUserID, 'EVENT_CLONE',
      Format('Event %d klonet til %d (%s)', [ASourceEventID, Result, ANewName]));
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

{ ---------------- Produkter ---------------- }

function TOpsCatalog.AddProduct(const ADef: TProductDef): Int64;
begin
  FDB.BeginTransaction;
  try
    FDB.ExecSQL('INSERT INTO products (sku, barcode_raw, name, category, product_type, ' +
      'requires_kitchen, price_incl_vat, vat_rate, deposit_amount_incl_vat, ' +
      'accounting_account_no, stock_qty, reorder_threshold, button_color, shortcut_f_key) ' +
      'VALUES (:p1, NULLIF(:p2, ''''), :p3, :p4, :p5, :p6, :p7, :p8, :p9, :p10, 0, :p11, :p12, :p13)',
      [ADef.SKU, ADef.BarcodeRaw, ADef.Name, ADef.Category, PRODUCT_TYPE_DB[ADef.ProductType],
       ADef.RequiresKitchen, ADef.PriceInclVatOre, ADef.VatRate, ADef.DepositOre,
       ADef.AccountNo, ADef.ReorderThreshold, ADef.ButtonColor, ADef.ShortcutFKey]);
    Result := FDB.LastInsertID;
    { Startbeholdning registreres som varetilgang, så lagerhistorikken er sporbar. }
    if (ADef.ProductType = ptStocked) and (ADef.StockQty > 0) then
      RegisterStockMovement(Result, mtRestock, ADef.StockQty, 'Startbeholdning');
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

procedure TOpsCatalog.AddRecipeComponent(AParentID, AComponentID: Int64; AQty: Double);
begin
  if AParentID = AComponentID then
    raise EPOSOperationError.Create('En vare kan ikke være komponent i sig selv.');
  FDB.ExecSQL('INSERT OR REPLACE INTO product_recipes (parent_product_id, component_product_id, ' +
    'quantity_required) VALUES (:p1, :p2, :p3)', [AParentID, AComponentID, AQty]);
end;

function TOpsCatalog.AddModifier(const ACategory, ALabel: String; AExtraOre: Int64): Int64;
begin
  FDB.ExecSQL('INSERT INTO product_modifiers (category, label, extra_price_ore) VALUES (:p1, :p2, :p3)',
    [ACategory, ALabel, AExtraOre]);
  Result := FDB.LastInsertID;
end;

function TOpsCatalog.FindProductID(const ACode: String): Int64;
begin
  Result := FDB.QueryInt64('SELECT id FROM products WHERE (sku = :p1 OR barcode_raw = :p1) ' +
    'AND is_active = 1 LIMIT 1', [Trim(ACode)]);
end;

function TOpsCatalog.LoadCartItem(AProductID: Int64; AQty: Double): TCartItem;
var
  Q: TSQLQuery;
begin
  Result := Default(TCartItem);
  Q := FDB.OpenQuery('SELECT id, sku, name, category, price_incl_vat, deposit_amount_incl_vat, ' +
    'vat_rate, accounting_account_no, requires_kitchen FROM products WHERE id = :p1', [AProductID]);
  try
    if Q.EOF then
      raise EPOSOperationError.CreateFmt('Vare %d findes ikke.', [AProductID]);
    Result.ProductID := Q.Fields[0].AsLargeInt;
    Result.SKU := Q.Fields[1].AsString;
    Result.Name := Q.Fields[2].AsString;
    Result.Category := Q.Fields[3].AsString;
    Result.UnitPriceOre := Q.Fields[4].AsLargeInt;
    Result.DepositOre := Q.Fields[5].AsLargeInt;
    Result.VatRate := Q.Fields[6].AsFloat;
    Result.AccountNo := Q.Fields[7].AsInteger;
    Result.RequiresKitchen := Q.Fields[8].AsInteger <> 0;
    Result.Qty := AQty;
  finally
    Q.Free;
  end;
end;

function TOpsCatalog.LowStockCount: Integer;
begin
  { [FR-INV-001] Kun lagerførte varer har en fysisk beholdning. }
  Result := FDB.QueryInt64('SELECT COUNT(*) FROM products WHERE is_active = 1 AND ' +
    'product_type = ''stocked'' AND stock_qty <= reorder_threshold', []);
end;

{ ---------------- Lager ---------------- }

procedure TOpsCatalog.ApplyStock(AProductID: Int64; AQtyChange: Double; AMovement: TMovementType;
  const ARef, ANote: String; ADepth: Integer);
var
  PType: String;
  Q: TSQLQuery;
  CompIDs: array of Int64;
  CompQty: array of Double;
  I: Integer;
begin
  if ADepth > 8 then
    raise EPOSOperationError.Create('Opskrift/combo er cirkulær eller for dybt indlejret.');
  PType := FDB.QueryString('SELECT product_type FROM products WHERE id = :p1', [AProductID]);
  if PType = '' then
    raise EPOSOperationError.CreateFmt('Vare %d findes ikke.', [AProductID]);
  if StrToProductType(PType) = ptStocked then
  begin
    FDB.ExecSQL('UPDATE products SET stock_qty = stock_qty + :p1 WHERE id = :p2', [AQtyChange, AProductID]);
    FDB.ExecSQL('INSERT INTO stock_movements (product_id, movement_type, qty_change, reference_id, ' +
      'note, user_id, created_at) VALUES (:p1, :p2, :p3, :p4, NULLIF(:p5, ''''), :p6, :p7)',
      [AProductID, MOVEMENT_TYPE_DB[AMovement], AQtyChange, ARef, ANote, FCurrentUserID,
       FJournal.CurrentTimestamp]);
    Exit;
  end;
  { Opskrift/combo: komponenterne indlæses først, så forespørgslen er lukket før rekursion. }
  SetLength(CompIDs, 0);
  SetLength(CompQty, 0);
  Q := FDB.OpenQuery('SELECT component_product_id, quantity_required FROM product_recipes ' +
    'WHERE parent_product_id = :p1', [AProductID]);
  try
    while not Q.EOF do
    begin
      SetLength(CompIDs, Length(CompIDs) + 1);
      SetLength(CompQty, Length(CompQty) + 1);
      CompIDs[High(CompIDs)] := Q.Fields[0].AsLargeInt;
      CompQty[High(CompQty)] := Q.Fields[1].AsFloat;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  for I := 0 to High(CompIDs) do
    ApplyStock(CompIDs[I], AQtyChange * CompQty[I], AMovement, ARef, ANote, ADepth + 1);
end;

procedure TOpsCatalog.RegisterStockMovement(AProductID: Int64; AMovement: TMovementType;
  AQtyChange: Double; const ANote: String);
begin
  RequireUser;
  FDB.BeginTransaction;
  try
    ApplyStock(AProductID, AQtyChange, AMovement,
      Format('%s-%s', [FJournal.TerminalID, MOVEMENT_TYPE_DB[AMovement]]), ANote, 0);
    FDB.CommitTransaction;
  except
    FDB.RollbackTransaction;
    raise;
  end;
end;

procedure TOpsCatalog.SetCountedStock(AProductID: Int64; ACountedQty: Double; const ANote: String);
var
  Current: Double;
begin
  Current := FDB.QueryFloat('SELECT stock_qty FROM products WHERE id = :p1', [AProductID]);
  if Abs(ACountedQty - Current) > QTY_EPSILON then
    RegisterStockMovement(AProductID, mtCountAdjustment, ACountedQty - Current, ANote);
end;

{ ---------------- JSON-hjælpere til varelinjer ---------------- }

function TOpsCatalog.ItemsToJSON(const AItems: TCartItemArray; ASign: Integer): TJSONArray;
var
  I: Integer;
  O: TJSONObject;
begin
  { Mængder gemmes som heltal i tusindedele og momssats i basispoint, så den
    kanoniske JSON aldrig indeholder flydende tal (deterministisk hash). }
  Result := TJSONArray.Create;
  for I := 0 to High(AItems) do
  begin
    O := TJSONObject.Create;
    O.Add('product_id', AItems[I].ProductID);
    O.Add('sku', AItems[I].SKU);
    O.Add('name', AItems[I].Name);
    O.Add('category', AItems[I].Category);
    O.Add('qty_milli', Int64(Round(AItems[I].Qty * 1000)));
    O.Add('unit_price_ore', AItems[I].UnitPriceOre);
    O.Add('modifiers', AItems[I].ModifiersText);
    O.Add('modifier_price_ore', AItems[I].ModifierPriceOre);
    O.Add('deposit_unit_ore', AItems[I].DepositOre);
    O.Add('line_total_ore', ASign * CartItemLineOre(AItems[I]));
    O.Add('deposit_ore', ASign * CartItemDepositOre(AItems[I]));
    O.Add('vat_ore', ASign * CartItemVatOre(AItems[I]));
    O.Add('vat_bp', VatRateToBasisPoints(AItems[I].VatRate));
    O.Add('account_no', AItems[I].AccountNo);
    O.Add('requires_kitchen', AItems[I].RequiresKitchen);
    Result.Add(O);
  end;
end;

function TOpsCatalog.ItemsFromJSON(AArr: TJSONArray): TCartItemArray;
var
  I: Integer;
  O: TJSONObject;
begin
  Result := nil;
  SetLength(Result, AArr.Count);
  for I := 0 to AArr.Count - 1 do
  begin
    O := AArr.Objects[I];
    Result[I] := Default(TCartItem);
    Result[I].ProductID := O.Get('product_id', Int64(0));
    Result[I].SKU := O.Get('sku', '');
    Result[I].Name := O.Get('name', '');
    Result[I].Category := O.Get('category', '');
    Result[I].Qty := Abs(O.Get('qty_milli', Int64(0))) / 1000;
    Result[I].UnitPriceOre := O.Get('unit_price_ore', Int64(0));
    Result[I].ModifiersText := O.Get('modifiers', '');
    Result[I].ModifierPriceOre := O.Get('modifier_price_ore', Int64(0));
    Result[I].DepositOre := O.Get('deposit_unit_ore', Int64(0));
    Result[I].VatRate := O.Get('vat_bp', 0) / 10000;
    Result[I].AccountNo := O.Get('account_no', 0);
    Result[I].RequiresKitchen := O.Get('requires_kitchen', False);
  end;
end;

function TOpsCatalog.ReceiptItemsFromPayload(const APayload: String): TCartItemArray;
var
  Data: TJSONData;
  Arr: TJSONArray;
begin
  Result := nil;
  Data := GetJSON(APayload);
  try
    if (Data is TJSONObject) and (TJSONObject(Data).Find('items', Arr)) then
      Result := ItemsFromJSON(Arr);
  finally
    Data.Free;
  end;
end;

function TOpsCatalog.KitchenSummary(const AItems: TCartItemArray): String;
var
  I: Integer;
  Line: String;
begin
  Result := '';
  for I := 0 to High(AItems) do
    if AItems[I].RequiresKitchen then
    begin
      Line := FormatFloat('0.##', AItems[I].Qty, DanishFormatSettings) + 'x ' + AItems[I].Name;
      if AItems[I].ModifiersText <> '' then
        Line := Line + ' (' + AItems[I].ModifiersText + ')';
      if Result <> '' then
        Result := Result + '; ';
      Result := Result + Line;
    end;
end;

end.

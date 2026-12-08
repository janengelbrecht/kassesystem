{ ==============================================================================
  uDemoSeed.pas — Standarddata ([DB-SEED-001]) og isoleret demodatabase ([FR-DEM-001])
  SRS-POS-LZR-2026-V1.3

  Under-unit ([ARK-MOD-001]) som TDatabaseOps.SeedInitialData og
  TDatabaseOps.RecreateDemoDatabase delegerer til.

  SeedStandardData opretter ved tom database:
    - Brugerne admin (PIN 1234), bar1 (PIN 0000) og tech (PIN 9999)
    - Aktivt event "Koncert & Pop-up Bar" med vareknapper
    - Demovarer inkl. opskrift (Burger) og combo (Koncertmenu) samt tilvalg
    - Standard kassebonskabelon og alle app_settings-standardnøgler
      (herunder kundedisplay med Mode = cdmNone)

  BuildDemoDatabase genskaber pos_demo.db med realistiske historiske data:
    12 færdige salg (heraf 1 delbetaling), 1 delvis returbon, 2 aktive
    køkkenordrer, 2 frivillig-udlæg med bilag, 1 afsluttet Z-rapport
    (DEMO-Z001) og 2 varer under minimumslager.
  ============================================================================== }
unit uDemoSeed;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, uTypes, uMoneyTime, uHashUtils, uDatabase, uDatabaseOps;

procedure SeedStandardData(AOps: TDatabaseOps);
procedure BuildDemoDatabase(const APath: String);

implementation

{ Hjælper: udfylder en TProductDef kompakt. }
function MakeProduct(const ASKU, AName, ACategory: String; AType: TProductType;
  APriceOre, ADepositOre: Int64; AVatRate: Double; AAccountNo: Integer;
  AStock, AReorder: Double; AKitchen: Boolean; const AColor: String; AFKey: Integer): TProductDef;
begin
  Result := Default(TProductDef);
  Result.SKU := ASKU;
  Result.Name := AName;
  Result.Category := ACategory;
  Result.ProductType := AType;
  Result.PriceInclVatOre := APriceOre;
  Result.DepositOre := ADepositOre;
  Result.VatRate := AVatRate;
  Result.AccountNo := AAccountNo;
  Result.StockQty := AStock;
  Result.ReorderThreshold := AReorder;
  Result.RequiresKitchen := AKitchen;
  Result.ButtonColor := AColor;
  Result.ShortcutFKey := AFKey;
end;

procedure SeedSettings(ADB: TDatabaseManager);
var
  CD: TCustomerDisplayConfig;
begin
  CD := DefaultCustomerDisplayConfig;
  ADB.SetSetting('terminal_id', DEFAULT_TERMINAL_ID);
  ADB.SetSetting('company_name', 'Min Forening');
  ADB.SetSetting('company_address', 'Foreningsvej 1, 8000 Aarhus C');
  ADB.SetSetting('company_cvr', '12345678');
  ADB.SetSetting('operating_mode', OperatingModeToStr(ADB.OperatingMode));
  ADB.SetSetting('printer_mode', EnumToStr(TypeInfo(TPrinterMode), Ord(pmThermal80mm)));
  ADB.SetSetting('printer_name', '');
  ADB.SetSetting('cash_drawer_mode', EnumToStr(TypeInfo(TCashDrawerMode), Ord(cdmPrinterRJ11)));
  ADB.SetSetting('accounting_target', EnumToStr(TypeInfo(TAccountingTarget), Ord(atDineroPro)));
  { Kundedisplay [FR-RPT-004] — standard: slået fra (cdmNone). }
  ADB.SetSetting('cd_mode', EnumToStr(TypeInfo(TCustomerDisplayMode), Ord(CD.Mode)));
  ADB.SetSetting('cd_port', CD.PortName);
  ADB.SetSetting('cd_baud', IntToStr(CD.BaudRate));
  ADB.SetSetting('cd_protocol', EnumToStr(TypeInfo(TCustomerDisplayProtocol), Ord(CD.Protocol)));
  ADB.SetSetting('cd_monitor_index', IntToStr(CD.MonitorIndex));
  ADB.SetSetting('cd_idle_line1', CD.IdleLine1);
  ADB.SetSetting('cd_idle_line2', CD.IdleLine2);
  ADB.SetSetting('cd_show_qr', '1');
  { Mobilscanner, MobilePay og kryptografi. }
  ADB.SetSetting('scanner_http_port', '8080');
  ADB.SetSetting('scanner_https_port', '8443');
  ADB.SetSetting('mobilepay_merchant_id', '');
  ADB.SetSetting('mobilepay_fee_bp', '100');
  ADB.SetSetting('oces3_cert_path', '');
  ADB.SetSetting('local_test_sign_key', SecureRandomHex(32));
  ADB.SetSetting('last_known_cet_time', CETNowStr);
end;

procedure SeedReceiptTemplate(ADB: TDatabaseManager);
var
  L: TReceiptLayoutConfig;
begin
  L := DefaultReceiptLayout;
  ADB.ExecSQL('INSERT INTO receipt_templates (name, logo_dither_threshold, logo_contrast, ' +
    'header_text, footer_text, return_policy_text, print_return_barcode, campaign_qr_data, ' +
    'campaign_qr_text, font_size, line_spacing_px, show_sku, multiline_item_details, ' +
    'show_per_item_vat, updated_at) VALUES (:p1, :p2, :p3, :p4, :p5, :p6, :p7, NULLIF(:p8, ''''), ' +
    'NULLIF(:p9, ''''), :p10, :p11, :p12, :p13, :p14, :p15)',
    [L.TemplateName, Integer(L.LogoDitherThreshold), L.LogoContrast, L.HeaderText, L.FooterText,
     L.ReturnPolicyText, L.PrintReturnBarcode, L.CampaignQRData, L.CampaignQRText,
     EnumToStr(TypeInfo(TReceiptFontSize), Ord(L.FontSize)), L.LineSpacingPx, L.ShowSKU,
     L.MultiLineItemDetails, L.ShowPerItemVAT, CETNowStr]);
  ADB.SetSetting('active_receipt_template_id', IntToStr(ADB.LastInsertID));
end;

procedure SeedStandardData(AOps: TDatabaseOps);
var
  DB: TDatabaseManager;
  AdminID, EventID: Int64;
  IdFadoel, IdBolle, IdBoef, IdBurger, IdMenu, IdTS, IdTM, IdTL, IdBillet: Int64;
begin
  DB := AOps.DB;
  DB.BeginTransaction;
  try
    SeedSettings(DB);
    { 1. Standardbrugere (PIN fungerer også som første adgangskode). }
    AdminID := AOps.CreateUser('admin', 'Administrator', rvAdmin, '1234');
    AOps.CreateUser('bar1', 'Bar-frivillig 1', rvVolunteer, '0000');
    AOps.CreateUser('tech', 'Servicetekniker', rvTechnician, '9999');
    AOps.CurrentUserID := AdminID;

    { 2. Aktivt demoevent. }
    EventID := AOps.CreateEvent('Koncert & Pop-up Bar',
      FormatDateTime('yyyy"-"mm"-"dd', GetDanishNormalTime), 'Foreningshuset');
    AOps.SetActiveEvent(EventID);

    { 3. Demovarer [DB-SEED-001]. }
    IdFadoel := AOps.AddProduct(MakeProduct('FADOEL-05', 'Fadøl 0,5L', 'Drikkevarer', ptStocked,
      4500, 100, 0.25, 1010, 200, 24, False, '#B45309', 1));
    IdBolle := AOps.AddProduct(MakeProduct('BURGER-BOLLE', 'Burger-bolle', 'Råvarer', ptStocked,
      0, 0, 0.25, 1000, 100, 20, False, '#6B7280', 0));
    IdBoef := AOps.AddProduct(MakeProduct('BURGER-BOEF', 'Burger-bøf', 'Råvarer', ptStocked,
      0, 0, 0.25, 1000, 100, 20, False, '#6B7280', 0));
    IdBurger := AOps.AddProduct(MakeProduct('BURGER-HJEM', 'Hjemmelavet Burger', 'Mad', ptRecipe,
      7500, 0, 0.25, 1020, 0, 0, True, '#DC2626', 2));
    IdTS := AOps.AddProduct(MakeProduct('TSHIRT-S', 'T-Shirt str. S', 'Merchandise', ptStocked,
      12000, 0, 0.25, 1040, 25, 5, False, '#7C3AED', 5));
    IdTM := AOps.AddProduct(MakeProduct('TSHIRT-M', 'T-Shirt str. M', 'Merchandise', ptStocked,
      12000, 0, 0.25, 1040, 25, 5, False, '#7C3AED', 6));
    IdTL := AOps.AddProduct(MakeProduct('TSHIRT-L', 'T-Shirt str. L', 'Merchandise', ptStocked,
      12000, 0, 0.25, 1040, 25, 5, False, '#7C3AED', 7));
    IdMenu := AOps.AddProduct(MakeProduct('KONCERTMENU', 'Koncertmenu', 'Menuer', ptCombo,
      18000, 0, 0.25, 1030, 0, 0, True, '#059669', 3));
    IdBillet := AOps.AddProduct(MakeProduct('BILLET-KONCERT', 'Koncertbillet', 'Billetter', ptStocked,
      15000, 0, 0.0, 1050, 300, 10, False, '#0EA5E9', 4));

    { Opskrift: Burger = 1 bolle + 1 bøf. Combo: Koncertmenu = Burger + Fadøl + T-Shirt L. }
    AOps.AddRecipeComponent(IdBurger, IdBolle, 1);
    AOps.AddRecipeComponent(IdBurger, IdBoef, 1);
    AOps.AddRecipeComponent(IdMenu, IdBurger, 1);
    AOps.AddRecipeComponent(IdMenu, IdFadoel, 1);
    AOps.AddRecipeComponent(IdMenu, IdTL, 1);

    { Tilvalg til burgerkategorien [FR-POS-001]. }
    AOps.AddModifier('Mad', 'Uden løg', 0);
    AOps.AddModifier('Mad', 'Ekstra ost', 1000);
    AOps.AddModifier('Mad', 'Glutenfri bolle', 1500);

    { Vareknapper på det aktive event (genvej = Ctrl/Cmd+1..9). }
    AOps.AssignProductToEvent(EventID, IdFadoel, '#B45309', 1, 1);
    AOps.AssignProductToEvent(EventID, IdBurger, '#DC2626', 2, 2);
    AOps.AssignProductToEvent(EventID, IdMenu, '#059669', 3, 3);
    AOps.AssignProductToEvent(EventID, IdBillet, '#0EA5E9', 4, 4);
    AOps.AssignProductToEvent(EventID, IdTS, '#7C3AED', 5, 5);
    AOps.AssignProductToEvent(EventID, IdTM, '#7C3AED', 6, 6);
    AOps.AssignProductToEvent(EventID, IdTL, '#7C3AED', 7, 7);

    { 4. Standard kassebonskabelon. }
    SeedReceiptTemplate(DB);
    DB.WriteAuditLog(AdminID, 'SEED', 'Standarddata oprettet ved første opstart');
    DB.CommitTransaction;
  except
    DB.RollbackTransaction;
    raise;
  end;
end;

{ ------------------------------------------------------------------------------
  Demo-mode [FR-DEM-001]
  ------------------------------------------------------------------------------ }
type
  { Lokal hjælper der holder styr på det historiske demo-ur. }
  TDemoBuilder = class
  private
    FOps: TDatabaseOps;
    FClock: TDateTime;
    FStep: TDateTime;
  public
    constructor Create(AOps: TDatabaseOps);
    procedure Tick;
    function Item(const ASKU: String; AQty: Double; const AModifiers: String = '';
      AModifierOre: Int64 = 0): TCartItem;
    function Sale(const AItems: array of TCartItem; AMethod: TPaymentMethod;
      ACashReceivedOre: Int64): TSaleResult;
    function WriteDemoAttachment(const ADir, AName, AText: String): String;
  end;

constructor TDemoBuilder.Create(AOps: TDatabaseOps);
begin
  inherited Create;
  FOps := AOps;
end;

procedure TDemoBuilder.Tick;
begin
  { Monotont stigende historisk tidsstempel for hver demohændelse. }
  FClock := FClock + FStep;
  FOps.Journal.TimestampOverride := FClock;
end;

function TDemoBuilder.Item(const ASKU: String; AQty: Double; const AModifiers: String;
  AModifierOre: Int64): TCartItem;
begin
  Result := FOps.LoadCartItem(FOps.FindProductID(ASKU), AQty);
  Result.ModifiersText := AModifiers;
  Result.ModifierPriceOre := AModifierOre;
end;

function TDemoBuilder.Sale(const AItems: array of TCartItem; AMethod: TPaymentMethod;
  ACashReceivedOre: Int64): TSaleResult;
var
  Arr: TCartItemArray;
  I: Integer;
  Total, Vat, Deposit, MobilePayPart, Fee: Int64;
begin
  SetLength(Arr, Length(AItems));
  for I := 0 to High(AItems) do
    Arr[I] := AItems[I];
  Tick;
  { MobilePay-gebyr i demo: 1 % (100 basispoint) af MobilePay-andelen, afrundet. }
  CalcCartTotals(Arr, Total, Vat, Deposit);
  case AMethod of
    pmMobilePay: MobilePayPart := Total;
    pmSplitCashMobilePay: MobilePayPart := Total - ACashReceivedOre;
  else
    MobilePayPart := 0;
  end;
  Fee := (MobilePayPart * 100 + 5000) div 10000;
  Result := FOps.CompleteSale(Arr, EmptyBuyerInfo, AMethod, ACashReceivedOre, Fee);
end;

function TDemoBuilder.WriteDemoAttachment(const ADir, AName, AText: String): String;
var
  SL: TStringList;
begin
  ForceDirectories(ADir);
  Result := IncludeTrailingPathDelimiter(ADir) + AName;
  SL := TStringList.Create;
  try
    SL.Text := AText;
    SL.SaveToFile(Result);
  finally
    SL.Free;
  end;
end;

procedure SeedDemoContent(AOps: TDatabaseOps; const AAttachDir: String);
var
  B: TDemoBuilder;
  DB: TDatabaseManager;
  AdminID, Bar1ID: Int64;
  Sale3, S: TSaleResult;
  NowCET, Day1, ZTime: TDateTime;
  RefundItems: TCartItemArray;
begin
  DB := AOps.DB;
  DB.SetSetting('company_name', 'Demo Musikforening');
  AdminID := DB.QueryInt64('SELECT id FROM users WHERE username = ''admin''', []);
  Bar1ID := DB.QueryInt64('SELECT id FROM users WHERE username = ''bar1''', []);
  NowCET := GetDanishNormalTime;
  Day1 := IncHour(DateOf(NowCET) - 1, 17);   { i går kl. 17:00 (CET) }
  ZTime := IncMinute(Day1, 390);             { i går kl. 23:30 }

  B := TDemoBuilder.Create(AOps);
  try
    { --- Dag 1: 7 salg, alle køkkenordrer udleveret, Z-rapport DEMO-Z001 --- }
    AOps.CurrentUserID := Bar1ID;
    B.FClock := Day1;
    B.FStep := EncodeTime(0, 35, 0, 0);
    B.Sale([B.Item('FADOEL-05', 2)], pmCash, 10000);
    B.Sale([B.Item('BURGER-HJEM', 1)], pmMobilePay, 0);
    Sale3 := B.Sale([B.Item('FADOEL-05', 2), B.Item('TSHIRT-M', 1)], pmCash, 25000);
    B.Sale([B.Item('KONCERTMENU', 1)], pmMobilePay, 0);
    B.Sale([B.Item('BILLET-KONCERT', 2)], pmCash, 30000);
    B.Sale([B.Item('BURGER-HJEM', 1, 'Ekstra ost', 1000)], pmCash, 10000);
    B.Sale([B.Item('TSHIRT-L', 1)], pmMobilePay, 0);
    B.Tick;
    DB.ExecSQL('UPDATE kitchen_orders SET status = ''DELIVERED'', updated_at = :p1',
      [FormatCETTimestamp(B.FClock)]);

    { Byttepenge 1.000 kr. + kontantsalg 689,00 kr. = optalt 1.689,00 kr. (0,00 difference). }
    AOps.CurrentUserID := AdminID;
    AOps.Journal.TimestampOverride := ZTime;
    AOps.CloseZReport(100000, 100000 + AOps.CalculateZTotals.SalesCashOre, '');

    { --- Dag 2: delvis retur, 5 salg (heraf 1 delbetaling), 2 aktive køkkenordrer --- }
    B.FClock := IncMinute(ZTime, 10);
    if NowCET > B.FClock then
      B.FStep := (NowCET - B.FClock) / 12
    else
      B.FStep := EncodeTime(0, 1, 0, 0);
    AOps.CurrentUserID := Bar1ID;

    { Delvis returbon: 1 af 2 fadøl fra dag 1's bon nr. 3 tilbagebetales kontant. }
    B.Tick;
    SetLength(RefundItems, 1);
    RefundItems[0] := B.Item('FADOEL-05', 1);
    AOps.CreateRefund(Sale3.ReceiptNo, RefundItems, pmCash);

    B.Sale([B.Item('FADOEL-05', 1)], pmCash, 5000);
    B.Sale([B.Item('BILLET-KONCERT', 2)], pmMobilePay, 0);
    { Delbetaling: 226,00 kr. = 100,00 kr. kontant + 126,00 kr. MobilePay. }
    S := B.Sale([B.Item('KONCERTMENU', 1), B.Item('FADOEL-05', 1)], pmSplitCashMobilePay, 10000);
    AOps.UpdateKitchenStatus(S.KitchenOrderID, ksDelivered);
    B.Sale([B.Item('BURGER-HJEM', 1, 'Uden løg', 0)], pmMobilePay, 0);
    S := B.Sale([B.Item('KONCERTMENU', 1)], pmCash, 20000);
    AOps.UpdateKitchenStatus(S.KitchenOrderID, ksPreparing);

    { 2 frivillig-udlæg med bilag. }
    B.Tick;
    AOps.AddExpense('Mette Frivillig', 'Indkøb af citroner og is', 18950, 3790, 2210,
      B.WriteDemoAttachment(AAttachDir, 'demo_bilag_citroner.txt',
      'DEMO-BILAG' + LineEnding + 'Netto - citroner og is' + LineEnding + 'I alt 189,50 kr. inkl. moms'));
    B.Tick;
    AOps.AddExpense('Jonas Frivillig', 'Rengøringsartikler', 12500, 2500, 2230,
      B.WriteDemoAttachment(AAttachDir, 'demo_bilag_rengoering.txt',
      'DEMO-BILAG' + LineEnding + 'Rengøringsartikler' + LineEnding + 'I alt 125,00 kr. inkl. moms'));

    { 2 varer under minimumslager via statusoptælling. }
    AOps.CurrentUserID := AdminID;
    B.Tick;
    AOps.SetCountedStock(AOps.FindProductID('TSHIRT-S'), 3, 'Demo: statusoptælling');
    AOps.SetCountedStock(AOps.FindProductID('BURGER-BOEF'), 15, 'Demo: statusoptælling');
    DB.WriteAuditLog(AdminID, 'DEMO_SEED', 'Isoleret demodatabase genskabt');
  finally
    AOps.Journal.TimestampOverride := 0;
    AOps.CurrentUserID := 0;
    B.Free;
  end;
end;

procedure DeleteDbFiles(const APath: String);
begin
  { SQLite WAL-tilstand efterlader -wal og -shm ved siden af databasefilen. }
  if FileExists(APath) and not DeleteFile(APath) then
    raise EPOSDatabaseError.CreateFmt('Demodatabasen kunne ikke slettes (i brug?): %s', [APath]);
  if FileExists(APath + '-wal') then
    DeleteFile(APath + '-wal');
  if FileExists(APath + '-shm') then
    DeleteFile(APath + '-shm');
end;

procedure BuildDemoDatabase(const APath: String);
var
  DB: TDatabaseManager;
  Ops: TDatabaseOps;
begin
  DeleteDbFiles(APath);
  DB := TDatabaseManager.Create(APath, omDemo);
  try
    DB.Connect;
    DB.InitializeSchema;
    Ops := TDatabaseOps.Create(DB);
    try
      SeedStandardData(Ops);
      SeedDemoContent(Ops, ExtractFilePath(ExpandFileName(APath)) + 'demo_attachments');
    finally
      Ops.Free;
    end;
  finally
    DB.Free;
  end;
end;

end.

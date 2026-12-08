{ ==============================================================================
  uTypes.pas — Domænetyper, enums, records, konstanter og DanishFormatSettings
  SRS-POS-LZR-2026-V1.3 · [ARK-TYP-001] [ARK-TYP-002] [ARK-SYS-003] [ARK-SYS-005]

  Denne unit er fundamentet for hele kassesystemet. Den indeholder:
  - Samtlige obligatoriske enumerationer (eksakt som i kravspecifikationen).
  - Kerne-records (varekurv, B2B-køber, parkeret bon, bonlayout, kundedisplay,
    selvtestresultat) samt hjælpe-records til produkter, salg og Z-rapport.
  - Global, locale-uafhængig DanishFormatSettings (decimalkomma).
  - Øre-aritmetik og dansk normaltid findes i under-unit uMoneyTime.pas.
  - Krydsplatform datarod (portabel ./data/ eller GetAppConfigDir).
  ============================================================================== }
unit uTypes;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, TypInfo;

type
  { ---------- [ARK-TYP-001] Obligatoriske enumerationer ---------- }
  TProductType = (ptStocked, ptRecipe, ptCombo);
  TMovementType = (mtSale, mtRestock, mtWaste, mtStaff, mtCountAdjustment);
  TJournalEventType = (jetSale, jetRefund, jetVoid, jetZReport, jetXReport,
    jetCashIn, jetCashOut, jetDrawerOpen, jetTrainingSale, jetProformaPrint,
    jetTimeAdjust);
  TPaymentMethod = (pmCash, pmMobilePay, pmSplitCashMobilePay);
  TUserRole = (rvVolunteer, rvManager, rvAdmin, rvTechnician);
  TScreenContext = (scPOS, scKitchen, scCatalog, scInventory, scReconciliation,
    scAccounting, scReceiptEditor, scSettings, scTechnician);
  TPrinterMode = (pmThermal58mm, pmThermal80mm, pmStandardA4, pmNoneDigitalOnly);
  TReceiptFontSize = (rfsSmall, rfsNormal, rfsLarge);
  TCashDrawerMode = (cdmDisabled, cdmPrinterRJ11, cdmDirectUSB);
  TCustomerDisplayMode = (cdmNone, cdmSerialVFD2x20, cdmSecondaryMonitor);
  TCustomerDisplayProtocol = (cdpEscPosEpson, cdpCD5220);
  TAccountingTarget = (atDineroPro, atDineroStarter, atBilly, atEconomic,
    atNumina, atWebFinance, atDynaccount);
  TOperatingMode = (omProduction, omTraining, omDemo);

  { Supplerende enums: køkkenstatus og dokumentnummer-serier (Terminal-ID). }
  TKitchenStatus = (ksReceived, ksPreparing, ksReady, ksDelivered);
  TDocumentKind = (dkReceipt, dkOrder, dkZReport, dkXReport, dkTraining,
    dkProforma, dkCashIn, dkCashOut, dkDrawer, dkTimeAdjust, dkVoid,
    dkTrainingOrder);  { dkTrainingOrder: K1-T#001 = træningsordre i køkkenkøen }

  { ---------- [ARK-TYP-002] Kerne-records ---------- }
  TCartItem = record
    ProductID: Int64;
    SKU, Name, Category: String;
    Qty: Double;
    UnitPriceOre, DepositOre: Int64;
    VatRate: Double;
    AccountNo: Integer;
    RequiresKitchen: Boolean;
    ModifiersText: String;
    ModifierPriceOre: Int64;
    SelectedForReturn: Boolean;
  end;
  TCartItemArray = array of TCartItem;

  TBuyerB2BInfo = record
    IsB2B: Boolean;
    CompanyName, CVR: String;
  end;

  TParkedCart = record
    ParkID: String;
    ParkedAt: String;
    Note: String;
    Items: array of TCartItem;
    BuyerInfo: TBuyerB2BInfo;
  end;

  TReceiptLayoutConfig = record
    TemplateID: Int64;
    TemplateName: String;
    LogoFilePath: String;
    LogoDitherThreshold: Byte;
    LogoContrast: Integer;
    HeaderText: String;
    FooterText: String;
    ReturnPolicyText: String;
    PrintReturnBarcode: Boolean;
    CampaignQRData: String;
    CampaignQRText: String;
    FontSize: TReceiptFontSize;
    LineSpacingPx: Integer;
    ShowSKU: Boolean;
    MultiLineItemDetails: Boolean;
    ShowPerItemVAT: Boolean;
  end;

  TCustomerDisplayConfig = record
    Mode: TCustomerDisplayMode;
    PortName: String;
    BaudRate: Integer;
    Protocol: TCustomerDisplayProtocol;
    MonitorIndex: Integer;
    IdleLine1, IdleLine2: String;
    ShowQRCode: Boolean;
  end;

  TSelfTestItemResult = record
    TestCode, ModuleName, Description: String;
    Passed: Boolean;
    DurationMs: Int64;
    Details: String;
  end;
  TSelfTestResults = array of TSelfTestItemResult;

  { ---------- Hjælpe-records til datalaget (Fase 1) ---------- }
  { Varedefinition til oprettelse/CSV-import af produkter. }
  TProductDef = record
    SKU, BarcodeRaw, Name, Category: String;
    ProductType: TProductType;
    RequiresKitchen: Boolean;
    PriceInclVatOre: Int64;
    VatRate: Double;
    DepositOre: Int64;
    AccountNo: Integer;
    StockQty, ReorderThreshold: Double;
    ButtonColor: String;
    ShortcutFKey: Integer;
  end;

  { Resultat af et gennemført salg eller en returnering. }
  TSaleResult = record
    EntryID: Int64;
    ReceiptNo, OrderNo: String;
    TotalOre, VatOre, DepositOre: Int64;
    CashAppliedOre, CashReceivedOre, ChangeOre: Int64;
    MobilePayOre, MobilePayFeeOre: Int64;
    KitchenOrderID: Int64;
    IsTraining: Boolean;
  end;

  { Akkumulerede tal siden seneste Z-rapport (bruges af X- og Z-rapport). }
  TZReportTotals = record
    LastZEntryID: Int64;
    OpenedAt: String;
    SaleCount, RefundCount: Integer;
    SalesInclVatOre, VatOre, DepositOre: Int64;
    RefundTotalOre: Int64;
    SalesCashOre, SalesMobilePayOre, MobilePayFeesOre: Int64;
    CashInOre, CashOutOre: Int64;
  end;

const
  APP_NAME = 'CashRegisterPOS';
  APP_VERSION = '1.3.0';
  DEFAULT_TERMINAL_ID = 'K1';
  PROD_DB_FILENAME = 'pos_prod.db';
  DEMO_DB_FILENAME = 'pos_demo.db';
  GENESIS_HASH = 'GENESIS_HASH';
  B2B_REMINDER_THRESHOLD_ORE = 500000;   { [FR-POS-003] 5.000,00 kr. }
  PBKDF2_ITERATIONS = 10000;             { [SEC-AUT-001] minimum 10.000 }

  { Databasestrenge (CHECK-constraints i skemaet). }
  PRODUCT_TYPE_DB: array[TProductType] of String = ('stocked', 'recipe', 'combo');
  MOVEMENT_TYPE_DB: array[TMovementType] of String =
    ('sale', 'restock', 'waste', 'staff', 'count_adjustment');
  JOURNAL_EVENT_DB: array[TJournalEventType] of String = ('SALE', 'REFUND',
    'VOID', 'Z_REPORT', 'X_REPORT', 'CASH_IN', 'CASH_OUT', 'DRAWER_OPEN',
    'TRAINING_SALE', 'PROFORMA_PRINT', 'TIME_ADJUST');
  PAYMENT_METHOD_DB: array[TPaymentMethod] of String =
    ('CASH', 'MOBILEPAY', 'SPLIT_CASH_MOBILEPAY');
  KITCHEN_STATUS_DB: array[TKitchenStatus] of String =
    ('RECEIVED', 'PREPARING', 'READY', 'DELIVERED');
  { [LEG-TRN-001]/[FR-KIT-001] Mærke foran items_summary for træningsordrer i køkkenkøen. }
  KITCHEN_TRAINING_MARKER = '[TRÆNING] ';
  ACCOUNTING_TARGET_NAMES: array[TAccountingTarget] of String = ('Dinero Pro',
    'Dinero Starter', 'Billy', 'e-conomic', 'Numina', 'WebFinance', 'Dynaccount');
  ROLE_DISPLAY_NAMES: array[TUserRole] of String =
    ('Frivillig', 'Kasseansvarlig', 'Administrator', 'Tekniker');

var
  { [ARK-SYS-005] Global, locale-uafhængig dansk formatering. Initialiseres i
    initialization-sektionen og må aldrig ændres efterfølgende. }
  DanishFormatSettings: TFormatSettings;

{ ---------- Enum <-> tekst (RTTI-baseret, hvor DB-tekst = identifikator) ---------- }
function EnumToStr(ATypeInfo: PTypeInfo; AOrdinal: Integer): String;
function StrToEnumDef(ATypeInfo: PTypeInfo; const AText: String; ADefault: Integer): Integer;
function UserRoleToStr(ARole: TUserRole): String;
function StrToUserRole(const AText: String): TUserRole;
function OperatingModeToStr(AMode: TOperatingMode): String;
function StrToOperatingMode(const AText: String): TOperatingMode;
function StrToProductType(const AText: String): TProductType;
function StrToJournalEvent(const AText: String): TJournalEventType;
function StrToPaymentMethod(const AText: String): TPaymentMethod;
function StrToKitchenStatus(const AText: String): TKitchenStatus;
{ True for ordrenumre fra træningsserien (f.eks. K1-T#001). }
function IsTrainingOrderNo(const AOrderNo: String): Boolean;

{ ---------- Krydsplatform datarod [ARK-SYS-003] ---------- }
function GetDataRootDir: String;
function GetDataDir: String;
function GetBackupDir: String;
function GetExportDir: String;
function GetCertDir: String;
procedure EnsureDataDirectories;
function IsPortableMode: Boolean;

{ ---------- Standardkonfigurationer ---------- }
function DefaultReceiptLayout: TReceiptLayoutConfig;
function DefaultCustomerDisplayConfig: TCustomerDisplayConfig;
function EmptyBuyerInfo: TBuyerB2BInfo;

implementation

var
  GDataRootDir: String = '';
  GPortableMode: Boolean = False;

{ ------------------------------------------------------------------------------
  Enum-konvertering
  ------------------------------------------------------------------------------ }

function EnumToStr(ATypeInfo: PTypeInfo; AOrdinal: Integer): String;
begin
  Result := GetEnumName(ATypeInfo, AOrdinal);
end;

function StrToEnumDef(ATypeInfo: PTypeInfo; const AText: String; ADefault: Integer): Integer;
begin
  { GetEnumValue returnerer -1 ved ukendt navn; så bruges standardværdien. }
  Result := GetEnumValue(ATypeInfo, Trim(AText));
  if Result < 0 then
    Result := ADefault;
end;

function UserRoleToStr(ARole: TUserRole): String;
begin
  Result := EnumToStr(TypeInfo(TUserRole), Ord(ARole));
end;

function StrToUserRole(const AText: String): TUserRole;
begin
  Result := TUserRole(StrToEnumDef(TypeInfo(TUserRole), AText, Ord(rvVolunteer)));
end;

function OperatingModeToStr(AMode: TOperatingMode): String;
begin
  Result := EnumToStr(TypeInfo(TOperatingMode), Ord(AMode));
end;

function StrToOperatingMode(const AText: String): TOperatingMode;
begin
  Result := TOperatingMode(StrToEnumDef(TypeInfo(TOperatingMode), AText, Ord(omProduction)));
end;

function StrToProductType(const AText: String): TProductType;
var
  T: TProductType;
begin
  Result := ptStocked;
  for T := Low(TProductType) to High(TProductType) do
    if SameText(PRODUCT_TYPE_DB[T], AText) then
      Exit(T);
end;

function StrToJournalEvent(const AText: String): TJournalEventType;
var
  T: TJournalEventType;
begin
  Result := jetSale;
  for T := Low(TJournalEventType) to High(TJournalEventType) do
    if SameText(JOURNAL_EVENT_DB[T], AText) then
      Exit(T);
end;

function StrToPaymentMethod(const AText: String): TPaymentMethod;
var
  T: TPaymentMethod;
begin
  Result := pmCash;
  for T := Low(TPaymentMethod) to High(TPaymentMethod) do
    if SameText(PAYMENT_METHOD_DB[T], AText) then
      Exit(T);
end;

function StrToKitchenStatus(const AText: String): TKitchenStatus;
var
  T: TKitchenStatus;
begin
  Result := ksReceived;
  for T := Low(TKitchenStatus) to High(TKitchenStatus) do
    if SameText(KITCHEN_STATUS_DB[T], AText) then
      Exit(T);
end;

function IsTrainingOrderNo(const AOrderNo: String): Boolean;
begin
  Result := Pos('-T#', AOrderNo) > 0;
end;

{ ------------------------------------------------------------------------------
  Datarod: portabel ./data/ ved siden af programfilen, hvis den er skrivbar;
  ellers OS-konfigurationsmappen (GetAppConfigDir(False)).
  ------------------------------------------------------------------------------ }

function DirectoryIsWritable(const ADir: String): Boolean;
var
  TestFile: String;
  F: TFileStream;
begin
  Result := False;
  if not DirectoryExists(ADir) and not ForceDirectories(ADir) then
    Exit;
  TestFile := IncludeTrailingPathDelimiter(ADir) + '.write_test_' + IntToStr(GetProcessID);
  try
    F := TFileStream.Create(TestFile, fmCreate);
    F.Free;
    Result := DeleteFile(TestFile);
  except
    Result := False;
  end;
end;

function GetDataRootDir: String;
var
  ExeDir: String;
begin
  if GDataRootDir <> '' then
    Exit(GDataRootDir);
  ExeDir := IncludeTrailingPathDelimiter(ExtractFilePath(ExpandFileName(ParamStr(0))));
  if DirectoryIsWritable(ExeDir + 'data') then
  begin
    GPortableMode := True;
    GDataRootDir := ExeDir;
  end
  else
  begin
    { %LOCALAPPDATA%\CashRegisterPOS, ~/.config/CashRegisterPOS eller
      ~/Library/Application Support/CashRegisterPOS }
    GPortableMode := False;
    GDataRootDir := IncludeTrailingPathDelimiter(GetAppConfigDir(False));
  end;
  Result := GDataRootDir;
end;

function GetDataDir: String;
begin
  Result := GetDataRootDir + 'data' + PathDelim;
end;

function GetBackupDir: String;
begin
  Result := GetDataRootDir + 'backups' + PathDelim;
end;

function GetExportDir: String;
begin
  Result := GetDataRootDir + 'exports' + PathDelim;
end;

function GetCertDir: String;
begin
  Result := GetDataRootDir + 'certs' + PathDelim;
end;

procedure EnsureDataDirectories;
begin
  ForceDirectories(GetDataDir);
  ForceDirectories(GetBackupDir);
  ForceDirectories(GetExportDir);
  ForceDirectories(GetCertDir);
end;

function IsPortableMode: Boolean;
begin
  GetDataRootDir;
  Result := GPortableMode;
end;

{ ------------------------------------------------------------------------------
  Standardkonfigurationer
  ------------------------------------------------------------------------------ }

function DefaultReceiptLayout: TReceiptLayoutConfig;
begin
  Result := Default(TReceiptLayoutConfig);
  Result.TemplateName := 'Standard';
  Result.LogoDitherThreshold := 128;
  Result.LogoContrast := 0;
  Result.HeaderText := 'Tak fordi du støtter foreningen!';
  Result.FooterText := 'Venlig hilsen' + LineEnding + 'Bestyrelsen';
  Result.ReturnPolicyText := 'Byttefrist 14 dage mod forevisning af bon.';
  Result.PrintReturnBarcode := True;
  Result.FontSize := rfsNormal;
  Result.LineSpacingPx := 4;
  Result.ShowSKU := True;
  Result.MultiLineItemDetails := False;
  Result.ShowPerItemVAT := False;
end;

function DefaultCustomerDisplayConfig: TCustomerDisplayConfig;
begin
  Result.Mode := cdmNone;
  Result.PortName := '';
  Result.BaudRate := 9600;
  Result.Protocol := cdpEscPosEpson;
  Result.MonitorIndex := 1;
  Result.IdleLine1 := 'Velkommen!';
  Result.IdleLine2 := 'Klar til ekspedition';
  Result.ShowQRCode := True;
end;

function EmptyBuyerInfo: TBuyerB2BInfo;
begin
  Result.IsB2B := False;
  Result.CompanyName := '';
  Result.CVR := '';
end;

initialization
  { [ARK-SYS-005] Uforanderlig dansk formatering — uafhængig af OS-locale. }
  DanishFormatSettings := DefaultFormatSettings;
  DanishFormatSettings.DecimalSeparator := ',';
  DanishFormatSettings.ThousandSeparator := #0;
  DanishFormatSettings.DateSeparator := '-';
  DanishFormatSettings.TimeSeparator := ':';
  DanishFormatSettings.ShortDateFormat := 'dd-mm-yyyy';
  DanishFormatSettings.LongDateFormat := 'dd-mm-yyyy';
  DanishFormatSettings.ShortTimeFormat := 'hh:nn';
  DanishFormatSettings.LongTimeFormat := 'hh:nn:ss';
  DanishFormatSettings.CurrencyString := 'kr.';
  DanishFormatSettings.CurrencyDecimals := 2;

end.

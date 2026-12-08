{ ==============================================================================
  uReceiptData.pas — Bondata, dokumentmodel og teksthjælpere til Bon-editoren
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-001] [LEG-RPT-001] [ARK-MOD-001]

  Under-unit til uReceiptDesigner. Indeholder:
  - TReceiptData: alle data til én bon (salg, retur, træning, mellemregning),
    indlæst direkte fra den signerede electronic_journal (ReceiptDataFromJournal)
    eller som prøvebon til editorens forhåndsvisning (SampleReceiptData).
  - TReceiptLine/TReceiptDocument: printeruafhængig dokumentmodel (tekst- og
    1-bit rasterlinjer), som ESC/POS, A4 (TPrinter), HTML og TCanvas renderer.
  - UTF-8-sikre kolonnehjælpere (FitLeft, TwoCol, AlignText) til faste
    tegnbredder (32/48 tegn ved 58/80 mm).
  ============================================================================== }
unit uReceiptData;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, fpjson, jsonparser, LazUTF8, sqldb, uTypes, uMoneyTime, uDatabase,
  uQRDecode;

type
  TReceiptKind = (rkSale, rkRefund, rkTraining, rkProforma);
  TReceiptAlign = (raLeft, raCenter, raRight);
  TReceiptLineKind = (rlText, rlImage, rlFeed);

  { Alle data til én bon. Beløb bærer journalens fortegn (retur = negativ). }
  TReceiptData = record
    Kind: TReceiptKind;
    IsDemo: Boolean;
    ReceiptNo, RefundOfReceiptNo, OrderNo, Timestamp, TerminalID, CashierName: String;
    CompanyName, CompanyAddress, CompanyCVR: String;
    Buyer: TBuyerB2BInfo;
    Items: TCartItemArray;
    TotalOre, VatOre, DepositOre: Int64;
    Method: TPaymentMethod;
    CashReceivedOre, ChangeOre, MobilePayOre: Int64;
    ReceiptQRPayload: String;
  end;

  TReceiptLine = record
    Kind: TReceiptLineKind;
    Text: String;
    Align: TReceiptAlign;
    Bold, Large, Locked: Boolean;
    Image: TBitImage;
  end;

  TReceiptDocument = record
    Lines: array of TReceiptLine;
    CharsPerLine, DotWidth, LineSpacingPx: Integer;
    FontSize: TReceiptFontSize;
  end;


const
  STAMP_TRAINING = '*** TEST-BON / TRÆNINGSBON - IKKE EN GYLDIG KVITTERING ***';
  STAMP_DEMO = '*** DEMO-BON - IKKE GYLDIG ***';
  STAMP_PROFORMA = '*** MELLEMREGNING - IKKE BETALT ***';
  PAYMENT_LABELS: array[TPaymentMethod] of String = ('Kontant', 'MobilePay', 'Delbetaling');


function ReceiptDataFromJournal(ADB: TDatabaseManager; const AReceiptNo: String): TReceiptData;
function SampleReceiptData(ADB: TDatabaseManager): TReceiptData;
function FitLeft(const AText: String; AWidth: Integer): String;
function TwoCol(const ALeft, ARight: String; AWidth: Integer): String;
function AlignText(const AText: String; AAlign: TReceiptAlign; AWidth: Integer): String;
function SignedOre(AOre: Int64; ASign: Integer): String;

implementation

{ ---------------- Teksthjælpere ---------------- }

function FitLeft(const AText: String; AWidth: Integer): String;
begin
  if UTF8Length(AText) > AWidth then
    Result := UTF8Copy(AText, 1, AWidth)
  else
    Result := AText;
end;

function TwoCol(const ALeft, ARight: String; AWidth: Integer): String;
var
  L: String;
begin
  L := FitLeft(ALeft, Max(0, AWidth - UTF8Length(ARight) - 1));
  Result := L + StringOfChar(' ', Max(1, AWidth - UTF8Length(L) - UTF8Length(ARight))) + ARight;
end;

function AlignText(const AText: String; AAlign: TReceiptAlign; AWidth: Integer): String;
var
  Pad: Integer;
begin
  Result := FitLeft(AText, AWidth);
  Pad := AWidth - UTF8Length(Result);
  case AAlign of
    raCenter: Result := StringOfChar(' ', Pad div 2) + Result;
    raRight: Result := StringOfChar(' ', Pad) + Result;
  end;
end;

function SignedOre(AOre: Int64; ASign: Integer): String;
begin
  Result := FormatOre(ASign * AOre);
end;

{ ---------------- Bondata fra journal og prøvedata ---------------- }

procedure FillCompany(ADB: TDatabaseManager; var R: TReceiptData);
begin
  R.CompanyName := ADB.GetSetting('company_name', APP_NAME);
  R.CompanyAddress := ADB.GetSetting('company_address', '');
  R.CompanyCVR := ADB.GetSetting('company_cvr', '');
  R.TerminalID := ADB.GetSetting('terminal_id', DEFAULT_TERMINAL_ID);
  R.IsDemo := ADB.OperatingMode = omDemo;
end;

function ReceiptDataFromJournal(ADB: TDatabaseManager; const AReceiptNo: String): TReceiptData;
var
  Q: TSQLQuery;
  Root: TJSONData;
  Arr: TJSONArray;
  O, Pay: TJSONObject;
  I: Integer;
  EvType: TJournalEventType;
begin
  Result := Default(TReceiptData);
  FillCompany(ADB, Result);
  Q := ADB.OpenQuery('SELECT j.event_type, j.timestamp, j.terminal_id, COALESCE(j.refund_of_receipt_no, ''''), ' +
    'COALESCE(j.buyer_company_name, ''''), COALESCE(j.buyer_cvr, ''''), COALESCE(j.payment_method, ''CASH''), ' +
    'j.total_incl_vat_ore, j.total_vat_ore, j.total_deposit_ore, j.mobilepay_paid_ore, j.payload_json, ' +
    'COALESCE(u.full_name, '''') FROM electronic_journal j LEFT JOIN users u ON u.id = j.user_id ' +
    'WHERE j.receipt_no = :p1', [AReceiptNo]);
  try
    if Q.EOF then
      raise EPOSDatabaseError.CreateFmt('Bon %s findes ikke i journalen.', [AReceiptNo]);
    EvType := StrToJournalEvent(Q.Fields[0].AsString);
    case EvType of
      jetRefund: Result.Kind := rkRefund;
      jetTrainingSale: Result.Kind := rkTraining;
      jetProformaPrint: Result.Kind := rkProforma;
    else
      Result.Kind := rkSale;
    end;
    Result.ReceiptNo := AReceiptNo;
    Result.IsDemo := Result.IsDemo or (Copy(AReceiptNo, 1, 4) = 'DEMO');
    Result.Timestamp := Q.Fields[1].AsString;
    Result.TerminalID := Q.Fields[2].AsString;
    Result.RefundOfReceiptNo := Q.Fields[3].AsString;
    Result.Buyer.IsB2B := Q.Fields[5].AsString <> '';
    Result.Buyer.CompanyName := Q.Fields[4].AsString;
    Result.Buyer.CVR := Q.Fields[5].AsString;
    Result.Method := StrToPaymentMethod(Q.Fields[6].AsString);
    Result.TotalOre := Q.Fields[7].AsLargeInt;
    Result.VatOre := Q.Fields[8].AsLargeInt;
    Result.DepositOre := Q.Fields[9].AsLargeInt;
    Result.MobilePayOre := Q.Fields[10].AsLargeInt;
    Result.CashierName := Q.Fields[12].AsString;
    Root := GetJSON(Q.Fields[11].AsString);
  finally
    Q.Free;
  end;
  try
    if Root is TJSONObject then
    begin
      Result.OrderNo := TJSONObject(Root).Get('order_no', '');
      if Result.Kind = rkProforma then
        Result.TotalOre := TJSONObject(Root).Get('proforma_total_ore', Int64(0));
      Pay := TJSONObject(Root).Find('payment') as TJSONObject;
      if Pay <> nil then
      begin
        Result.CashReceivedOre := Pay.Get('cash_received_ore', Int64(0));
        Result.ChangeOre := Pay.Get('change_ore', Int64(0));
      end;
      Arr := TJSONObject(Root).Find('items') as TJSONArray;
      if Arr <> nil then
      begin
        SetLength(Result.Items, Arr.Count);
        for I := 0 to Arr.Count - 1 do
        begin
          O := Arr.Objects[I];
          Result.Items[I] := Default(TCartItem);
          Result.Items[I].ProductID := O.Get('product_id', Int64(0));
          Result.Items[I].SKU := O.Get('sku', '');
          Result.Items[I].Name := O.Get('name', '');
          Result.Items[I].Qty := O.Get('qty_milli', Int64(0)) / 1000;
          Result.Items[I].UnitPriceOre := O.Get('unit_price_ore', Int64(0));
          Result.Items[I].ModifiersText := O.Get('modifiers', '');
          Result.Items[I].ModifierPriceOre := O.Get('modifier_price_ore', Int64(0));
          Result.Items[I].DepositOre := O.Get('deposit_unit_ore', Int64(0));
          Result.Items[I].VatRate := O.Get('vat_bp', 0) / 10000;
          Result.Items[I].AccountNo := O.Get('account_no', 0);
        end;
      end;
    end;
  finally
    Root.Free;
  end;
end;

function SampleReceiptData(ADB: TDatabaseManager): TReceiptData;
begin
  { Prøvebon til Bon-editorens live forhåndsvisning. }
  Result := Default(TReceiptData);
  if ADB <> nil then
    FillCompany(ADB, Result)
  else
  begin
    Result.CompanyName := 'Min Forening';
    Result.CompanyCVR := '12345678';
    Result.TerminalID := DEFAULT_TERMINAL_ID;
  end;
  Result.Kind := rkSale;
  Result.ReceiptNo := Result.TerminalID + '-0042';
  Result.OrderNo := Result.TerminalID + '-#042';
  Result.Timestamp := CETNowStr;
  Result.CashierName := 'Bar-frivillig 1';
  SetLength(Result.Items, 2);
  Result.Items[0] := Default(TCartItem);
  Result.Items[0].SKU := 'FADOEL-05';
  Result.Items[0].Name := 'Fadøl 0,5L';
  Result.Items[0].Qty := 2;
  Result.Items[0].UnitPriceOre := 4500;
  Result.Items[0].DepositOre := 100;
  Result.Items[0].VatRate := 0.25;
  Result.Items[1] := Default(TCartItem);
  Result.Items[1].SKU := 'BURGER-HJEM';
  Result.Items[1].Name := 'Hjemmelavet Burger';
  Result.Items[1].Qty := 1;
  Result.Items[1].UnitPriceOre := 7500;
  Result.Items[1].VatRate := 0.25;
  CalcCartTotals(Result.Items, Result.TotalOre, Result.VatOre, Result.DepositOre);
  Result.Method := pmCash;
  Result.CashReceivedOre := 20000;
  Result.ChangeOre := 20000 - Result.TotalOre;
end;

end.

{ ==============================================================================
  uAccountingVouchers.pas — Flerbenede bilag fra Z-rapporter og udlæg (0,00-balance)
  SRS-POS-LZR-2026-V1.3 · [FR-ACC-002] [FR-ACC-004] [ARK-SYS-005] [ARK-MOD-001]

  Basisklasse for TAccountingExporter (uExportAccounting). Hver Z-rapport bliver
  ét bilag (bilagsnr. = Z-kode med Terminal-ID, f.eks. K1-Z104), hvert
  frivillig-udlæg ét bilag (K1-U0007). Beløb i øre: + = debet, - = kredit.
    Omsætning pr. salgskonto/momssats (kredit inkl. moms + momskode),
    pant (momsfrit), kasse (kontant + kassedifference), kassedifference,
    MobilePay netto + gebyr samt CASH_IN/CASH_OUT mod bank.
  CheckBalance verificerer at hvert bilag summerer til præcis 0,00.
  Kontonumre (acc_account_*) og momskoder (acc_vatcode_sales_/purchase_<system>)
  ligger i app_settings og kan ændres i Fane 8.
  ============================================================================== }
unit uAccountingVouchers;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, jsonparser, sqldb, uTypes, uDatabase, uOpsCatalog,
  uDatabaseOps;

type
  TVoucherLine = record
    Date, VoucherNo, Text: String;     { Date = DD-MM-YYYY }
    Account: Integer;
    VatBP: Integer;                    { 2500 = 25 %, 0 = momsfri }
    IsPurchase: Boolean;
    AmountOre: Int64;                  { + debet / - kredit }
  end;
  TVoucherLines = array of TVoucherLine;

  TAccountMap = record
    Cash, MobilePay, Bank, Deposit, Fee, Difference, ExpensePayable: Integer;
  end;

  TVoucherBuilder = class
  protected
    FOps: TDatabaseOps;
    FDB: TDatabaseManager;
    procedure AddLine(var L: TVoucherLines; const ADate, AVoucher, AText: String;
      AAccount, AVatBP: Integer; AAmountOre: Int64; APurchase: Boolean = False);
  public
    constructor Create(AOps: TDatabaseOps);
    function Accounts: TAccountMap;
    function VatCode(ATarget: TAccountingTarget; AVatBP: Integer; APurchase: Boolean): String;
    function BuildZVoucher(const AZCode: String): TVoucherLines;
    function BuildExpenseVouchers(const AFromDate, AToDate: String): TVoucherLines;
    function BuildPeriodVouchers(const AFromDate, AToDate: String; AIncludeExpenses: Boolean): TVoucherLines;
    function CheckBalance(const ALines: TVoucherLines; out AError: String): Boolean;
  end;

const
  { Standard-momskoder for salg (kravspecifikation [FR-ACC-002]) og køb. }
  SALES_VAT_CODES: array[TAccountingTarget] of String =
    ('I25', 'I25', 'S25', 'U25', 'U25', 'U25', 'U25');
  PURCHASE_VAT_CODES: array[TAccountingTarget] of String =
    ('I25', 'I25', 'K25', 'I25', 'I25', 'I25', 'I25');
  TARGET_FILE_TAGS: array[TAccountingTarget] of String =
    ('dinero_pro', 'dinero_starter', 'billy', 'economic', 'numina', 'webfinance', 'dynaccount');


function FormatCSVAmount(AOre: Int64): String;
function IsoToDanishDate(const AIso: String): String;

implementation

function FormatCSVAmount(AOre: Int64): String;
begin
  { Eksakt øre-formatering med DanishFormatSettings' decimaltegn (aldrig punktum). }
  Result := Format('%d%s%.2d', [Abs(AOre) div 100, DanishFormatSettings.DecimalSeparator,
    Abs(AOre) mod 100]);
  if AOre < 0 then
    Result := '-' + Result;
end;

function IsoToDanishDate(const AIso: String): String;
begin
  Result := Copy(AIso, 9, 2) + DanishFormatSettings.DateSeparator + Copy(AIso, 6, 2) +
    DanishFormatSettings.DateSeparator + Copy(AIso, 1, 4);
end;

{ ---------------- TVoucherBuilder ---------------- }

constructor TVoucherBuilder.Create(AOps: TDatabaseOps);
begin
  inherited Create;
  FOps := AOps;
  FDB := AOps.DB;
end;

function TVoucherBuilder.Accounts: TAccountMap;
begin
  Result.Cash := FDB.GetSettingInt('acc_account_cash', 5800);
  Result.MobilePay := FDB.GetSettingInt('acc_account_mobilepay', 5810);
  Result.Bank := FDB.GetSettingInt('acc_account_bank', 5820);
  Result.Deposit := FDB.GetSettingInt('acc_account_deposit', 1090);
  Result.Fee := FDB.GetSettingInt('acc_account_fee', 2800);
  Result.Difference := FDB.GetSettingInt('acc_account_difference', 2850);
  Result.ExpensePayable := FDB.GetSettingInt('acc_account_expense_payable', 6900);
end;

function TVoucherBuilder.VatCode(ATarget: TAccountingTarget; AVatBP: Integer; APurchase: Boolean): String;
begin
  if AVatBP <= 0 then
    Exit('');
  if APurchase then
    Result := FDB.GetSetting('acc_vatcode_purchase_' + TARGET_FILE_TAGS[ATarget], PURCHASE_VAT_CODES[ATarget])
  else
    Result := FDB.GetSetting('acc_vatcode_sales_' + TARGET_FILE_TAGS[ATarget], SALES_VAT_CODES[ATarget]);
end;

procedure TVoucherBuilder.AddLine(var L: TVoucherLines; const ADate, AVoucher, AText: String;
  AAccount, AVatBP: Integer; AAmountOre: Int64; APurchase: Boolean);
var
  N: Integer;
begin
  if AAmountOre = 0 then
    Exit;
  N := Length(L);
  SetLength(L, N + 1);
  L[N].Date := ADate;
  L[N].VoucherNo := AVoucher;
  L[N].Text := AText;
  L[N].Account := AAccount;
  L[N].VatBP := AVatBP;
  L[N].IsPurchase := APurchase;
  L[N].AmountOre := AAmountOre;
end;

{ ---------------- Bilag ---------------- }

function TVoucherBuilder.BuildZVoucher(const AZCode: String): TVoucherLines;
type
  TRevenue = record Account, VatBP: Integer; Amount: Int64; end;
var
  Q: TSQLQuery;
  Rev: array of TRevenue;
  ZNo, EntryID, PrevEntry, SalesCash, MP, Fee, CashIn, CashOut, Diff, Deposit: Int64;
  Date: String;
  Root: TJSONData;
  Arr: TJSONArray;
  I, J, Acc, Bp: Integer;
  A: TAccountMap;
begin
  Result := nil;
  Rev := nil;
  A := Accounts;
  Q := FDB.OpenQuery('SELECT z_report_no, journal_entry_id, closed_at, sales_cash_ore, sales_mobilepay_ore, ' +
    'mobilepay_fees_ore, cash_in_ore, cash_out_ore, cash_difference_ore FROM z_reports ' +
    'WHERE z_report_code = :p1', [AZCode]);
  try
    if Q.EOF then
      raise EPOSOperationError.CreateFmt('Z-rapport %s findes ikke.', [AZCode]);
    ZNo := Q.Fields[0].AsLargeInt;
    EntryID := Q.Fields[1].AsLargeInt;
    Date := IsoToDanishDate(Q.Fields[2].AsString);
    SalesCash := Q.Fields[3].AsLargeInt;
    MP := Q.Fields[4].AsLargeInt;
    Fee := Q.Fields[5].AsLargeInt;
    CashIn := Q.Fields[6].AsLargeInt;
    CashOut := Q.Fields[7].AsLargeInt;
    Diff := Q.Fields[8].AsLargeInt;
  finally
    Q.Free;
  end;
  PrevEntry := FDB.QueryInt64('SELECT COALESCE(MAX(journal_entry_id), 0) FROM z_reports ' +
    'WHERE z_report_no < :p1', [ZNo]);
  { Omsætning og pant aggregeres fra journalens varelinjer i Z-perioden. }
  Deposit := 0;
  Q := FDB.OpenQuery('SELECT payload_json FROM electronic_journal WHERE entry_id > :p1 AND ' +
    'entry_id < :p2 AND is_training = 0 AND event_type IN (''SALE'', ''REFUND'')', [PrevEntry, EntryID]);
  try
    while not Q.EOF do
    begin
      Root := GetJSON(Q.Fields[0].AsString);
      try
        Arr := TJSONObject(Root).Find('items') as TJSONArray;
        if Arr <> nil then
          for I := 0 to Arr.Count - 1 do
          begin
            Acc := Arr.Objects[I].Get('account_no', 0);
            Bp := Arr.Objects[I].Get('vat_bp', 0);
            Inc(Deposit, Arr.Objects[I].Get('deposit_ore', Int64(0)));
            J := 0;
            while (J <= High(Rev)) and not ((Rev[J].Account = Acc) and (Rev[J].VatBP = Bp)) do
              Inc(J);
            if J > High(Rev) then
            begin
              SetLength(Rev, J + 1);
              Rev[J].Account := Acc;
              Rev[J].VatBP := Bp;
              Rev[J].Amount := 0;
            end;
            Inc(Rev[J].Amount, Arr.Objects[I].Get('line_total_ore', Int64(0)));
          end;
      finally
        Root.Free;
      end;
      Q.Next;
    end;
  finally
    Q.Free;
  end;
  for J := 0 to High(Rev) do
    AddLine(Result, Date, AZCode, 'Omsætning ' + AZCode, Rev[J].Account, Rev[J].VatBP, -Rev[J].Amount);
  AddLine(Result, Date, AZCode, 'Pant (momsfrit) ' + AZCode, A.Deposit, 0, -Deposit);
  AddLine(Result, Date, AZCode, 'Kontant ' + AZCode, A.Cash, 0, SalesCash + Diff);
  AddLine(Result, Date, AZCode, 'Kassedifference ' + AZCode, A.Difference, 0, -Diff);
  AddLine(Result, Date, AZCode, 'MobilePay netto ' + AZCode, A.MobilePay, 0, MP - Fee);
  AddLine(Result, Date, AZCode, 'MobilePay-gebyr ' + AZCode, A.Fee, 0, Fee);
  AddLine(Result, Date, AZCode, 'Indskud fra bank ' + AZCode, A.Cash, 0, CashIn);
  AddLine(Result, Date, AZCode, 'Indskud fra bank ' + AZCode, A.Bank, 0, -CashIn);
  AddLine(Result, Date, AZCode, 'Udtag til bank ' + AZCode, A.Bank, 0, CashOut);
  AddLine(Result, Date, AZCode, 'Udtag til bank ' + AZCode, A.Cash, 0, -CashOut);
end;

function TVoucherBuilder.BuildExpenseVouchers(const AFromDate, AToDate: String): TVoucherLines;
var
  Q: TSQLQuery;
  VNo, Date, Txt: String;
  Amount: Int64;
  Bp: Integer;
begin
  Result := nil;
  Q := FDB.OpenQuery('SELECT id, created_at, description, paid_by_name, amount_incl_vat_ore, vat_ore, ' +
    'account_no FROM expenses WHERE substr(created_at, 1, 10) BETWEEN :p1 AND :p2 ORDER BY id',
    [AFromDate, AToDate]);
  try
    while not Q.EOF do
    begin
      VNo := Format('%s-U%.4d', [FOps.Journal.TerminalID, Q.Fields[0].AsLargeInt]);
      Date := IsoToDanishDate(Q.Fields[1].AsString);
      Txt := 'Udlæg ' + Q.Fields[3].AsString + ': ' + Q.Fields[2].AsString;
      Amount := Q.Fields[4].AsLargeInt;
      if Q.Fields[5].AsLargeInt > 0 then Bp := 2500 else Bp := 0;
      AddLine(Result, Date, VNo, Txt, Q.Fields[6].AsInteger, Bp, Amount, True);
      AddLine(Result, Date, VNo, Txt, Accounts.ExpensePayable, 0, -Amount, True);
      Q.Next;
    end;
  finally
    Q.Free;
  end;
end;

function TVoucherBuilder.BuildPeriodVouchers(const AFromDate, AToDate: String;
  AIncludeExpenses: Boolean): TVoucherLines;
var
  Codes: TStringList;
  Q: TSQLQuery;
  I: Integer;
  Part: TVoucherLines;
  procedure Append(const P: TVoucherLines);
  var
    K, N: Integer;
  begin
    N := Length(Result);
    SetLength(Result, N + Length(P));
    for K := 0 to High(P) do
      Result[N + K] := P[K];
  end;
begin
  Result := nil;
  Codes := TStringList.Create;
  try
    Q := FDB.OpenQuery('SELECT z_report_code FROM z_reports WHERE substr(closed_at, 1, 10) ' +
      'BETWEEN :p1 AND :p2 ORDER BY z_report_no', [AFromDate, AToDate]);
    try
      while not Q.EOF do
      begin
        Codes.Add(Q.Fields[0].AsString);
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    for I := 0 to Codes.Count - 1 do
      Append(BuildZVoucher(Codes[I]));
  finally
    Codes.Free;
  end;
  if AIncludeExpenses then
  begin
    Part := BuildExpenseVouchers(AFromDate, AToDate);
    Append(Part);
  end;
end;

function TVoucherBuilder.CheckBalance(const ALines: TVoucherLines; out AError: String): Boolean;
var
  I, J: Integer;
  Sum: Int64;
  Done: TStringList;
begin
  AError := '';
  Done := TStringList.Create;
  try
    for I := 0 to High(ALines) do
      if Done.IndexOf(ALines[I].VoucherNo) < 0 then
      begin
        Done.Add(ALines[I].VoucherNo);
        Sum := 0;
        for J := I to High(ALines) do
          if ALines[J].VoucherNo = ALines[I].VoucherNo then
            Inc(Sum, ALines[J].AmountOre);
        if Sum <> 0 then
          AError := AError + Format('Bilag %s balancerer ikke (%s); ', [ALines[I].VoucherNo,
            FormatCSVAmount(Sum)]);
      end;
  finally
    Done.Free;
  end;
  Result := AError = '';
end;

end.

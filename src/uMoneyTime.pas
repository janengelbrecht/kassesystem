{ ==============================================================================
  uMoneyTime.pas — Øre-aritmetik, moms og dansk normaltid (CET / UTC+1)
  SRS-POS-LZR-2026-V1.3 · [ARK-SYS-005] · [LEG-CLK-001] · Øre-aritmetik (1.3)

  Under-unit til uTypes ([ARK-MOD-001]). Alle monetære beløb håndteres som
  eksakte Int64-øre; momssatser omregnes til heltals-basispoint. Tidsstempler
  udledes altid som IncHour(LocalTimeToUniversal(Now), 1) med '+01:00'-suffix,
  uafhængigt af værts-OS'ets sommertid og tidszone.
  ============================================================================== }
unit uMoneyTime;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, DateUtils, uTypes;

{ ---------- Øre-aritmetik og moms ---------- }
function VatRateToBasisPoints(AVatRate: Double): Integer;
function CalcVatFromInclOre(AAmountInclOre: Int64; AVatBasisPoints: Integer): Int64;
function CartItemLineOre(const AItem: TCartItem): Int64;
function CartItemDepositOre(const AItem: TCartItem): Int64;
function CartItemVatOre(const AItem: TCartItem): Int64;
procedure CalcCartTotals(const AItems: TCartItemArray; out ATotalOre, AVatOre, ADepositOre: Int64);
function FormatOre(AOre: Int64): String;
function FormatOreKr(AOre: Int64): String;
function ParseOre(const AText: String; out AOre: Int64): Boolean;

{ ---------- Dansk normaltid (CET / UTC+1) [LEG-CLK-001] ---------- }
function GetDanishNormalTime: TDateTime;
function FormatCETTimestamp(ADateTime: TDateTime): String;
function CETNowStr: String;
function ParseCETTimestamp(const AText: String; out ADateTime: TDateTime): Boolean;
function FormatDanishDate(ADateTime: TDateTime): String;

implementation

{ ------------------------------------------------------------------------------
  Øre-aritmetik. Momssatsen lagres som REAL i databasen (krav), men omregnes
  straks til heltals-basispoint (0,25 -> 2500), så selve momsberegningen sker
  med eksakt heltalsaritmetik og afrunding "halvt væk fra nul".
  ------------------------------------------------------------------------------ }

function VatRateToBasisPoints(AVatRate: Double): Integer;
begin
  Result := Round(AVatRate * 10000);
end;

function CalcVatFromInclOre(AAmountInclOre: Int64; AVatBasisPoints: Integer): Int64;
var
  AbsAmount, Divisor: Int64;
begin
  if (AVatBasisPoints <= 0) or (AAmountInclOre = 0) then
    Exit(0);
  AbsAmount := Abs(AAmountInclOre);
  Divisor := 10000 + AVatBasisPoints;
  { moms = beløb * sats / (1 + sats), afrundet til nærmeste øre }
  Result := (AbsAmount * AVatBasisPoints * 2 + Divisor) div (2 * Divisor);
  if AAmountInclOre < 0 then
    Result := -Result;
end;

function CartItemLineOre(const AItem: TCartItem): Int64;
begin
  { Linjetotal inkl. moms, ekskl. pant (pant er momsfrit og føres særskilt). }
  Result := Round(AItem.Qty * (AItem.UnitPriceOre + AItem.ModifierPriceOre));
end;

function CartItemDepositOre(const AItem: TCartItem): Int64;
begin
  Result := Round(AItem.Qty * AItem.DepositOre);
end;

function CartItemVatOre(const AItem: TCartItem): Int64;
begin
  Result := CalcVatFromInclOre(CartItemLineOre(AItem), VatRateToBasisPoints(AItem.VatRate));
end;

procedure CalcCartTotals(const AItems: TCartItemArray; out ATotalOre, AVatOre, ADepositOre: Int64);
var
  I: Integer;
begin
  ATotalOre := 0;
  AVatOre := 0;
  ADepositOre := 0;
  for I := 0 to High(AItems) do
  begin
    Inc(ATotalOre, CartItemLineOre(AItems[I]) + CartItemDepositOre(AItems[I]));
    Inc(AVatOre, CartItemVatOre(AItems[I]));
    Inc(ADepositOre, CartItemDepositOre(AItems[I]));
  end;
end;

function FormatOre(AOre: Int64): String;
var
  AbsOre: Int64;
begin
  { Formaterer øre som dansk beløb uden tusindtalsseparator: 4600 -> '46,00'. }
  AbsOre := Abs(AOre);
  Result := Format('%d,%.2d', [AbsOre div 100, AbsOre mod 100]);
  if AOre < 0 then
    Result := '-' + Result;
end;

function FormatOreKr(AOre: Int64): String;
begin
  Result := FormatOre(AOre) + ' kr.';
end;

function ParseOre(const AText: String; out AOre: Int64): Boolean;
var
  S, IntPart, FracPart: String;
  P: Integer;
  Negative: Boolean;
  IntVal, FracVal: Int64;
begin
  { Accepterer '45', '45,5', '45,50' og '45.50' — returnerer False ved fejl. }
  AOre := 0;
  S := StringReplace(Trim(AText), ' ', '', [rfReplaceAll]);
  S := StringReplace(S, 'kr.', '', [rfReplaceAll, rfIgnoreCase]);
  Negative := (S <> '') and (S[1] = '-');
  if Negative then
    Delete(S, 1, 1);
  P := Pos(',', S);
  if P = 0 then
    P := Pos('.', S);
  if P > 0 then
  begin
    IntPart := Copy(S, 1, P - 1);
    FracPart := Copy(S, P + 1, MaxInt);
  end
  else
  begin
    IntPart := S;
    FracPart := '';
  end;
  if IntPart = '' then
    IntPart := '0';
  if Length(FracPart) > 2 then
    Exit(False);
  while Length(FracPart) < 2 do
    FracPart := FracPart + '0';
  Result := TryStrToInt64(IntPart, IntVal) and TryStrToInt64(FracPart, FracVal);
  if Result then
  begin
    AOre := IntVal * 100 + FracVal;
    if Negative then
      AOre := -AOre;
  end;
end;

{ ------------------------------------------------------------------------------
  Dansk normaltid (CET / UTC+1) — uafhængig af OS-sommertid og tidszone.
  ------------------------------------------------------------------------------ }

function GetDanishNormalTime: TDateTime;
begin
  Result := IncHour(LocalTimeToUniversal(Now), 1);
end;

function FormatCETTimestamp(ADateTime: TDateTime): String;
begin
  { Bogstavelige separatorer i anførselstegn => locale-uafhængigt ISO-8601. }
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss', ADateTime) + '+01:00';
end;

function CETNowStr: String;
begin
  Result := FormatCETTimestamp(GetDanishNormalTime);
end;

function ParseCETTimestamp(const AText: String; out ADateTime: TDateTime): Boolean;
var
  Y, M, D, H, N, S: Integer;
begin
  { Forventet format: YYYY-MM-DDTHH:NN:SS(+01:00) }
  ADateTime := 0;
  Result := (Length(AText) >= 19)
    and TryStrToInt(Copy(AText, 1, 4), Y) and TryStrToInt(Copy(AText, 6, 2), M)
    and TryStrToInt(Copy(AText, 9, 2), D) and TryStrToInt(Copy(AText, 12, 2), H)
    and TryStrToInt(Copy(AText, 15, 2), N) and TryStrToInt(Copy(AText, 18, 2), S)
    and TryEncodeDateTime(Y, M, D, H, N, S, 0, ADateTime);
end;

function FormatDanishDate(ADateTime: TDateTime): String;
begin
  Result := FormatDateTime('dd"-"mm"-"yyyy', ADateTime);
end;

end.

{ ==============================================================================
  uCode128.pas — 1D Code-128 generator og billeddekoder (returstregkode på bon)
  SRS-POS-LZR-2026-V1.3 · [FR-POS-004] [FR-RPT-001] [FR-NET-001] [ST-13]

  Under-unit til uBarcodeDecoder ([ARK-MOD-001]).
  - Kodning: Start B for tekst; automatisk skift til kodesæt C for cifferløb
    (>= 4 ved slutningen, ellers >= 6), modulo-103 kontrolciffer og stopmønster.
    Bonnumre som "K1-0042" giver dermed korte, robuste returstregkoder.
  - Modulvektor (True = streg), som både TCanvas-tegning, ESC/POS-raster (Fase 4)
    og test-rendering bruger.
  - Dekodning fra binariseret billede: løbslængder pr. scanlinje normaliseres pr.
    symbol (11 moduler), matches mod tabellen, kontrolcifferet valideres, og
    kodesæt A/B/C samt SHIFT håndteres. Prøver flere linjer og begge retninger.
  ============================================================================== }
unit uCode128;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Math, uQRCore, uQRDecode;

const
  C128_START_A = 103;
  C128_START_B = 104;
  C128_START_C = 105;
  C128_STOP = 106;
  C128_QUIET_MODULES = 10;

function Code128Pattern(AValue: Integer): String;
function Code128Values(const AText: String): TIntArray;
function Code128Modules(const AText: String): TBoolArray;
function Code128ValuesToText(const AValues: TIntArray; out AText: String): Boolean;
function Code128RenderGray(const AText: String; AModuleWidth, AHeight: Integer): TGrayImage;
function Code128DecodeBitImage(const ABits: TBitImage; out AText: String): Boolean;
function Code128DecodeGray(const AImg: TGrayImage; out AText: String): Boolean;
function Code128TableValid: Boolean;

implementation

const
  { Bredder (streg, mellemrum, ...) for værdi 0..106; hvert symbol = 11 moduler,
    stop = 13 moduler. }
  PATTERNS: array[0..106] of String[7] = (
    '212222', '222122', '222221', '121223', '121322', '131222', '122213', '122312',
    '132212', '221213', '221312', '231212', '112232', '122132', '122231', '113222',
    '123122', '123221', '223211', '221132', '221231', '213212', '223112', '312131',
    '311222', '321122', '321221', '312212', '322112', '322211', '212123', '212321',
    '232121', '111323', '131123', '131321', '112313', '132113', '132311', '211313',
    '231113', '231311', '112133', '112331', '132131', '113123', '113321', '133121',
    '313121', '211331', '231131', '213113', '213311', '213131', '311123', '311321',
    '331121', '312113', '312311', '332111', '314111', '221411', '431111', '111224',
    '111422', '121124', '121421', '141122', '141221', '112214', '112412', '122114',
    '122411', '142112', '142211', '241211', '221114', '413111', '241112', '134111',
    '111242', '121142', '121241', '114212', '124112', '124211', '411212', '421112',
    '421211', '212141', '214121', '412121', '111143', '111341', '131141', '114113',
    '114311', '411113', '411311', '113141', '114131', '311141', '411131', '211412',
    '211214', '211232', '2331112');

function Code128Pattern(AValue: Integer): String;
begin
  Result := PATTERNS[AValue];
end;

{ Kontrollerer tabellens integritet: 11 moduler pr. symbol, 13 for stop, unikke. }
function Code128TableValid: Boolean;
var
  I, J, Sum: Integer;
begin
  for I := 0 to 106 do
  begin
    Sum := 0;
    for J := 1 to Length(PATTERNS[I]) do
      Inc(Sum, Ord(PATTERNS[I][J]) - Ord('0'));
    if ((I < C128_STOP) and (Sum <> 11)) or ((I = C128_STOP) and (Sum <> 13)) then
      Exit(False);
    for J := 0 to I - 1 do
      if PATTERNS[J] = PATTERNS[I] then
        Exit(False);
  end;
  Result := True;
end;

function DigitRun(const AText: String; AStart: Integer): Integer;
begin
  Result := 0;
  while (AStart + Result <= Length(AText)) and (AText[AStart + Result] in ['0'..'9']) do
    Inc(Result);
end;

function Code128Values(const AText: String): TIntArray;
var
  I, R, N, Sum: Integer;
  UseSetC: Boolean;
  procedure Add(V: Integer);
  begin
    SetLength(Result, N + 1);
    Result[N] := V;
    Inc(N);
  end;
  procedure AddB(Ch: Char);
  begin
    if (Ord(Ch) >= 32) and (Ord(Ch) <= 127) then
      Add(Ord(Ch) - 32)
    else
      Add(Ord('?') - 32);   { kun ASCII understøttes i kodesæt B }
  end;
begin
  Result := nil;
  N := 0;
  R := DigitRun(AText, 1);
  UseSetC := (R >= 4) or ((R = Length(AText)) and (R >= 2) and (R mod 2 = 0));
  if UseSetC then Add(C128_START_C) else Add(C128_START_B);
  I := 1;
  while I <= Length(AText) do
    if UseSetC then
    begin
      if DigitRun(AText, I) >= 2 then
      begin
        Add(StrToInt(Copy(AText, I, 2)));
        Inc(I, 2);
      end
      else
      begin
        Add(100);   { CODE B }
        UseSetC := False;
      end;
    end
    else
    begin
      R := DigitRun(AText, I);
      if (R >= 6) or ((R >= 4) and (I + R - 1 = Length(AText))) then
      begin
        if Odd(R) then
        begin
          AddB(AText[I]);
          Inc(I);
        end;
        Add(99);    { CODE C }
        UseSetC := True;
      end
      else
      begin
        AddB(AText[I]);
        Inc(I);
      end;
    end;
  Sum := Result[0];
  for I := 1 to N - 1 do
    Inc(Sum, I * Result[I]);
  Add(Sum mod 103);
  Add(C128_STOP);
end;

function Code128Modules(const AText: String): TBoolArray;
var
  Values: TIntArray;
  I, J, K, N: Integer;
  Bar: Boolean;
  P: String;
begin
  Values := Code128Values(AText);
  Result := nil;
  N := 0;
  for I := 0 to High(Values) do
  begin
    P := PATTERNS[Values[I]];
    Bar := True;
    for J := 1 to Length(P) do
    begin
      for K := 1 to Ord(P[J]) - Ord('0') do
      begin
        SetLength(Result, N + 1);
        Result[N] := Bar;
        Inc(N);
      end;
      Bar := not Bar;
    end;
  end;
end;

function Code128ValuesToText(const AValues: TIntArray; out AText: String): Boolean;
var
  I, Sum, CodeSet, Cur, V: Integer;
  Shift: Boolean;
begin
  AText := '';
  Result := False;
  if (Length(AValues) < 3) or (AValues[0] < C128_START_A) or (AValues[0] > C128_START_C) or
     (AValues[High(AValues)] <> C128_STOP) then
    Exit;
  Sum := AValues[0];
  for I := 1 to High(AValues) - 2 do
    Inc(Sum, I * AValues[I]);
  if Sum mod 103 <> AValues[High(AValues) - 1] then
    Exit;
  CodeSet := AValues[0] - C128_START_A;   { 0 = A, 1 = B, 2 = C }
  Shift := False;
  for I := 1 to High(AValues) - 2 do
  begin
    V := AValues[I];
    Cur := CodeSet;
    if Shift then
    begin
      Cur := 1 - CodeSet;
      Shift := False;
    end;
    case Cur of
      2:
        if V < 100 then AText := AText + Format('%.2d', [V])
        else if V = 100 then CodeSet := 1
        else if V = 101 then CodeSet := 0;
      1:
        if V < 96 then AText := AText + Chr(V + 32)
        else if V = 98 then Shift := True
        else if V = 99 then CodeSet := 2
        else if V = 101 then CodeSet := 0;
    else
      if V < 64 then AText := AText + Chr(V + 32)
      else if V < 96 then AText := AText + Chr(V - 64)
      else if V = 98 then Shift := True
      else if V = 99 then CodeSet := 2
      else if V = 100 then CodeSet := 1;
    end;
  end;
  Result := True;
end;

function Code128RenderGray(const AText: String; AModuleWidth, AHeight: Integer): TGrayImage;
var
  Mods: TBoolArray;
  X, Y, M: Integer;
begin
  Mods := Code128Modules(AText);
  Result.Width := (Length(Mods) + 2 * C128_QUIET_MODULES) * AModuleWidth;
  Result.Height := AHeight;
  Result.Pix := nil;
  SetLength(Result.Pix, Result.Width * AHeight);
  FillChar(Result.Pix[0], Length(Result.Pix), 255);
  for M := 0 to High(Mods) do
    if Mods[M] then
      for Y := 0 to AHeight - 1 do
        for X := 0 to AModuleWidth - 1 do
          Result.Pix[Y * Result.Width + (M + C128_QUIET_MODULES) * AModuleWidth + X] := 0;
end;

{ Matcher 6 (eller 7 for stop) løbslængder fra indeks AIdx mod tabellen. }
function MatchSymbol(const ARuns: TIntArray; AIdx: Integer): Integer;
var
  I, Sum, N: Integer;
  Module: Double;
  S: String;
begin
  Result := -1;
  if AIdx + 6 > Length(ARuns) then
    Exit;
  Sum := 0;
  for I := 0 to 5 do
    Inc(Sum, ARuns[AIdx + I]);
  Module := Sum / 11;
  if Module <= 0 then
    Exit;
  S := '';
  for I := 0 to 5 do
  begin
    N := Round(ARuns[AIdx + I] / Module);
    if (N < 1) or (N > 4) then
      Exit;
    S := S + Chr(Ord('0') + N);
  end;
  for I := 0 to C128_START_C do
    if PATTERNS[I] = S then
      Exit(I);
  if (S = '233111') and (AIdx + 6 < Length(ARuns)) then
    Result := C128_STOP;
end;

function DecodeRuns(const ARuns: TIntArray; out AText: String): Boolean;
var
  Start, Idx, V, N: Integer;
  Values: TIntArray;
begin
  Result := False;
  AText := '';
  Start := 0;
  while Start + 6 <= Length(ARuns) do
  begin
    V := MatchSymbol(ARuns, Start);
    if (V >= C128_START_A) and (V <= C128_START_C) then
    begin
      Values := nil;
      N := 0;
      Idx := Start;
      repeat
        V := MatchSymbol(ARuns, Idx);
        if V < 0 then Break;
        SetLength(Values, N + 1);
        Values[N] := V;
        Inc(N);
        Inc(Idx, 6);
      until V = C128_STOP;
      if (N >= 3) and (Values[N - 1] = C128_STOP) and Code128ValuesToText(Values, AText) then
        Exit(True);
    end;
    Inc(Start, 2);   { start altid på en streg (lige indeks) }
  end;
end;

function Code128DecodeBitImage(const ABits: TBitImage; out AText: String): Boolean;
var
  Line, X, Y, N, I, J: Integer;
  Runs, Rev: TIntArray;
  Cur: Boolean;
begin
  Result := False;
  AText := '';
  for Line := 0 to 10 do
  begin
    { Midterlinjen først, derefter linjer fordelt over billedet }
    if Line = 0 then Y := ABits.Height div 2 else Y := (ABits.Height * Line) div 11;
    Runs := nil;
    N := 0;
    X := 0;
    while (X < ABits.Width) and not ABits.Dark[Y * ABits.Width + X] do
      Inc(X);
    if X >= ABits.Width then Continue;
    Cur := True;
    while X < ABits.Width do
    begin
      SetLength(Runs, N + 1);
      Runs[N] := 0;
      while (X < ABits.Width) and (ABits.Dark[Y * ABits.Width + X] = Cur) do
      begin
        Inc(Runs[N]);
        Inc(X);
      end;
      Inc(N);
      Cur := not Cur;
    end;
    if DecodeRuns(Runs, AText) then
      Exit(True);
    { Omvendt retning (stregkoden ligger på hovedet): start på sidste streg }
    Rev := nil;
    J := High(Runs);
    if not Odd(J) then
    begin
      SetLength(Rev, J + 1);
      for I := 0 to J do
        Rev[I] := Runs[J - I];
      if DecodeRuns(Rev, AText) then
        Exit(True);
    end
    else if J > 0 then
    begin
      SetLength(Rev, J);
      for I := 0 to J - 1 do
        Rev[I] := Runs[J - 1 - I];
      if DecodeRuns(Rev, AText) then
        Exit(True);
    end;
  end;
end;

function Code128DecodeGray(const AImg: TGrayImage; out AText: String): Boolean;
begin
  AText := '';
  if (AImg.Width < 20) or (AImg.Height < 1) then
    Exit(False);
  Result := Code128DecodeBitImage(BinarizeOtsu(AImg), AText);
end;

end.

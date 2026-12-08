{ ==============================================================================
  uQRCode.pas — QR-kodegenerator (ISO/IEC 18004, version 1–40, ECC L/M/Q/H)
  SRS-POS-LZR-2026-V1.3 · [SEC-QRB-001] [FR-PAY-001] [FR-NET-001] [ST-13]

  Under-unit til uBarcodeDecoder ([ARK-MOD-001]). Ren Free Pascal uden eksterne
  pakker; bruges til medarbejder-QR-badges, MobilePay-QR, parrings-QR til
  mobilscanneren, kampagne-QR og digital kvitterings-QR.
  Fremgangsmåde (ISO 18004 kap. 7):
  1. Automatisk tilstand: numerisk, alfanumerisk eller byte (UTF-8).
  2. Mindste version for valgt ECC-niveau; ECC hæves gratis, hvis der er plads.
  3. Bitstrøm: tilstand + tæller + data + terminator + udfyldning (0xEC/0x11).
  4. Opdeling i blokke, Reed-Solomon pr. blok (uReedSolomon) og fletning.
  5. Funktionsmønstre + zigzag-placering (uQRCore) for alle 8 masker; masken
     med laveste straftal (N1 løb, N2 2x2-blokke, N3 finderlignende, N4 balance)
     vælges.
  ============================================================================== }
unit uQRCode;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, uQRCore, uReedSolomon;

{ Koder tekst (UTF-8 byte-strøm) til en QR-matrix med mindst AMinEcc. }
function QREncodeText(const AText: String; AMinEcc: TQREcc = qeM): TQRMatrix;

implementation

type
  TBitBuffer = record
    Bits: TBoolArray;
    Count: Integer;
  end;

procedure AppendBits(var B: TBitBuffer; AValue: LongWord; ALen: Integer);
var
  I: Integer;
begin
  if B.Count + ALen > Length(B.Bits) then
    SetLength(B.Bits, (B.Count + ALen) * 2 + 64);
  for I := ALen - 1 downto 0 do
  begin
    B.Bits[B.Count] := ((AValue shr I) and 1) <> 0;
    Inc(B.Count);
  end;
end;

function DetectMode(const AText: String): TQRMode;
var
  I: Integer;
  Numeric, Alnum: Boolean;
begin
  Numeric := AText <> '';
  Alnum := AText <> '';
  for I := 1 to Length(AText) do
  begin
    if not (AText[I] in ['0'..'9']) then
      Numeric := False;
    if Pos(AText[I], QR_ALNUM_CHARSET) = 0 then
      Alnum := False;
  end;
  if Numeric then
    Result := qmNumeric
  else if Alnum then
    Result := qmAlphanumeric
  else
    Result := qmByte;
end;

function DataBitLength(AMode: TQRMode; ALen: Integer): Integer;
begin
  case AMode of
    qmNumeric: Result := (ALen div 3) * 10 + ((ALen mod 3) * 7 + 1) div 2;
    qmAlphanumeric: Result := (ALen div 2) * 11 + (ALen mod 2) * 6;
  else
    Result := ALen * 8;
  end;
end;

procedure AppendData(var B: TBitBuffer; AMode: TQRMode; const AText: String);
var
  I, N: Integer;
begin
  I := 1;
  case AMode of
    qmNumeric:
      while I <= Length(AText) do
      begin
        N := Length(AText) - I + 1;
        if N > 3 then
          N := 3;
        AppendBits(B, StrToInt(Copy(AText, I, N)), N * 3 + 1);
        Inc(I, N);
      end;
    qmAlphanumeric:
      while I <= Length(AText) do
        if I < Length(AText) then
        begin
          AppendBits(B, (Pos(AText[I], QR_ALNUM_CHARSET) - 1) * 45 +
            Pos(AText[I + 1], QR_ALNUM_CHARSET) - 1, 11);
          Inc(I, 2);
        end
        else
        begin
          AppendBits(B, Pos(AText[I], QR_ALNUM_CHARSET) - 1, 6);
          Inc(I);
        end;
  else
    for I := 1 to Length(AText) do
      AppendBits(B, Ord(AText[I]), 8);
  end;
end;

{ Deler data i blokke (korte blokke først), beregner Reed-Solomon pr. blok og
  fletter kodeordene kolonnevis. Korte blokke får en pladsholder, som springes
  over ved fletningen. }
function AddEccAndInterleave(const AData: TBytes; AVersion: Integer; AEcc: TQREcc): TBytes;
var
  NumBlk, EccLen, RawCW, NumShort, ShortLen, I, J, K, DatLen, Idx: Integer;
  Blocks: array of TBytes;
  Divisor, Dat, Ecc: TBytes;
begin
  NumBlk := QRNumBlocks(AEcc, AVersion);
  EccLen := QREccPerBlock(AEcc, AVersion);
  RawCW := QRNumRawDataModules(AVersion) div 8;
  NumShort := NumBlk - RawCW mod NumBlk;
  ShortLen := RawCW div NumBlk;
  Divisor := RSComputeDivisor(EccLen);
  Blocks := nil;
  SetLength(Blocks, NumBlk);
  K := 0;
  for I := 0 to NumBlk - 1 do
  begin
    DatLen := ShortLen - EccLen;
    if I >= NumShort then
      Inc(DatLen);
    Dat := Copy(AData, K, DatLen);
    Inc(K, DatLen);
    Ecc := RSComputeRemainder(Dat, Divisor);
    SetLength(Blocks[I], ShortLen + 1);
    Move(Dat[0], Blocks[I][0], DatLen);
    Idx := DatLen;
    if I < NumShort then
    begin
      Blocks[I][Idx] := 0;
      Inc(Idx);
    end;
    Move(Ecc[0], Blocks[I][Idx], EccLen);
  end;
  Result := nil;
  SetLength(Result, RawCW);
  K := 0;
  for I := 0 to ShortLen do
    for J := 0 to NumBlk - 1 do
      if (I <> ShortLen - EccLen) or (J >= NumShort) then
      begin
        Result[K] := Blocks[J][I];
        Inc(K);
      end;
end;

procedure PlaceCodewords(var W: TQRWork; const AData: TBytes);
var
  Order: TIntArray;
  I: Integer;
begin
  Order := QRDataModuleOrder(W);
  for I := 0 to High(Order) do
    if I < Length(AData) * 8 then
      W.Dark[Order[I]] := ((AData[I shr 3] shr (7 - (I and 7))) and 1) <> 0;
end;

procedure ApplyMask(var W: TQRWork; AMask: Integer);
var
  X, Y: Integer;
begin
  for Y := 0 to W.Size - 1 do
    for X := 0 to W.Size - 1 do
      if not W.Func[Y * W.Size + X] and QRMaskBit(AMask, X, Y) then
        W.Dark[Y * W.Size + X] := not W.Dark[Y * W.Size + X];
end;

{ Straftal (ISO 18004 afsnit 7.8.3). }
function Penalty(const W: TQRWork): Integer;
var
  X, Y, I, Run, Dark, Total, K: Integer;
  Horiz: Boolean;
  function M(AX, AY: Integer): Boolean;
  begin
    if Horiz then
      Result := W.Dark[AY * W.Size + AX]
    else
      Result := W.Dark[AX * W.Size + AY];
  end;
  function Pattern(AX, AY: Integer; const P: String): Boolean;
  var
    N: Integer;
  begin
    for N := 1 to 11 do
      if M(AX + N - 1, AY) <> (P[N] = '1') then
        Exit(False);
    Result := True;
  end;
begin
  Result := 0;
  for Horiz := False to True do
    for Y := 0 to W.Size - 1 do
    begin
      { N1: løb af >= 5 ens moduler giver 3 + (længde - 5) }
      Run := 1;
      for X := 1 to W.Size do
        if (X < W.Size) and (M(X, Y) = M(X - 1, Y)) then
          Inc(Run)
        else
        begin
          if Run >= 5 then
            Inc(Result, Run - 2);
          Run := 1;
        end;
      { N3: 1:1:3:1:1 med 4 lyse moduler på en af siderne }
      for X := 0 to W.Size - 11 do
        if Pattern(X, Y, '10111010000') or Pattern(X, Y, '00001011101') then
          Inc(Result, 40);
    end;
  { N2: 2x2-blokke i samme farve }
  for Y := 0 to W.Size - 2 do
    for X := 0 to W.Size - 2 do
    begin
      I := Y * W.Size + X;
      if (W.Dark[I] = W.Dark[I + 1]) and (W.Dark[I] = W.Dark[I + W.Size]) and
         (W.Dark[I] = W.Dark[I + W.Size + 1]) then
        Inc(Result, 3);
    end;
  { N4: afvigelse fra 50 % mørke moduler i trin af 5 % }
  Dark := 0;
  for I := 0 to High(W.Dark) do
    if W.Dark[I] then
      Inc(Dark);
  Total := Length(W.Dark);
  K := (Abs(Dark * 20 - Total * 10) + Total - 1) div Total - 1;
  if K > 0 then
    Inc(Result, K * 10);
end;

function QREncodeText(const AText: String; AMinEcc: TQREcc): TQRMatrix;
var
  Mode: TQRMode;
  Ver, CapBits, UsedBits, I, Mask, BestMask, BestPen, Pen: Integer;
  Ecc, E: TQREcc;
  Buf: TBitBuffer;
  Data, CW: TBytes;
  Pad: Byte;
  W: TQRWork;
  BestDark: TBoolArray;
begin
  Mode := DetectMode(AText);
  Ecc := AMinEcc;
  Ver := 1;
  while True do
  begin
    UsedBits := 4 + QRCharCountBits(Mode, Ver) + DataBitLength(Mode, Length(AText));
    if UsedBits <= QRNumDataCodewords(Ver, Ecc) * 8 then
      Break;
    Inc(Ver);
    if Ver > 40 then
      raise EQRCodeError.Create('Teksten er for lang til en QR-kode.');
  end;
  for E := Low(TQREcc) to High(TQREcc) do
    if (E > Ecc) and (UsedBits <= QRNumDataCodewords(Ver, E) * 8) then
      Ecc := E;
  CapBits := QRNumDataCodewords(Ver, Ecc) * 8;
  Buf.Bits := nil;
  Buf.Count := 0;
  case Mode of
    qmNumeric: AppendBits(Buf, 1, 4);
    qmAlphanumeric: AppendBits(Buf, 2, 4);
  else
    AppendBits(Buf, 4, 4);
  end;
  AppendBits(Buf, Length(AText), QRCharCountBits(Mode, Ver));
  AppendData(Buf, Mode, AText);
  I := CapBits - Buf.Count;
  if I > 4 then
    I := 4;
  AppendBits(Buf, 0, I);
  AppendBits(Buf, 0, (8 - Buf.Count mod 8) mod 8);
  Pad := $EC;
  while Buf.Count < CapBits do
  begin
    AppendBits(Buf, Pad, 8);
    Pad := Pad xor ($EC xor $11);
  end;
  Data := nil;
  SetLength(Data, Buf.Count div 8);
  FillChar(Data[0], Length(Data), 0);
  for I := 0 to Buf.Count - 1 do
    if Buf.Bits[I] then
      Data[I shr 3] := Data[I shr 3] or (1 shl (7 - (I and 7)));
  CW := AddEccAndInterleave(Data, Ver, Ecc);
  BestPen := MaxInt;
  BestMask := 0;
  BestDark := nil;
  for Mask := 0 to 7 do
  begin
    QRInitWork(W, Ver);
    QRDrawFunctionPatterns(W, Ecc, Mask);
    PlaceCodewords(W, CW);
    ApplyMask(W, Mask);
    Pen := Penalty(W);
    if Pen < BestPen then
    begin
      BestPen := Pen;
      BestMask := Mask;
      BestDark := Copy(W.Dark);
    end;
  end;
  Result.Version := Ver;
  Result.Size := Ver * 4 + 17;
  Result.Mask := BestMask;
  Result.Ecc := Ecc;
  Result.Modules := BestDark;
end;

end.

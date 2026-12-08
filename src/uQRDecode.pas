{ ==============================================================================
  uQRDecode.pas — QR-kodedekoder til billeder (PNG/JPG/BMP og kamera-stillbilleder)
  SRS-POS-LZR-2026-V1.3 · [SEC-QRB-001] [FR-NET-001] [ST-13]

  Under-unit til uBarcodeDecoder ([ARK-MOD-001]). Ren Free Pascal-dekoder:
  1. Binarisering: global Otsu-tærskel og (som fallback) adaptiv lokal middelværdi
     via integralbillede, så ujævnt kameralys også kan aflæses.
  2. Finder-mønstre findes med 1:1:3:1:1-løbslængder vandret og bekræftes lodret
     og vandret igen (samme princip som ZXing). De tre bedste kandidater, der
     danner en ret, ligebenet trekant, vælges og orienteres (krydsprodukt).
  3. Modulgitteret samples via affin transformation fra finder-centrene;
     version estimeres ud fra afstand/modulstørrelse (±1 prøves).
  4. Formatinformation (BCH, maks. 3 bitfejl), afmaskning, zigzag-aflæsning,
     de-interleaving og Reed-Solomon-fejlrettelse pr. blok (uReedSolomon:
     Berlekamp-Massey, Chien, Forney). Til sidst parses segmenterne.
  Alle funktioner er tilstandsløse og trådsikre (bruges også fra HTTP-tråde).
  ============================================================================== }
unit uQRDecode;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Math, uQRCore, uReedSolomon;

type
  { Gråtonebillede (luminans 0–255, række-major). }
  TGrayImage = record
    Width, Height: Integer;
    Pix: TBytes;
  end;

  TBitImage = record
    Width, Height: Integer;
    Dark: TBoolArray;
  end;

function BinarizeOtsu(const AImg: TGrayImage): TBitImage;
function BinarizeAdaptive(const AImg: TGrayImage): TBitImage;
function QRDecodeModules(const AModules: TBoolArray; ASize: Integer; out AText: String;
  out ACorrected: Integer): Boolean;
function QRDecodeBitImage(const ABits: TBitImage; out AText: String): Boolean;
function QRDecodeGray(const AImg: TGrayImage; out AText: String): Boolean;

implementation

type
  TFinder = record
    X, Y, Module: Double;
    Count: Integer;
  end;
  TFinderArray = array of TFinder;
  TCounts = array[0..4] of Integer;

{ ------------------------------------------------------------------------------
  Binarisering
  ------------------------------------------------------------------------------ }

function OtsuThreshold(const AImg: TGrayImage): Integer;
var
  Hist: array[0..255] of Int64;
  I, Total: Integer;
  SumAll, SumB, WB, WF, MB, MF, Between, Best: Double;
begin
  FillChar(Hist, SizeOf(Hist), 0);
  for I := 0 to High(AImg.Pix) do
    Inc(Hist[AImg.Pix[I]]);
  Total := Length(AImg.Pix);
  SumAll := 0;
  for I := 0 to 255 do
    SumAll := SumAll + I * Hist[I];
  SumB := 0; WB := 0; Best := -1; Result := 128;
  for I := 0 to 255 do
  begin
    WB := WB + Hist[I];
    if WB = 0 then Continue;
    WF := Total - WB;
    if WF = 0 then Break;
    SumB := SumB + I * Hist[I];
    MB := SumB / WB;
    MF := (SumAll - SumB) / WF;
    Between := WB * WF * Sqr(MB - MF);
    if Between > Best then
    begin
      Best := Between;
      Result := I;
    end;
  end;
end;

function BinarizeOtsu(const AImg: TGrayImage): TBitImage;
var
  I, T: Integer;
begin
  T := OtsuThreshold(AImg);
  Result.Width := AImg.Width;
  Result.Height := AImg.Height;
  Result.Dark := nil;
  SetLength(Result.Dark, Length(AImg.Pix));
  for I := 0 to High(AImg.Pix) do
    Result.Dark[I] := AImg.Pix[I] <= T;
end;

function BinarizeAdaptive(const AImg: TGrayImage): TBitImage;
var
  Integral: array of Int64;
  W, H, X, Y, R, X0, Y0, X1, Y1, Area: Integer;
  Mean: Int64;
begin
  W := AImg.Width;
  H := AImg.Height;
  Integral := nil;
  SetLength(Integral, (W + 1) * (H + 1));
  for Y := 1 to H do
    for X := 1 to W do
      Integral[Y * (W + 1) + X] := AImg.Pix[(Y - 1) * W + X - 1] + Integral[(Y - 1) * (W + 1) + X] +
        Integral[Y * (W + 1) + X - 1] - Integral[(Y - 1) * (W + 1) + X - 1];
  R := Max(7, Min(W, H) div 16);
  Result.Width := W;
  Result.Height := H;
  Result.Dark := nil;
  SetLength(Result.Dark, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      X0 := Max(0, X - R); Y0 := Max(0, Y - R);
      X1 := Min(W, X + R + 1); Y1 := Min(H, Y + R + 1);
      Area := (X1 - X0) * (Y1 - Y0);
      Mean := (Integral[Y1 * (W + 1) + X1] - Integral[Y0 * (W + 1) + X1] -
        Integral[Y1 * (W + 1) + X0] + Integral[Y0 * (W + 1) + X0]) div Area;
      Result.Dark[Y * W + X] := (AImg.Pix[Y * W + X] < Mean - 6) or (AImg.Pix[Y * W + X] < 40);
    end;
end;

{ ------------------------------------------------------------------------------
  Afkodning af et samplet modulgitter
  ------------------------------------------------------------------------------ }

function ReadFormat(const AMod: TBoolArray; ASize: Integer; out AEcc: TQREcc; out AMask: Integer): Boolean;
var
  F1, F2, I, Dist, Best, V, X: Integer;
  E: TQREcc;
  function Bit(AX, AY: Integer): Integer;
  begin
    if AMod[AY * ASize + AX] then Result := 1 else Result := 0;
  end;
  function Hamming(A: Integer): Integer;
  begin
    Result := 0;
    while A <> 0 do
    begin
      Inc(Result, A and 1);
      A := A shr 1;
    end;
  end;
begin
  F1 := 0; F2 := 0;
  for I := 0 to 5 do
    F1 := F1 or (Bit(8, I) shl I);
  F1 := F1 or (Bit(8, 7) shl 6) or (Bit(8, 8) shl 7) or (Bit(7, 8) shl 8);
  for I := 9 to 14 do
    F1 := F1 or (Bit(14 - I, 8) shl I);
  for I := 0 to 7 do
    F2 := F2 or (Bit(ASize - 1 - I, 8) shl I);
  for I := 8 to 14 do
    F2 := F2 or (Bit(8, ASize - 15 + I) shl I);
  Best := 99;
  AEcc := qeM;
  AMask := 0;
  for E := Low(TQREcc) to High(TQREcc) do
    for X := 0 to 7 do
    begin
      V := QRFormatBits(E, X);
      Dist := Min(Hamming(V xor F1), Hamming(V xor F2));
      if Dist < Best then
      begin
        Best := Dist;
        AEcc := E;
        AMask := X;
      end;
    end;
  Result := Best <= 3;
end;

function QRDecodeModules(const AModules: TBoolArray; ASize: Integer; out AText: String;
  out ACorrected: Integer): Boolean;
var
  Ver, Mask, RawCW, NumBlk, EccLen, NumShort, ShortLen, DatLen, I, J, K, Fixed: Integer;
  Ecc: TQREcc;
  W: TQRWork;
  CW, Data, Block: TBytes;
  Blocks: array of TBytes;
  Order: TIntArray;
begin
  Result := False;
  AText := '';
  ACorrected := 0;
  if (ASize < 21) or ((ASize - 17) mod 4 <> 0) then
    Exit;
  Ver := (ASize - 17) div 4;
  if (Ver > 40) or not ReadFormat(AModules, ASize, Ecc, Mask) then
    Exit;
  QRInitWork(W, Ver);
  QRDrawFunctionPatterns(W, Ecc, Mask);
  RawCW := QRNumRawDataModules(Ver) div 8;
  CW := nil;
  SetLength(CW, RawCW);
  FillChar(CW[0], RawCW, 0);
  { Zigzag-aflæsning (samme rækkefølge som generatoren) med afmaskning }
  Order := QRDataModuleOrder(W);
  for I := 0 to Min(High(Order), RawCW * 8 - 1) do
    if AModules[Order[I]] xor QRMaskBit(Mask, Order[I] mod ASize, Order[I] div ASize) then
      CW[I shr 3] := CW[I shr 3] or (1 shl (7 - (I and 7)));
  { De-interleaving (omvendt af generatorens fletning) }
  NumBlk := QRNumBlocks(Ecc, Ver);
  EccLen := QREccPerBlock(Ecc, Ver);
  NumShort := NumBlk - RawCW mod NumBlk;
  ShortLen := RawCW div NumBlk;
  Blocks := nil;
  SetLength(Blocks, NumBlk);
  for J := 0 to NumBlk - 1 do
    SetLength(Blocks[J], ShortLen + 1);
  K := 0;
  for I := 0 to ShortLen do
    for J := 0 to NumBlk - 1 do
      if (I <> ShortLen - EccLen) or (J >= NumShort) then
      begin
        Blocks[J][I] := CW[K];
        Inc(K);
      end;
  Data := nil;
  for J := 0 to NumBlk - 1 do
  begin
    DatLen := ShortLen - EccLen;
    if J < NumShort then
      Block := Concat(Copy(Blocks[J], 0, DatLen), Copy(Blocks[J], DatLen + 1, EccLen))
    else
    begin
      Inc(DatLen);
      Block := Copy(Blocks[J], 0, ShortLen + 1);
    end;
    if not RSCorrect(Block, EccLen, Fixed) then
      Exit;
    Inc(ACorrected, Fixed);
    Data := Concat(Data, Copy(Block, 0, DatLen));
  end;
  Result := QRParseSegments(Data, Ver, AText);
end;

{ ------------------------------------------------------------------------------
  Finder-mønstre og sampling
  ------------------------------------------------------------------------------ }

function RatioOK(const C: TCounts): Boolean;
var
  Total, I: Integer;
  M, V: Double;
begin
  Total := 0;
  for I := 0 to 4 do
  begin
    if C[I] = 0 then
      Exit(False);
    Inc(Total, C[I]);
  end;
  if Total < 7 then
    Exit(False);
  M := Total / 7;
  V := M / 2;
  Result := (Abs(M - C[0]) < V) and (Abs(M - C[1]) < V) and (Abs(3 * M - C[2]) < 3 * V) and
    (Abs(M - C[3]) < V) and (Abs(M - C[4]) < V);
end;

function CenterFromEnd(const C: TCounts; AEnd: Integer): Double;
begin
  Result := AEnd - C[4] - C[3] - C[2] / 2;
end;

{ Bekræfter et finder-mønster langs en linje (lodret: AVert=True) gennem (AX,AY).
  Returnerer centerkoordinaten langs linjen eller NaN. }
function CrossCheck(const B: TBitImage; AX, AY: Integer; AVert: Boolean; AMaxCount, ATotal: Integer): Double;
var
  C: TCounts;
  I, Lim, Total, K: Integer;
  function D(APos: Integer): Boolean;
  begin
    if AVert then Result := B.Dark[APos * B.Width + AX] else Result := B.Dark[AY * B.Width + APos];
  end;
begin
  Result := NaN;
  FillChar(C, SizeOf(C), 0);
  if AVert then begin I := AY; Lim := B.Height; end else begin I := AX; Lim := B.Width; end;
  K := I;
  while (I >= 0) and D(I) do begin Inc(C[2]); Dec(I); end;
  if I < 0 then Exit;
  while (I >= 0) and not D(I) and (C[1] <= AMaxCount) do begin Inc(C[1]); Dec(I); end;
  if (I < 0) or (C[1] > AMaxCount) then Exit;
  while (I >= 0) and D(I) and (C[0] <= AMaxCount) do begin Inc(C[0]); Dec(I); end;
  if C[0] > AMaxCount then Exit;
  I := K + 1;
  while (I < Lim) and D(I) do begin Inc(C[2]); Inc(I); end;
  if I = Lim then Exit;
  while (I < Lim) and not D(I) and (C[3] < AMaxCount) do begin Inc(C[3]); Inc(I); end;
  if (I = Lim) or (C[3] >= AMaxCount) then Exit;
  while (I < Lim) and D(I) and (C[4] < AMaxCount) do begin Inc(C[4]); Inc(I); end;
  if C[4] >= AMaxCount then Exit;
  Total := C[0] + C[1] + C[2] + C[3] + C[4];
  if 5 * Abs(Total - ATotal) >= 2 * ATotal then Exit;
  if RatioOK(C) then
    Result := CenterFromEnd(C, I);
end;

procedure AddCandidate(var F: TFinderArray; const B: TBitImage; const C: TCounts; ARow, AEnd: Integer);
var
  Total, I: Integer;
  CX, CY, Module: Double;
begin
  Total := C[0] + C[1] + C[2] + C[3] + C[4];
  CX := CenterFromEnd(C, AEnd);
  CY := CrossCheck(B, Trunc(CX), ARow, True, C[2], Total);
  if IsNaN(CY) then Exit;
  CX := CrossCheck(B, Trunc(CX), Trunc(CY), False, C[2], Total);
  if IsNaN(CX) then Exit;
  Module := Total / 7;
  for I := 0 to High(F) do
    if (Abs(CY - F[I].Y) <= Module) and (Abs(CX - F[I].X) <= Module) and
       ((Abs(Module - F[I].Module) <= 1) or (Abs(Module - F[I].Module) <= F[I].Module)) then
    begin
      F[I].X := (F[I].X * F[I].Count + CX) / (F[I].Count + 1);
      F[I].Y := (F[I].Y * F[I].Count + CY) / (F[I].Count + 1);
      F[I].Module := (F[I].Module * F[I].Count + Module) / (F[I].Count + 1);
      Inc(F[I].Count);
      Exit;
    end;
  SetLength(F, Length(F) + 1);
  F[High(F)].X := CX; F[High(F)].Y := CY; F[High(F)].Module := Module; F[High(F)].Count := 1;
end;

function FindFinders(const B: TBitImage): TFinderArray;
var
  X, Y, State, Skip: Integer;
  C: TCounts;
begin
  Result := nil;
  Skip := 1;
  if B.Height > 900 then Skip := 2;
  Y := 0;
  while Y < B.Height do
  begin
    FillChar(C, SizeOf(C), 0);
    State := 0;
    for X := 0 to B.Width - 1 do
      if B.Dark[Y * B.Width + X] then
      begin
        if (State and 1) = 1 then Inc(State);
        Inc(C[State]);
      end
      else if (State and 1) = 0 then
      begin
        if State = 4 then
        begin
          if RatioOK(C) then
            AddCandidate(Result, B, C, Y, X);
          C[0] := C[2]; C[1] := C[3]; C[2] := C[4]; C[3] := 1; C[4] := 0;
          State := 3;
        end
        else
        begin
          Inc(State);
          Inc(C[State]);
        end;
      end
      else
        Inc(C[State]);
    if (State = 4) and RatioOK(C) then
      AddCandidate(Result, B, C, Y, B.Width);
    Inc(Y, Skip);
  end;
end;

function Dist(const A, B: TFinder): Double;
begin
  Result := Sqrt(Sqr(A.X - B.X) + Sqr(A.Y - B.Y));
end;

{ Vælger og orienterer de tre finder-mønstre: [0]=øverst venstre, [1]=øverst højre,
  [2]=nederst venstre. }
function SelectTriple(F: TFinderArray; out TL, TR, BL: TFinder): Boolean;
var
  I, J, K, N: Integer;
  Tmp: TFinder;
  A, B, C, Score, Best, MinM, MaxM: Double;
  P: array[0..2] of TFinder;
begin
  Result := False;
  N := Length(F);
  for I := 0 to N - 2 do
    for J := I + 1 to N - 1 do
      if F[J].Count > F[I].Count then
      begin
        Tmp := F[I]; F[I] := F[J]; F[J] := Tmp;
      end;
  if N > 8 then N := 8;
  Best := 1e9;
  for I := 0 to N - 3 do
    for J := I + 1 to N - 2 do
      for K := J + 1 to N - 1 do
      begin
        MinM := Min(F[I].Module, Min(F[J].Module, F[K].Module));
        MaxM := Max(F[I].Module, Max(F[J].Module, F[K].Module));
        if MaxM > MinM * 1.6 then Continue;
        A := Dist(F[I], F[J]); B := Dist(F[I], F[K]); C := Dist(F[J], F[K]);
        { Placér hypotenusen i C og spidsen (øverst venstre) i P[0] }
        if (A >= B) and (A >= C) then begin P[0] := F[K]; P[1] := F[I]; P[2] := F[J]; Score := A; A := C; C := Score; end
        else if (B >= A) and (B >= C) then begin P[0] := F[J]; P[1] := F[I]; P[2] := F[K]; Score := B; B := C; C := Score; end
        else begin P[0] := F[I]; P[1] := F[J]; P[2] := F[K]; end;
        if (A < 7 * MinM) or (B < 7 * MinM) then Continue;
        Score := Abs(A - B) / Max(A, B) + Abs(Sqr(C) - Sqr(A) - Sqr(B)) / Sqr(C) + (MaxM - MinM) / MaxM;
        if Score < Best then
        begin
          Best := Score;
          TL := P[0];
          if (P[1].X - TL.X) * (P[2].Y - TL.Y) - (P[1].Y - TL.Y) * (P[2].X - TL.X) > 0 then
          begin TR := P[1]; BL := P[2]; end
          else
          begin TR := P[2]; BL := P[1]; end;
          Result := True;
        end;
      end;
  Result := Result and (Best < 0.6);
end;

function SampleGrid(const B: TBitImage; const TL, TR, BL: TFinder; ASize: Integer): TBoolArray;
var
  MX, MY, PX, PY: Integer;
  U, V: Double;
begin
  Result := nil;
  SetLength(Result, ASize * ASize);
  for MY := 0 to ASize - 1 do
    for MX := 0 to ASize - 1 do
    begin
      U := (MX + 0.5 - 3.5) / (ASize - 7);
      V := (MY + 0.5 - 3.5) / (ASize - 7);
      PX := Floor(TL.X + U * (TR.X - TL.X) + V * (BL.X - TL.X));
      PY := Floor(TL.Y + U * (TR.Y - TL.Y) + V * (BL.Y - TL.Y));
      if (PX >= 0) and (PY >= 0) and (PX < B.Width) and (PY < B.Height) then
        Result[MY * ASize + MX] := B.Dark[PY * B.Width + PX]
      else
        Result[MY * ASize + MX] := False;
    end;
end;

function QRDecodeBitImage(const ABits: TBitImage; out AText: String): Boolean;
var
  TL, TR, BL: TFinder;
  Module, D: Double;
  Est, Delta, Ver, Fixed: Integer;
const
  DELTAS: array[0..2] of Integer = (0, -1, 1);
begin
  Result := False;
  AText := '';
  if not SelectTriple(FindFinders(ABits), TL, TR, BL) then
    Exit;
  Module := (TL.Module + TR.Module + BL.Module) / 3;
  D := (Dist(TL, TR) + Dist(TL, BL)) / 2;
  Est := Round((D / Module + 7 - 17) / 4);
  for Delta in DELTAS do
  begin
    Ver := Est + Delta;
    if (Ver < 1) or (Ver > 40) then Continue;
    if QRDecodeModules(SampleGrid(ABits, TL, TR, BL, Ver * 4 + 17), Ver * 4 + 17, AText, Fixed) then
      Exit(True);
  end;
end;

function QRDecodeGray(const AImg: TGrayImage; out AText: String): Boolean;
begin
  AText := '';
  if (AImg.Width < 21) or (AImg.Height < 21) then
    Exit(False);
  Result := QRDecodeBitImage(BinarizeOtsu(AImg), AText);
  if not Result then
    Result := QRDecodeBitImage(BinarizeAdaptive(AImg), AText);
end;

end.

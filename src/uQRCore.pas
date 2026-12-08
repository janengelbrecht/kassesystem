{ ==============================================================================
  uQRCore.pas — Fælles QR-struktur: typer, versionstabeller og funktionsmønstre
  SRS-POS-LZR-2026-V1.3 · [SEC-QRB-001] [FR-PAY-001] [FR-NET-001] [ST-13]

  Under-unit ([ARK-MOD-001]) som både generatoren (uQRCode) og dekoderen
  (uQRDecode) bygger på, så de to altid er bit-for-bit enige om layoutet:
  - ISO/IEC 18004 tabeller: ECC-kodeord pr. blok og antal blokke (version 1–40,
    niveau L/M/Q/H), rå datamoduler, alignment-positioner og tællerbredder.
  - Format- (BCH 15,5 + XOR 0x5412) og versionsinformation (Golay 18,6).
  - De 8 masker og tegning af funktionsmønstre (finder, separator, timing,
    alignment, format, version, mørkt modul) i en TQRWork.
  - Zigzag-rækkefølgen for datamoduler (fra nederste højre hjørne, to kolonner
    ad gangen, springer timing-kolonnen over).
  ============================================================================== }
unit uQRCore;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  EQRCodeError = class(Exception);
  TQREcc = (qeL, qeM, qeQ, qeH);
  TQRMode = (qmNumeric, qmAlphanumeric, qmByte);
  TBoolArray = array of Boolean;
  TIntArray = array of Integer;

  { Færdigt QR-symbol. Modules[y * Size + x] = True betyder mørkt modul. }
  TQRMatrix = record
    Version, Size, Mask: Integer;
    Ecc: TQREcc;
    Modules: TBoolArray;
  end;

  { Arbejdsstruktur: moduler + markering af funktionsmoduler. }
  TQRWork = record
    Size, Version: Integer;
    Dark, Func: TBoolArray;
  end;

const
  QR_ALNUM_CHARSET = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:';
  QR_ECC_FORMAT_BITS: array[TQREcc] of Integer = (1, 0, 3, 2);

function QREccPerBlock(AEcc: TQREcc; AVersion: Integer): Integer;
function QRNumBlocks(AEcc: TQREcc; AVersion: Integer): Integer;
function QRNumRawDataModules(AVersion: Integer): Integer;
function QRNumDataCodewords(AVersion: Integer; AEcc: TQREcc): Integer;
function QRAlignmentPositions(AVersion: Integer): TBytes;
function QRCharCountBits(AMode: TQRMode; AVersion: Integer): Integer;
function QRFormatBits(AEcc: TQREcc; AMask: Integer): Integer;
function QRVersionBits(AVersion: Integer): Integer;
function QRMaskBit(AMask, X, Y: Integer): Boolean;
procedure QRInitWork(out W: TQRWork; AVersion: Integer);
procedure QRDrawFunctionPatterns(var W: TQRWork; AEcc: TQREcc; AMask: Integer);
{ Modulindeks (y * Size + x) for hver databit i placeringsrækkefølge. }
function QRDataModuleOrder(const W: TQRWork): TIntArray;
{ Afkoder bitstrømmen (efter fejlrettelse) til tekst. False ved ugyldig strøm. }
function QRParseSegments(const AData: TBytes; AVersion: Integer; out AText: String): Boolean;
function QRModule(const M: TQRMatrix; X, Y: Integer): Boolean;

implementation

const
  ECC_PER_BLOCK: array[TQREcc, 0..40] of ShortInt = (
    (-1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28,
     28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30),
    (-1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26,
     26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28),
    (-1, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30,
     28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30),
    (-1, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28,
     30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30));
  NUM_BLOCKS: array[TQREcc, 0..40] of ShortInt = (
    (-1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8,
     8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25),
    (-1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16,
     17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49),
    (-1, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20,
     23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68),
    (-1, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25,
     25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81));

function QREccPerBlock(AEcc: TQREcc; AVersion: Integer): Integer;
begin
  Result := ECC_PER_BLOCK[AEcc, AVersion];
end;

function QRNumBlocks(AEcc: TQREcc; AVersion: Integer): Integer;
begin
  Result := NUM_BLOCKS[AEcc, AVersion];
end;

function QRNumRawDataModules(AVersion: Integer): Integer;
var
  NumAlign: Integer;
begin
  Result := (16 * AVersion + 128) * AVersion + 64;
  if AVersion >= 2 then
  begin
    NumAlign := AVersion div 7 + 2;
    Dec(Result, (25 * NumAlign - 10) * NumAlign - 55);
    if AVersion >= 7 then
      Dec(Result, 36);
  end;
end;

function QRNumDataCodewords(AVersion: Integer; AEcc: TQREcc): Integer;
begin
  Result := QRNumRawDataModules(AVersion) div 8 -
    QREccPerBlock(AEcc, AVersion) * QRNumBlocks(AEcc, AVersion);
end;

function QRAlignmentPositions(AVersion: Integer): TBytes;
var
  NumAlign, Step, I, Pos: Integer;
begin
  Result := nil;
  if AVersion = 1 then
    Exit;
  NumAlign := AVersion div 7 + 2;
  Step := (AVersion * 8 + NumAlign * 3 + 5) div (NumAlign * 4 - 4) * 2;
  SetLength(Result, NumAlign);
  Result[0] := 6;
  Pos := AVersion * 4 + 17 - 7;
  for I := NumAlign - 1 downto 1 do
  begin
    Result[I] := Pos;
    Dec(Pos, Step);
  end;
end;

function QRCharCountBits(AMode: TQRMode; AVersion: Integer): Integer;
const
  BITS: array[TQRMode, 0..2] of Integer = ((10, 12, 14), (9, 11, 13), (8, 16, 16));
begin
  if AVersion <= 9 then
    Result := BITS[AMode, 0]
  else if AVersion <= 26 then
    Result := BITS[AMode, 1]
  else
    Result := BITS[AMode, 2];
end;

function QRFormatBits(AEcc: TQREcc; AMask: Integer): Integer;
var
  Data, Rem, I: Integer;
begin
  Data := (QR_ECC_FORMAT_BITS[AEcc] shl 3) or AMask;
  Rem := Data;
  for I := 1 to 10 do
    Rem := (Rem shl 1) xor ((Rem shr 9) * $537);
  Result := ((Data shl 10) or (Rem and $3FF)) xor $5412;
end;

function QRVersionBits(AVersion: Integer): Integer;
var
  Rem, I: Integer;
begin
  Rem := AVersion;
  for I := 1 to 12 do
    Rem := (Rem shl 1) xor ((Rem shr 11) * $1F25);
  Result := (AVersion shl 12) or (Rem and $FFF);
end;

function QRMaskBit(AMask, X, Y: Integer): Boolean;
begin
  case AMask of
    0: Result := (X + Y) mod 2 = 0;
    1: Result := Y mod 2 = 0;
    2: Result := X mod 3 = 0;
    3: Result := (X + Y) mod 3 = 0;
    4: Result := (X div 3 + Y div 2) mod 2 = 0;
    5: Result := (X * Y) mod 2 + (X * Y) mod 3 = 0;
    6: Result := ((X * Y) mod 2 + (X * Y) mod 3) mod 2 = 0;
  else
    Result := ((X + Y) mod 2 + (X * Y) mod 3) mod 2 = 0;
  end;
end;

procedure QRInitWork(out W: TQRWork; AVersion: Integer);
begin
  if (AVersion < 1) or (AVersion > 40) then
    raise EQRCodeError.CreateFmt('Ugyldig QR-version %d.', [AVersion]);
  W.Version := AVersion;
  W.Size := AVersion * 4 + 17;
  W.Dark := nil;
  W.Func := nil;
  SetLength(W.Dark, W.Size * W.Size);
  SetLength(W.Func, W.Size * W.Size);
  FillChar(W.Dark[0], Length(W.Dark), 0);
  FillChar(W.Func[0], Length(W.Func), 0);
end;

procedure SetFunc(var W: TQRWork; X, Y: Integer; ADark: Boolean);
begin
  W.Dark[Y * W.Size + X] := ADark;
  W.Func[Y * W.Size + X] := True;
end;

function Chebyshev(DX, DY: Integer): Integer;
begin
  Result := Abs(DX);
  if Abs(DY) > Result then
    Result := Abs(DY);
end;

{ Finder 7x7 + hvid separator (afstand 4 klippes ved symbolkanten). }
procedure DrawFinder(var W: TQRWork; CX, CY: Integer);
var
  DX, DY, D: Integer;
begin
  for DY := -4 to 4 do
    for DX := -4 to 4 do
      if (CX + DX >= 0) and (CX + DX < W.Size) and (CY + DY >= 0) and (CY + DY < W.Size) then
      begin
        D := Chebyshev(DX, DY);
        SetFunc(W, CX + DX, CY + DY, (D <> 2) and (D <> 4));
      end;
end;

procedure DrawAlignment(var W: TQRWork; CX, CY: Integer);
var
  DX, DY: Integer;
begin
  for DY := -2 to 2 do
    for DX := -2 to 2 do
      SetFunc(W, CX + DX, CY + DY, Chebyshev(DX, DY) <> 1);
end;

procedure DrawFormat(var W: TQRWork; AEcc: TQREcc; AMask: Integer);
var
  Bits, I: Integer;
  function Bit(N: Integer): Boolean;
  begin
    Result := ((Bits shr N) and 1) <> 0;
  end;
begin
  Bits := QRFormatBits(AEcc, AMask);
  { Første kopi omkring øverste venstre finder }
  for I := 0 to 5 do
    SetFunc(W, 8, I, Bit(I));
  SetFunc(W, 8, 7, Bit(6));
  SetFunc(W, 8, 8, Bit(7));
  SetFunc(W, 7, 8, Bit(8));
  for I := 9 to 14 do
    SetFunc(W, 14 - I, 8, Bit(I));
  { Anden kopi ved øverste højre og nederste venstre finder }
  for I := 0 to 7 do
    SetFunc(W, W.Size - 1 - I, 8, Bit(I));
  for I := 8 to 14 do
    SetFunc(W, 8, W.Size - 15 + I, Bit(I));
  SetFunc(W, 8, W.Size - 8, True);   { altid mørkt modul }
end;

procedure QRDrawFunctionPatterns(var W: TQRWork; AEcc: TQREcc; AMask: Integer);
var
  I, J, N, Bits, A, B: Integer;
  Align: TBytes;
begin
  for I := 0 to W.Size - 1 do
  begin
    SetFunc(W, 6, I, I mod 2 = 0);
    SetFunc(W, I, 6, I mod 2 = 0);
  end;
  DrawFinder(W, 3, 3);
  DrawFinder(W, W.Size - 4, 3);
  DrawFinder(W, 3, W.Size - 4);
  Align := QRAlignmentPositions(W.Version);
  N := Length(Align);
  for I := 0 to N - 1 do
    for J := 0 to N - 1 do
      if not (((I = 0) and (J = 0)) or ((I = 0) and (J = N - 1)) or ((I = N - 1) and (J = 0))) then
        DrawAlignment(W, Align[I], Align[J]);
  DrawFormat(W, AEcc, AMask);
  if W.Version >= 7 then
  begin
    Bits := QRVersionBits(W.Version);
    for I := 0 to 17 do
    begin
      A := W.Size - 11 + I mod 3;
      B := I div 3;
      SetFunc(W, A, B, ((Bits shr I) and 1) <> 0);
      SetFunc(W, B, A, ((Bits shr I) and 1) <> 0);
    end;
  end;
end;

function QRDataModuleOrder(const W: TQRWork): TIntArray;
var
  N, Right, Vert, J, X, Y: Integer;
begin
  Result := nil;
  SetLength(Result, W.Size * W.Size);
  N := 0;
  Right := W.Size - 1;
  while Right >= 1 do
  begin
    if Right = 6 then
      Right := 5;
    for Vert := 0 to W.Size - 1 do
      for J := 0 to 1 do
      begin
        X := Right - J;
        if ((Right + 1) and 2) = 0 then
          Y := W.Size - 1 - Vert     { opad }
        else
          Y := Vert;                 { nedad }
        if not W.Func[Y * W.Size + X] then
        begin
          Result[N] := Y * W.Size + X;
          Inc(N);
        end;
      end;
    Dec(Right, 2);
  end;
  SetLength(Result, N);
end;

{ Parser datasegmenter (numerisk, alfanumerisk, byte, ECI springes over). }
function QRParseSegments(const AData: TBytes; AVersion: Integer; out AText: String): Boolean;
var
  BitPos, TotalBits, Mode, Count, V, I: Integer;
  function ReadBits(N: Integer): Integer;
  var
    J: Integer;
  begin
    if BitPos + N > TotalBits then
      raise EQRCodeError.Create('Datastrøm afkortet');
    Result := 0;
    for J := 1 to N do
    begin
      Result := (Result shl 1) or ((AData[BitPos shr 3] shr (7 - (BitPos and 7))) and 1);
      Inc(BitPos);
    end;
  end;
begin
  AText := '';
  BitPos := 0;
  TotalBits := Length(AData) * 8;
  try
    while BitPos + 4 <= TotalBits do
    begin
      Mode := ReadBits(4);
      case Mode of
        0: Break;
        1:
          begin
            Count := ReadBits(QRCharCountBits(qmNumeric, AVersion));
            while Count >= 3 do
            begin
              AText := AText + Format('%.3d', [ReadBits(10)]);
              Dec(Count, 3);
            end;
            if Count = 2 then
              AText := AText + Format('%.2d', [ReadBits(7)])
            else if Count = 1 then
              AText := AText + IntToStr(ReadBits(4));
          end;
        2:
          begin
            Count := ReadBits(QRCharCountBits(qmAlphanumeric, AVersion));
            while Count >= 2 do
            begin
              V := ReadBits(11);
              AText := AText + QR_ALNUM_CHARSET[V div 45 + 1] + QR_ALNUM_CHARSET[V mod 45 + 1];
              Dec(Count, 2);
            end;
            if Count = 1 then
              AText := AText + QR_ALNUM_CHARSET[ReadBits(6) + 1];
          end;
        4:
          begin
            Count := ReadBits(QRCharCountBits(qmByte, AVersion));
            for I := 1 to Count do
              AText := AText + Chr(ReadBits(8));
          end;
        7:
          begin
            V := ReadBits(8);
            if (V and $C0) = $80 then
              ReadBits(8)
            else if (V and $E0) = $C0 then
              ReadBits(16);
          end;
      else
        Exit(False);
      end;
    end;
    Result := True;
  except
    on EQRCodeError do
      Result := False;
  end;
end;

function QRModule(const M: TQRMatrix; X, Y: Integer): Boolean;
begin
  if (X < 0) or (Y < 0) or (X >= M.Size) or (Y >= M.Size) then
    Result := False
  else
    Result := M.Modules[Y * M.Size + X];
end;

end.

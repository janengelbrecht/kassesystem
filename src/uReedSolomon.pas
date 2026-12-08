{ ==============================================================================
  uReedSolomon.pas — GF(256)-aritmetik og Reed-Solomon kodning/fejlrettelse
  SRS-POS-LZR-2026-V1.3 · [SEC-QRB-001] [ST-13] · under-unit ([ARK-MOD-001])

  Bruges af QR-generatoren (uQRCode: ECC-kodeord pr. blok) og QR-dekoderen
  (uQRDecode: fejlrettelse af kamerabilleder med pletter, refleksioner o.l.).
  - Feltet GF(2^8) med primitivt polynomium x^8 + x^4 + x^3 + x^2 + 1 (0x11D).
  - Generatorpolynomium med rødderne a^0 .. a^(n-1) (ISO/IEC 18004).
  - Fejlrettelse: syndromer -> Berlekamp-Massey (fejl-lokator) -> Chien-søgning
    (fejlpositioner) -> Forney (fejlværdier) -> efterkontrol af syndromer.
  Kodeord gemmes med højeste grads koefficient først (som i QR-symbolet).
  Alle funktioner er tilstandsløse og trådsikre efter initialization.
  ============================================================================== }
unit uReedSolomon;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Math;

type
  EReedSolomonError = class(Exception);

function GFMul(A, B: Byte): Byte;
function GFExp(APower: Integer): Byte;
function GFLog(AValue: Byte): Integer;
function GFInv(AValue: Byte): Byte;
function RSComputeDivisor(ADegree: Integer): TBytes;
function RSComputeRemainder(const AData: TBytes; const ADivisor: TBytes): TBytes;
{ Retter op til AEccLen/2 fejlbehæftede bytes i ACodeword (data + ECC).
  Returnerer False, hvis kodeordet ikke kan rettes. }
function RSCorrect(var ACodeword: TBytes; AEccLen: Integer; out ACorrected: Integer): Boolean;

implementation

var
  GF_EXP: array[0..511] of Byte;
  GF_LOG: array[0..255] of Integer;

procedure InitGaloisTables;
var
  I, X: Integer;
begin
  X := 1;
  for I := 0 to 254 do
  begin
    GF_EXP[I] := X;
    GF_LOG[X] := I;
    X := X shl 1;
    if X >= 256 then
      X := X xor $11D;
  end;
  for I := 255 to 511 do
    GF_EXP[I] := GF_EXP[I - 255];
  GF_LOG[0] := -1;
end;

function GFMul(A, B: Byte): Byte;
begin
  if (A = 0) or (B = 0) then
    Exit(0);
  Result := GF_EXP[GF_LOG[A] + GF_LOG[B]];
end;

function GFExp(APower: Integer): Byte;
begin
  APower := APower mod 255;
  if APower < 0 then
    Inc(APower, 255);
  Result := GF_EXP[APower];
end;

function GFLog(AValue: Byte): Integer;
begin
  Result := GF_LOG[AValue];
end;

function GFInv(AValue: Byte): Byte;
begin
  if AValue = 0 then
    raise EReedSolomonError.Create('Division med nul i GF(256).');
  Result := GF_EXP[255 - GF_LOG[AValue]];
end;

{ Generatorpolynomium (koefficienter fra højeste grad, ledende 1 udeladt). }
function RSComputeDivisor(ADegree: Integer): TBytes;
var
  I, J: Integer;
  Root: Byte;
begin
  Result := nil;
  SetLength(Result, ADegree);
  FillChar(Result[0], ADegree, 0);
  Result[ADegree - 1] := 1;
  Root := 1;
  for I := 0 to ADegree - 1 do
  begin
    for J := 0 to ADegree - 1 do
    begin
      Result[J] := GFMul(Result[J], Root);
      if J + 1 < ADegree then
        Result[J] := Result[J] xor Result[J + 1];
    end;
    Root := GFMul(Root, 2);
  end;
end;

{ Polynomiedivision: resten er ECC-kodeordene, der tilføjes efter data. }
function RSComputeRemainder(const AData: TBytes; const ADivisor: TBytes): TBytes;
var
  I, J: Integer;
  Factor: Byte;
begin
  Result := nil;
  SetLength(Result, Length(ADivisor));
  if Length(Result) > 0 then
    FillChar(Result[0], Length(Result), 0);
  for I := 0 to High(AData) do
  begin
    Factor := AData[I] xor Result[0];
    for J := 0 to High(Result) - 1 do
      Result[J] := Result[J + 1];
    Result[High(Result)] := 0;
    for J := 0 to High(Result) do
      Result[J] := Result[J] xor GFMul(ADivisor[J], Factor);
  end;
end;

{ Syndrom S_i = r(a^i) via Horner (højeste grad først). }
function Syndrome(const ACodeword: TBytes; AIndex: Integer): Byte;
var
  K: Integer;
  X: Byte;
begin
  Result := 0;
  X := GFExp(AIndex);
  for K := 0 to High(ACodeword) do
    Result := GFMul(Result, X) xor ACodeword[K];
end;

function RSCorrect(var ACodeword: TBytes; AEccLen: Integer; out ACorrected: Integer): Boolean;
var
  N, I, K, R, L, M, P, Found: Integer;
  S, Lambda, B, T, Omega: TBytes;
  D, BB, Coef, XInv, Sum, Num, Den, Pw: Byte;
  ErrPos: array of Integer;
  AllZero: Boolean;
begin
  ACorrected := 0;
  N := Length(ACodeword);
  S := nil;
  SetLength(S, AEccLen);
  AllZero := True;
  for I := 0 to AEccLen - 1 do
  begin
    S[I] := Syndrome(ACodeword, I);
    if S[I] <> 0 then
      AllZero := False;
  end;
  if AllZero then
    Exit(True);
  { Berlekamp-Massey: fejl-lokatorpolynomium Lambda (stigende grad) }
  Lambda := nil;
  B := nil;
  SetLength(Lambda, AEccLen + 1);
  SetLength(B, AEccLen + 1);
  FillChar(Lambda[0], Length(Lambda), 0);
  FillChar(B[0], Length(B), 0);
  Lambda[0] := 1;
  B[0] := 1;
  L := 0;
  M := 1;
  BB := 1;
  for R := 0 to AEccLen - 1 do
  begin
    D := S[R];
    for I := 1 to L do
      D := D xor GFMul(Lambda[I], S[R - I]);
    if D = 0 then
      Inc(M)
    else
    begin
      Coef := GFMul(D, GFInv(BB));
      T := Copy(Lambda);
      for I := 0 to AEccLen - M do
        Lambda[I + M] := Lambda[I + M] xor GFMul(Coef, B[I]);
      if 2 * L <= R then
      begin
        L := R + 1 - L;
        B := T;
        BB := D;
        M := 1;
      end
      else
        Inc(M);
    end;
  end;
  if 2 * L > AEccLen then
    Exit(False);
  { Chien-søgning: position p (grad) er fejlbehæftet, hvis Lambda(a^-p) = 0 }
  ErrPos := nil;
  for P := 0 to N - 1 do
  begin
    XInv := GFExp(-P);
    Sum := 0;
    Pw := 1;
    for I := 0 to L do
    begin
      Sum := Sum xor GFMul(Lambda[I], Pw);
      Pw := GFMul(Pw, XInv);
    end;
    if Sum = 0 then
    begin
      SetLength(ErrPos, Length(ErrPos) + 1);
      ErrPos[High(ErrPos)] := P;
    end;
  end;
  Found := Length(ErrPos);
  if Found <> L then
    Exit(False);
  { Forney (første rod a^0): e = X * Omega(X^-1) / Lambda'(X^-1) }
  Omega := nil;
  SetLength(Omega, AEccLen);
  for K := 0 to AEccLen - 1 do
  begin
    Sum := 0;
    for I := 0 to Min(K, L) do
      Sum := Sum xor GFMul(S[K - I], Lambda[I]);
    Omega[K] := Sum;
  end;
  for I := 0 to Found - 1 do
  begin
    P := ErrPos[I];
    XInv := GFExp(-P);
    Num := 0;
    Pw := 1;
    for K := 0 to AEccLen - 1 do
    begin
      Num := Num xor GFMul(Omega[K], Pw);
      Pw := GFMul(Pw, XInv);
    end;
    { Formel afledt: kun ulige led; Lambda_k * x^(k-1) }
    Den := 0;
    K := 1;
    while K <= L do
    begin
      Pw := 1;
      for R := 1 to K - 1 do
        Pw := GFMul(Pw, XInv);
      Den := Den xor GFMul(Lambda[K], Pw);
      Inc(K, 2);
    end;
    if Den = 0 then
      Exit(False);
    ACodeword[N - 1 - P] := ACodeword[N - 1 - P] xor GFMul(GFExp(P), GFMul(Num, GFInv(Den)));
  end;
  ACorrected := Found;
  for I := 0 to AEccLen - 1 do
    if Syndrome(ACodeword, I) <> 0 then
      Exit(False);
  Result := True;
end;

initialization
  InitGaloisTables;

end.

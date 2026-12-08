{ ==============================================================================
  uHashUtils.pas — Ren Free Pascal SHA-256, HMAC, PBKDF2, CSPRNG og kanonisk JSON
  SRS-POS-LZR-2026-V1.3 · [LEG-CHN-001] (hash-kæde) · [SEC-AUT-001] (PBKDF2)

  FPC 3.2.2 indeholder kun sha1/md5 i standardpakkerne. Denne under-unit
  ([ARK-MOD-001]) leverer derfor en selvstændig, afhængighedsfri SHA-256
  (FIPS 180-4), så journalens hash-kæde og PBKDF2-HMAC-SHA256 virker, selv hvis
  OpenSSL 3 ikke kan indlæses. uCryptoOCES (Fase 2) bruger OpenSSL til selve
  OCES3-signeringen, men genbruger disse funktioner til hashing.
  ============================================================================== }
unit uHashUtils;

{$mode objfpc}{$H+}
{$Q-}{$R-}  { SHA-256 kræver modulo 2^32 aritmetik uden overløbskontrol }

interface

uses
  Classes, SysUtils, fpjson;

type
  TSHA256Digest = array[0..31] of Byte;

  TSHA256Context = record
    State: array[0..7] of LongWord;
    Buffer: array[0..63] of Byte;
    BufLen: Integer;
    TotalLen: QWord;
  end;

procedure SHA256Init(out ACtx: TSHA256Context);
procedure SHA256Update(var ACtx: TSHA256Context; AData: PByte; ALen: SizeInt);
procedure SHA256Final(var ACtx: TSHA256Context; out ADigest: TSHA256Digest);

function SHA256Bytes(const AData: TBytes): TBytes;
function SHA256Hex(const AText: String): String;
function SHA256FileHex(const AFileName: String): String;
function HMACSHA256(const AKey, AData: TBytes): TBytes;
function PBKDF2SHA256(const APassword, ASalt: TBytes; AIterations, AKeyLen: Integer): TBytes;

function StrToBytesRaw(const AText: String): TBytes;
function BytesToHex(const ABytes: TBytes): String;
function HexToBytes(const AHex: String): TBytes;
function SecureRandomBytes(ACount: Integer): TBytes;
function SecureRandomHex(AByteCount: Integer): String;

{ Hash/verifikation af hemmeligheder (adgangskoder, PIN). Format:
  'PBKDF2-SHA256$<iterationer>$<hex-nøgle>' med salt i separat kolonne. }
function HashSecret(const ASecret, ASaltHex: String; AIterations: Integer): String;
function VerifySecret(const ASecret, ASaltHex, AStoredHash: String): Boolean;
function ConstantTimeEquals(const A, B: String): Boolean;

{ Kanonisk JSON: sorterede nøgler (ordinal), ingen ekstra whitespace. }
function CanonicalJSON(AData: TJSONData): String;

implementation

{$IFDEF WINDOWS}
function RtlGenRandom(RandomBuffer: Pointer; RandomBufferLength: LongWord): ByteBool;
  stdcall; external 'advapi32.dll' name 'SystemFunction036';
{$ENDIF}

const
  K256: array[0..63] of LongWord = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2);

{ Komprimerer én 64-byte blok ind i hash-tilstanden (FIPS 180-4 §6.2.2). }
procedure SHA256Compress(var ACtx: TSHA256Context; ABlock: PByte);
var
  W: array[0..63] of LongWord;
  A, B, C, D, E, F, G, H, S0, S1, T1, T2: LongWord;
  I: Integer;
begin
  for I := 0 to 15 do
    W[I] := (LongWord(ABlock[I * 4]) shl 24) or (LongWord(ABlock[I * 4 + 1]) shl 16)
      or (LongWord(ABlock[I * 4 + 2]) shl 8) or LongWord(ABlock[I * 4 + 3]);
  for I := 16 to 63 do
  begin
    S0 := RorDWord(W[I - 15], 7) xor RorDWord(W[I - 15], 18) xor (W[I - 15] shr 3);
    S1 := RorDWord(W[I - 2], 17) xor RorDWord(W[I - 2], 19) xor (W[I - 2] shr 10);
    W[I] := W[I - 16] + S0 + W[I - 7] + S1;
  end;
  A := ACtx.State[0]; B := ACtx.State[1]; C := ACtx.State[2]; D := ACtx.State[3];
  E := ACtx.State[4]; F := ACtx.State[5]; G := ACtx.State[6]; H := ACtx.State[7];
  for I := 0 to 63 do
  begin
    S1 := RorDWord(E, 6) xor RorDWord(E, 11) xor RorDWord(E, 25);
    T1 := H + S1 + ((E and F) xor ((not E) and G)) + K256[I] + W[I];
    S0 := RorDWord(A, 2) xor RorDWord(A, 13) xor RorDWord(A, 22);
    T2 := S0 + ((A and B) xor (A and C) xor (B and C));
    H := G; G := F; F := E; E := D + T1;
    D := C; C := B; B := A; A := T1 + T2;
  end;
  Inc(ACtx.State[0], A); Inc(ACtx.State[1], B); Inc(ACtx.State[2], C); Inc(ACtx.State[3], D);
  Inc(ACtx.State[4], E); Inc(ACtx.State[5], F); Inc(ACtx.State[6], G); Inc(ACtx.State[7], H);
end;

procedure SHA256Init(out ACtx: TSHA256Context);
begin
  ACtx.State[0] := $6a09e667; ACtx.State[1] := $bb67ae85;
  ACtx.State[2] := $3c6ef372; ACtx.State[3] := $a54ff53a;
  ACtx.State[4] := $510e527f; ACtx.State[5] := $9b05688c;
  ACtx.State[6] := $1f83d9ab; ACtx.State[7] := $5be0cd19;
  FillChar(ACtx.Buffer, SizeOf(ACtx.Buffer), 0);
  ACtx.BufLen := 0;
  ACtx.TotalLen := 0;
end;

procedure SHA256Update(var ACtx: TSHA256Context; AData: PByte; ALen: SizeInt);
var
  Take: SizeInt;
begin
  Inc(ACtx.TotalLen, QWord(ALen));
  while ALen > 0 do
  begin
    Take := 64 - ACtx.BufLen;
    if Take > ALen then
      Take := ALen;
    Move(AData^, ACtx.Buffer[ACtx.BufLen], Take);
    Inc(ACtx.BufLen, Take);
    Inc(AData, Take);
    Dec(ALen, Take);
    if ACtx.BufLen = 64 then
    begin
      SHA256Compress(ACtx, @ACtx.Buffer[0]);
      ACtx.BufLen := 0;
    end;
  end;
end;

procedure SHA256Final(var ACtx: TSHA256Context; out ADigest: TSHA256Digest);
var
  BitLen: QWord;
  Pad: array[0..63] of Byte;
  PadLen, I: Integer;
  LenBytes: array[0..7] of Byte;
begin
  BitLen := ACtx.TotalLen * 8;
  FillChar(Pad, SizeOf(Pad), 0);
  Pad[0] := $80;
  if ACtx.BufLen < 56 then
    PadLen := 56 - ACtx.BufLen
  else
    PadLen := 120 - ACtx.BufLen;
  for I := 0 to 7 do
    LenBytes[I] := Byte(BitLen shr (56 - I * 8));
  SHA256Update(ACtx, @Pad[0], PadLen);
  SHA256Update(ACtx, @LenBytes[0], 8);
  for I := 0 to 7 do
  begin
    ADigest[I * 4] := Byte(ACtx.State[I] shr 24);
    ADigest[I * 4 + 1] := Byte(ACtx.State[I] shr 16);
    ADigest[I * 4 + 2] := Byte(ACtx.State[I] shr 8);
    ADigest[I * 4 + 3] := Byte(ACtx.State[I]);
  end;
end;

function SHA256Bytes(const AData: TBytes): TBytes;
var
  Ctx: TSHA256Context;
  Digest: TSHA256Digest;
begin
  SHA256Init(Ctx);
  if Length(AData) > 0 then
    SHA256Update(Ctx, @AData[0], Length(AData));
  SHA256Final(Ctx, Digest);
  Result := nil;
  SetLength(Result, 32);
  Move(Digest[0], Result[0], 32);
end;

function StrToBytesRaw(const AText: String): TBytes;
begin
  { Strengene er UTF-8 i hele applikationen; bytes kopieres uændret. }
  Result := nil;
  SetLength(Result, Length(AText));
  if Length(AText) > 0 then
    Move(AText[1], Result[0], Length(AText));
end;

function SHA256Hex(const AText: String): String;
begin
  Result := BytesToHex(SHA256Bytes(StrToBytesRaw(AText)));
end;

function SHA256FileHex(const AFileName: String): String;
var
  FS: TFileStream;
  Ctx: TSHA256Context;
  Digest: TSHA256Digest;
  Buf: array[0..65535] of Byte;
  ReadCount: Integer;
  D: TBytes;
begin
  SHA256Init(Ctx);
  FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    repeat
      ReadCount := FS.Read(Buf[0], SizeOf(Buf));
      if ReadCount > 0 then
        SHA256Update(Ctx, @Buf[0], ReadCount);
    until ReadCount <= 0;
  finally
    FS.Free;
  end;
  SHA256Final(Ctx, Digest);
  SetLength(D, 32);
  Move(Digest[0], D[0], 32);
  Result := BytesToHex(D);
end;

function HMACSHA256(const AKey, AData: TBytes): TBytes;
var
  K, IPad, OPad, Inner: TBytes;
  I: Integer;
begin
  { RFC 2104: nøgler længere end blokstørrelsen hashes først. }
  if Length(AKey) > 64 then
    K := SHA256Bytes(AKey)
  else
    K := Copy(AKey, 0, Length(AKey));
  SetLength(K, 64);  { nul-udfyldning }
  SetLength(IPad, 64 + Length(AData));
  SetLength(OPad, 64 + 32);
  for I := 0 to 63 do
  begin
    IPad[I] := K[I] xor $36;
    OPad[I] := K[I] xor $5C;
  end;
  if Length(AData) > 0 then
    Move(AData[0], IPad[64], Length(AData));
  Inner := SHA256Bytes(IPad);
  Move(Inner[0], OPad[64], 32);
  Result := SHA256Bytes(OPad);
end;

function PBKDF2SHA256(const APassword, ASalt: TBytes; AIterations, AKeyLen: Integer): TBytes;
var
  BlockIndex, Iter, I, Offset, Take: Integer;
  SaltBlock, U, T: TBytes;
begin
  { RFC 8018 §5.2 — PBKDF2 med HMAC-SHA256 som pseudotilfældig funktion. }
  Result := nil;
  SetLength(Result, AKeyLen);
  Offset := 0;
  BlockIndex := 1;
  while Offset < AKeyLen do
  begin
    SetLength(SaltBlock, Length(ASalt) + 4);
    if Length(ASalt) > 0 then
      Move(ASalt[0], SaltBlock[0], Length(ASalt));
    SaltBlock[Length(ASalt)] := Byte(BlockIndex shr 24);
    SaltBlock[Length(ASalt) + 1] := Byte(BlockIndex shr 16);
    SaltBlock[Length(ASalt) + 2] := Byte(BlockIndex shr 8);
    SaltBlock[Length(ASalt) + 3] := Byte(BlockIndex);
    U := HMACSHA256(APassword, SaltBlock);
    T := Copy(U, 0, 32);
    for Iter := 2 to AIterations do
    begin
      U := HMACSHA256(APassword, U);
      for I := 0 to 31 do
        T[I] := T[I] xor U[I];
    end;
    Take := AKeyLen - Offset;
    if Take > 32 then
      Take := 32;
    Move(T[0], Result[Offset], Take);
    Inc(Offset, Take);
    Inc(BlockIndex);
  end;
end;

function BytesToHex(const ABytes: TBytes): String;
const
  HexChars: array[0..15] of Char = '0123456789abcdef';
var
  I: Integer;
begin
  SetLength(Result, Length(ABytes) * 2);
  for I := 0 to High(ABytes) do
  begin
    Result[I * 2 + 1] := HexChars[ABytes[I] shr 4];
    Result[I * 2 + 2] := HexChars[ABytes[I] and $0F];
  end;
end;

function HexToBytes(const AHex: String): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(AHex) div 2);
  for I := 0 to High(Result) do
    Result[I] := StrToInt('$' + Copy(AHex, I * 2 + 1, 2));
end;

function SecureRandomBytes(ACount: Integer): TBytes;
{$IFDEF UNIX}
var
  FS: TFileStream;
{$ENDIF}
begin
  { Kryptografisk sikker tilfældighed fra operativsystemet. }
  Result := nil;
  SetLength(Result, ACount);
  if ACount <= 0 then
    Exit;
  {$IFDEF WINDOWS}
  if not RtlGenRandom(@Result[0], ACount) then
    raise Exception.Create('Operativsystemets tilfældighedsgenerator fejlede (RtlGenRandom).');
  {$ELSE}
  FS := TFileStream.Create('/dev/urandom', fmOpenRead or fmShareDenyNone);
  try
    if FS.Read(Result[0], ACount) <> ACount then
      raise Exception.Create('Kunne ikke læse nok bytes fra /dev/urandom.');
  finally
    FS.Free;
  end;
  {$ENDIF}
end;

function SecureRandomHex(AByteCount: Integer): String;
begin
  Result := BytesToHex(SecureRandomBytes(AByteCount));
end;

function HashSecret(const ASecret, ASaltHex: String; AIterations: Integer): String;
begin
  Result := Format('PBKDF2-SHA256$%d$%s', [AIterations,
    BytesToHex(PBKDF2SHA256(StrToBytesRaw(ASecret), HexToBytes(ASaltHex), AIterations, 32))]);
end;

function ConstantTimeEquals(const A, B: String): Boolean;
var
  I: Integer;
  Diff: Byte;
begin
  { Sammenligning uden tidlig afbrydelse modvirker timing-angreb. }
  if Length(A) <> Length(B) then
    Exit(False);
  Diff := 0;
  for I := 1 to Length(A) do
    Diff := Diff or (Ord(A[I]) xor Ord(B[I]));
  Result := Diff = 0;
end;

function VerifySecret(const ASecret, ASaltHex, AStoredHash: String): Boolean;
var
  Parts: TStringArray;
  Iterations: Integer;
begin
  Result := False;
  Parts := AStoredHash.Split(['$']);
  if (Length(Parts) <> 3) or (Parts[0] <> 'PBKDF2-SHA256') then
    Exit;
  if not TryStrToInt(Parts[1], Iterations) or (Iterations < 1) then
    Exit;
  Result := ConstantTimeEquals(HashSecret(ASecret, ASaltHex, Iterations), AStoredHash);
end;

{ ------------------------------------------------------------------------------
  Kanonisk JSON — rekursiv serialisering med ordinalt sorterede nøgler.
  ------------------------------------------------------------------------------ }

function CompareOrdinal(List: TStringList; Index1, Index2: Integer): Integer;
begin
  Result := CompareStr(List[Index1], List[Index2]);
end;

function CanonicalJSON(AData: TJSONData): String;
var
  Names: TStringList;
  Obj: TJSONObject;
  I: Integer;
begin
  if AData = nil then
    Exit('null');
  case AData.JSONType of
    jtObject:
      begin
        Obj := TJSONObject(AData);
        Names := TStringList.Create;
        try
          for I := 0 to Obj.Count - 1 do
            Names.AddObject(Obj.Names[I], Obj.Items[I]);
          Names.CustomSort(@CompareOrdinal);
          Result := '{';
          for I := 0 to Names.Count - 1 do
          begin
            if I > 0 then
              Result := Result + ',';
            Result := Result + '"' + StringToJSONString(Names[I]) + '":'
              + CanonicalJSON(TJSONData(Names.Objects[I]));
          end;
          Result := Result + '}';
        finally
          Names.Free;
        end;
      end;
    jtArray:
      begin
        Result := '[';
        for I := 0 to AData.Count - 1 do
        begin
          if I > 0 then
            Result := Result + ',';
          Result := Result + CanonicalJSON(AData.Items[I]);
        end;
        Result := Result + ']';
      end;
    jtString:
      Result := '"' + StringToJSONString(AData.AsString) + '"';
  else
    { Tal, booleans og null: fpjson's kompakte repræsentation. }
    Result := Trim(AData.AsJSON);
  end;
end;

end.

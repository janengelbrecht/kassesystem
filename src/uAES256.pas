{ ==============================================================================
  uAES256.pas — Ren Free Pascal AES-256-CBC (FIPS-197) og krypteret backupbeholder
  SRS-POS-LZR-2026-V1.3 · [SEC-BKP-001] · under-unit til uCryptoOCES ([ARK-MOD-001])

  Backupkrypteringen skal virke på alle tre platforme — også hvis OpenSSL 3
  mangler på maskinen. Derfor leverer denne unit en selvstændig, afhængighedsfri
  AES-256 (14 runder, 240 bytes udvidet nøgle) i CBC-tilstand med PKCS#7-padding.

  Beholderformat (encrypt-then-MAC, alle heltal little-endian):
    'POSAES01' (8 B) | PBKDF2-iterationer (4 B) | salt (16 B) | IV (16 B)
    | ciphertekst (n*16 B) | HMAC-SHA256 over alt foregående (32 B)
  Nøglemateriale: PBKDF2-HMAC-SHA256(passphrase, salt, iterationer, 64 B)
    -> bytes 0..31 = AES-256-nøgle, bytes 32..63 = HMAC-nøgle.
  S-boksen beregnes ved opstart ud fra GF(2^8)-aritmetik i stedet for at blive
  indlejret som tabel, så koden er kompakt og let at verificere.
  ============================================================================== }
unit uAES256;

{$mode objfpc}{$H+}
{$Q-}{$R-}  { Byte-aritmetik modulo 256 uden overløbskontrol }

interface

uses
  Classes, SysUtils, uHashUtils;

type
  EAESError = class(Exception);

  TAESBlock = array[0..15] of Byte;

  { Udvidet AES-256-nøgle (15 rundenøgler á 16 bytes). }
  TAES256Context = record
    RoundKeys: array[0..239] of Byte;
  end;

const
  AES_CONTAINER_MAGIC = 'POSAES01';
  BACKUP_KDF_ITERATIONS = 50000;

{ ---------- Blokniveau ---------- }
procedure AES256Init(out ACtx: TAES256Context; const AKey: TBytes);
procedure AES256EncryptBlock(const ACtx: TAES256Context; var ABlock: TAESBlock);
procedure AES256DecryptBlock(const ACtx: TAES256Context; var ABlock: TAESBlock);

{ ---------- CBC med PKCS#7-padding ---------- }
function AES256CBCEncrypt(const AKey, AIV, APlain: TBytes): TBytes;
function AES256CBCDecrypt(const AKey, AIV, ACipher: TBytes): TBytes;

{ ---------- Passphrase-beholder (encrypt-then-MAC) ---------- }
function EncryptBytesWithPassphrase(const APlain: TBytes; const APassphrase: String;
  AIterations: Integer = BACKUP_KDF_ITERATIONS): TBytes;
function DecryptBytesWithPassphrase(const AData: TBytes; const APassphrase: String): TBytes;
procedure EncryptFileWithPassphrase(const AInFile, AOutFile, APassphrase: String);
procedure DecryptFileWithPassphrase(const AInFile, AOutFile, APassphrase: String);

{ Fil <-> bytes (bruges også af uCryptoOCES til PKCS#12-filer). }
function ReadFileBytes(const AFileName: String): TBytes;
procedure WriteFileBytes(const AFileName: String; const AData: TBytes);

implementation

var
  SBox, InvSBox: array[0..255] of Byte;

{ ------------------------------------------------------------------------------
  GF(2^8)-hjælpefunktioner og S-boks-generering
  ------------------------------------------------------------------------------ }

{ Multiplikation med x (= 2) modulo det irreducible polynomium x^8+x^4+x^3+x+1. }
function XTime(A: Byte): Byte; inline;
begin
  if (A and $80) <> 0 then
    Result := Byte((A shl 1) xor $1B)
  else
    Result := Byte(A shl 1);
end;

{ Generel multiplikation i GF(2^8) (bruges af InvMixColumns). }
function GMul(A, B: Byte): Byte;
begin
  Result := 0;
  while B <> 0 do
  begin
    if (B and 1) <> 0 then
      Result := Result xor A;
    A := XTime(A);
    B := B shr 1;
  end;
end;

function RotL8(X: Byte; AShift: Integer): Byte; inline;
begin
  Result := Byte((X shl AShift) or (X shr (8 - AShift)));
end;

{ Beregner S-boksen: multiplikativ invers efterfulgt af den affine transformation.
  p gennemløber alle elementer via multiplikation med 3; q er dets invers. }
procedure BuildSBoxes;
var
  P, Q, X: Byte;
  I: Integer;
begin
  P := 1;
  Q := 1;
  repeat
    P := P xor XTime(P);                         { p := p * 3 }
    Q := Q xor Byte(Q shl 1);                    { q := q / 3 }
    Q := Q xor Byte(Q shl 2);
    Q := Q xor Byte(Q shl 4);
    if (Q and $80) <> 0 then
      Q := Q xor $09;
    X := Q xor RotL8(Q, 1) xor RotL8(Q, 2) xor RotL8(Q, 3) xor RotL8(Q, 4);
    SBox[P] := X xor $63;
  until P = 1;
  SBox[0] := $63;
  for I := 0 to 255 do
    InvSBox[SBox[I]] := Byte(I);
end;

{ ------------------------------------------------------------------------------
  Nøgleudvidelse (Nk = 8, Nr = 14)
  ------------------------------------------------------------------------------ }

procedure AES256Init(out ACtx: TAES256Context; const AKey: TBytes);
var
  I, J: Integer;
  T: array[0..3] of Byte;
  Tmp, RCon: Byte;
begin
  if Length(AKey) <> 32 then
    raise EAESError.Create('AES-256 kræver en nøgle på præcis 32 bytes.');
  FillChar(ACtx, SizeOf(ACtx), 0);
  Move(AKey[0], ACtx.RoundKeys[0], 32);
  RCon := 1;
  I := 32;
  while I < 240 do
  begin
    for J := 0 to 3 do
      T[J] := ACtx.RoundKeys[I - 4 + J];
    if (I mod 32) = 0 then
    begin
      { RotWord + SubWord + Rcon }
      Tmp := T[0];
      T[0] := SBox[T[1]] xor RCon;
      T[1] := SBox[T[2]];
      T[2] := SBox[T[3]];
      T[3] := SBox[Tmp];
      RCon := XTime(RCon);
    end
    else if (I mod 32) = 16 then
      for J := 0 to 3 do
        T[J] := SBox[T[J]];
    for J := 0 to 3 do
    begin
      ACtx.RoundKeys[I] := ACtx.RoundKeys[I - 32] xor T[J];
      Inc(I);
    end;
  end;
end;

{ ------------------------------------------------------------------------------
  Rundefunktioner. Tilstanden er 16 bytes i kolonneorden: s[r + 4c].
  ------------------------------------------------------------------------------ }

procedure AddRoundKey(var S: TAESBlock; const ACtx: TAES256Context; ARound: Integer); inline;
var
  I: Integer;
begin
  for I := 0 to 15 do
    S[I] := S[I] xor ACtx.RoundKeys[ARound * 16 + I];
end;

procedure SubAndShift(var S: TAESBlock);
var
  T: TAESBlock;
  R, C: Integer;
begin
  for R := 0 to 3 do
    for C := 0 to 3 do
      T[R + 4 * C] := SBox[S[R + 4 * ((C + R) mod 4)]];
  S := T;
end;

procedure InvShiftAndSub(var S: TAESBlock);
var
  T: TAESBlock;
  R, C: Integer;
begin
  for R := 0 to 3 do
    for C := 0 to 3 do
      T[R + 4 * ((C + R) mod 4)] := InvSBox[S[R + 4 * C]];
  S := T;
end;

procedure MixColumns(var S: TAESBlock);
var
  C: Integer;
  A0, A1, A2, A3, All: Byte;
begin
  for C := 0 to 3 do
  begin
    A0 := S[4 * C]; A1 := S[4 * C + 1]; A2 := S[4 * C + 2]; A3 := S[4 * C + 3];
    All := A0 xor A1 xor A2 xor A3;
    S[4 * C] := A0 xor All xor XTime(A0 xor A1);
    S[4 * C + 1] := A1 xor All xor XTime(A1 xor A2);
    S[4 * C + 2] := A2 xor All xor XTime(A2 xor A3);
    S[4 * C + 3] := A3 xor All xor XTime(A3 xor A0);
  end;
end;

procedure InvMixColumns(var S: TAESBlock);
var
  C: Integer;
  A0, A1, A2, A3: Byte;
begin
  for C := 0 to 3 do
  begin
    A0 := S[4 * C]; A1 := S[4 * C + 1]; A2 := S[4 * C + 2]; A3 := S[4 * C + 3];
    S[4 * C] := GMul(A0, $0E) xor GMul(A1, $0B) xor GMul(A2, $0D) xor GMul(A3, $09);
    S[4 * C + 1] := GMul(A0, $09) xor GMul(A1, $0E) xor GMul(A2, $0B) xor GMul(A3, $0D);
    S[4 * C + 2] := GMul(A0, $0D) xor GMul(A1, $09) xor GMul(A2, $0E) xor GMul(A3, $0B);
    S[4 * C + 3] := GMul(A0, $0B) xor GMul(A1, $0D) xor GMul(A2, $09) xor GMul(A3, $0E);
  end;
end;

procedure AES256EncryptBlock(const ACtx: TAES256Context; var ABlock: TAESBlock);
var
  Round: Integer;
begin
  AddRoundKey(ABlock, ACtx, 0);
  for Round := 1 to 13 do
  begin
    SubAndShift(ABlock);
    MixColumns(ABlock);
    AddRoundKey(ABlock, ACtx, Round);
  end;
  SubAndShift(ABlock);
  AddRoundKey(ABlock, ACtx, 14);
end;

procedure AES256DecryptBlock(const ACtx: TAES256Context; var ABlock: TAESBlock);
var
  Round: Integer;
begin
  AddRoundKey(ABlock, ACtx, 14);
  for Round := 13 downto 1 do
  begin
    InvShiftAndSub(ABlock);
    AddRoundKey(ABlock, ACtx, Round);
    InvMixColumns(ABlock);
  end;
  InvShiftAndSub(ABlock);
  AddRoundKey(ABlock, ACtx, 0);
end;

{ ------------------------------------------------------------------------------
  CBC-tilstand med PKCS#7
  ------------------------------------------------------------------------------ }

function AES256CBCEncrypt(const AKey, AIV, APlain: TBytes): TBytes;
var
  Ctx: TAES256Context;
  Chain, Blk: TAESBlock;
  PadLen, Total, Off, I: Integer;
begin
  if Length(AIV) <> 16 then
    raise EAESError.Create('AES-CBC kræver en IV på 16 bytes.');
  AES256Init(Ctx, AKey);
  PadLen := 16 - (Length(APlain) mod 16);       { altid 1..16 bytes padding }
  Total := Length(APlain) + PadLen;
  Result := nil;
  SetLength(Result, Total);
  if Length(APlain) > 0 then
    Move(APlain[0], Result[0], Length(APlain));
  FillChar(Result[Length(APlain)], PadLen, Byte(PadLen));
  Move(AIV[0], Chain[0], 16);
  Off := 0;
  while Off < Total do
  begin
    for I := 0 to 15 do
      Blk[I] := Result[Off + I] xor Chain[I];
    AES256EncryptBlock(Ctx, Blk);
    Move(Blk[0], Result[Off], 16);
    Chain := Blk;
    Inc(Off, 16);
  end;
  FillChar(Ctx, SizeOf(Ctx), 0);
end;

function AES256CBCDecrypt(const AKey, AIV, ACipher: TBytes): TBytes;
var
  Ctx: TAES256Context;
  Chain, Blk, Saved: TAESBlock;
  Off, I, PadLen: Integer;
begin
  if (Length(ACipher) = 0) or ((Length(ACipher) mod 16) <> 0) then
    raise EAESError.Create('Ciphertekstens længde er ikke et multiplum af 16 bytes.');
  if Length(AIV) <> 16 then
    raise EAESError.Create('AES-CBC kræver en IV på 16 bytes.');
  AES256Init(Ctx, AKey);
  Result := nil;
  SetLength(Result, Length(ACipher));
  Move(AIV[0], Chain[0], 16);
  Off := 0;
  while Off < Length(ACipher) do
  begin
    Move(ACipher[Off], Blk[0], 16);
    Saved := Blk;
    AES256DecryptBlock(Ctx, Blk);
    for I := 0 to 15 do
      Result[Off + I] := Blk[I] xor Chain[I];
    Chain := Saved;
    Inc(Off, 16);
  end;
  FillChar(Ctx, SizeOf(Ctx), 0);
  PadLen := Result[High(Result)];
  if (PadLen < 1) or (PadLen > 16) then
    raise EAESError.Create('Ugyldig PKCS#7-padding (forkert nøgle eller beskadiget fil).');
  for I := Length(Result) - PadLen to High(Result) do
    if Result[I] <> PadLen then
      raise EAESError.Create('Ugyldig PKCS#7-padding (forkert nøgle eller beskadiget fil).');
  SetLength(Result, Length(Result) - PadLen);
end;

{ ------------------------------------------------------------------------------
  Passphrase-beholder
  ------------------------------------------------------------------------------ }

procedure DeriveKeys(const APassphrase: String; const ASalt: TBytes; AIterations: Integer;
  out AEncKey, AMacKey: TBytes);
var
  Material: TBytes;
begin
  Material := PBKDF2SHA256(StrToBytesRaw(APassphrase), ASalt, AIterations, 64);
  AEncKey := Copy(Material, 0, 32);
  AMacKey := Copy(Material, 32, 32);
  FillChar(Material[0], Length(Material), 0);
end;

function EncryptBytesWithPassphrase(const APlain: TBytes; const APassphrase: String;
  AIterations: Integer): TBytes;
var
  Salt, IV, EncKey, MacKey, Cipher, Mac: TBytes;
  HeaderLen: Integer;
  Iter: LongWord;
  Magic: String;
begin
  if APassphrase = '' then
    raise EAESError.Create('Backup-kryptering kræver en adgangsfrase.');
  Salt := SecureRandomBytes(16);
  IV := SecureRandomBytes(16);
  DeriveKeys(APassphrase, Salt, AIterations, EncKey, MacKey);
  Cipher := AES256CBCEncrypt(EncKey, IV, APlain);
  HeaderLen := 8 + 4 + 16 + 16;
  Result := nil;
  SetLength(Result, HeaderLen + Length(Cipher) + 32);
  Magic := AES_CONTAINER_MAGIC;
  Move(Magic[1], Result[0], 8);
  Iter := NtoLE(LongWord(AIterations));
  Move(Iter, Result[8], 4);
  Move(Salt[0], Result[12], 16);
  Move(IV[0], Result[28], 16);
  Move(Cipher[0], Result[HeaderLen], Length(Cipher));
  Mac := HMACSHA256(MacKey, Copy(Result, 0, HeaderLen + Length(Cipher)));
  Move(Mac[0], Result[HeaderLen + Length(Cipher)], 32);
  FillChar(EncKey[0], 32, 0);
  FillChar(MacKey[0], 32, 0);
end;

function DecryptBytesWithPassphrase(const AData: TBytes; const APassphrase: String): TBytes;
var
  Salt, IV, EncKey, MacKey, Mac, Expected: TBytes;
  Magic: String;
  Iter: LongWord;
  BodyLen: Integer;
begin
  if Length(AData) < 8 + 4 + 16 + 16 + 16 + 32 then
    raise EAESError.Create('Backupfilen er for kort til at være en gyldig beholder.');
  Magic := '';
  SetLength(Magic, 8);
  Move(AData[0], Magic[1], 8);
  if Magic <> AES_CONTAINER_MAGIC then
    raise EAESError.Create('Ukendt backupformat (mangler POSAES01-signatur).');
  Move(AData[8], Iter, 4);
  Iter := LEtoN(Iter);
  if (Iter < 1000) or (Iter > 10000000) then
    raise EAESError.Create('Ugyldigt antal PBKDF2-iterationer i backupfilen.');
  Salt := Copy(AData, 12, 16);
  IV := Copy(AData, 28, 16);
  BodyLen := Length(AData) - 32;
  DeriveKeys(APassphrase, Salt, Integer(Iter), EncKey, MacKey);
  Mac := Copy(AData, BodyLen, 32);
  Expected := HMACSHA256(MacKey, Copy(AData, 0, BodyLen));
  if not ConstantTimeEquals(BytesToHex(Mac), BytesToHex(Expected)) then
    raise EAESError.Create('Integritetskontrol fejlede: forkert adgangsfrase eller manipuleret backup.');
  Result := AES256CBCDecrypt(EncKey, IV, Copy(AData, 44, BodyLen - 44));
  FillChar(EncKey[0], 32, 0);
  FillChar(MacKey[0], 32, 0);
end;

function ReadFileBytes(const AFileName: String): TBytes;
var
  FS: TFileStream;
begin
  Result := nil;
  FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then
      FS.ReadBuffer(Result[0], FS.Size);
  finally
    FS.Free;
  end;
end;

procedure WriteFileBytes(const AFileName: String; const AData: TBytes);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(AFileName, fmCreate);
  try
    if Length(AData) > 0 then
      FS.WriteBuffer(AData[0], Length(AData));
  finally
    FS.Free;
  end;
end;

procedure EncryptFileWithPassphrase(const AInFile, AOutFile, APassphrase: String);
begin
  WriteFileBytes(AOutFile, EncryptBytesWithPassphrase(ReadFileBytes(AInFile), APassphrase));
end;

procedure DecryptFileWithPassphrase(const AInFile, AOutFile, APassphrase: String);
begin
  WriteFileBytes(AOutFile, DecryptBytesWithPassphrase(ReadFileBytes(AInFile), APassphrase));
end;

initialization
  BuildSBoxes;

end.

{ ==============================================================================
  uDitherImaging.pas — Skalering og Floyd-Steinberg 1-bit dithering til bonprintere
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-001] [ST-13] [ARK-MOD-001]

  Under-unit til uReceiptDesigner. Gråtonebilleder (TGrayImage fra
  uBarcodeImaging/uQRDecode) skaleres proportionalt til printerens fysiske
  dot-bredde (384 px ved 58 mm, 576 px ved 80 mm) og konverteres til sort/hvide
  prikker med klassisk Floyd-Steinberg fejldiffusion (7/16, 3/16, 5/16, 1/16),
  justerbar kontrast (-100..100) og tærskelværdi (0..255).
  BitsToPNGBase64 bruges til den digitale HTML-kvittering (pmNoneDigitalOnly).
  ============================================================================== }
unit uDitherImaging;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, FPImage, FPWritePNG, base64, uQRDecode, uBarcodeImaging;

function FloydSteinbergDither(const AGray: TGrayImage; AThreshold: Byte; AContrast: Integer): TBitImage;
function ScaleGrayToWidth(const AGray: TGrayImage; AWidth: Integer): TGrayImage;
function BitsToGray(const ABits: TBitImage): TGrayImage;
function GrayToBits(const AGray: TGrayImage): TBitImage;
function BitsToPNGBase64(const ABits: TBitImage): String;

implementation

function ScaleGrayToWidth(const AGray: TGrayImage; AWidth: Integer): TGrayImage;
var
  X, Y, SX, SY, X0, X1, Y0, Y1, N: Integer;
  Sum: Int64;
begin
  Result.Width := Max(1, AWidth);
  Result.Height := Max(1, Round(AGray.Height * AWidth / Max(1, AGray.Width)));
  Result.Pix := nil;
  SetLength(Result.Pix, Result.Width * Result.Height);
  { Områdemiddel: nedskalering midler, opskalering bliver nærmeste nabo. }
  for Y := 0 to Result.Height - 1 do
  begin
    Y0 := Y * AGray.Height div Result.Height;
    Y1 := Max(Y0, (Y + 1) * AGray.Height div Result.Height - 1);
    for X := 0 to Result.Width - 1 do
    begin
      X0 := X * AGray.Width div Result.Width;
      X1 := Max(X0, (X + 1) * AGray.Width div Result.Width - 1);
      Sum := 0;
      N := 0;
      for SY := Y0 to Min(Y1, AGray.Height - 1) do
        for SX := X0 to Min(X1, AGray.Width - 1) do
        begin
          Inc(Sum, AGray.Pix[SY * AGray.Width + SX]);
          Inc(N);
        end;
      Result.Pix[Y * Result.Width + X] := Sum div Max(1, N);
    end;
  end;
end;

function FloydSteinbergDither(const AGray: TGrayImage; AThreshold: Byte; AContrast: Integer): TBitImage;
var
  Buf: array of Integer;
  X, Y, I, Old, New, Err: Integer;
  procedure Spread(AX, AY, AWeight: Integer);
  begin
    if (AX >= 0) and (AX < AGray.Width) and (AY < AGray.Height) then
      Inc(Buf[AY * AGray.Width + AX], Err * AWeight div 16);
  end;
begin
  Result.Width := AGray.Width;
  Result.Height := AGray.Height;
  Result.Dark := nil;
  SetLength(Result.Dark, AGray.Width * AGray.Height);
  Buf := nil;
  SetLength(Buf, Length(AGray.Pix));
  AContrast := EnsureRange(AContrast, -100, 100);
  { Kontrast strækker gråtonerne omkring midtpunktet 128. }
  for I := 0 to High(AGray.Pix) do
    Buf[I] := EnsureRange(128 + (AGray.Pix[I] - 128) * (100 + AContrast) div 100, 0, 255);
  for Y := 0 to AGray.Height - 1 do
    for X := 0 to AGray.Width - 1 do
    begin
      I := Y * AGray.Width + X;
      Old := Buf[I];
      if Old < AThreshold then New := 0 else New := 255;
      Result.Dark[I] := New = 0;
      Err := Old - New;
      { Klassiske Floyd-Steinberg vægte 7/16, 3/16, 5/16, 1/16 }
      Spread(X + 1, Y, 7);
      Spread(X - 1, Y + 1, 3);
      Spread(X, Y + 1, 5);
      Spread(X + 1, Y + 1, 1);
    end;
end;

function BitsToGray(const ABits: TBitImage): TGrayImage;
var
  I: Integer;
begin
  Result.Width := ABits.Width;
  Result.Height := ABits.Height;
  Result.Pix := nil;
  SetLength(Result.Pix, Length(ABits.Dark));
  for I := 0 to High(ABits.Dark) do
    if ABits.Dark[I] then Result.Pix[I] := 0 else Result.Pix[I] := 255;
end;

function GrayToBits(const AGray: TGrayImage): TBitImage;
var
  I: Integer;
begin
  Result.Width := AGray.Width;
  Result.Height := AGray.Height;
  Result.Dark := nil;
  SetLength(Result.Dark, Length(AGray.Pix));
  for I := 0 to High(AGray.Pix) do
    Result.Dark[I] := AGray.Pix[I] < 128;
end;

function BitsToPNGBase64(const ABits: TBitImage): String;
var
  Img: TFPMemoryImage;
  Writer: TFPWriterPNG;
  MS: TStringStream;
begin
  Img := GrayToFPImage(BitsToGray(ABits));
  Writer := TFPWriterPNG.Create;
  MS := TStringStream.Create('');
  try
    Writer.Indexed := False;
    Img.SaveToStream(MS, Writer);
    Result := EncodeStringBase64(MS.DataString);
  finally
    MS.Free;
    Writer.Free;
    Img.Free;
  end;
end;

end.

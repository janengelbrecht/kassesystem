{ ==============================================================================
  uBarcodeImaging.pas — Billedindlæsning, gråtonekonvertering og OS-kamera-capture
  SRS-POS-LZR-2026-V1.3 · [SEC-QRB-001] [ARK-SYS-002] [ARK-SYS-003] [ST-13]

  Under-unit til uBarcodeDecoder ([ARK-MOD-001]).
  - PNG/JPG/BMP indlæses med FPC's FPImage-læsere (FPReadPNG/FPReadJPEG/
    FPReadBMP) og konverteres til luminans (ITU-R BT.601), nedskaleret med
    boksfilter til maks. 1600 px, så mobilfotos dekodes hurtigt.
  - DecodeGrayImage prøver QR (uQRDecode) og derefter Code-128 (uCode128).
  - Kamera via platformspecifik CLI-bro (ingen Pascal-pakker), indkapslet i
    IFDEF WINDOWS / IFDEF DARWIN / Linux:
      Windows : ffmpeg -f dshow  (første DirectShow-videoenhed findes automatisk)
      macOS   : imagesnap, ellers ffmpeg -f avfoundation
      Linux   : fswebcam, ellers ffmpeg -f v4l2 (/dev/video0)
    Værktøjer findes i .\tools\ ved programfilen eller i PATH (Homebrew-stier på
    macOS). Processen køres med tidsgrænse, og output drænes løbende.
  Alle funktioner er tilstandsløse og kan kaldes fra HTTP-tråde.
  ============================================================================== }
unit uBarcodeImaging;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, FPImage, FPReadPNG, FPReadJPEG, FPReadBMP, Process,
  uQRCore, uQRDecode, uCode128;

type
  TBarcodeFormat = (bfNone, bfQRCode, bfCode128);

const
  MAX_DECODE_DIMENSION = 1600;
  BARCODE_FORMAT_NAMES: array[TBarcodeFormat] of String = ('Ingen', 'QR-kode', 'Code-128');

function LoadGrayImageFromStream(AStream: TStream; AMaxDim: Integer = MAX_DECODE_DIMENSION): TGrayImage;
function LoadGrayImageFromFile(const AFileName: String; AMaxDim: Integer = MAX_DECODE_DIMENSION): TGrayImage;
function DecodeGrayImage(const AImg: TGrayImage; out ACode: String; out AFormat: TBarcodeFormat): Boolean;
function DecodeImageStream(AStream: TStream; out ACode: String; out AFormat: TBarcodeFormat): Boolean;
function QRRenderGray(const M: TQRMatrix; AModulePx: Integer; AQuiet: Integer = 4): TGrayImage;
function GrayToFPImage(const AImg: TGrayImage): TFPMemoryImage;

function FindExecutableTool(const AName: String): String;
function RunExternalTool(const AExe: String; const AArgs: array of String; ATimeoutMs: Integer;
  out AOutput: String): Boolean;
function CaptureCameraStill(const ADevice, AOutFile: String; out AError: String): Boolean;

implementation

function ImageToGray(AImg: TFPCustomImage; AMaxDim: Integer): TGrayImage;
var
  F, X, Y, SX, SY, N: Integer;
  Sum: Int64;
  C: TFPColor;
begin
  F := Max(1, Ceil(Max(AImg.Width, AImg.Height) / AMaxDim));
  Result.Width := AImg.Width div F;
  Result.Height := AImg.Height div F;
  Result.Pix := nil;
  SetLength(Result.Pix, Result.Width * Result.Height);
  for Y := 0 to Result.Height - 1 do
    for X := 0 to Result.Width - 1 do
    begin
      Sum := 0;
      N := 0;
      for SY := Y * F to Y * F + F - 1 do
        for SX := X * F to X * F + F - 1 do
        begin
          C := AImg.Colors[SX, SY];
          { Transparente pixels behandles som hvid baggrund }
          if C.Alpha < $8000 then
            Inc(Sum, 255)
          else
            Inc(Sum, ((C.Red shr 8) * 299 + (C.Green shr 8) * 587 + (C.Blue shr 8) * 114) div 1000);
          Inc(N);
        end;
      Result.Pix[Y * Result.Width + X] := Sum div N;
    end;
end;

function LoadGrayImageFromStream(AStream: TStream; AMaxDim: Integer): TGrayImage;
var
  Img: TFPMemoryImage;
begin
  Img := TFPMemoryImage.Create(0, 0);
  try
    Img.LoadFromStream(AStream);
    Result := ImageToGray(Img, AMaxDim);
  finally
    Img.Free;
  end;
end;

function LoadGrayImageFromFile(const AFileName: String; AMaxDim: Integer): TGrayImage;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyNone);
  try
    Result := LoadGrayImageFromStream(FS, AMaxDim);
  finally
    FS.Free;
  end;
end;

function DecodeGrayImage(const AImg: TGrayImage; out ACode: String; out AFormat: TBarcodeFormat): Boolean;
begin
  AFormat := bfNone;
  Result := QRDecodeGray(AImg, ACode);
  if Result then
    AFormat := bfQRCode
  else
  begin
    Result := Code128DecodeGray(AImg, ACode);
    if Result then
      AFormat := bfCode128;
  end;
end;

function DecodeImageStream(AStream: TStream; out ACode: String; out AFormat: TBarcodeFormat): Boolean;
begin
  ACode := '';
  AFormat := bfNone;
  try
    Result := DecodeGrayImage(LoadGrayImageFromStream(AStream), ACode, AFormat);
  except
    on E: Exception do
      Result := False;   { ukendt/ødelagt billedformat }
  end;
end;

function QRRenderGray(const M: TQRMatrix; AModulePx: Integer; AQuiet: Integer): TGrayImage;
var
  X, Y: Integer;
begin
  Result.Width := (M.Size + 2 * AQuiet) * AModulePx;
  Result.Height := Result.Width;
  Result.Pix := nil;
  SetLength(Result.Pix, Result.Width * Result.Height);
  for Y := 0 to Result.Height - 1 do
    for X := 0 to Result.Width - 1 do
      if QRModule(M, X div AModulePx - AQuiet, Y div AModulePx - AQuiet) then
        Result.Pix[Y * Result.Width + X] := 0
      else
        Result.Pix[Y * Result.Width + X] := 255;
end;

{ Gråtonebillede -> TFPMemoryImage (til PNG-eksport af badges, test og rapporter). }
function GrayToFPImage(const AImg: TGrayImage): TFPMemoryImage;
var
  X, Y: Integer;
  V: Word;
begin
  Result := TFPMemoryImage.Create(AImg.Width, AImg.Height);
  for Y := 0 to AImg.Height - 1 do
    for X := 0 to AImg.Width - 1 do
    begin
      V := AImg.Pix[Y * AImg.Width + X] * $101;
      Result.Colors[X, Y] := FPColor(V, V, V, $FFFF);
    end;
end;

{ ------------------------------------------------------------------------------
  Eksterne værktøjer og kamera
  ------------------------------------------------------------------------------ }

function FindExecutableTool(const AName: String): String;
var
  ExeName, Local: String;
begin
  ExeName := AName;
  {$IFDEF WINDOWS}
  ExeName := ExeName + '.exe';
  {$ENDIF}
  Local := IncludeTrailingPathDelimiter(ExtractFilePath(ExpandFileName(ParamStr(0)))) +
    'tools' + PathDelim + ExeName;
  if FileExists(Local) then
    Exit(Local);
  Result := ExeSearch(ExeName, GetEnvironmentVariable('PATH'));
  {$IFDEF DARWIN}
  if (Result = '') and FileExists('/opt/homebrew/bin/' + AName) then
    Result := '/opt/homebrew/bin/' + AName;
  if (Result = '') and FileExists('/usr/local/bin/' + AName) then
    Result := '/usr/local/bin/' + AName;
  {$ENDIF}
end;

function RunExternalTool(const AExe: String; const AArgs: array of String; ATimeoutMs: Integer;
  out AOutput: String): Boolean;
var
  P: TProcess;
  I: Integer;
  Start: QWord;
  Buf: array[0..4095] of Char;
  N: LongInt;
  Chunk: String;
begin
  AOutput := '';
  Result := False;
  P := TProcess.Create(nil);
  try
    P.Executable := AExe;
    for I := 0 to High(AArgs) do
      P.Parameters.Add(AArgs[I]);
    P.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    try
      P.Execute;
    except
      on E: Exception do
      begin
        AOutput := E.Message;
        Exit;
      end;
    end;
    Start := GetTickCount64;
    while P.Running or (P.Output.NumBytesAvailable > 0) do
    begin
      if P.Output.NumBytesAvailable > 0 then
      begin
        N := P.Output.Read(Buf[0], Min(SizeOf(Buf), P.Output.NumBytesAvailable));
        if N > 0 then
        begin
          SetString(Chunk, PChar(@Buf[0]), N);
          AOutput := AOutput + Chunk;
        end;
      end
      else
        Sleep(20);
      if GetTickCount64 - Start > QWord(ATimeoutMs) then
      begin
        P.Terminate(1);
        AOutput := AOutput + LineEnding + 'Tidsgrænse overskredet';
        Exit;
      end;
    end;
    Result := P.ExitStatus = 0;
  finally
    P.Free;
  end;
end;

{$IFDEF WINDOWS}
{ Første DirectShow-videoenhed fra "ffmpeg -list_devices true -f dshow -i dummy". }
function FirstDirectShowDevice(const AFFmpeg: String): String;
var
  Lines: TStringList;
  Output: String;
  I, P1, P2: Integer;
  InVideo: Boolean;
begin
  Result := '';
  RunExternalTool(AFFmpeg, ['-hide_banner', '-list_devices', 'true', '-f', 'dshow', '-i', 'dummy'],
    10000, Output);
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    InVideo := False;
    for I := 0 to Lines.Count - 1 do
    begin
      if Pos('DirectShow video devices', Lines[I]) > 0 then InVideo := True;
      if Pos('DirectShow audio devices', Lines[I]) > 0 then InVideo := False;
      P1 := Pos('"', Lines[I]);
      if (P1 > 0) and (Pos('Alternative name', Lines[I]) = 0) and
         (InVideo or (Pos('(video)', Lines[I]) > 0)) then
      begin
        P2 := Pos('"', Copy(Lines[I], P1 + 1, MaxInt));
        if P2 > 1 then
          Exit(Copy(Lines[I], P1 + 1, P2 - 1));
      end;
    end;
  finally
    Lines.Free;
  end;
end;
{$ENDIF}

function CaptureCameraStill(const ADevice, AOutFile: String; out AError: String): Boolean;
var
  Exe, Device, Output: String;
begin
  AError := '';
  Output := '';
  DeleteFile(AOutFile);
  {$IFDEF WINDOWS}
  Exe := FindExecutableTool('ffmpeg');
  Device := ADevice;
  if (Exe <> '') and (Device = '') then
    Device := FirstDirectShowDevice(Exe);
  if Exe = '' then
    Output := 'ffmpeg.exe blev ikke fundet (PATH eller .\tools\).'
  else if Device = '' then
    Output := 'Ingen DirectShow-kamera fundet.'
  else
    RunExternalTool(Exe, ['-hide_banner', '-loglevel', 'error', '-f', 'dshow', '-i',
      'video=' + Device, '-frames:v', '1', '-y', AOutFile], 20000, Output);
  {$ELSE}
  {$IFDEF DARWIN}
  Exe := FindExecutableTool('imagesnap');
  if Exe <> '' then
  begin
    if ADevice <> '' then
      RunExternalTool(Exe, ['-q', '-w', '1', '-d', ADevice, AOutFile], 20000, Output)
    else
      RunExternalTool(Exe, ['-q', '-w', '1', AOutFile], 20000, Output);
  end
  else
  begin
    Exe := FindExecutableTool('ffmpeg');
    Device := ADevice;
    if Device = '' then
      Device := '0';
    if Exe <> '' then
      RunExternalTool(Exe, ['-hide_banner', '-loglevel', 'error', '-f', 'avfoundation',
        '-framerate', '30', '-i', Device, '-frames:v', '1', '-y', AOutFile], 20000, Output)
    else
      Output := 'Hverken imagesnap eller ffmpeg blev fundet (brew install imagesnap).';
  end;
  {$ELSE}
  Device := ADevice;
  if Device = '' then
    Device := '/dev/video0';
  Exe := FindExecutableTool('fswebcam');
  if Exe <> '' then
    RunExternalTool(Exe, ['-q', '-d', Device, '--no-banner', '-r', '1280x720',
      '--jpeg', '90', AOutFile], 20000, Output)
  else
  begin
    Exe := FindExecutableTool('ffmpeg');
    if Exe <> '' then
      RunExternalTool(Exe, ['-hide_banner', '-loglevel', 'error', '-f', 'v4l2', '-i',
        Device, '-frames:v', '1', '-y', AOutFile], 20000, Output)
    else
      Output := 'Hverken fswebcam eller ffmpeg blev fundet (apt install fswebcam).';
  end;
  {$ENDIF}
  {$ENDIF}
  Result := FileExists(AOutFile);
  if not Result then
    AError := 'Kamera-capture fejlede: ' + Trim(Output);
end;

end.

{ ==============================================================================
  uPrinterPorts.pas — Krydsplatform rå bytekanaler til bonprinter og pengeskuffe
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-002] [FR-RPT-003] [ARK-MOD-001]

  Under-unit til uReceiptPrinter. Leverer rå ESC/POS-bytes uændret til:
    Windows     : WinSpool (OpenPrinter/StartDocPrinter datatype 'RAW'/WritePrinter)
                  eller virtuel COM-port (\.\COMx) via FPC Serial-unit.
    Linux/macOS : seriel enhed (/dev/ttyUSB*, /dev/ttyACM*, /dev/cu.*) eller
                  CUPS raw-kø (lp -d <printer> -o raw), så CUPS ikke konverterer.
    Alle OS     : 'file:<sti>' (diagnostik og selvtest).
  Fejl returneres som tekst (AError) og kaster ikke undtagelser.
  ============================================================================== }
unit uPrinterPorts;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF WINDOWS}
  Windows, WinSpool,
  {$ENDIF}
  Classes, SysUtils, Process, Serial, uTypes;

type
  TPrinterChannel = (pchNone, pchWinSpool, pchSerial, pchCUPS, pchFile);

function PrinterChannelOf(const ATarget: String): TPrinterChannel;
{ Sender AData til målet (printernavn, COMx, /dev/..., CUPS-kø eller file:<sti>). }
function SendToPrinterTarget(const ATarget: String; const AData: RawByteString; ABaudRate: Integer;
  out AError: String): Boolean;

implementation

function PrinterChannelOf(const ATarget: String): TPrinterChannel;
var
  T: String;
begin
  T := Trim(ATarget);
  if T = '' then
    Exit(pchNone);
  if SameText(Copy(T, 1, 5), 'file:') then
    Exit(pchFile);
  {$IFDEF WINDOWS}
  if SameText(Copy(T, 1, 3), 'COM') or (Copy(T, 1, 4) = '\\.\') then
    Result := pchSerial
  else
    Result := pchWinSpool;
  {$ELSE}
  if Copy(T, 1, 5) = '/dev/' then
    Result := pchSerial
  else
    Result := pchCUPS;
  {$ENDIF}
end;

function SendSerial(const ADevice: String; const AData: RawByteString; ABaudRate: Integer;
  out AError: String): Boolean;
var
  H: TSerialHandle;
  Dev: String;
begin
  Result := False;
  Dev := ADevice;
  {$IFDEF WINDOWS}
  if Copy(Dev, 1, 4) <> '\\.\' then
    Dev := '\\.\' + Dev;
  {$ENDIF}
  H := SerOpen(Dev);
  if (H = 0) or (H = TSerialHandle(-1)) then
  begin
    AError := 'Porten ' + Dev + ' kunne ikke åbnes.';
    Exit;
  end;
  try
    SerSetParams(H, ABaudRate, 8, NoneParity, 1, []);
    Result := SerWrite(H, AData[1], Length(AData)) = Length(AData);
    SerSync(H);
    if not Result then
      AError := 'Skrivning til ' + Dev + ' fejlede.';
  finally
    SerClose(H);
  end;
end;

function SendFile(const AFileName: String; const AData: RawByteString; out AError: String): Boolean;
var
  FS: TFileStream;
begin
  Result := False;
  try
    ForceDirectories(ExtractFilePath(ExpandFileName(AFileName)));
    if FileExists(AFileName) then
    begin
      FS := TFileStream.Create(AFileName, fmOpenReadWrite or fmShareDenyWrite);
      FS.Seek(0, soEnd);
    end
    else
      FS := TFileStream.Create(AFileName, fmCreate);
    try
      FS.WriteBuffer(AData[1], Length(AData));
      Result := True;
    finally
      FS.Free;
    end;
  except
    on E: Exception do
      AError := E.Message;
  end;
end;

function SendCUPS(const AQueue: String; const AData: RawByteString; out AError: String): Boolean;
var
  Tmp, Output: String;
begin
  { CUPS raw-kø: -o raw forhindrer konvertering af ESC/POS til PostScript. }
  Tmp := GetTempFileName(GetTempDir(False), 'escpos');
  Result := SendFile(Tmp, AData, AError);
  if not Result then
    Exit;
  try
    Result := RunCommand('lp', ['-d', AQueue, '-o', 'raw', Tmp], Output, [poStderrToOutPut]);
    if not Result then
      AError := 'lp fejlede: ' + Trim(Output);
  finally
    DeleteFile(Tmp);
  end;
end;

{$IFDEF WINDOWS}
function SendWinSpool(const APrinter: String; const AData: RawByteString; out AError: String): Boolean;
var
  H: THandle;
  DI: DOC_INFO_1;
  Written: DWORD;
begin
  Result := False;
  H := 0;
  if not OpenPrinter(PChar(APrinter), @H, nil) then
  begin
    AError := 'WinSpool: printeren "' + APrinter + '" findes ikke.';
    Exit;
  end;
  try
    DI.pDocName := PChar(APP_NAME + ' ESC/POS');
    DI.pOutputFile := nil;
    DI.pDatatype := 'RAW';
    if StartDocPrinter(H, 1, PBYTE(@DI)) = 0 then
    begin
      AError := 'WinSpool: StartDocPrinter fejlede.';
      Exit;
    end;
    try
      StartPagePrinter(H);
      Written := 0;
      Result := WritePrinter(H, @AData[1], Length(AData), @Written) and (Written = DWORD(Length(AData)));
      EndPagePrinter(H);
      if not Result then
        AError := 'WinSpool: WritePrinter fejlede.';
    finally
      EndDocPrinter(H);
    end;
  finally
    ClosePrinter(H);
  end;
end;
{$ENDIF}

function SendToPrinterTarget(const ATarget: String; const AData: RawByteString; ABaudRate: Integer;
  out AError: String): Boolean;
begin
  AError := '';
  if AData = '' then
    Exit(True);
  case PrinterChannelOf(ATarget) of
    pchFile: Result := SendFile(Copy(Trim(ATarget), 6, MaxInt), AData, AError);
    pchSerial: Result := SendSerial(Trim(ATarget), AData, ABaudRate, AError);
    pchCUPS: Result := SendCUPS(Trim(ATarget), AData, AError);
    {$IFDEF WINDOWS}
    pchWinSpool: Result := SendWinSpool(Trim(ATarget), AData, AError);
    {$ENDIF}
  else
    begin
      AError := 'Ingen bonprinter/port er konfigureret.';
      Result := False;
    end;
  end;
end;

end.

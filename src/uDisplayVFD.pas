{ ==============================================================================
  uDisplayVFD.pas — 2x20 VFD/LCD-kundedisplay: CP865, linjeformat, protokol og port
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-004] [ST-15]

  Under-unit til uCustomerDisplay ([ARK-MOD-001]) med de rene, hardware-
  uafhængige dele, så de kan testes headless:
  - UTF-8 -> CP865 (Nordisk): Æ=#$92 Ø=#$9D Å=#$8F æ=#$91 ø=#$9B å=#$86 é=#$82 ü=#$81.
  - Præcis 20 tegn pr. linje (venstrejusteret tekst + højrejusteret beløb).
  - Protokolrammer: ESC/POS Epson DM-D110 (ESC @, ESC t #2, CLR, US $ x y) og
    CD5220 (ESC Q A / ESC Q B).
  - TVFDPort: seriel port via standard FPC Serial-unit (\.\COMx, /dev/ttyUSB*,
    /dev/ttyACM*, /dev/cu.*), 8N1 og konfigurerbar baudrate. Fejl kastes aldrig;
    de returneres som tekst, så kassen aldrig blokeres.
  - Indlæsning/lagring af TCustomerDisplayConfig i app_settings (cd_*).
  ============================================================================== }
unit uDisplayVFD;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, LazUTF8, Serial, uTypes, uDatabase;

const
  VFD_WIDTH = 20;

{ UTF-8 -> CP865 (Nordisk). Ukendte tegn bliver '?'. }
function Utf8ToCP865(const AText: String): RawByteString;
{ Tilpasser tekst til præcis 20 tegn (afkort eller udfyld med mellemrum). }
function FitDisplayText(const AText: String): String;
{ Venstrejusteret tekst + højrejusteret beløb = præcis 20 tegn uden overløb. }
function FormatDisplayLine(const ALeft, ARight: String): String;
{ Komplet rå bytesekvens for to linjer i valgt protokol. }
function BuildVFDFrame(AProtocol: TCustomerDisplayProtocol; const ALine1, ALine2: String;
  AInit: Boolean): RawByteString;

function LoadCustomerDisplayConfig(ADB: TDatabaseManager): TCustomerDisplayConfig;
procedure SaveCustomerDisplayConfig(ADB: TDatabaseManager; const ACfg: TCustomerDisplayConfig);

type
  { Seriel forbindelse til displayet. Open/Write returnerer False + fejltekst. }
  TVFDPort = class
  private
    FHandle: TSerialHandle;
    FIsOpen: Boolean;
  public
    destructor Destroy; override;
    function Open(const APortName: String; ABaudRate: Integer; out AError: String): Boolean;
    function Write(const AData: RawByteString; out AError: String): Boolean;
    procedure Close;
    property IsOpen: Boolean read FIsOpen;
  end;

implementation

function CodePointToCP865(ACP: Cardinal): Char;
begin
  if ACP < $80 then
    Exit(Chr(ACP));
  case ACP of
    $C7: Result := #$80; $FC: Result := #$81; $E9: Result := #$82; $E2: Result := #$83;
    $E4: Result := #$84; $E0: Result := #$85; $E5: Result := #$86; $E7: Result := #$87;
    $EA: Result := #$88; $EB: Result := #$89; $E8: Result := #$8A; $EF: Result := #$8B;
    $EE: Result := #$8C; $EC: Result := #$8D; $C4: Result := #$8E; $C5: Result := #$8F;
    $C9: Result := #$90; $E6: Result := #$91; $C6: Result := #$92; $F4: Result := #$93;
    $F6: Result := #$94; $F2: Result := #$95; $FB: Result := #$96; $F9: Result := #$97;
    $FF: Result := #$98; $D6: Result := #$99; $DC: Result := #$9A; $F8: Result := #$9B;
    $A3: Result := #$9C; $D8: Result := #$9D; $E1: Result := #$A0; $ED: Result := #$A1;
    $F3: Result := #$A2; $FA: Result := #$A3; $F1: Result := #$A4; $D1: Result := #$A5;
    $A4: Result := #$AF; $A7: Result := #$15; $20AC: Result := 'E';
  else
    Result := '?';
  end;
end;

function Utf8ToCP865(const AText: String): RawByteString;
var
  P, PEnd: PChar;
  CharLen: Integer;
begin
  Result := '';
  if AText = '' then
    Exit;
  P := PChar(AText);
  PEnd := P + Length(AText);
  while P < PEnd do
  begin
    Result := Result + CodePointToCP865(UTF8CodepointToUnicode(P, CharLen));
    if CharLen < 1 then
      CharLen := 1;
    Inc(P, CharLen);
  end;
end;

function FitDisplayText(const AText: String): String;
var
  Len: PtrInt;
begin
  Len := UTF8Length(AText);
  if Len >= VFD_WIDTH then
    Result := UTF8Copy(AText, 1, VFD_WIDTH)
  else
    Result := AText + StringOfChar(' ', VFD_WIDTH - Len);
end;

function FormatDisplayLine(const ALeft, ARight: String): String;
var
  R, L: String;
  Avail: Integer;
begin
  if ARight = '' then
    Exit(FitDisplayText(ALeft));
  R := ARight;
  if UTF8Length(R) > VFD_WIDTH then
    R := UTF8Copy(R, UTF8Length(R) - VFD_WIDTH + 1, VFD_WIDTH);
  { Mindst ét mellemrum mellem tekst og beløb, når teksten ikke er tom. }
  Avail := VFD_WIDTH - UTF8Length(R);
  L := ALeft;
  if (L <> '') and (Avail > 0) then
  begin
    if UTF8Length(L) > Avail - 1 then
      L := UTF8Copy(L, 1, Max(0, Avail - 1));
  end
  else
    L := '';
  Result := L + StringOfChar(' ', VFD_WIDTH - UTF8Length(L) - UTF8Length(R)) + R;
end;

function BuildVFDFrame(AProtocol: TCustomerDisplayProtocol; const ALine1, ALine2: String;
  AInit: Boolean): RawByteString;
var
  L1, L2: RawByteString;
begin
  L1 := Utf8ToCP865(FitDisplayText(ALine1));
  L2 := Utf8ToCP865(FitDisplayText(ALine2));
  Result := '';
  case AProtocol of
    cdpEscPosEpson:
      begin
        { ESC @ init + ESC t #2 (CP865-tabel), CLR, US $ x y cursorpositionering }
        if AInit then
          Result := #27'@'#27't'#2;
        Result := Result + #12 + #$1F'$'#1#1 + L1 + #$1F'$'#1#2 + L2;
      end;
    cdpCD5220:
      begin
        { CD5220: ESC Q A <tekst> CR = linje 1, ESC Q B <tekst> CR = linje 2 }
        if AInit then
          Result := #27'@';
        Result := Result + #12 + #27'QA' + L1 + #13 + #27'QB' + L2 + #13;
      end;
  end;
end;

function LoadCustomerDisplayConfig(ADB: TDatabaseManager): TCustomerDisplayConfig;
begin
  Result := DefaultCustomerDisplayConfig;
  Result.Mode := TCustomerDisplayMode(StrToEnumDef(TypeInfo(TCustomerDisplayMode),
    ADB.GetSetting('cd_mode', ''), Ord(Result.Mode)));
  Result.PortName := ADB.GetSetting('cd_port', Result.PortName);
  Result.BaudRate := ADB.GetSettingInt('cd_baud', Result.BaudRate);
  Result.Protocol := TCustomerDisplayProtocol(StrToEnumDef(TypeInfo(TCustomerDisplayProtocol),
    ADB.GetSetting('cd_protocol', ''), Ord(Result.Protocol)));
  Result.MonitorIndex := ADB.GetSettingInt('cd_monitor_index', Result.MonitorIndex);
  Result.IdleLine1 := ADB.GetSetting('cd_idle_line1', Result.IdleLine1);
  Result.IdleLine2 := ADB.GetSetting('cd_idle_line2', Result.IdleLine2);
  Result.ShowQRCode := ADB.GetSetting('cd_show_qr', '1') = '1';
end;

procedure SaveCustomerDisplayConfig(ADB: TDatabaseManager; const ACfg: TCustomerDisplayConfig);
const
  B: array[Boolean] of String = ('0', '1');
begin
  ADB.SetSetting('cd_mode', EnumToStr(TypeInfo(TCustomerDisplayMode), Ord(ACfg.Mode)));
  ADB.SetSetting('cd_port', ACfg.PortName);
  ADB.SetSetting('cd_baud', IntToStr(ACfg.BaudRate));
  ADB.SetSetting('cd_protocol', EnumToStr(TypeInfo(TCustomerDisplayProtocol), Ord(ACfg.Protocol)));
  ADB.SetSetting('cd_monitor_index', IntToStr(ACfg.MonitorIndex));
  ADB.SetSetting('cd_idle_line1', ACfg.IdleLine1);
  ADB.SetSetting('cd_idle_line2', ACfg.IdleLine2);
  ADB.SetSetting('cd_show_qr', B[ACfg.ShowQRCode]);
end;

{ ---------------- TVFDPort ---------------- }

destructor TVFDPort.Destroy;
begin
  Close;
  inherited Destroy;
end;

function TVFDPort.Open(const APortName: String; ABaudRate: Integer; out AError: String): Boolean;
var
  Dev: String;
begin
  AError := '';
  Close;
  Dev := Trim(APortName);
  if Dev = '' then
  begin
    AError := 'ingen seriel port konfigureret';
    Exit(False);
  end;
  {$IFDEF WINDOWS}
  { COM10+ kræver \.\-præfiks; virker også for COM1-9. }
  if Copy(Dev, 1, 4) <> '\.\' then
    Dev := '\.\' + Dev;
  {$ENDIF}
  try
    FHandle := SerOpen(Dev);
  except
    FHandle := 0;
  end;
  if (FHandle = 0) or (FHandle = TSerialHandle(-1)) then
  begin
    FHandle := 0;
    AError := 'porten ' + Dev + ' kunne ikke åbnes (frakoblet?)';
    Exit(False);
  end;
  SerSetParams(FHandle, ABaudRate, 8, NoneParity, 1, []);
  FIsOpen := True;
  Result := True;
end;

function TVFDPort.Write(const AData: RawByteString; out AError: String): Boolean;
begin
  AError := '';
  if not FIsOpen then
  begin
    AError := 'porten er ikke åben';
    Exit(False);
  end;
  Result := (AData = '') or (SerWrite(FHandle, AData[1], Length(AData)) = Length(AData));
  if not Result then
  begin
    AError := 'skrivning til seriel port fejlede';
    Close;
  end;
end;

procedure TVFDPort.Close;
begin
  if FIsOpen then
    SerClose(FHandle);
  FHandle := 0;
  FIsOpen := False;
end;

end.

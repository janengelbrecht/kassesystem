{ ==============================================================================
  uCustomerDisplay.pas — Krydsplatform kundedisplay (2x20 VFD/LCD + sekundær skærm)
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-004] [UI-ARC-001] [ST-15]

  To varianter (TCustomerDisplayMode):
  1. cdmSerialVFD2x20: Rå CP865-bytes via FPC Serial-unit (\.\COMx, /dev/ttyUSB*,
     /dev/ttyACM*, /dev/cu.*) med ESC/POS Epson DM-D110 eller CD5220. De rene
     funktioner (CP865, 2x20-format, protokol, port) ligger i under-unit
     uDisplayVFD ([ARK-MOD-001]). En frakoblet port giver kun en diskret
     advarsel (Warnings + audit_log) og blokerer aldrig ekspeditionen.
  2. cdmSecondaryMonitor: 100 % kodebaseret TCustomerDisplayForm (ingen .lfm),
     BorderStyle := bsNone, BoundsRect := Screen.Monitors[MonitorIndex].BoundsRect.
     Viser butiksnavn, live varekurv, total/moms/pant, MobilePay-QR,
     kvitterings-QR, byttepenge og trænings-/demo-banner.
  Efter byttepenge vender begge varianter tilbage til Velkommen efter 8 sek.
  ============================================================================== }
unit uCustomerDisplay;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Forms, Controls, StdCtrls, ExtCtrls, Graphics,
  uTypes, uMoneyTime, uDatabase, uBarcodeDecoder, uDisplayVFD;

const
  IDLE_RETURN_MS = 8000;
  MARKER_TRAINING = '[TRÆNING]';
  MARKER_DEMO = '[DEMO]';

{ Dedikeret UTF-8 -> CP865-konvertering (delegerer til uDisplayVFD). }
function Utf8ToCP865(const AText: String): RawByteString;
{ Præcis 20 tegn: venstrejusteret tekst + højrejusteret beløb. }
function FormatDisplayLine(const ALeft, ARight: String): String;

type
  { TCustomerDisplayForm — fuldskærms kundevendt vindue, bygget i kode. }
  TCustomerDisplayForm = class(TForm)
  private
    FBanner: TPanel;
    FHeader: TLabel;
    FItems: TListBox;
    FQRPanel: TPanel;
    FQRBox: TPaintBox;
    FQRCaption: TLabel;
    FFooter: TPanel;
    FTotalLabel: TLabel;
    FVatLabel: TLabel;
    FMessage: TLabel;
    FQRPayload: String;
    procedure QRPaint(Sender: TObject);
  public
    constructor CreateDisplay(const AShopName: String);
    procedure SetBanner(const AText: String);
    procedure SetIdle(const ALine1, ALine2: String);
    procedure SetCart(const AItems: TCartItemArray; AHighlight: Integer);
    procedure ShowQR(const APayload, ACaption: String);
    procedure ShowMessageText(const AText: String);
    property TotalLabel: TLabel read FTotalLabel;
    property ItemList: TListBox read FItems;
    property QRPayload: String read FQRPayload;
  end;

  { TCustomerDisplayManager — fælles API for begge displaytyper. }
  TCustomerDisplayManager = class
  private
    FConfig: TCustomerDisplayConfig;
    FMode: TOperatingMode;
    FShopName: String;
    FDB: TDatabaseManager;
    FPort: TVFDPort;
    FPortTried, FInitSent: Boolean;
    FForm: TCustomerDisplayForm;
    FIdleTimer: TTimer;
    FLine1, FLine2: String;
    FLastBytes: RawByteString;
    FWarnings: TStringList;
    procedure Warn(const AMessage: String);
    function ModeMarker: String;
    function MarkLeft(const AText: String): String;
    procedure OutputLines(const ALine1, ALine2: String);
    procedure IdleTimerFired(Sender: TObject);
  public
    constructor Create(const AConfig: TCustomerDisplayConfig; AMode: TOperatingMode;
      const AShopName: String; ADB: TDatabaseManager = nil);
    destructor Destroy; override;
    { Åbner port/vindue. AShowForm=False opretter vinduet skjult (selvtest). }
    procedure Open(AShowForm: Boolean = True);
    procedure Close;
    procedure ShowIdle;
    procedure ShowCart(const AItems: TCartItemArray; ALastIndex: Integer);
    procedure ShowPayment(AAmountOre: Int64; const AQRPayload: String);
    procedure ShowChange(AReceivedOre, AChangeOre: Int64; const AReceiptQR: String = '');
    procedure ShowText(const ALine1, ALine2: String);
    property Config: TCustomerDisplayConfig read FConfig;
    property OperatingMode: TOperatingMode read FMode write FMode;
    property Line1: String read FLine1;
    property Line2: String read FLine2;
    property LastBytes: RawByteString read FLastBytes;
    property Warnings: TStringList read FWarnings;
    property Form: TCustomerDisplayForm read FForm;
    property Port: TVFDPort read FPort;
  end;

var
  GCustomerDisplay: TCustomerDisplayManager = nil;


implementation

function Utf8ToCP865(const AText: String): RawByteString;
begin
  Result := uDisplayVFD.Utf8ToCP865(AText);
end;

function FormatDisplayLine(const ALeft, ARight: String): String;
begin
  Result := uDisplayVFD.FormatDisplayLine(ALeft, ARight);
end;

{ ------------------------------------------------------------------------------
  TCustomerDisplayForm — alle komponenter oprettes dynamisk med Align
  ------------------------------------------------------------------------------ }

function MakeLabel(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign;
  AFontSize: Integer; AColor: TColor): TLabel;
begin
  Result := TLabel.Create(AOwner);
  Result.Parent := AParent;
  Result.Align := AAlign;
  Result.Font.Height := -AFontSize;
  Result.Font.Color := AColor;
  Result.Font.Style := [fsBold];
  Result.BorderSpacing.Around := 8;
end;

function MakePanel(AOwner: TWinControl; AAlign: TAlign; AColor: TColor): TPanel;
begin
  Result := TPanel.Create(AOwner);
  Result.Parent := AOwner;
  Result.Align := AAlign;
  Result.BevelOuter := bvNone;
  Result.Color := AColor;
  Result.AutoSize := AAlign in [alTop, alBottom];
end;

constructor TCustomerDisplayForm.CreateDisplay(const AShopName: String);
begin
  inherited CreateNew(nil);
  Caption := 'Kundedisplay';
  BorderStyle := bsNone;
  Color := clBlack;
  FormStyle := fsStayOnTop;
  { Trænings-/demo-banner øverst (orange, skjult i produktion). }
  FBanner := MakePanel(Self, alTop, $0000A5FF);
  FBanner.Font.Height := -36;
  FBanner.Font.Style := [fsBold];
  FBanner.BorderSpacing.InnerBorder := 8;
  FBanner.Visible := False;
  FHeader := MakeLabel(Self, Self, alTop, 48, clWhite);
  FHeader.Alignment := taCenter;
  FHeader.Caption := AShopName;
  { Bund: moms/pant til venstre, stor total til højre, beskedlinje over. }
  FFooter := MakePanel(Self, alBottom, $00202020);
  FVatLabel := MakeLabel(Self, FFooter, alLeft, 28, clSilver);
  FTotalLabel := MakeLabel(Self, FFooter, alRight, 64, clLime);
  FMessage := MakeLabel(Self, Self, alBottom, 40, clYellow);
  FMessage.Alignment := taCenter;
  { Højre: QR-felt (MobilePay / digital kvittering). }
  FQRPanel := MakePanel(Self, alRight, clWhite);
  FQRPanel.Width := 520;
  FQRPanel.BorderSpacing.Around := 16;
  FQRPanel.Visible := False;
  FQRCaption := MakeLabel(Self, FQRPanel, alBottom, 32, clBlack);
  FQRCaption.Alignment := taCenter;
  FQRBox := TPaintBox.Create(Self);
  FQRBox.Parent := FQRPanel;
  FQRBox.Align := alClient;
  FQRBox.BorderSpacing.Around := 16;
  FQRBox.OnPaint := @QRPaint;
  { Midte: live varekurv. }
  FItems := TListBox.Create(Self);
  FItems.Parent := Self;
  FItems.Align := alClient;
  FItems.BorderSpacing.Around := 16;
  FItems.Color := clBlack;
  FItems.Font.Color := clWhite;
  FItems.Font.Height := -34;
  FItems.Font.Name := 'Courier New';
end;

procedure TCustomerDisplayForm.QRPaint(Sender: TObject);
var
  R: TRect;
  S: Integer;
begin
  FQRBox.Canvas.Brush.Color := clWhite;
  FQRBox.Canvas.FillRect(FQRBox.ClientRect);
  if FQRPayload = '' then
    Exit;
  { Kvadratisk område centreret i paintboxen (skaleret til monitorens DPI). }
  S := Min(FQRBox.Width, FQRBox.Height);
  R := Rect((FQRBox.Width - S) div 2, (FQRBox.Height - S) div 2,
    (FQRBox.Width - S) div 2 + S, (FQRBox.Height - S) div 2 + S);
  DrawQRText(FQRBox.Canvas, R, FQRPayload);
end;

procedure TCustomerDisplayForm.SetBanner(const AText: String);
begin
  FBanner.Caption := AText;
  FBanner.Visible := AText <> '';
end;

procedure TCustomerDisplayForm.SetIdle(const ALine1, ALine2: String);
begin
  FItems.Items.Clear;
  FItems.Items.Add('');
  FItems.Items.Add('  ' + ALine1);
  FItems.Items.Add('  ' + ALine2);
  FTotalLabel.Caption := '';
  FVatLabel.Caption := '';
  FMessage.Caption := '';
  ShowQR('', '');
end;

procedure TCustomerDisplayForm.SetCart(const AItems: TCartItemArray; AHighlight: Integer);
var
  I: Integer;
  TotalOre, VatOre, DepOre: Int64;
  Line: String;
begin
  FItems.Items.BeginUpdate;
  try
    FItems.Items.Clear;
    for I := 0 to High(AItems) do
    begin
      Line := Format('%s x %s', [FormatFloat('0.##', AItems[I].Qty, DanishFormatSettings),
        AItems[I].Name]);
      if AItems[I].ModifiersText <> '' then
        Line := Line + ' (' + AItems[I].ModifiersText + ')';
      FItems.Items.Add(Line + '   ' + FormatOre(CartItemLineOre(AItems[I]) + CartItemDepositOre(AItems[I])));
    end;
  finally
    FItems.Items.EndUpdate;
  end;
  { Senest tilføjede vare fremhæves (markeret række). }
  if (AHighlight >= 0) and (AHighlight < FItems.Items.Count) then
    FItems.ItemIndex := AHighlight;
  CalcCartTotals(AItems, TotalOre, VatOre, DepOre);
  FTotalLabel.Caption := 'TOTAL ' + FormatOreKr(TotalOre);
  FVatLabel.Caption := 'Heraf moms ' + FormatOre(VatOre);
  if DepOre <> 0 then
    FVatLabel.Caption := FVatLabel.Caption + '   Pant ' + FormatOre(DepOre);
  FMessage.Caption := '';
  ShowQR('', '');
end;

procedure TCustomerDisplayForm.ShowQR(const APayload, ACaption: String);
begin
  FQRPayload := APayload;
  FQRCaption.Caption := ACaption;
  FQRPanel.Visible := APayload <> '';
  FQRBox.Invalidate;
end;

procedure TCustomerDisplayForm.ShowMessageText(const AText: String);
begin
  FMessage.Caption := AText;
end;

{ ------------------------------------------------------------------------------
  TCustomerDisplayManager
  ------------------------------------------------------------------------------ }

constructor TCustomerDisplayManager.Create(const AConfig: TCustomerDisplayConfig;
  AMode: TOperatingMode; const AShopName: String; ADB: TDatabaseManager);
begin
  inherited Create;
  FConfig := AConfig;
  FMode := AMode;
  FShopName := AShopName;
  FDB := ADB;
  FPort := TVFDPort.Create;
  FWarnings := TStringList.Create;
  FIdleTimer := TTimer.Create(nil);
  FIdleTimer.Enabled := False;
  FIdleTimer.Interval := IDLE_RETURN_MS;
  FIdleTimer.OnTimer := @IdleTimerFired;
end;

destructor TCustomerDisplayManager.Destroy;
begin
  Close;
  FIdleTimer.Free;
  FPort.Free;
  FWarnings.Free;
  inherited Destroy;
end;

procedure TCustomerDisplayManager.Warn(const AMessage: String);
begin
  { Diskret advarsel: logges, men afbryder aldrig ekspeditionen. }
  FWarnings.Add(CETNowStr + ' ' + AMessage);
  if FDB <> nil then
  try
    FDB.WriteAuditLog(0, 'CUSTOMER_DISPLAY_WARN', AMessage);
  except
    { audit-fejl ignoreres bevidst her }
  end;
end;

function TCustomerDisplayManager.ModeMarker: String;
begin
  case FMode of
    omTraining: Result := MARKER_TRAINING;
    omDemo: Result := MARKER_DEMO;
  else
    Result := '';
  end;
end;

function TCustomerDisplayManager.MarkLeft(const AText: String): String;
begin
  if ModeMarker = '' then
    Result := AText
  else
    Result := ModeMarker + ' ' + AText;
end;

procedure TCustomerDisplayManager.OutputLines(const ALine1, ALine2: String);
var
  Err: String;
begin
  FLine1 := FitDisplayText(ALine1);
  FLine2 := FitDisplayText(ALine2);
  if FConfig.Mode <> cdmSerialVFD2x20 then
    Exit;
  FLastBytes := BuildVFDFrame(FConfig.Protocol, FLine1, FLine2, not FInitSent);
  { Porten forsøges åbnet én gang pr. Open; derefter kun diskret advarsel. }
  if not FPort.IsOpen then
  begin
    if FPortTried then
      Exit;
    FPortTried := True;
    if not FPort.Open(FConfig.PortName, FConfig.BaudRate, Err) then
    begin
      Warn('Kundedisplay: ' + Err + '.');
      Exit;
    end;
  end;
  if FPort.Write(FLastBytes, Err) then
    FInitSent := True
  else
    Warn('Kundedisplay: ' + Err + '.');
end;

procedure TCustomerDisplayManager.Open(AShowForm: Boolean);
var
  Idx: Integer;
begin
  FPortTried := False;
  FInitSent := False;
  if (FConfig.Mode = cdmSecondaryMonitor) and (FForm = nil) then
  begin
    FForm := TCustomerDisplayForm.CreateDisplay(FShopName);
    FForm.SetBanner(ModeMarker);
    Idx := FConfig.MonitorIndex;
    if (Idx >= 0) and (Idx < Screen.MonitorCount) then
      FForm.BoundsRect := Screen.Monitors[Idx].BoundsRect
    else
    begin
      { Manglende monitor er ikke en fejl: vinduet holdes skjult. }
      Warn(Format('Kundedisplay: monitor %d findes ikke (%d tilsluttet).', [Idx, Screen.MonitorCount]));
      AShowForm := False;
    end;
    if AShowForm then
      FForm.Show;
  end;
  ShowIdle;
end;

procedure TCustomerDisplayManager.Close;
begin
  FIdleTimer.Enabled := False;
  FPort.Close;
  FreeAndNil(FForm);
end;

procedure TCustomerDisplayManager.IdleTimerFired(Sender: TObject);
begin
  ShowIdle;
end;

procedure TCustomerDisplayManager.ShowIdle;
begin
  FIdleTimer.Enabled := False;
  OutputLines(FormatDisplayLine(MarkLeft(FConfig.IdleLine1), ''), FConfig.IdleLine2);
  if FForm <> nil then
  begin
    FForm.SetBanner(ModeMarker);
    FForm.SetIdle(FConfig.IdleLine1, FConfig.IdleLine2);
  end;
end;

procedure TCustomerDisplayManager.ShowCart(const AItems: TCartItemArray; ALastIndex: Integer);
var
  TotalOre, VatOre, DepOre: Int64;
  L1: String;
begin
  FIdleTimer.Enabled := False;
  CalcCartTotals(AItems, TotalOre, VatOre, DepOre);
  if (ALastIndex >= 0) and (ALastIndex <= High(AItems)) then
    L1 := FormatDisplayLine(MarkLeft(AItems[ALastIndex].Name), FormatOre(
      CartItemLineOre(AItems[ALastIndex]) + CartItemDepositOre(AItems[ALastIndex])))
  else
    L1 := FormatDisplayLine(MarkLeft(''), '');
  OutputLines(L1, FormatDisplayLine('TOTAL:', FormatOre(TotalOre)));
  if FForm <> nil then
    FForm.SetCart(AItems, ALastIndex);
end;

procedure TCustomerDisplayManager.ShowPayment(AAmountOre: Int64; const AQRPayload: String);
var
  L1: String;
begin
  FIdleTimer.Enabled := False;
  if AQRPayload <> '' then
    L1 := MarkLeft('Scan MobilePay QR')
  else
    L1 := MarkLeft('Betal beløb:');
  OutputLines(FormatDisplayLine(L1, ''), FormatDisplayLine('Beløb:', FormatOre(AAmountOre)));
  if FForm <> nil then
  begin
    if FConfig.ShowQRCode and (AQRPayload <> '') then
      FForm.ShowQR(AQRPayload, 'Betal ' + FormatOreKr(AAmountOre) + ' med MobilePay');
    FForm.ShowMessageText('Betal: ' + FormatOreKr(AAmountOre));
  end;
end;

procedure TCustomerDisplayManager.ShowChange(AReceivedOre, AChangeOre: Int64; const AReceiptQR: String);
begin
  OutputLines(FormatDisplayLine(MarkLeft('Modtaget:'), FormatOre(AReceivedOre)),
    FormatDisplayLine('Byttepenge:', FormatOre(AChangeOre)));
  if FForm <> nil then
  begin
    if FConfig.ShowQRCode and (AReceiptQR <> '') then
      FForm.ShowQR(AReceiptQR, 'Digital kvittering')
    else
      FForm.ShowQR('', '');
    FForm.ShowMessageText(Format('Modtaget %s · Byttepenge %s · Tak for besøget!',
      [FormatOreKr(AReceivedOre), FormatOreKr(AChangeOre)]));
  end;
  { Tilbage til Velkommen efter 8 sek. (eller ved næste bons første vare). }
  FIdleTimer.Enabled := False;
  FIdleTimer.Enabled := True;
end;

procedure TCustomerDisplayManager.ShowText(const ALine1, ALine2: String);
begin
  FIdleTimer.Enabled := False;
  OutputLines(ALine1, ALine2);
  if FForm <> nil then
    FForm.SetIdle(ALine1, ALine2);
end;

end.

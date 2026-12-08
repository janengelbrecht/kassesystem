{ ==============================================================================
  uPOSDialogs.pas — Betalingsdialog (Kontant / MobilePay / Delbetaling), tilvalg og B2B
  SRS-POS-LZR-2026-V1.3 · [FR-PAY-001] [FR-POS-001] [FR-POS-003] [FR-RPT-004]
                          [ARK-SYS-004] [UI-TCH-001]

  Under-unit til uTabPOS ([ARK-MOD-001]). Alle dialoger er TForm.CreateNew uden
  .lfm og bygges i kode med touch-knapper og numpad.
  - TPaymentDialog: kontant med hurtigbeløb og byttepenge; MobilePay med dynamisk
    QR for det EKSAKTE beløb; delbetaling hvor kontantdelen tastes og MobilePay-
    QR'en dækker præcis restbeløbet (CalcSplitPayment). Statusændringer kommer
    fra MobilePay-trådene via TThread.Queue (TMobilePayClient.OnStatusChanged) —
    dialogen blokerer aldrig. Simulator-knapper vises i offline-tilstand, og
    Nød-MobilePay kræver administrator-PIN/badge + notat (ActivateEmergency).
  - ChooseModifiers: tilvalg fra product_modifiers for varens kategori.
  - EditBuyerInfo: B2B-køber med 8-cifret CVR (journalfelt buyer_cvr).
  ============================================================================== }
unit uPOSDialogs;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Controls, Graphics, Forms, StdCtrls, ExtCtrls, sqldb,
  uTypes, uMoneyTime, uDatabaseOps, uBarcodeDecoder, uMobilePayWorker, uPaymentMobilePay,
  uCustomerDisplay, uTouchControls, uTouchHelpers;

type
  TPaymentKind = (pkCash, pkMobilePay, pkSplit);

  TPaymentDialog = class(TForm)
  private
    FTotal, FMPAmount: Int64;
    FKind: TPaymentKind;
    FDesc, FRef, FQR: String;
    FCashPanel, FMPPanel, FSimBar: TPanel;
    FCashEdit: TEdit;
    FCashInfo, FStatus, FTitle: TLabel;
    FQRBox: TPaintBox;
    FConfirmEmergency: TTouchButton;
    FPrevStatusHandler: TMobilePayStatusEvent;
    procedure BuildCash;
    procedure BuildMobilePay;
    procedure CashChanged(Sender: TObject);
    procedure QuickCash(Sender: TObject);
    procedure CashOK(Sender: TObject);
    procedure StartMobilePay(AAmountOre, ACashPartOre: Int64);
    procedure MPStatus(Sender: TObject; const APayment: TMobilePayPayment);
    procedure QRPaint(Sender: TObject);
    procedure SimApprove(Sender: TObject);
    procedure SimReject(Sender: TObject);
    procedure CancelClick(Sender: TObject);
    procedure EmergencyClick(Sender: TObject);
    procedure ConfirmEmergencyClick(Sender: TObject);
  public
    Method: TPaymentMethod;
    CashReceivedOre, FeeOre: Int64;
    constructor CreatePayment(ATotalOre: Int64; AKind: TPaymentKind; const ADescription: String);
    destructor Destroy; override;
  end;

{ Viser betalingsdialogen. True = betalt (kontant modtaget eller MobilePay hævet). }
function RunPaymentDialog(ATotalOre: Int64; AKind: TPaymentKind; const ADescription: String;
  out AMethod: TPaymentMethod; out ACashReceivedOre, AFeeOre: Int64): Boolean;
{ [FR-POS-001] Tilvalg for kategori. True = fortsæt (evt. uden tilvalg). }
function ChooseModifiers(const ACategory: String; out AText: String; out AExtraOre: Int64): Boolean;
{ [FR-POS-003] B2B-købers firmanavn og CVR. }
function EditBuyerInfo(var ABuyer: TBuyerB2BInfo): Boolean;
function IsValidCVR(const ACVR: String): Boolean;

implementation

{ ------------------------------------------------------------------------------
  TPaymentDialog
  ------------------------------------------------------------------------------ }

constructor TPaymentDialog.CreatePayment(ATotalOre: Int64; AKind: TPaymentKind;
  const ADescription: String);
var
  Bar: TPanel;
begin
  inherited CreateNew(nil);
  FTotal := ATotalOre;
  FKind := AKind;
  FDesc := ADescription;
  Caption := 'Betaling';
  Position := poScreenCenter;
  BorderStyle := bsDialog;
  Width := S96(560);
  Height := S96(720);
  KeyPreview := True;
  FTitle := NewLabel(Self, Self, 'At betale: ' + FormatOreKr(FTotal), alTop, True, 20);
  FTitle.Alignment := taCenter;
  Bar := NewGridPanel(Self, Self, 2, alBottom);
  NewButton(Self, Bar, 'Nød-MobilePay', tbkAction, @EmergencyClick);
  NewButton(Self, Bar, 'Annuller', tbkDanger, @CancelClick);
  FPrevStatusHandler := GMobilePay.OnStatusChanged;
  GMobilePay.OnStatusChanged := @MPStatus;
  BuildCash;
  BuildMobilePay;
  if FKind = pkMobilePay then
    StartMobilePay(FTotal, 0)
  else
  begin
    FMPPanel.Visible := False;
    if FKind = pkSplit then
      FCashInfo.Caption := 'Tast kontantdelen — resten betales med MobilePay';
    if GCustomerDisplay <> nil then
      GCustomerDisplay.ShowPayment(FTotal, '');
  end;
end;

destructor TPaymentDialog.Destroy;
begin
  if GMobilePay <> nil then
  begin
    { En ikke-afsluttet MobilePay-betaling annulleres, når dialogen lukkes. }
    if (FRef <> '') and (ModalResult <> mrOK) then
      GMobilePay.CancelPayment(FRef);
    GMobilePay.OnStatusChanged := FPrevStatusHandler;
  end;
  inherited Destroy;
end;

procedure TPaymentDialog.BuildCash;
var
  Quick: TPanel;
  Pad: TTouchNumpad;
  B: TTouchButton;
  V: Integer;
const
  QUICK_KR: array[0..4] of Integer = (50, 100, 200, 500, 1000);
begin
  FCashPanel := NewPanel(Self, Self, alClient);
  FCashInfo := NewLabel(Self, FCashPanel, 'Modtaget kontant:', alTop, True, 12);
  FCashEdit := NewEdit(Self, FCashPanel, '0,00', alTop);
  FCashEdit.Font.Size := 20;
  FCashEdit.OnChange := @CashChanged;
  Quick := NewGridPanel(Self, FCashPanel, 6, alTop);
  B := NewButton(Self, Quick, 'Præcis', tbkAction, @QuickCash);
  B.Data := FTotal;
  for V in QUICK_KR do
  begin
    B := NewButton(Self, Quick, IntToStr(V), tbkAction, @QuickCash);
    B.Data := Int64(V) * 100;
  end;
  NewButton(Self, FCashPanel, 'Godkend kontant', tbkPayment, @CashOK, alBottom);
  Pad := TTouchNumpad.Create(Self);
  Pad.Align := alClient;
  Pad.Target := FCashEdit;
  Pad.OnOK := @CashOK;
  Pad.BorderSpacing.Around := S96(6);
  Pad.Parent := FCashPanel;
  ActiveControl := FCashEdit;
end;

procedure TPaymentDialog.BuildMobilePay;
begin
  FMPPanel := NewPanel(Self, Self, alClient);
  FStatus := NewLabel(Self, FMPPanel, 'MobilePay', alTop, True, 14);
  FStatus.Alignment := taCenter;
  FSimBar := NewGridPanel(Self, FMPPanel, 2, alBottom);
  NewButton(Self, FSimBar, 'Simulér: Godkend', tbkSuccess, @SimApprove);
  NewButton(Self, FSimBar, 'Simulér: Afvis', tbkDanger, @SimReject);
  FSimBar.Visible := GMobilePay.Config.Mode = mpmSimulator;
  FConfirmEmergency := NewButton(Self, FMPPanel, 'Bekræft modtaget (Nød-MobilePay)', tbkPayment,
    @ConfirmEmergencyClick, alBottom);
  FConfirmEmergency.Visible := False;
  FQRBox := TPaintBox.Create(Self);
  FQRBox.Align := alClient;
  FQRBox.BorderSpacing.Around := S96(12);
  FQRBox.OnPaint := @QRPaint;
  FQRBox.Parent := FMPPanel;
end;

procedure TPaymentDialog.CashChanged(Sender: TObject);
var
  V: Int64;
begin
  if not ParseOre(FCashEdit.Text, V) then
    Exit;
  if FKind = pkCash then
  begin
    if V >= FTotal then
      FCashInfo.Caption := 'Byttepenge: ' + FormatOreKr(V - FTotal)
    else
      FCashInfo.Caption := 'Mangler: ' + FormatOreKr(FTotal - V);
  end
  else
    FCashInfo.Caption := 'Kontant ' + FormatOreKr(V) + ' + MobilePay ' +
      FormatOreKr(Max(0, FTotal - V));
end;

procedure TPaymentDialog.QuickCash(Sender: TObject);
begin
  FCashEdit.Text := FormatOre(TTouchButton(Sender).Data);
  if FKind = pkCash then
    CashOK(Sender);
end;

procedure TPaymentDialog.CashOK(Sender: TObject);
var
  V: Int64;
  Split: TSplitPayment;
begin
  if not ParseOre(FCashEdit.Text, V) then
  begin
    ShowError('Ugyldigt beløb.');
    Exit;
  end;
  if FKind = pkCash then
  begin
    if V < FTotal then
    begin
      ShowError('Modtaget beløb er mindre end ' + FormatOreKr(FTotal) + '.');
      Exit;
    end;
    Method := pmCash;
    CashReceivedOre := V;
    FeeOre := 0;
    ModalResult := mrOK;
    Exit;
  end;
  { [FR-PAY-001] Delbetaling: MobilePay-QR for præcis restbeløbet. }
  Split := CalcSplitPayment(FTotal, V);
  if not Split.Valid then
  begin
    ShowError(Split.Message);
    Exit;
  end;
  FCashPanel.Visible := False;
  FMPPanel.Visible := True;
  CashReceivedOre := Split.CashOre;
  StartMobilePay(Split.MobilePayOre, Split.CashOre);
end;

procedure TPaymentDialog.StartMobilePay(AAmountOre, ACashPartOre: Int64);
var
  P: TMobilePayPayment;
begin
  FCashPanel.Visible := False;
  FMPAmount := AAmountOre;
  FTitle.Caption := 'MobilePay: ' + FormatOreKr(AAmountOre);
  try
    FRef := GMobilePay.StartPayment(AAmountOre, FDesc, ACashPartOre);
  except
    on E: Exception do
    begin
      ShowError('MobilePay kunne ikke startes: ' + E.Message);
      ModalResult := mrCancel;
      Exit;
    end;
  end;
  if GMobilePay.GetPayment(FRef, P) then
    MPStatus(GMobilePay, P);
end;

procedure TPaymentDialog.MPStatus(Sender: TObject; const APayment: TMobilePayPayment);
begin
  if APayment.Reference <> FRef then
  begin
    if Assigned(FPrevStatusHandler) then
      FPrevStatusHandler(Sender, APayment);
    Exit;
  end;
  if APayment.QRPayload <> '' then
  begin
    FQR := APayment.QRPayload;
    FQRBox.Invalidate;
    if GCustomerDisplay <> nil then
      GCustomerDisplay.ShowPayment(APayment.AmountOre, FQR);
  end;
  FStatus.Caption := MOBILEPAY_STATUS_TEXT[APayment.Status] +
    IfThen(APayment.Message <> '', LineEnding + APayment.Message, '');
  FConfirmEmergency.Visible := APayment.IsEmergency and (APayment.Status = mpsAwaitingCustomer);
  FSimBar.Visible := (not APayment.IsEmergency) and (GMobilePay.Config.Mode = mpmSimulator);
  case APayment.Status of
    mpsCaptured:
      begin
        FeeOre := APayment.FeeOre;
        if FKind = pkSplit then
          Method := pmSplitCashMobilePay
        else
        begin
          Method := pmMobilePay;
          CashReceivedOre := 0;
        end;
        ModalResult := mrOK;
      end;
    mpsRejected, mpsCancelled, mpsExpired, mpsFailed:
      begin
        FRef := '';
        ShowError('MobilePay: ' + MOBILEPAY_STATUS_TEXT[APayment.Status] + '. ' + APayment.Message);
        ModalResult := mrCancel;
      end;
  end;
end;

procedure TPaymentDialog.QRPaint(Sender: TObject);
var
  R: TRect;
  Side: Integer;
begin
  R := FQRBox.ClientRect;
  FQRBox.Canvas.Brush.Color := clWhite;
  FQRBox.Canvas.FillRect(R);
  if FQR = '' then
    Exit;
  Side := Min(R.Right, R.Bottom);
  R := Rect((R.Right - Side) div 2, (R.Bottom - Side) div 2, (R.Right + Side) div 2,
    (R.Bottom + Side) div 2);
  DrawQRText(FQRBox.Canvas, R, FQR);
end;

procedure TPaymentDialog.SimApprove(Sender: TObject);
begin
  if FRef <> '' then
    GMobilePay.SimulateApprove(FRef);
end;

procedure TPaymentDialog.SimReject(Sender: TObject);
begin
  if FRef <> '' then
    GMobilePay.SimulateReject(FRef);
end;

procedure TPaymentDialog.CancelClick(Sender: TObject);
begin
  ModalResult := mrCancel;
end;

{ [FR-PAY-001] Nød-MobilePay: administrator-PIN eller QR-badge + notat (>= 10 tegn). }
procedure TPaymentDialog.EmergencyClick(Sender: TObject);
var
  Who, Pin, Note: String;
begin
  if GMobilePay.EmergencyActive then
  begin
    ShowInfo('Nød-MobilePay er allerede aktiv. Start betalingen med MobilePay-knappen.');
    Exit;
  end;
  Who := '';
  Pin := '';
  Note := '';
  if not TouchInputText('Nød-MobilePay', 'Administrators brugernavn eller QR-badge:', Who) then
    Exit;
  if not TouchInputText('Nød-MobilePay', 'Administrators PIN:', Pin, True, True) then
    Exit;
  if not TouchInputText('Nød-MobilePay', 'Begrundelse (mindst 10 tegn, journalnotat):', Note) then
    Exit;
  try
    if GMobilePay.ActivateEmergency(Who, Pin, Note) then
    begin
      ShowInfo('Nød-MobilePay aktiveret. Kunden betaler til foreningens nummer ' +
        GMobilePay.Config.EmergencyNumber + ', og betalingen bekræftes manuelt.');
      if FKind <> pkCash then
      begin
        if FRef <> '' then
          GMobilePay.CancelPayment(FRef);
        FRef := '';
        StartMobilePay(FMPAmount, CashReceivedOre);
      end;
    end
    else
      ShowError('Godkendelse afvist (kræver administrator med Nød-MobilePay-rettighed).');
  except
    on E: Exception do
      ShowError(E.Message);
  end;
end;

procedure TPaymentDialog.ConfirmEmergencyClick(Sender: TObject);
var
  Note: String;
begin
  Note := '';
  if not TouchInputText('Bekræft Nød-MobilePay',
    'Notat (mindst 10 tegn, f.eks. kundens telefonnr. og tidspunkt):', Note) then
    Exit;
  try
    if not GMobilePay.ConfirmEmergencyPayment(FRef, Note) then
      ShowError('Betalingen kunne ikke bekræftes.');
  except
    on E: Exception do
      ShowError(E.Message);
  end;
end;

function RunPaymentDialog(ATotalOre: Int64; AKind: TPaymentKind; const ADescription: String;
  out AMethod: TPaymentMethod; out ACashReceivedOre, AFeeOre: Int64): Boolean;
var
  D: TPaymentDialog;
begin
  AMethod := pmCash;
  ACashReceivedOre := 0;
  AFeeOre := 0;
  D := TPaymentDialog.CreatePayment(ATotalOre, AKind, ADescription);
  try
    Result := D.ShowModal = mrOK;
    if Result then
    begin
      AMethod := D.Method;
      ACashReceivedOre := D.CashReceivedOre;
      AFeeOre := D.FeeOre;
    end;
  finally
    D.Free;
  end;
end;

{ ------------------------------------------------------------------------------
  Tilvalg [FR-POS-001]
  ------------------------------------------------------------------------------ }

function ChooseModifiers(const ACategory: String; out AText: String; out AExtraOre: Int64): Boolean;
var
  Q: TSQLQuery;
  F: TForm;
  Grid, Bar: TPanel;
  B: TTouchButton;
  Btns: array of TTouchButton;
  Prices: array of Int64;
  I: Integer;
begin
  AText := '';
  AExtraOre := 0;
  Btns := nil;
  Prices := nil;
  F := TForm.CreateNew(nil);
  try
    Q := GOps.DB.OpenQuery('SELECT label, extra_price_ore FROM product_modifiers ' +
      'WHERE category = :p1 ORDER BY id', [ACategory]);
    try
      if Q.EOF then
        Exit(True);  { ingen tilvalg for kategorien }
      F.Caption := 'Tilvalg — ' + ACategory;
      F.Position := poScreenCenter;
      F.BorderStyle := bsDialog;
      F.Width := S96(560);
      F.Height := S96(480);
      NewLabel(F, F, 'Vælg tilvalg (tryk igen for at fravælge):', alTop, True, 12);
      Bar := NewGridPanel(F, F, 3, alBottom);
      Grid := NewGridPanel(F, F, 3, alClient);
      while not Q.EOF do
      begin
        B := NewButton(F, Grid, Q.Fields[0].AsString, tbkProduct, nil);
        B.FaceColor := CLR_GREY;
        B.Toggle := True;  { afkrydsningsknap: Checked skifter ved klik }
        if Q.Fields[1].AsLargeInt <> 0 then
          B.SubCaption := '+' + FormatOreKr(Q.Fields[1].AsLargeInt);
        SetLength(Btns, Length(Btns) + 1);
        Btns[High(Btns)] := B;
        SetLength(Prices, Length(Prices) + 1);
        Prices[High(Prices)] := Q.Fields[1].AsLargeInt;
        Q.Next;
      end;
    finally
      Q.Free;
    end;
    B := NewButton(F, Bar, 'Annuller', tbkDanger, nil);
    B.ModalResult := mrCancel;
    B := NewButton(F, Bar, 'Uden tilvalg', tbkAction, nil);
    B.ModalResult := mrIgnore;
    B := NewButton(F, Bar, 'OK', tbkSuccess, nil);
    B.ModalResult := mrOK;
    case F.ShowModal of
      mrOK: Result := True;
      mrIgnore: Exit(True);   { fortsæt uden tilvalg }
    else
      Exit(False);
    end;
    for I := 0 to High(Btns) do
      if Btns[I].Checked then
      begin
        if AText <> '' then
          AText := AText + ', ';
        AText := AText + Btns[I].Caption;
        Inc(AExtraOre, Prices[I]);
      end;
  finally
    F.Free;
  end;
end;

{ ------------------------------------------------------------------------------
  B2B / Køber-CVR [FR-POS-003]
  ------------------------------------------------------------------------------ }

function IsValidCVR(const ACVR: String): Boolean;
var
  C: Char;
begin
  Result := Length(ACVR) = 8;
  if Result then
    for C in ACVR do
      if not (C in ['0'..'9']) then
        Exit(False);
end;

function EditBuyerInfo(var ABuyer: TBuyerB2BInfo): Boolean;
var
  Name, CVR: String;
begin
  Name := ABuyer.CompanyName;
  CVR := ABuyer.CVR;
  Result := False;
  if not TouchInputText('B2B / Køber-CVR', 'Købers firmanavn (tomt = fjern B2B):', Name) then
    Exit;
  if Name = '' then
  begin
    ABuyer := EmptyBuyerInfo;
    Exit(True);
  end;
  repeat
    if not TouchInputText('B2B / Køber-CVR', 'Købers CVR-nummer (8 cifre):', CVR, False, True) then
      Exit;
    CVR := StringReplace(CVR, ' ', '', [rfReplaceAll]);
    if IsValidCVR(CVR) then
      Break;
    ShowError('CVR-nummeret skal bestå af præcis 8 cifre.');
  until False;
  ABuyer.IsB2B := True;
  ABuyer.CompanyName := Name;
  ABuyer.CVR := CVR;
  Result := True;
end;

end.

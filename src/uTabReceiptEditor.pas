{ ==============================================================================
  uTabReceiptEditor.pas — Fane 7: Visuel Bon-editor med live 1-bit dithering
  SRS-POS-LZR-2026-V1.3 · [UI-MOD-001] [FR-RPT-001] [LEG-RPT-001] [UI-ARC-001]

  Under-unit til uTabAccountingEdit ([ARK-MOD-001]). TReceiptEditorTab redigerer
  en SELVSTÆNDIG TReceiptDesigner, så ændringer først påvirker kassens bonner,
  når skabelonen gemmes (SaveTemplate + ReloadPrinterServices).
  - Ramme: header, footer, returregler, Code-128 returstregkode, kampagne-QR,
    skriftstørrelse, linjeafstand, SKU / flerlinjede detaljer / moms pr. linje.
  - Logo: PNG/JPG/BMP -> proportional skalering til 384/576 dots og Floyd-
    Steinberg 1-bit dithering; tærskel- og kontrastskydere opdaterer live.
  - Forhåndsvisning: High-DPI/Retina-skarp TPaintBox. Bonen renderes til en
    off-screen bitmap i FYSISKE pixels (GetCanvasScaleFactor) og tegnes 1:1,
    så 1-bit-logoet ikke udviskes på 2x-skærme.
  - Den lovpligtige kerne ([LEG-RPT-001]) vises låst og kan ikke fjernes.
  ============================================================================== }
unit uTabReceiptEditor;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Controls, Graphics, Forms, StdCtrls, ExtCtrls, ComCtrls, Dialogs,
  uTypes, uMoneyTime, uDatabaseOps, uAuthPrimitives, uSecurityAuth, uReceiptData, uReceiptDesigner,
  uReceiptPrinter, uAppServices, uTouchControls, uTouchHelpers;

type
  TReceiptEditorTab = class(TComponent)
  private
    FDesigner: TReceiptDesigner;
    FUpdating: Boolean;
    FHeader, FFooter, FReturn: TMemo;
    FQRData, FQRText: TEdit;
    FFont, FPaper: TComboBox;
    FSpacing, FThreshold, FContrast: TTrackBar;
    FBarcode, FSKU, FMulti, FItemVat: TCheckBox;
    FLogoLabel, FCoreLabel: TLabel;
    FScroll: TScrollBox;
    FPreview: TPaintBox;
    function NewMemoField(AParent: TWinControl; const ACaption: String): TMemo;
    function NewSlider(AParent: TWinControl; const ACaption: String; AMin, AMax: Integer): TTrackBar;
    procedure Changed(Sender: TObject);
    procedure ApplyToLayout;
    procedure PreviewPaint(Sender: TObject);
    procedure UpdatePreview;
    procedure LogoClick(Sender: TObject);
    procedure ClearLogoClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure TestPrintClick(Sender: TObject);
  public
    constructor CreateTab(AOwner: TComponent; AParent: TWinControl);
    destructor Destroy; override;
    procedure Refresh;
  end;

implementation

constructor TReceiptEditorTab.CreateTab(AOwner: TComponent; AParent: TWinControl);
var
  Left, Bar: TPanel;
  Scroll: TScrollBox;
  G: TGroupBox;
begin
  inherited Create(AOwner);
  FDesigner := TReceiptDesigner.Create;
  Left := NewPanel(Self, AParent, alLeft);
  Left.Width := S96(520);
  Bar := NewGridPanel(Self, Left, 2, alBottom);
  NewButton(Self, Bar, 'Gem skabelon', tbkSuccess, @SaveClick);
  NewButton(Self, Bar, 'Testudskrift', tbkAction, @TestPrintClick);
  Scroll := NewScrollBox(Self, Left, alClient);

  G := NewGroup(Self, Scroll, 'Tekster');
  FHeader := NewMemoField(G, 'Header (øverst)');
  FFooter := NewMemoField(G, 'Footer (nederst)');
  FReturn := NewMemoField(G, 'Returregler');
  FBarcode := NewCheck(Self, G, 'Code-128 returstregkode med bonnummer');
  FQRData := NewLabeledEdit(Self, G, 'Kampagne-QR (URL/tekst)');
  FQRText := NewLabeledEdit(Self, G, 'Tekst under QR');

  G := NewGroup(Self, Scroll, 'Layout');
  FPaper := NewLabeledCombo(Self, G, 'Papir', ['58 mm (384 dots)', '80 mm (576 dots)']);
  FFont := NewLabeledCombo(Self, G, 'Skriftstørrelse', ['Lille', 'Normal', 'Stor']);
  FSpacing := NewSlider(G, 'Linjeafstand (px)', 0, 16);
  FSKU := NewCheck(Self, G, 'Vis SKU/varenummer');
  FMulti := NewCheck(Self, G, 'Varedetaljer på flere linjer');
  FItemVat := NewCheck(Self, G, 'Moms pr. varelinje');

  G := NewGroup(Self, Scroll, 'Logo (Floyd-Steinberg 1-bit)');
  FLogoLabel := NewLabel(Self, G, 'Intet logo', alTop);
  Bar := NewGridPanel(Self, G, 2, alTop);
  NewButton(Self, Bar, 'Vælg logo', tbkNormal, @LogoClick);
  NewButton(Self, Bar, 'Fjern logo', tbkAction, @ClearLogoClick);
  FThreshold := NewSlider(G, 'Tærskel (0–255)', 0, 255);
  FContrast := NewSlider(G, 'Kontrast (−100..100)', -100, 100);

  FCoreLabel := NewLabel(Self, AParent, 'Låst lovpligtig kerne (firma, CVR, ' + TerminalID +
    '-bonnr., CET-tid, varer, moms, betaling) indsættes altid af systemet.', alTop, True);
  FScroll := NewScrollBox(Self, AParent, alClient);
  FScroll.Color := clGray;
  FPreview := TPaintBox.Create(Self);
  FPreview.Align := alTop;
  FPreview.OnPaint := @PreviewPaint;
  FPreview.Parent := FScroll;
end;

destructor TReceiptEditorTab.Destroy;
begin
  FDesigner.Free;
  inherited Destroy;
end;

function TReceiptEditorTab.NewMemoField(AParent: TWinControl; const ACaption: String): TMemo;
begin
  NewLabel(Self, AParent, ACaption, alTop);
  Result := NewMemo(Self, AParent, alTop, False);
  Result.Height := S96(64);
  Result.Font.Size := 11;
  Result.OnChange := @Changed;
end;

function TReceiptEditorTab.NewSlider(AParent: TWinControl; const ACaption: String;
  AMin, AMax: Integer): TTrackBar;
begin
  NewLabel(Self, AParent, ACaption, alTop);
  Result := TTrackBar.Create(Self);
  Result.Align := alTop;
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Height := S96(44);  { touch-venlig håndtagshøjde }
  Result.BorderSpacing.Around := S96(4);
  Result.OnChange := @Changed;
  Result.Parent := AParent;
end;

{ Indlæser den aktive skabelon og udfylder felterne. }
procedure TReceiptEditorTab.Refresh;
var
  L: TReceiptLayoutConfig;
begin
  if GDatabase = nil then
    Exit;
  FUpdating := True;
  try
    FDesigner.LoadTemplate(GDatabase);
    if not (FDesigner.PrinterMode in [pmThermal58mm, pmThermal80mm]) then
      FDesigner.PrinterMode := pmThermal80mm;
    L := FDesigner.Layout;
    FHeader.Text := L.HeaderText;
    FFooter.Text := L.FooterText;
    FReturn.Text := L.ReturnPolicyText;
    FBarcode.Checked := L.PrintReturnBarcode;
    FQRData.Text := L.CampaignQRData;
    FQRText.Text := L.CampaignQRText;
    FFont.ItemIndex := Ord(L.FontSize);
    FSpacing.Position := L.LineSpacingPx;
    FSKU.Checked := L.ShowSKU;
    FMulti.Checked := L.MultiLineItemDetails;
    FItemVat.Checked := L.ShowPerItemVAT;
    FThreshold.Position := L.LogoDitherThreshold;
    FContrast.Position := L.LogoContrast;
    FPaper.ItemIndex := IfThen(FDesigner.PrinterMode = pmThermal58mm, 0, 1);
    if L.LogoFilePath <> '' then
      FLogoLabel.Caption := 'Logo: ' + ExtractFileName(L.LogoFilePath)
    else
      FLogoLabel.Caption := 'Intet logo';
  finally
    FUpdating := False;
  end;
  UpdatePreview;
end;

procedure TReceiptEditorTab.ApplyToLayout;
var
  L: TReceiptLayoutConfig;
  OldThreshold, OldContrast: Integer;
  OldMode: TPrinterMode;
begin
  L := FDesigner.Layout;
  OldThreshold := L.LogoDitherThreshold;
  OldContrast := L.LogoContrast;
  OldMode := FDesigner.PrinterMode;
  L.HeaderText := FHeader.Text;
  L.FooterText := FFooter.Text;
  L.ReturnPolicyText := FReturn.Text;
  L.PrintReturnBarcode := FBarcode.Checked;
  L.CampaignQRData := Trim(FQRData.Text);
  L.CampaignQRText := Trim(FQRText.Text);
  L.FontSize := TReceiptFontSize(Max(0, FFont.ItemIndex));
  L.LineSpacingPx := FSpacing.Position;
  L.ShowSKU := FSKU.Checked;
  L.MultiLineItemDetails := FMulti.Checked;
  L.ShowPerItemVAT := FItemVat.Checked;
  L.LogoDitherThreshold := FThreshold.Position;
  L.LogoContrast := FContrast.Position;
  FDesigner.Layout := L;
  if FPaper.ItemIndex = 0 then
    FDesigner.PrinterMode := pmThermal58mm
  else
    FDesigner.PrinterMode := pmThermal80mm;
  { Live 1-bit dithering: kun genberegning når tærskel, kontrast eller bredde ændres. }
  if (OldThreshold <> L.LogoDitherThreshold) or (OldContrast <> L.LogoContrast) or
    (OldMode <> FDesigner.PrinterMode) then
    FDesigner.RebuildLogo;
end;

procedure TReceiptEditorTab.Changed(Sender: TObject);
begin
  if FUpdating then
    Exit;
  ApplyToLayout;
  UpdatePreview;
end;

procedure TReceiptEditorTab.UpdatePreview;
var
  Doc: TReceiptDocument;
  Scale: Double;
begin
  if GDatabase = nil then
    Exit;
  Doc := FDesigner.BuildDocument(SampleReceiptData(GDatabase));
  Scale := S96(380) / FDesigner.DotWidth;
  FPreview.Height := FDesigner.DocumentHeight(Doc, Scale) + S96(40);
  FPreview.Invalidate;
end;

{ High-DPI: render i fysiske pixels og tegn skaleret ned til logiske punkter. }
procedure TReceiptEditorTab.PreviewPaint(Sender: TObject);
var
  Doc: TReceiptDocument;
  Factor, Scale: Double;
  Bmp: TBitmap;
  PaperW, PaperH, X0: Integer;
begin
  FPreview.Canvas.Brush.Color := clGray;
  FPreview.Canvas.FillRect(FPreview.ClientRect);
  if GDatabase = nil then
    Exit;
  Doc := FDesigner.BuildDocument(SampleReceiptData(GDatabase));
  Scale := S96(380) / FDesigner.DotWidth;
  Factor := Max(1.0, FPreview.GetCanvasScaleFactor);
  PaperW := Round(FDesigner.DotWidth * Scale);
  PaperH := FDesigner.DocumentHeight(Doc, Scale);
  X0 := Max(0, (FPreview.ClientWidth - PaperW) div 2);
  Bmp := TBitmap.Create;
  try
    Bmp.SetSize(Round(PaperW * Factor), Round(PaperH * Factor));
    Bmp.Canvas.Brush.Color := clWhite;
    Bmp.Canvas.FillRect(0, 0, Bmp.Width, Bmp.Height);
    FDesigner.RenderToCanvas(Bmp.Canvas, Point(0, 0), Doc, Scale * Factor);
    FPreview.Canvas.StretchDraw(Rect(X0, S96(20), X0 + PaperW, S96(20) + PaperH), Bmp);
  finally
    Bmp.Free;
  end;
end;

procedure TReceiptEditorTab.LogoClick(Sender: TObject);
var
  D: TOpenDialog;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'Logo (*.png;*.jpg;*.jpeg;*.bmp)|*.png;*.jpg;*.jpeg;*.bmp';
    if not D.Execute then
      Exit;
    ApplyToLayout;
    if FDesigner.LoadLogo(D.FileName) then
      FLogoLabel.Caption := 'Logo: ' + ExtractFileName(D.FileName)
    else
      ShowError('Logoet kunne ikke indlæses.');
    UpdatePreview;
  finally
    D.Free;
  end;
end;

procedure TReceiptEditorTab.ClearLogoClick(Sender: TObject);
var
  L: TReceiptLayoutConfig;
begin
  FDesigner.ClearLogo;
  L := FDesigner.Layout;
  L.LogoFilePath := '';
  FDesigner.Layout := L;
  FLogoLabel.Caption := 'Intet logo';
  UpdatePreview;
end;

procedure TReceiptEditorTab.SaveClick(Sender: TObject);
var
  Mode: TPrinterSettings;
begin
  if (GAuth = nil) or not GAuth.HasPermission(permEditReceipt) then
  begin
    ShowError('Bon-editoren kræver en administrator.');
    Exit;
  end;
  ApplyToLayout;
  try
    FDesigner.SaveTemplate(GDatabase);
    { Papirbredden følger printerindstillingen, når der er en termoprinter. }
    Mode := LoadPrinterSettings(GDatabase);
    if Mode.Mode in [pmThermal58mm, pmThermal80mm] then
    begin
      Mode.Mode := FDesigner.PrinterMode;
      SavePrinterSettings(GDatabase, Mode);
    end;
    ReloadPrinterServices;
    GDatabase.WriteAuditLog(GAuth.CurrentUser.ID, 'RECEIPT_TEMPLATE_SAVED', FDesigner.Layout.TemplateName);
    ShowInfo('Bonskabelonen er gemt og bruges fra næste bon.');
  except
    on E: Exception do
      ShowError('Skabelonen kunne ikke gemmes: ' + E.Message);
  end;
end;

procedure TReceiptEditorTab.TestPrintClick(Sender: TObject);
var
  P: TReceiptPrinter;
begin
  ApplyToLayout;
  P := TReceiptPrinter.Create(FDesigner, LoadPrinterSettings(GDatabase));
  try
    if not P.PrintDocument(FDesigner.BuildDocument(SampleReceiptData(GDatabase)), 'bon_editor_test') then
      ShowError('Testudskrift fejlede: ' + P.LastError);
  finally
    P.Free;
  end;
end;

end.

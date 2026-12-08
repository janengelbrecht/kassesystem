{ ==============================================================================
  uTouchControls.pas — Ejertegnede touch-knapper, touch-grid, numpad og hjælpere
  SRS-POS-LZR-2026-V1.3 · [UI-TCH-001] [UI-ARC-001] [ARK-MOD-001]

  Alle kontroller tegnes selv (TCustomControl.Paint), så farver, størrelser og
  trykfeedback ser ens ud på Windows, macOS Cocoa og Linux GTK2 — native
  TButton ignorerer f.eks. baggrundsfarve på Cocoa/GTK2.
  - TTouchButton: min. 48x48 px (tbkNormal/tbkKey), vareknapper >= 64x64 px
    (tbkProduct), betalingsknapper >= 72 px høje (tbkPayment). Størrelser er
    angivet ved 96 DPI og skaleres med Scale96ToScreen (High-DPI/Retina).
  - TTouchNumpad: 0–9, 00, ',', Slet, C og OK i et ChildSizing-gitter.
  - TTouchGrid: TStringGrid med >= 44 px rækkehøjde, rækkevalg og farver/ID'er
    pr. række.
  - Fabriksfunktioner (NewPanel, NewLabel, ...) der altid sætter Owner + Parent
    og kun bruger Align/BorderSpacing/ChildSizing — aldrig faste Left/Top.
  - Kodebaserede touch-dialoger (TouchInputText/TouchInputAmount).
  ============================================================================== }
unit uTouchControls;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Controls, Graphics, Forms, StdCtrls, ExtCtrls, Grids,
  Dialogs, LCLType, LCLIntf, uTypes, uMoneyTime;

type
  TTouchButtonKind = (tbkNormal, tbkKey, tbkProduct, tbkPayment, tbkAction, tbkDanger, tbkSuccess);

  { Ejertegnet touch-knap (Cocoa/GTK2-sikker). }
  TTouchButton = class(TCustomControl)
  private
    FKind: TTouchButtonKind;
    FFaceColor, FTextColor: TColor;
    FSubCaption: String;
    FDown, FHover, FChecked: Boolean;
    FData: Int64;
    FToggle: Boolean;
    FModalResult: TModalResult;
    procedure SetKind(AValue: TTouchButtonKind);
    procedure SetFaceColor(AValue: TColor);
    procedure SetSubCaption(const AValue: String);
    procedure SetChecked(AValue: Boolean);
  protected
    procedure Paint; override;
    procedure Click; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseEnter; override;
    procedure MouseLeave; override;
    procedure KeyDown(var Key: Word; Shift: TShiftState); override;
    procedure RealSetText(const AValue: TCaption); override;
    procedure CalculatePreferredSize(var PreferredWidth, PreferredHeight: Integer;
      WithThemeSpace: Boolean); override;
  public
    constructor Create(AOwner: TComponent); override;
    property Kind: TTouchButtonKind read FKind write SetKind;
    property FaceColor: TColor read FFaceColor write SetFaceColor;
    property TextColor: TColor read FTextColor write FTextColor;
    property SubCaption: String read FSubCaption write SetSubCaption;
    property Checked: Boolean read FChecked write SetChecked;
    property Data: Int64 read FData write FData;
    { Toggle = afkrydsningsknap (Checked skifter ved klik). }
    property Toggle: Boolean read FToggle write FToggle;
    { Lukker den modale forælderform med denne værdi (som TButton.ModalResult). }
    property ModalResult: TModalResult read FModalResult write FModalResult;
    property OnClick;
  end;

  { Indbygget touch-numpad. Skriver i Target og kalder OnOK ved OK. }
  TTouchNumpad = class(TPanel)
  private
    FTarget: TCustomEdit;
    FOnOK: TNotifyEvent;
    FAllowComma: Boolean;
    procedure KeyClick(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    property Target: TCustomEdit read FTarget write FTarget;
    property AllowComma: Boolean read FAllowComma write FAllowComma;
    property OnOK: TNotifyEvent read FOnOK write FOnOK;
  end;

  { Touch-venligt gitter (>= 44 px rækker) med rækkefarve og Int64-ID pr. række. }
  TTouchGrid = class(TStringGrid)
  private
    FRowIDs: array of Int64;
    FRowColors: array of TColor;
    function GetRowID(ARow: Integer): Int64;
    function GetRowColor(ARow: Integer): TColor;
    procedure SetRowColor(ARow: Integer; AColor: TColor);
  protected
    procedure PrepareCanvas(aCol, aRow: Integer; aState: TGridDrawState); override;
  public
    constructor Create(AOwner: TComponent); override;
    procedure SetHeaders(const AHeaders: array of String);
    procedure ClearRows;
    function AddRow(const AValues: array of String; AID: Int64 = 0; AColor: TColor = clNone): Integer;
    function SelectedID: Int64;
    function SelectedText(ACol: Integer): String;
    function SelectByID(AID: Int64): Boolean;
    procedure FitColumns;
    property RowID[ARow: Integer]: Int64 read GetRowID;
    property RowColor[ARow: Integer]: TColor read GetRowColor write SetRowColor;
  end;

const
  { Farvepalet (ens på alle platforme). }
  CLR_BLUE = TColor($00EB6325);      { #2563EB }
  CLR_DARKBLUE = TColor($00AF401E);  { #1E40AF }
  CLR_GREEN = TColor($004AA316);     { #16A34A }
  CLR_RED = TColor($002626DC);       { #DC2626 }
  CLR_ORANGE = TColor($000B9EF5);    { #F59E0B }
  CLR_GREY = TColor($00807468);      { #687480 }
  CLR_LIGHT = TColor($00F9F5F3);     { #F3F5F9 }
  CLR_DARK = TColor($00372A1F);      { #1F2A37 }
  CLR_YELLOW = TColor($0047E6FD);    { #FDE647 }
  CLR_TRAINING = TColor($00D6B9FF);  { #FFB9D6 }

{ ---------- Skalering (96 DPI -> skærm, High-DPI/Retina) ---------- }
function S96(ASize: Integer): Integer;

{ ---------- Farver ---------- }
function HexToColor(const AHex: String; ADefault: TColor): TColor;
function ColorToHex(AColor: TColor): String;
function ContrastTextColor(ABack: TColor): TColor;
function ShadeColor(AColor: TColor; APercent: Integer): TColor;

implementation

var
  GMeasure: TBitmap = nil;

function S96(ASize: Integer): Integer;
begin
  Result := MulDiv(ASize, Screen.PixelsPerInch, 96);
end;

{ Delt off-screen lærred til tekstmåling (oprettes ved første brug). }
function MeasureCanvas: TCanvas;
begin
  if GMeasure = nil then
  begin
    GMeasure := TBitmap.Create;
    GMeasure.SetSize(4, 4);
  end;
  Result := GMeasure.Canvas;
end;

{ ------------------------------------------------------------------------------
  Farver
  ------------------------------------------------------------------------------ }

function HexToColor(const AHex: String; ADefault: TColor): TColor;
var
  S: String;
  V: Integer;
begin
  S := Trim(AHex);
  if (S <> '') and (S[1] = '#') then
    Delete(S, 1, 1);
  if (Length(S) <> 6) or not TryStrToInt('$' + S, V) then
    Exit(ADefault);
  { #RRGGBB -> TColor ($00BBGGRR) }
  Result := RGBToColor((V shr 16) and $FF, (V shr 8) and $FF, V and $FF);
end;

function ColorToHex(AColor: TColor): String;
var
  C: TColor;
begin
  C := ColorToRGB(AColor);
  Result := Format('#%.2X%.2X%.2X', [Red(C), Green(C), Blue(C)]);
end;

function ContrastTextColor(ABack: TColor): TColor;
var
  C: TColor;
begin
  C := ColorToRGB(ABack);
  { Opfattet lysstyrke (ITU-R BT.601) afgør sort eller hvid tekst. }
  if (Red(C) * 299 + Green(C) * 587 + Blue(C) * 114) div 1000 > 150 then
    Result := clBlack
  else
    Result := clWhite;
end;

function ShadeColor(AColor: TColor; APercent: Integer): TColor;
var
  C: TColor;
  function Adj(V: Integer): Integer;
  begin
    if APercent >= 0 then
      Result := V + (255 - V) * APercent div 100
    else
      Result := V + V * APercent div 100;
    Result := EnsureRange(Result, 0, 255);
  end;
begin
  C := ColorToRGB(AColor);
  Result := RGBToColor(Adj(Red(C)), Adj(Green(C)), Adj(Blue(C)));
end;

{ ------------------------------------------------------------------------------
  TTouchButton
  ------------------------------------------------------------------------------ }

constructor TTouchButton.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  ControlStyle := ControlStyle + [csClickEvents, csCaptureMouse, csOpaque] - [csDoubleClicks];
  TabStop := True;
  FTextColor := clWhite;
  FFaceColor := CLR_BLUE;
  BorderSpacing.Around := S96(6);
  SetKind(tbkNormal);
end;

procedure TTouchButton.SetKind(AValue: TTouchButtonKind);
var
  MinW, MinH: Integer;
begin
  FKind := AValue;
  MinW := 48;
  MinH := 48;
  case AValue of
    tbkProduct: begin MinW := 96; MinH := 80; end;
    tbkPayment: begin MinW := 120; MinH := 72; end;
    tbkKey: begin MinW := 56; MinH := 56; end;
  end;
  case AValue of
    tbkNormal, tbkKey: FFaceColor := CLR_DARKBLUE;
    tbkProduct: FFaceColor := CLR_BLUE;
    tbkPayment, tbkSuccess: FFaceColor := CLR_GREEN;
    tbkAction: FFaceColor := CLR_GREY;
    tbkDanger: FFaceColor := CLR_RED;
  end;
  FTextColor := ContrastTextColor(FFaceColor);
  Constraints.MinWidth := S96(MinW);
  Constraints.MinHeight := S96(MinH);
  Font.Size := IfThen(AValue in [tbkPayment, tbkKey], 14, 11);
  Font.Style := [fsBold];
  Invalidate;
end;

procedure TTouchButton.SetFaceColor(AValue: TColor);
begin
  FFaceColor := AValue;
  FTextColor := ContrastTextColor(AValue);
  Invalidate;
end;

procedure TTouchButton.SetSubCaption(const AValue: String);
begin
  FSubCaption := AValue;
  Invalidate;
end;

procedure TTouchButton.SetChecked(AValue: Boolean);
begin
  FChecked := AValue;
  Invalidate;
end;

procedure TTouchButton.RealSetText(const AValue: TCaption);
begin
  inherited RealSetText(AValue);
  InvalidatePreferredSize;
  Invalidate;
end;

procedure TTouchButton.CalculatePreferredSize(var PreferredWidth, PreferredHeight: Integer;
  WithThemeSpace: Boolean);
begin
  { Måling på en delt off-screen bitmap, så kontrollen ikke behøver et håndtag. }
  MeasureCanvas.Font.Assign(Font);
  PreferredWidth := Max(Constraints.MinWidth, MeasureCanvas.TextWidth(Caption) + S96(28));
  PreferredHeight := Max(Constraints.MinHeight, MeasureCanvas.TextHeight('Åg') + S96(24));
end;

procedure TTouchButton.Paint;
var
  R, SubR: TRect;
  Face: TColor;
  Style: TTextStyle;
  Radius: Integer;
begin
  R := ClientRect;
  { Baggrund som forælderen, så de runde hjørner ikke efterlader artefakter. }
  Canvas.Brush.Color := Parent.Brush.Color;
  Canvas.FillRect(R);
  Face := FFaceColor;
  if not Enabled then
    Face := clSilver
  else if FDown then
    Face := ShadeColor(Face, -25)
  else if FHover then
    Face := ShadeColor(Face, 12);
  Radius := S96(10);
  Canvas.Brush.Color := Face;
  if FChecked then
  begin
    Canvas.Pen.Color := CLR_YELLOW;
    Canvas.Pen.Width := S96(4);
  end
  else
  begin
    Canvas.Pen.Color := ShadeColor(Face, -20);
    Canvas.Pen.Width := 1;
  end;
  Canvas.RoundRect(R.Left + 1, R.Top + 1, R.Right - 1, R.Bottom - 1, Radius, Radius);
  Canvas.Pen.Width := 1;

  Style := Default(TTextStyle);
  Style.Alignment := taCenter;
  Style.Layout := tlCenter;
  Style.Wordbreak := True;
  Style.SingleLine := False;
  Style.Clipping := True;
  Style.Opaque := False;
  Canvas.Font.Assign(Font);
  if Enabled then
    Canvas.Font.Color := FTextColor
  else
    Canvas.Font.Color := clGray;
  InflateRect(R, -S96(6), -S96(4));
  if FSubCaption <> '' then
  begin
    SubR := R;
    SubR.Top := R.Bottom - Canvas.TextHeight('Åg');
    R.Bottom := SubR.Top;
    Canvas.TextRect(R, R.Left, R.Top, Caption, Style);
    Canvas.Font.Style := [];
    Canvas.Font.Size := Max(8, Font.Size - 2);
    Canvas.TextRect(SubR, SubR.Left, SubR.Top, FSubCaption, Style);
  end
  else
    Canvas.TextRect(R, R.Left, R.Top, Caption, Style);
end;

procedure TTouchButton.Click;
var
  F: TCustomForm;
begin
  if FToggle then
    SetChecked(not FChecked);
  inherited Click;
  if FModalResult <> mrNone then
  begin
    F := GetParentForm(Self);
    if F <> nil then
      F.ModalResult := FModalResult;
  end;
end;

procedure TTouchButton.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  if Button = mbLeft then
  begin
    FDown := True;
    Invalidate;
  end;
  inherited MouseDown(Button, Shift, X, Y);
end;

procedure TTouchButton.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  FDown := False;
  Invalidate;
  inherited MouseUp(Button, Shift, X, Y);
end;

procedure TTouchButton.MouseEnter;
begin
  FHover := True;
  Invalidate;
  inherited MouseEnter;
end;

procedure TTouchButton.MouseLeave;
begin
  FHover := False;
  FDown := False;
  Invalidate;
  inherited MouseLeave;
end;

procedure TTouchButton.KeyDown(var Key: Word; Shift: TShiftState);
begin
  { Kun mellemrum aktiverer: Enter er reserveret til USB HID-scanneren. }
  if (Key = VK_SPACE) and Enabled then
  begin
    Key := 0;
    Click;
  end
  else
    inherited KeyDown(Key, Shift);
end;

{ ------------------------------------------------------------------------------
  TTouchNumpad
  ------------------------------------------------------------------------------ }

constructor TTouchNumpad.Create(AOwner: TComponent);
const
  KEYS: array[0..14] of String = ('7', '8', '9', '4', '5', '6', '1', '2', '3',
    '0', '00', ',', 'Slet', 'C', 'OK');
var
  I: Integer;
  B: TTouchButton;
begin
  inherited Create(AOwner);
  BevelOuter := bvNone;
  FAllowComma := True;
  ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  ChildSizing.ControlsPerLine := 3;
  ChildSizing.EnlargeHorizontal := crsHomogenousChildResize;
  ChildSizing.EnlargeVertical := crsHomogenousChildResize;
  ChildSizing.HorizontalSpacing := S96(4);
  ChildSizing.VerticalSpacing := S96(4);
  for I := 0 to High(KEYS) do
  begin
    B := TTouchButton.Create(Self);
    B.Kind := tbkKey;
    B.BorderSpacing.Around := 0;
    B.Caption := KEYS[I];
    if KEYS[I] = 'OK' then
      B.FaceColor := CLR_GREEN
    else if (KEYS[I] = 'Slet') or (KEYS[I] = 'C') then
      B.FaceColor := CLR_GREY;
    B.TabStop := False;
    B.OnClick := @KeyClick;
    B.Parent := Self;
  end;
  Constraints.MinWidth := S96(3 * 60);
  Constraints.MinHeight := S96(5 * 60);
end;

procedure TTouchNumpad.KeyClick(Sender: TObject);
var
  K, S: String;
begin
  K := TTouchButton(Sender).Caption;
  if K = 'OK' then
  begin
    if Assigned(FOnOK) then
      FOnOK(Self);
    Exit;
  end;
  if FTarget = nil then
    Exit;
  S := FTarget.Text;
  if FTarget.SelLength = Length(S) then
    S := '';  { hele teksten markeret = overskriv }
  if K = 'Slet' then
    Delete(S, Length(S), 1)
  else if K = 'C' then
    S := ''
  else if K = ',' then
  begin
    if FAllowComma and (Pos(',', S) = 0) then
    begin
      if S = '' then
        S := '0';
      S := S + ',';
    end;
  end
  else
    S := S + K;
  FTarget.Text := S;
  FTarget.SelStart := Length(S);
  FTarget.SelLength := 0;
end;

{ ------------------------------------------------------------------------------
  TTouchGrid
  ------------------------------------------------------------------------------ }

constructor TTouchGrid.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  DefaultRowHeight := S96(44);
  FixedCols := 0;
  RowCount := 1;
  FixedRows := 1;
  Options := Options + [goRowSelect, goColSizing, goThumbTracking] - [goRangeSelect, goEditing];
  Font.Size := 11;
  AutoFillColumns := False;
  ScrollBars := ssAutoBoth;
  BorderSpacing.Around := S96(4);
end;

function TTouchGrid.GetRowID(ARow: Integer): Int64;
begin
  if (ARow >= 0) and (ARow <= High(FRowIDs)) then
    Result := FRowIDs[ARow]
  else
    Result := 0;
end;

function TTouchGrid.GetRowColor(ARow: Integer): TColor;
begin
  if (ARow >= 0) and (ARow <= High(FRowColors)) then
    Result := FRowColors[ARow]
  else
    Result := clNone;
end;

procedure TTouchGrid.SetRowColor(ARow: Integer; AColor: TColor);
begin
  if ARow >= Length(FRowColors) then
    SetLength(FRowColors, ARow + 1);
  if ARow >= 0 then
    FRowColors[ARow] := AColor;
  Invalidate;
end;

procedure TTouchGrid.PrepareCanvas(aCol, aRow: Integer; aState: TGridDrawState);
begin
  inherited PrepareCanvas(aCol, aRow, aState);
  if (aRow >= FixedRows) and (aRow <= High(FRowColors)) and (FRowColors[aRow] <> clNone)
    and not (gdSelected in aState) then
  begin
    Canvas.Brush.Color := FRowColors[aRow];
    Canvas.Font.Color := ContrastTextColor(FRowColors[aRow]);
  end;
end;

procedure TTouchGrid.SetHeaders(const AHeaders: array of String);
var
  I: Integer;
begin
  ColCount := Max(1, Length(AHeaders));
  for I := 0 to High(AHeaders) do
    Cells[I, 0] := AHeaders[I];
end;

procedure TTouchGrid.ClearRows;
begin
  RowCount := FixedRows;
  SetLength(FRowIDs, FixedRows);
  SetLength(FRowColors, FixedRows);
end;

function TTouchGrid.AddRow(const AValues: array of String; AID: Int64; AColor: TColor): Integer;
var
  I: Integer;
begin
  RowCount := RowCount + 1;
  Result := RowCount - 1;
  SetLength(FRowIDs, RowCount);
  SetLength(FRowColors, RowCount);
  FRowIDs[Result] := AID;
  FRowColors[Result] := AColor;
  for I := 0 to Min(High(AValues), ColCount - 1) do
    Cells[I, Result] := AValues[I];
end;

function TTouchGrid.SelectedID: Int64;
begin
  if (Row >= FixedRows) and (Row < RowCount) then
    Result := GetRowID(Row)
  else
    Result := 0;
end;

function TTouchGrid.SelectedText(ACol: Integer): String;
begin
  if (Row >= FixedRows) and (Row < RowCount) and (ACol < ColCount) then
    Result := Cells[ACol, Row]
  else
    Result := '';
end;

function TTouchGrid.SelectByID(AID: Int64): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := FixedRows to RowCount - 1 do
    if GetRowID(I) = AID then
    begin
      Row := I;
      Exit(True);
    end;
end;

procedure TTouchGrid.FitColumns;
begin
  AutoSizeColumns;
end;

finalization
  FreeAndNil(GMeasure);

end.

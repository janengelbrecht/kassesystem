{ ==============================================================================
  uTouchHelpers.pas — Fabriksfunktioner, touch-dialoger og tekstformatering
  SRS-POS-LZR-2026-V1.3 · [UI-ARC-001] [UI-TCH-001] [ARK-MOD-001] [ARK-SYS-005]

  Under-unit til uTouchControls. Alle fane-builders opretter deres kontroller
  gennem disse funktioner, som altid sætter Owner (Create(AOwner)) og Parent
  eksplicit og kun bruger Align, BorderSpacing og ChildSizing — aldrig faste
  Left/Top-koordinater ([UI-ARC-001]).
  Dialogerne (TouchInputText/-Amount/-Qty) bygges 100 % i kode med indbygget
  touch-numpad. Dato- og antalsfortolkning bruger DanishFormatSettings, så
  engelsk OS-locale aldrig giver punktum som decimaltegn ([ARK-SYS-005]).
  ============================================================================== }
unit uTouchHelpers;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Controls, Graphics, Forms, StdCtrls, ExtCtrls, Grids,
  Dialogs, uTypes, uMoneyTime, uTouchControls;

{ ---------- Fabriksfunktioner (Owner + Parent, kun Align/BorderSpacing) ---------- }
function NewPanel(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign; AColor: TColor = clDefault): TPanel;
function NewFlowPanel(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign = alTop): TPanel;
function NewGridPanel(AOwner: TComponent; AParent: TWinControl; AColumns: Integer; AAlign: TAlign = alTop): TPanel;
function NewLabel(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AAlign: TAlign = alTop; ABold: Boolean = False; ASize: Integer = 0): TLabel;
function NewEdit(AOwner: TComponent; AParent: TWinControl; const AHint: String = '';
  AAlign: TAlign = alTop): TEdit;
function NewLabeledEdit(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  const AText: String = ''): TEdit;
function NewLabeledCombo(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  const AItems: array of String): TComboBox;
function NewCheck(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AAlign: TAlign = alTop): TCheckBox;
function NewGroup(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AAlign: TAlign = alTop): TGroupBox;
function NewMemo(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign = alClient;
  AReadOnly: Boolean = True): TMemo;
function NewButton(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AKind: TTouchButtonKind; AOnClick: TNotifyEvent; AAlign: TAlign = alNone): TTouchButton;
function NewGrid(AOwner: TComponent; AParent: TWinControl; const AHeaders: array of String;
  AAlign: TAlign = alClient): TTouchGrid;
function NewScrollBox(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign = alClient): TScrollBox;

{ ---------- Dialoger og tekst ---------- }
procedure ShowInfo(const AText: String);
procedure ShowError(const AText: String);
function AskConfirm(const AText: String): Boolean;
function TouchInputText(const ATitle, APrompt: String; var AValue: String;
  APassword: Boolean = False; ANumeric: Boolean = False): Boolean;
function TouchInputAmount(const ATitle, APrompt: String; var AOre: Int64): Boolean;
function TouchInputQty(const ATitle, APrompt: String; var AQty: Double): Boolean;
{ 'dd-mm-yyyy' -> 'yyyy-mm-dd' (False ved ugyldig dato). }
function DanishDateToIso(const AText: String; out AIso: String): Boolean;
function ParseQty(const AText: String; out AQty: Double): Boolean;
function FormatQty(AQty: Double): String;

implementation

{ ------------------------------------------------------------------------------
  Fabriksfunktioner
  ------------------------------------------------------------------------------ }

function NewPanel(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign; AColor: TColor): TPanel;
begin
  Result := TPanel.Create(AOwner);
  Result.BevelOuter := bvNone;
  Result.Caption := '';
  Result.Align := AAlign;
  if AColor <> clDefault then
  begin
    Result.ParentColor := False;
    Result.Color := AColor;
  end;
  Result.Parent := AParent;
end;

function NewFlowPanel(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign): TPanel;
begin
  Result := NewPanel(AOwner, AParent, AAlign);
  Result.AutoSize := True;
  Result.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  Result.ChildSizing.ControlsPerLine := 100;
end;

function NewGridPanel(AOwner: TComponent; AParent: TWinControl; AColumns: Integer; AAlign: TAlign): TPanel;
begin
  Result := NewPanel(AOwner, AParent, AAlign);
  Result.AutoSize := AAlign in [alTop, alBottom];
  Result.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  Result.ChildSizing.ControlsPerLine := AColumns;
  Result.ChildSizing.EnlargeHorizontal := crsHomogenousChildResize;
  if AAlign = alClient then
    Result.ChildSizing.EnlargeVertical := crsHomogenousChildResize;
end;

function NewLabel(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AAlign: TAlign; ABold: Boolean; ASize: Integer): TLabel;
begin
  Result := TLabel.Create(AOwner);
  Result.Caption := ACaption;
  Result.Align := AAlign;
  Result.WordWrap := AAlign in [alTop, alBottom, alClient];
  Result.BorderSpacing.Around := S96(4);
  if ABold then
    Result.Font.Style := [fsBold];
  if ASize > 0 then
    Result.Font.Size := ASize;
  Result.Parent := AParent;
end;

function NewEdit(AOwner: TComponent; AParent: TWinControl; const AHint: String; AAlign: TAlign): TEdit;
begin
  Result := TEdit.Create(AOwner);
  Result.Align := AAlign;
  Result.TextHint := AHint;
  Result.Font.Size := 13;
  Result.BorderSpacing.Around := S96(4);
  Result.Parent := AParent;
end;

function NewLabeledEdit(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  const AText: String): TEdit;
var
  Row: TPanel;
  L: TLabel;
begin
  Row := NewPanel(AOwner, AParent, alTop);
  Row.AutoSize := True;
  L := NewLabel(AOwner, Row, ACaption, alLeft);
  L.Constraints.MinWidth := S96(190);
  L.Layout := tlCenter;
  Result := NewEdit(AOwner, Row, '', alClient);
  Result.Text := AText;
end;

function NewLabeledCombo(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  const AItems: array of String): TComboBox;
var
  Row: TPanel;
  L: TLabel;
  I: Integer;
begin
  Row := NewPanel(AOwner, AParent, alTop);
  Row.AutoSize := True;
  L := NewLabel(AOwner, Row, ACaption, alLeft);
  L.Constraints.MinWidth := S96(190);
  L.Layout := tlCenter;
  Result := TComboBox.Create(AOwner);
  Result.Style := csDropDownList;
  Result.Align := alClient;
  Result.Font.Size := 13;
  Result.BorderSpacing.Around := S96(4);
  for I := 0 to High(AItems) do
    Result.Items.Add(AItems[I]);
  if Result.Items.Count > 0 then
    Result.ItemIndex := 0;
  Result.Parent := Row;
end;

function NewCheck(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AAlign: TAlign): TCheckBox;
begin
  Result := TCheckBox.Create(AOwner);
  Result.Caption := ACaption;
  Result.Align := AAlign;
  Result.Font.Size := 12;
  Result.BorderSpacing.Around := S96(6);
  Result.Parent := AParent;
end;

function NewGroup(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AAlign: TAlign): TGroupBox;
begin
  Result := TGroupBox.Create(AOwner);
  Result.Caption := ACaption;
  Result.Align := AAlign;
  Result.AutoSize := AAlign in [alTop, alBottom];
  Result.BorderSpacing.Around := S96(6);
  Result.ChildSizing.TopBottomSpacing := S96(4);
  Result.Parent := AParent;
end;

function NewMemo(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign; AReadOnly: Boolean): TMemo;
begin
  Result := TMemo.Create(AOwner);
  Result.Align := AAlign;
  Result.ReadOnly := AReadOnly;
  Result.ScrollBars := ssAutoBoth;
  Result.WordWrap := False;
  Result.Font.Name := 'Courier New';
  Result.Font.Size := 10;
  Result.BorderSpacing.Around := S96(4);
  Result.Parent := AParent;
end;

function NewButton(AOwner: TComponent; AParent: TWinControl; const ACaption: String;
  AKind: TTouchButtonKind; AOnClick: TNotifyEvent; AAlign: TAlign): TTouchButton;
begin
  Result := TTouchButton.Create(AOwner);
  Result.Kind := AKind;
  Result.Caption := ACaption;
  Result.Align := AAlign;
  Result.OnClick := AOnClick;
  Result.Parent := AParent;
end;

function NewGrid(AOwner: TComponent; AParent: TWinControl; const AHeaders: array of String;
  AAlign: TAlign): TTouchGrid;
begin
  Result := TTouchGrid.Create(AOwner);
  Result.Align := AAlign;
  Result.SetHeaders(AHeaders);
  Result.Parent := AParent;
end;

function NewScrollBox(AOwner: TComponent; AParent: TWinControl; AAlign: TAlign): TScrollBox;
begin
  Result := TScrollBox.Create(AOwner);
  Result.Align := AAlign;
  Result.BorderStyle := bsNone;
  Result.HorzScrollBar.Visible := False;
  Result.VertScrollBar.Tracking := True;
  Result.Parent := AParent;
end;

{ ------------------------------------------------------------------------------
  Dialoger
  ------------------------------------------------------------------------------ }

procedure ShowInfo(const AText: String);
begin
  MessageDlg(APP_NAME, AText, mtInformation, [mbOK], 0);
end;

procedure ShowError(const AText: String);
begin
  MessageDlg(APP_NAME, AText, mtError, [mbOK], 0);
end;

function AskConfirm(const AText: String): Boolean;
begin
  Result := MessageDlg(APP_NAME, AText, mtConfirmation, [mbYes, mbNo], 0) = mrYes;
end;

{ Kodebaseret indtastningsdialog med valgfri touch-numpad. }
function TouchInputText(const ATitle, APrompt: String; var AValue: String;
  APassword: Boolean; ANumeric: Boolean): Boolean;
var
  F: TForm;
  E: TEdit;
  Pad: TTouchNumpad;
  Bar: TPanel;
  B: TTouchButton;
begin
  F := TForm.CreateNew(nil);
  try
    F.Caption := ATitle;
    F.Position := poScreenCenter;
    F.BorderStyle := bsDialog;
    F.Width := S96(420);
    F.Height := S96(IfThen(ANumeric, 560, 230));
    NewLabel(F, F, APrompt, alTop, True, 12);
    E := NewEdit(F, F, '', alTop);
    E.Text := AValue;
    if APassword then
      E.PasswordChar := '*';
    Bar := NewGridPanel(F, F, 2, alBottom);
    B := NewButton(F, Bar, 'Annuller', tbkAction, nil);
    B.ModalResult := mrCancel;
    B := NewButton(F, Bar, 'OK', tbkSuccess, nil);
    B.ModalResult := mrOK;
    if ANumeric then
    begin
      Pad := TTouchNumpad.Create(F);
      Pad.Align := alClient;
      Pad.BorderSpacing.Around := S96(6);
      Pad.Target := E;
      Pad.OnOK := nil;
      Pad.Parent := F;
      Pad.AllowComma := not APassword;
    end;
    F.ActiveControl := E;
    E.SelectAll;
    Result := F.ShowModal = mrOK;
    if Result then
      AValue := Trim(E.Text);
  finally
    F.Free;
  end;
end;

function TouchInputAmount(const ATitle, APrompt: String; var AOre: Int64): Boolean;
var
  S: String;
  V: Int64;
begin
  S := FormatOre(AOre);
  repeat
    Result := TouchInputText(ATitle, APrompt, S, False, True);
    if not Result then
      Exit;
    if ParseOre(S, V) and (V >= 0) then
    begin
      AOre := V;
      Exit(True);
    end;
    ShowError('Ugyldigt beløb: "' + S + '". Brug formatet 123,45.');
  until False;
end;

function TouchInputQty(const ATitle, APrompt: String; var AQty: Double): Boolean;
var
  S: String;
  V: Double;
begin
  S := FormatQty(AQty);
  repeat
    Result := TouchInputText(ATitle, APrompt, S, False, True);
    if not Result then
      Exit;
    if ParseQty(S, V) then
    begin
      AQty := V;
      Exit(True);
    end;
    ShowError('Ugyldigt antal: "' + S + '".');
  until False;
end;

function DanishDateToIso(const AText: String; out AIso: String): Boolean;
var
  D: TDateTime;
begin
  Result := TryStrToDate(Trim(AText), D, DanishFormatSettings);
  if Result then
    AIso := FormatDateTime('yyyy-mm-dd', D)
  else
    AIso := '';
end;

function ParseQty(const AText: String; out AQty: Double): Boolean;
begin
  Result := TryStrToFloat(StringReplace(Trim(AText), '.', ',', [rfReplaceAll]), AQty,
    DanishFormatSettings);
end;

function FormatQty(AQty: Double): String;
begin
  Result := FormatFloat('0.###', AQty, DanishFormatSettings);
end;

end.

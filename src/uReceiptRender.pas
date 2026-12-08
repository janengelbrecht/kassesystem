{ ==============================================================================
  uReceiptRender.pas — Rendering af TReceiptDocument til tekst, HTML og TCanvas
  SRS-POS-LZR-2026-V1.3 · [FR-RPT-001] [FR-RPT-002] [UI-ARC-001] [ARK-MOD-001]

  Under-unit til uReceiptDesigner:
  - ReceiptDocumentToText: ren tekst i fast tegnbredde (log/diagnostik).
  - ReceiptDocumentToHTML: selvstændig HTML-kvittering med indlejrede PNG-
    billeder (pmNoneDigitalOnly / digital kvittering).
  - RenderReceiptDocument: High-DPI TCanvas-tegning (Bon-editorens TPaintBox
    og A4 via TPrinter.Canvas). AScale inkluderer kalderens GetCanvasScaleFactor,
    og 1-bit rasterbilleder tegnes som sorte løb, så de er skarpe i alle skalaer.
  ============================================================================== }
unit uReceiptRender;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Graphics, uTypes, uReceiptData, uDitherImaging;

function ReceiptDocumentToText(const ADoc: TReceiptDocument): String;
function ReceiptDocumentToHTML(const ADoc: TReceiptDocument): String;
function ReceiptDocumentHeight(const ADoc: TReceiptDocument; AScale: Double): Integer;
procedure RenderReceiptDocument(ACanvas: TCanvas; const AOrigin: TPoint; const ADoc: TReceiptDocument;
  AScale: Double);

implementation

function ReceiptDocumentToText(const ADoc: TReceiptDocument): String;
var
  I: Integer;
  SB: TStringList;
begin
  SB := TStringList.Create;
  try
    for I := 0 to High(ADoc.Lines) do
      case ADoc.Lines[I].Kind of
        rlText: SB.Add(AlignText(ADoc.Lines[I].Text, ADoc.Lines[I].Align, ADoc.CharsPerLine));
        rlImage: SB.Add(AlignText(Format('[grafik %dx%d]', [ADoc.Lines[I].Image.Width,
          ADoc.Lines[I].Image.Height]), raCenter, ADoc.CharsPerLine));
        rlFeed: SB.Add('');
      end;
    Result := SB.Text;
  finally
    SB.Free;
  end;
end;


function HTMLEscape(const S: String): String;
begin
  Result := StringReplace(S, '&', '&amp;', [rfReplaceAll]);
  Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
  Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
end;

function ReceiptDocumentToHTML(const ADoc: TReceiptDocument): String;
var
  I: Integer;
  L: TReceiptLine;
  Body: String;
begin
  { pmNoneDigitalOnly: selvstændig HTML-kvittering med indlejrede PNG-billeder. }
  Body := '';
  for I := 0 to High(ADoc.Lines) do
  begin
    L := ADoc.Lines[I];
    case L.Kind of
      rlText:
        if L.Bold then
          Body := Body + '<b>' + HTMLEscape(AlignText(L.Text, L.Align, ADoc.CharsPerLine)) +
            '</b>' + LineEnding
        else
          Body := Body + HTMLEscape(AlignText(L.Text, L.Align, ADoc.CharsPerLine)) + LineEnding;
      rlImage: Body := Body + '<div style="text-align:center"><img alt="" src="data:image/png;base64,' +
        BitsToPNGBase64(L.Image) + '"></div>';
      rlFeed: Body := Body + LineEnding;
    end;
  end;
  Result := '<!DOCTYPE html><html lang="da"><head><meta charset="utf-8"><title>Kvittering</title>' +
    '<meta name="viewport" content="width=device-width,initial-scale=1"></head>' +
    '<body style="background:#eee"><pre style="background:#fff;margin:1em auto;padding:1em;' +
    'max-width:' + IntToStr(ADoc.CharsPerLine) + 'ch;font:14px monospace">' + Body +
    '</pre></body></html>';
end;

function LineHeightPx(const ADoc: TReceiptDocument; const L: TReceiptLine): Integer;
begin
  case L.Kind of
    rlImage: Result := L.Image.Height + ADoc.LineSpacingPx;
    rlFeed: Result := 24;
  else
    Result := 24 + ADoc.LineSpacingPx;
    if ADoc.FontSize = rfsSmall then Result := 17 + ADoc.LineSpacingPx;
    if L.Large or (ADoc.FontSize = rfsLarge) then Result := 48 + ADoc.LineSpacingPx;
  end;
end;

function ReceiptDocumentHeight(const ADoc: TReceiptDocument; AScale: Double): Integer;
var
  I, H: Integer;
begin
  H := 16;
  for I := 0 to High(ADoc.Lines) do
    Inc(H, LineHeightPx(ADoc, ADoc.Lines[I]));
  Result := Round((H + 16) * AScale);
end;

procedure RenderReceiptDocument(ACanvas: TCanvas; const AOrigin: TPoint;
  const ADoc: TReceiptDocument; AScale: Double);
var
  I, X, Y, Run, PX, PY, CellW: Integer;
  L: TReceiptLine;
  T: String;
begin
  { Papir: hvid baggrund i fysisk bredde * skala (High-DPI: AScale inkl. canvas-faktor). }
  ACanvas.Brush.Style := bsSolid;
  ACanvas.Brush.Color := clWhite;
  ACanvas.Pen.Color := clSilver;
  ACanvas.Rectangle(AOrigin.X, AOrigin.Y, AOrigin.X + Round(ADoc.DotWidth * AScale),
    AOrigin.Y + ReceiptDocumentHeight(ADoc, AScale));
  ACanvas.Font.Name := 'Courier New';
  ACanvas.Font.Color := clBlack;
  CellW := Max(1, Round(ADoc.DotWidth * AScale / ADoc.CharsPerLine));
  PY := AOrigin.Y + Round(16 * AScale);
  for I := 0 to High(ADoc.Lines) do
  begin
    L := ADoc.Lines[I];
    if L.Kind = rlText then
    begin
      ACanvas.Font.Height := -Round(CellW / 0.6);
      if L.Large or (ADoc.FontSize = rfsLarge) then
        ACanvas.Font.Height := -Round(CellW / 0.6 * 1.8);
      if L.Bold then ACanvas.Font.Style := [fsBold] else ACanvas.Font.Style := [];
      ACanvas.Brush.Style := bsClear;
      T := AlignText(L.Text, L.Align, ADoc.CharsPerLine);
      ACanvas.TextOut(AOrigin.X, PY, T);
      ACanvas.Brush.Style := bsSolid;
    end
    else if L.Kind = rlImage then
    begin
      { Rækkevise sorte løb tegnes som rektangler (hurtigt og skarpt ved alle skalaer). }
      PX := AOrigin.X + Round(Max(0, ADoc.DotWidth - L.Image.Width) / 2 * AScale);
      ACanvas.Brush.Color := clBlack;
      for Y := 0 to L.Image.Height - 1 do
      begin
        X := 0;
        while X < L.Image.Width do
        begin
          if L.Image.Dark[Y * L.Image.Width + X] then
          begin
            Run := X;
            while (Run < L.Image.Width) and L.Image.Dark[Y * L.Image.Width + Run] do
              Inc(Run);
            ACanvas.FillRect(PX + Round(X * AScale), PY + Round(Y * AScale),
              PX + Round(Run * AScale), PY + Round((Y + 1) * AScale));
            X := Run;
          end
          else
            Inc(X);
        end;
      end;
      ACanvas.Brush.Color := clWhite;
    end;
    Inc(PY, Round(LineHeightPx(ADoc, L) * AScale));
  end;
end;

end.

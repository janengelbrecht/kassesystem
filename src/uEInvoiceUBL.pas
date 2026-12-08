{ ==============================================================================
  uEInvoiceUBL.pas — OIOUBL 2.1 / Peppol BIS 3.0 e-faktura (eksport + importparser)
  SRS-POS-LZR-2026-V1.3 · [FR-ACC-004] [ST-12] [ARK-MOD-001]

  Basisklasse for TExportReports (uExportReports) samt fælles XML-hjælpere.
  - ExportInvoiceUBL: UBL 2.1 <Invoice> fra et B2B-salg i electronic_journal
    (leverandør = foreningens CVR, kunde = købers CVR, momsspecifikation pr.
    linje, momsfrit pant som særskilt linje med kategori Z).
    OIOUBL: CustomizationID OIOUBL-2.01, EndpointID schemeID DK:CVR.
    Peppol BIS 3.0: EN16931/Peppol billing 3.0, EndpointID schemeID 0184.
  - ImportInvoiceUBL: navnerumsuafhængig DOM-parser (fcl-xml) for modtagne
    fakturaer; RegisterInvoiceAsExpense bogfører den som udlæg med XML-bilag.
  XML-tal bruger punktum (XML Schema decimal), aldrig dansk decimalkomma.
  ============================================================================== }
unit uEInvoiceUBL;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, DOM, XMLRead, uTypes, uMoneyTime, uDatabase, uOpsCatalog, uDatabaseOps,
  uReceiptData;

type
  TUBLProfile = (upOIOUBL21, upPeppolBIS3);

  TUBLInvoiceInfo = record
    Profile: TUBLProfile;
    InvoiceID, IssueDate, SupplierName, SupplierCVR, CustomerName: String;
    TaxExclusiveOre, TaxOre, PayableOre: Int64;
    LineCount: Integer;
  end;

  TEInvoiceUBL = class
  protected
    FOps: TDatabaseOps;
    FDB: TDatabaseManager;
  public
    constructor Create(AOps: TDatabaseOps); virtual;
    function ExportInvoiceUBL(const AReceiptNo: String; AProfile: TUBLProfile; const AFileName: String): String;
    function ImportInvoiceUBL(const AFileName: String): TUBLInvoiceInfo;
    function RegisterInvoiceAsExpense(const AInfo: TUBLInvoiceInfo; const AFileName: String;
      AAccountNo: Integer): Int64;
  end;

var
  { Invariant talformat til XML (punktum som decimaltegn). }
  XmlFS: TFormatSettings;

function XmlEsc(const S: String): String;
function OreToXml(AOre: Int64): String;
function ValidateXMLFile(const AFileName: String; out AError: String): Boolean;

function Tag(const AName, AValue: String): String;
procedure SaveText(const AText, AFileName: String);

implementation

function XmlEsc(const S: String): String;
begin
  Result := StringReplace(S, '&', '&amp;', [rfReplaceAll]);
  Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
  Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '&quot;', [rfReplaceAll]);
end;

function OreToXml(AOre: Int64): String;
begin
  Result := Format('%d.%.2d', [Abs(AOre) div 100, Abs(AOre) mod 100]);
  if AOre < 0 then
    Result := '-' + Result;
end;

function Tag(const AName, AValue: String): String;
begin
  Result := '<' + AName + '>' + XmlEsc(AValue) + '</' + AName + '>';
end;

function ValidateXMLFile(const AFileName: String; out AError: String): Boolean;
var
  Doc: TXMLDocument;
begin
  AError := '';
  Doc := nil;
  try
    ReadXMLFile(Doc, AFileName);
    Result := Doc.DocumentElement <> nil;
  except
    on E: Exception do
    begin
      AError := E.Message;
      Result := False;
    end;
  end;
  Doc.Free;
end;

procedure SaveText(const AText, AFileName: String);
var
  SL: TStringList;
begin
  ForceDirectories(ExtractFilePath(ExpandFileName(AFileName)));
  SL := TStringList.Create;
  try
    SL.Text := AText;
    SL.WriteBOM := False;
    SL.SaveToFile(AFileName);
  finally
    SL.Free;
  end;
end;

constructor TEInvoiceUBL.Create(AOps: TDatabaseOps);
begin
  inherited Create;
  FOps := AOps;
  FDB := AOps.DB;
end;

function TEInvoiceUBL.ExportInvoiceUBL(const AReceiptNo: String; AProfile: TUBLProfile;
  const AFileName: String): String;
var
  D: TReceiptData;
  X, Scheme, Lines, Cat: String;
  I: Integer;
  Net, Vat, NetTotal, VatTotal, LineNet: Int64;
begin
  D := ReceiptDataFromJournal(FDB, AReceiptNo);
  if D.Kind <> rkSale then
    raise EPOSOperationError.Create('E-faktura kan kun dannes for et gennemført salg.');
  if not D.Buyer.IsB2B then
    raise EPOSOperationError.Create('Salget har ingen B2B-køber (CVR).');
  if AProfile = upPeppolBIS3 then Scheme := '0184' else Scheme := 'DK:CVR';
  Lines := '';
  NetTotal := 0;
  VatTotal := 0;
  for I := 0 to High(D.Items) do
  begin
    LineNet := CartItemLineOre(D.Items[I]) - CartItemVatOre(D.Items[I]);
    Inc(NetTotal, LineNet);
    Inc(VatTotal, CartItemVatOre(D.Items[I]));
    if D.Items[I].VatRate > 0 then Cat := 'S' else Cat := 'Z';
    Lines := Lines + '<cac:InvoiceLine>' + Tag('cbc:ID', IntToStr(I + 1)) +
      '<cbc:InvoicedQuantity unitCode="EA">' + FormatFloat('0.###', D.Items[I].Qty, XmlFS) + '</cbc:InvoicedQuantity>' +
      '<cbc:LineExtensionAmount currencyID="DKK">' + OreToXml(LineNet) + '</cbc:LineExtensionAmount>' +
      '<cac:Item>' + Tag('cbc:Name', D.Items[I].Name) + '<cac:SellersItemIdentification>' + Tag('cbc:ID',
      D.Items[I].SKU) + '</cac:SellersItemIdentification><cac:ClassifiedTaxCategory>' + Tag('cbc:ID', Cat) +
      Tag('cbc:Percent', OreToXml(Round(D.Items[I].VatRate * 10000))) +
      '<cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:ClassifiedTaxCategory></cac:Item>' +
      '<cac:Price><cbc:PriceAmount currencyID="DKK">' + OreToXml(Round(LineNet / D.Items[I].Qty)) +
      '</cbc:PriceAmount></cac:Price></cac:InvoiceLine>';
    if D.Items[I].DepositOre <> 0 then
    begin
      Inc(NetTotal, CartItemDepositOre(D.Items[I]));
      Lines := Lines + '<cac:InvoiceLine>' + Tag('cbc:ID', IntToStr(I + 1) + '-P') +
        '<cbc:InvoicedQuantity unitCode="EA">' + FormatFloat('0.###', D.Items[I].Qty, XmlFS) + '</cbc:InvoicedQuantity>' +
        '<cbc:LineExtensionAmount currencyID="DKK">' + OreToXml(CartItemDepositOre(D.Items[I])) +
        '</cbc:LineExtensionAmount><cac:Item>' + Tag('cbc:Name', 'Pant ' + D.Items[I].Name) +
        '<cac:ClassifiedTaxCategory><cbc:ID>Z</cbc:ID><cbc:Percent>0.00</cbc:Percent><cac:TaxScheme>' +
        '<cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:ClassifiedTaxCategory></cac:Item><cac:Price>' +
        '<cbc:PriceAmount currencyID="DKK">' + OreToXml(D.Items[I].DepositOre) + '</cbc:PriceAmount></cac:Price>' +
        '</cac:InvoiceLine>';
    end;
  end;
  Net := NetTotal;
  Vat := VatTotal;
  X := '<?xml version="1.0" encoding="UTF-8"?>' +
    '<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2" ' +
    'xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" ' +
    'xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">';
  if AProfile = upPeppolBIS3 then
    X := X + Tag('cbc:CustomizationID', 'urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0') +
      Tag('cbc:ProfileID', 'urn:fdc:peppol.eu:2017:poacc:billing:01:1.0')
  else
    X := X + Tag('cbc:UBLVersionID', '2.0') + Tag('cbc:CustomizationID', 'OIOUBL-2.01') +
      Tag('cbc:ProfileID', 'urn:www.nesubl.eu:profiles:profile5:ver2.0');
  X := X + Tag('cbc:ID', D.ReceiptNo) + Tag('cbc:IssueDate', Copy(D.Timestamp, 1, 10)) +
    Tag('cbc:InvoiceTypeCode', '380') + Tag('cbc:DocumentCurrencyCode', 'DKK') +
    '<cac:AccountingSupplierParty><cac:Party><cbc:EndpointID schemeID="' + Scheme + '">' +
    XmlEsc(D.CompanyCVR) + '</cbc:EndpointID><cac:PartyName>' + Tag('cbc:Name', D.CompanyName) +
    '</cac:PartyName><cac:PostalAddress>' + Tag('cbc:StreetName', D.CompanyAddress) +
    '<cac:Country><cbc:IdentificationCode>DK</cbc:IdentificationCode></cac:Country></cac:PostalAddress>' +
    '<cac:PartyTaxScheme>' + Tag('cbc:CompanyID', 'DK' + D.CompanyCVR) +
    '<cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:PartyTaxScheme><cac:PartyLegalEntity>' +
    Tag('cbc:RegistrationName', D.CompanyName) + Tag('cbc:CompanyID', D.CompanyCVR) +
    '</cac:PartyLegalEntity></cac:Party></cac:AccountingSupplierParty>' +
    '<cac:AccountingCustomerParty><cac:Party><cbc:EndpointID schemeID="' + Scheme + '">' +
    XmlEsc(D.Buyer.CVR) + '</cbc:EndpointID><cac:PartyName>' + Tag('cbc:Name', D.Buyer.CompanyName) +
    '</cac:PartyName><cac:PartyLegalEntity>' + Tag('cbc:RegistrationName', D.Buyer.CompanyName) +
    Tag('cbc:CompanyID', D.Buyer.CVR) + '</cac:PartyLegalEntity></cac:Party></cac:AccountingCustomerParty>' +
    '<cac:TaxTotal><cbc:TaxAmount currencyID="DKK">' + OreToXml(Vat) + '</cbc:TaxAmount>' +
    '<cac:TaxSubtotal><cbc:TaxableAmount currencyID="DKK">' + OreToXml(Net - D.DepositOre) +
    '</cbc:TaxableAmount><cbc:TaxAmount currencyID="DKK">' + OreToXml(Vat) + '</cbc:TaxAmount>' +
    '<cac:TaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>25.00</cbc:Percent><cac:TaxScheme><cbc:ID>VAT</cbc:ID>' +
    '</cac:TaxScheme></cac:TaxCategory></cac:TaxSubtotal></cac:TaxTotal>' +
    '<cac:LegalMonetaryTotal><cbc:LineExtensionAmount currencyID="DKK">' + OreToXml(Net) +
    '</cbc:LineExtensionAmount><cbc:TaxExclusiveAmount currencyID="DKK">' + OreToXml(Net) +
    '</cbc:TaxExclusiveAmount><cbc:TaxInclusiveAmount currencyID="DKK">' + OreToXml(Net + Vat) +
    '</cbc:TaxInclusiveAmount><cbc:PayableAmount currencyID="DKK">' + OreToXml(D.TotalOre) +
    '</cbc:PayableAmount></cac:LegalMonetaryTotal>' + Lines + '</Invoice>';
  Result := AFileName;
  if Result = '' then
    Result := GetExportDir + 'efaktura' + PathDelim + AReceiptNo + '.xml';
  SaveText(X, Result);
end;

{ ---------------- UBL-import (DOM, navnerumsuafhængig) ---------------- }

function LocalName(N: TDOMNode): String;
var
  P: Integer;
begin
  Result := String(N.NodeName);
  P := Pos(':', Result);
  if P > 0 then
    Result := Copy(Result, P + 1, MaxInt);
end;

function ChildNamed(AParent: TDOMNode; const AName: String): TDOMNode;
var
  N: TDOMNode;
begin
  Result := nil;
  if AParent = nil then
    Exit;
  N := AParent.FirstChild;
  while N <> nil do
  begin
    if (N.NodeType = ELEMENT_NODE) and (LocalName(N) = AName) then
      Exit(N);
    N := N.NextSibling;
  end;
end;

function PathText(AParent: TDOMNode; const APath: array of String): String;
var
  I: Integer;
  N: TDOMNode;
begin
  N := AParent;
  for I := 0 to High(APath) do
    N := ChildNamed(N, APath[I]);
  if N <> nil then Result := Trim(String(N.TextContent)) else Result := '';
end;

function XmlAmount(const S: String): Int64;
begin
  if not ParseOre(S, Result) then
    Result := 0;
end;

function TEInvoiceUBL.ImportInvoiceUBL(const AFileName: String): TUBLInvoiceInfo;
var
  Doc: TXMLDocument;
  Root, N: TDOMNode;
begin
  Result := Default(TUBLInvoiceInfo);
  ReadXMLFile(Doc, AFileName);
  try
    Root := Doc.DocumentElement;
    if (Root = nil) or (LocalName(Root) <> 'Invoice') then
      raise EPOSOperationError.Create('Filen er ikke en UBL-faktura (<Invoice>).');
    if Pos('peppol', LowerCase(PathText(Root, ['CustomizationID']))) > 0 then
      Result.Profile := upPeppolBIS3
    else
      Result.Profile := upOIOUBL21;
    Result.InvoiceID := PathText(Root, ['ID']);
    Result.IssueDate := PathText(Root, ['IssueDate']);
    Result.SupplierName := PathText(Root, ['AccountingSupplierParty', 'Party', 'PartyName', 'Name']);
    Result.SupplierCVR := PathText(Root, ['AccountingSupplierParty', 'Party', 'PartyLegalEntity', 'CompanyID']);
    if Result.SupplierCVR = '' then
      Result.SupplierCVR := PathText(Root, ['AccountingSupplierParty', 'Party', 'EndpointID']);
    Result.CustomerName := PathText(Root, ['AccountingCustomerParty', 'Party', 'PartyName', 'Name']);
    Result.TaxOre := XmlAmount(PathText(Root, ['TaxTotal', 'TaxAmount']));
    Result.TaxExclusiveOre := XmlAmount(PathText(Root, ['LegalMonetaryTotal', 'TaxExclusiveAmount']));
    Result.PayableOre := XmlAmount(PathText(Root, ['LegalMonetaryTotal', 'PayableAmount']));
    N := Root.FirstChild;
    while N <> nil do
    begin
      if (N.NodeType = ELEMENT_NODE) and (LocalName(N) = 'InvoiceLine') then
        Inc(Result.LineCount);
      N := N.NextSibling;
    end;
  finally
    Doc.Free;
  end;
end;

function TEInvoiceUBL.RegisterInvoiceAsExpense(const AInfo: TUBLInvoiceInfo; const AFileName: String;
  AAccountNo: Integer): Int64;
begin
  { Modtaget e-faktura bogføres som udlæg med XML-filen som 5-års bilag. }
  Result := FOps.AddExpense(AInfo.SupplierName, 'E-faktura ' + AInfo.InvoiceID + ' (CVR ' +
    AInfo.SupplierCVR + ')', AInfo.PayableOre, AInfo.TaxOre, AAccountNo, AFileName);
end;

initialization
  XmlFS := DefaultFormatSettings;
  XmlFS.DecimalSeparator := '.';
  XmlFS.ThousandSeparator := #0;

end.

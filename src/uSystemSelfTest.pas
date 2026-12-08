{ ==============================================================================
  uSystemSelfTest.pas — TSystemSelfTest: automatiseret systemtjek af 15 delsystemer
  SRS-POS-LZR-2026-V1.3 · [FR-TEC-001] [ST-01..ST-15] [NFR-PRF-001]

  Samler alle kontroller fra Fase 1–4 i én struktureret liste af
  TSelfTestItemResult (testkode, modul, beskrivelse, bestået, svartid i ms,
  detaljer). Kontrollerne afvikles i isolerede temp-databaser:
    uSelfTestCore   : ST-01..ST-10 (datalag, sikkerhed, kryptografi, backup)
    uSelfTestPhase3 : ST-13/ST-14 (QR/Code-128, HID, MobilePay, mobilscanner)
    uSelfTestPhase4 : ST-06/10/11/12/13/15 (import, X/Z, CSV, Excel, SAF-T,
                      OIOUBL/Peppol, Bon-editor, ESC/POS, kundedisplay)
  Hjælpekoder (HASH, CHAIN, SEC-AUT, FR-PAY, …) henføres til det delsystem,
  de verificerer. Et delsystem er bestået, når mindst én kontrol findes og
  ingen fejler. Bruges headless (CashRegisterPOS --selftest: exit 0/1) og
  visuelt fra Teknikermenuen (OnProgress + grøn/rød oversigt + rapporteksport).
  ============================================================================== }
unit uSystemSelfTest;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, uTypes, uMoneyTime, uSelfTestPhase3, uSelfTestCore, uSelfTestPhase4;

type
  TSelfTestProgressEvent = procedure(Sender: TObject; const AItem: TSelfTestItemResult) of object;
  TSelfTestProgressProc = procedure(const AItem: TSelfTestItemResult);

  TSelfTestSubsystem = record
    Code, Module, Title: String;
  end;

  TSystemSelfTest = class
  private
    FResults: TSelfTestResults;
    FTmpDir: String;
    FLastTick, FStartTick, FTotalMs: QWord;
    FOnProgress: TSelfTestProgressEvent;
    FProgressProc: TSelfTestProgressProc;
    procedure RunGroup(const AGroupCode, AName: String; AStep: Integer);
  public
    constructor Create(const ATmpDir: String = '');
    { Afvikler samtlige kontroller og returnerer resultatlisten. }
    function Run: TSelfTestResults;
    procedure AddResult(const ARawCode, ADescription: String; APassed: Boolean; const ADetails: String);
    function FailureCount: Integer;
    function CheckCount(const ACode: String): Integer;
    function SubsystemPassed(const ACode: String): Boolean;
    function PassedSubsystemCount: Integer;
    procedure WriteReport(AList: TStrings);
    procedure SaveReport(const AFileName: String);
    property Results: TSelfTestResults read FResults;
    property TotalMs: QWord read FTotalMs;
    property TmpDir: String read FTmpDir;
    property OnProgress: TSelfTestProgressEvent read FOnProgress write FOnProgress;
    property ProgressProc: TSelfTestProgressProc read FProgressProc write FProgressProc;
  end;

const
  SELFTEST_SUBSYSTEMS: array[1..15] of TSelfTestSubsystem = (
    (Code: 'ST-01'; Module: 'uDatabase'; Title: 'SQLite WAL, foreign_keys og busy_timeout'),
    (Code: 'ST-02'; Module: 'uDatabaseSchema'; Title: 'Append-only triggers på electronic_journal'),
    (Code: 'ST-03'; Module: 'uDatabase'; Title: '5-års opbevaringslås'),
    (Code: 'ST-04'; Module: 'uCryptoOCES'; Title: 'Dansk normaltid CET/UTC+1 og urjustering'),
    (Code: 'ST-05'; Module: 'uCryptoOCES'; Title: 'OpenSSL 3, SHA-256 kæde og PKCS#12-signering'),
    (Code: 'ST-06'; Module: 'uOpsCatalog'; Title: 'Varer, opskrift/combo-lager og genbestilling'),
    (Code: 'ST-07'; Module: 'uOpsSales'; Title: 'Kontant, MobilePay og delbetaling i øre'),
    (Code: 'ST-08'; Module: 'uOpsSales'; Title: 'Hel og delvis returnering med lager'),
    (Code: 'ST-09'; Module: 'uOpsSales'; Title: 'Træningssalg og mellemregning isoleret'),
    (Code: 'ST-10'; Module: 'uExportAccounting'; Title: 'X-rapport og Z-rapport med kassedifference'),
    (Code: 'ST-11'; Module: 'uExportAccounting'; Title: 'Multi-regnskabs CSV med 0,00-balance'),
    (Code: 'ST-12'; Module: 'uExportReports'; Title: '5-faneblades Excel og SAF-T XML'),
    (Code: 'ST-13'; Module: 'uReceiptDesigner'; Title: 'Bon-editor, dithering, QR/Code-128, låst kerne'),
    (Code: 'ST-14'; Module: 'uScannerServer'; Title: 'HTTP/HTTPS mobilscanner-server og kø'),
    (Code: 'ST-15'; Module: 'uCustomerDisplay'; Title: 'Kundedisplay CP865, 2x20 og sekundær skærm'));

{ Henfører en rå kontrolkode (f.eks. 'CHAIN') til et ST-delsystem. }
function MapToSubsystem(const ARawCode: String): String;
function SubsystemIndex(const ACode: String): Integer;
{ Standard temp-mappe til systemtjekkets isolerede databaser (slutter med PathDelim). }
function DefaultSelfTestDir: String;

implementation

var
  GActiveTest: TSystemSelfTest = nil;

{ Fælles TSelfCheckProc, som alle under-units kalder. }
procedure CollectCheck(const ACode, ADescription: String; ACondition: Boolean; const ADetails: String);
begin
  if GActiveTest <> nil then
    GActiveTest.AddResult(ACode, ADescription, ACondition, ADetails);
end;

function MapToSubsystem(const ARawCode: String): String;
begin
  if Copy(ARawCode, 1, 3) = 'ST-' then
    Result := ARawCode
  else if (ARawCode = 'HASH') or (ARawCode = 'CHAIN') or (ARawCode = 'BKP') or
    (Copy(ARawCode, 1, 4) = 'SEC-') then
    Result := 'ST-05'
  else if ARawCode = 'FMT' then
    Result := 'ST-11'
  else if ARawCode = 'SEED' then
    Result := 'ST-06'
  else if (ARawCode = 'TID') or (ARawCode = 'FR-PAY') then
    Result := 'ST-07'
  else if ARawCode = 'DEMO' then
    Result := 'ST-01'
  else
    Result := 'ST-01';
end;

function SubsystemIndex(const ACode: String): Integer;
var
  I: Integer;
begin
  for I := Low(SELFTEST_SUBSYSTEMS) to High(SELFTEST_SUBSYSTEMS) do
    if SELFTEST_SUBSYSTEMS[I].Code = ACode then
      Exit(I);
  Result := 0;
end;

function DefaultSelfTestDir: String;
begin
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'CashRegisterPOS_selftest' + PathDelim;
end;

{ ---------------- TSystemSelfTest ---------------- }

constructor TSystemSelfTest.Create(const ATmpDir: String);
begin
  inherited Create;
  if ATmpDir = '' then
    FTmpDir := DefaultSelfTestDir
  else
    FTmpDir := IncludeTrailingPathDelimiter(ATmpDir);
end;

procedure TSystemSelfTest.AddResult(const ARawCode, ADescription: String; APassed: Boolean;
  const ADetails: String);
var
  R: TSelfTestItemResult;
  Now64: QWord;
  Idx: Integer;
begin
  Now64 := GetTickCount64;
  R := Default(TSelfTestItemResult);
  R.TestCode := MapToSubsystem(ARawCode);
  Idx := SubsystemIndex(R.TestCode);
  if Idx > 0 then
    R.ModuleName := SELFTEST_SUBSYSTEMS[Idx].Module;
  if ARawCode <> R.TestCode then
    R.Description := '[' + ARawCode + '] ' + ADescription
  else
    R.Description := ADescription;
  R.Passed := APassed;
  { Svartid = tid siden forrige kontrol (inkl. opsætning af dens testdata). }
  R.DurationMs := Now64 - FLastTick;
  FLastTick := Now64;
  if not APassed then
    R.Details := ADetails;
  SetLength(FResults, Length(FResults) + 1);
  FResults[High(FResults)] := R;
  if Assigned(FOnProgress) then
    FOnProgress(Self, R);
  if Assigned(FProgressProc) then
    FProgressProc(R);
end;

procedure TSystemSelfTest.RunGroup(const AGroupCode, AName: String; AStep: Integer);
begin
  try
    case AStep of
      1: RunCoreDataSelfCheck(@CollectCheck);
      2: RunSecuritySelfCheck(@CollectCheck);
      3: RunPhase3SelfCheck(@CollectCheck, FTmpDir);
      4: RunPhase4SelfCheck(@CollectCheck, FTmpDir);
    end;
  except
    on E: Exception do
      { En undtagelse markerer gruppens delsystem som fejlet — resten fortsætter. }
      AddResult(AGroupCode, AName + ' afbrudt af undtagelse', False, E.ClassName + ': ' + E.Message);
  end;
end;

function TSystemSelfTest.Run: TSelfTestResults;
var
  I: Integer;
begin
  FResults := nil;
  ForceDirectories(FTmpDir);
  FStartTick := GetTickCount64;
  FLastTick := FStartTick;
  GActiveTest := Self;
  try
    RunGroup('ST-01', 'Datalag (Fase 1)', 1);
    RunGroup('ST-05', 'Sikkerhed og kryptografi (Fase 2)', 2);
    RunGroup('ST-14', 'Stregkoder, MobilePay og mobilscanner (Fase 3)', 3);
    RunGroup('ST-11', 'Bon-editor, printer, kundedisplay og eksport (Fase 4)', 4);
  finally
    GActiveTest := nil;
  end;
  { Hvert af de 15 delsystemer skal være dækket af mindst én kontrol. }
  for I := Low(SELFTEST_SUBSYSTEMS) to High(SELFTEST_SUBSYSTEMS) do
    if CheckCount(SELFTEST_SUBSYSTEMS[I].Code) = 0 then
      AddResult(SELFTEST_SUBSYSTEMS[I].Code, SELFTEST_SUBSYSTEMS[I].Title + ': ingen kontroller afviklet',
        False, 'Delsystemet blev ikke testet.');
  FTotalMs := GetTickCount64 - FStartTick;
  Result := FResults;
end;

function TSystemSelfTest.FailureCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(FResults) do
    if not FResults[I].Passed then
      Inc(Result);
end;

function TSystemSelfTest.CheckCount(const ACode: String): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(FResults) do
    if FResults[I].TestCode = ACode then
      Inc(Result);
end;

function TSystemSelfTest.SubsystemPassed(const ACode: String): Boolean;
var
  I: Integer;
begin
  Result := CheckCount(ACode) > 0;
  for I := 0 to High(FResults) do
    if (FResults[I].TestCode = ACode) and not FResults[I].Passed then
      Exit(False);
end;

function TSystemSelfTest.PassedSubsystemCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := Low(SELFTEST_SUBSYSTEMS) to High(SELFTEST_SUBSYSTEMS) do
    if SubsystemPassed(SELFTEST_SUBSYSTEMS[I].Code) then
      Inc(Result);
end;

procedure TSystemSelfTest.WriteReport(AList: TStrings);
const
  STATUS: array[Boolean] of String = ('FEJLET ', 'BESTÅET');
  MARK: array[Boolean] of String = ('[FAIL]', '[PASS]');
var
  I: Integer;
  R: TSelfTestItemResult;
begin
  AList.Add(Format('%s %s — systemtjek %s', [APP_NAME, APP_VERSION, CETNowStr]));
  AList.Add('');
  for I := 0 to High(FResults) do
  begin
    R := FResults[I];
    AList.Add(Format('%s %s (%s) %s  [%d ms]', [MARK[R.Passed], R.TestCode, R.ModuleName,
      R.Description, R.DurationMs]));
    if R.Details <> '' then
      AList.Add('       ' + StringReplace(Trim(R.Details), LineEnding, ' | ', [rfReplaceAll]));
  end;
  AList.Add('');
  AList.Add('Delsystemer:');
  for I := Low(SELFTEST_SUBSYSTEMS) to High(SELFTEST_SUBSYSTEMS) do
    AList.Add(Format('  %s  %s  %-58s (%d kontroller)', [SELFTEST_SUBSYSTEMS[I].Code,
      STATUS[SubsystemPassed(SELFTEST_SUBSYSTEMS[I].Code)], SELFTEST_SUBSYSTEMS[I].Title,
      CheckCount(SELFTEST_SUBSYSTEMS[I].Code)]));
  AList.Add('');
  AList.Add(Format('Resultat: %d/%d delsystemer bestået, %d/%d kontroller bestået, %d fejl, %d ms',
    [PassedSubsystemCount, Length(SELFTEST_SUBSYSTEMS), Length(FResults) - FailureCount,
     Length(FResults), FailureCount, FTotalMs]));
end;

procedure TSystemSelfTest.SaveReport(const AFileName: String);
var
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    WriteReport(SL);
    ForceDirectories(ExtractFilePath(ExpandFileName(AFileName)));
    SL.WriteBOM := False;
    SL.SaveToFile(AFileName);
  finally
    SL.Free;
  end;
end;

end.

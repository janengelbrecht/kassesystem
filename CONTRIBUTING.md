# Bidrag til CashRegisterPOS

Tak, fordi du vil hjælpe! Systemet bruges til rigtige penge og bogføring, så ændringer skal
holde de faste regler nedenfor.

## Før du sender en pull request

1. **Byg uden fejl og advarsler**
   ```bash
   lazbuild CashRegisterPOS.lpi
   lazbuild --bm=Debug CashRegisterPOS.lpi
   ```
2. **Kør systemtjekket**, som skal give exit-kode 0 og 15/15 delsystemer:
   ```bash
   CashRegisterPOS --selftest
   ```
   Ny forretningslogik skal have en kontrol i `src/uSelfTest*.pas` under det relevante `ST-xx`.
3. **Ingen hukommelseslækager:** Debug-buildet (`-gh -gl`) skal skrive `0 unfreed memory blocks`.

## Kodestandard

- **Højst 600 linjer pr. `.pas`-fil** (mål: 300–550). Del store units op efter ansvar.
- **Kun standard-units fra FPC og LCL.** Ingen tredjepartspakker. OpenSSL indlæses dynamisk.
- **Beløb i øre** som `Int64`. Aldrig `Double` til penge.
- **Dansk formatering** via `DanishFormatSettings` i al `FormatFloat`/`FormatDateTime`.
- **Tid** via `uMoneyTime.GetDanishNormalTime` (UTC+1). Ikke `Now` direkte i journalen.
- **GUI bygges i kode:** Opret komponenter med `Create(Owner)` + `Parent`, og placér dem med
  `Align`, `Anchors`, `BorderSpacing` og `ChildSizing`. Ingen faste `Left`/`Top`.
  `uMainForm.lfm` må kun indeholde `object MainForm: TMainForm` / `end`.
- **Tråde:** HTTP-tråde må ikke kalde `TThread.Synchronize` eller røre databasen. Brug køen i
  `uScannerServer` + `TThread.Queue`.
- **Journalen må kun tilføjes til.** Lav aldrig `UPDATE`/`DELETE` på `electronic_journal`.
- **Danske kommentarer** og krav-ID'er (`[FR-…]`, `[LEG-…]`) ved den kode, der opfylder kravet.

## Commits

- Én logisk ændring pr. commit med en kort beskrivelse i bydeform, f.eks.
  `Vis kassens IP-adresse under Mobilscanner`.
- Opdatér [CHANGELOG.md](CHANGELOG.md), og henvis til krav-ID fra [kravspecifikation.txt](kravspecifikation.txt) ved nye krav.
- Commit aldrig databaser, certifikater, backups, eksporter eller DLL-filer. `.gitignore` dækker dem.

## Fejlrapporter

Opret et issue med operativsystem, Lazarus/FPC-version, trin til at genskabe fejlen og
`exports/selftest_report.txt`. Fjern personoplysninger og salgsdata først.
Sikkerhedsfejl rapporteres som beskrevet i [SECURITY.md](SECURITY.md).

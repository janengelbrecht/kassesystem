# CashRegisterPOS — mobilt kasse- og lagersystem i Lazarus

Et lokalt, offline-først kasse-, lager- og regnskabssystem til foreninger, pop-up shops,
koncerter og mindre butikker. Skrevet i **Free Pascal / Lazarus** med en indbygget
**SQLite**-database. Kører på **Windows, Linux og macOS**.

> ⚠️ **Juridisk status:** Systemet er **ikke** et registreret digitalt standardbogføringssystem
> hos Erhvervsstyrelsen. Den, der tager det i brug, har selv ansvaret for, at opsætning og drift
> overholder bogføringsloven, momsreglerne og Skattestyrelsens krav. Se [LICENSE.md](LICENSE.md).

---

## Skærmbilleder

| Kasse | Betaling | Køkken |
|---|---|---|
| ![Kasse](Billeder/kasse.png) | ![Betaling](Billeder/betaling.png) | ![Køkken](Billeder/k%C3%B8kken.png) |
| **Lager** | **Kasserapport** | **Regnskab** |
| ![Lager](Billeder/lager.png) | ![Kasserapport](Billeder/kasserapport.png) | ![Regnskab](Billeder/regnskab.png) |
| **Bon-editor** | **Kundedisplay** | **MobilePay** |
| ![Bon-editor](Billeder/boneditor.png) | ![Kundedisplay](Billeder/kundedisplay.png) | ![MobilePay](Billeder/mobilepay.png) |

Flere billeder i [Billeder/](Billeder/).

---

## Funktioner

| Område | Indhold |
|---|---|
| **Kasse** | Touch-venlige vareknapper, kategorier, tilvalg, F1–F12 og Ctrl/Cmd+1..9, parkerede bonner, B2B-køber med CVR, hel og delvis retur, mellemregning og træningstilstand |
| **Betaling** | Kontant med byttepenge, MobilePay (dynamisk QR, offline-simulator eller Vipps MobilePay ePayment), delbetaling og nød-MobilePay |
| **Køkken** | Ordrenumre (`K1-#042`), køkkenkø med statusflow (Modtaget → Tilberedes → Klar → Udleveret) og køkkenkø ved siden af kassen |
| **Lager** | Lagervarer, opskrifter og menuer med automatisk lagertræk af ingredienser, varetilgang, spild, optælling og genbestillingsadvarsel |
| **Rapporter** | X-rapport og Z-rapport i 3 trin med mønttæller og kassedifference |
| **Regnskab** | CSV til Dinero Pro/Starter, Billy, e-conomic, Numina, WebFinance og Dynaccount, "Tast-selv"-oversigt, Excel-regnskab med 5 faneblade, SAF-T Cash Register XML og OIOUBL 2.1 / Peppol BIS 3.0 |
| **Lovkrav** | Elektronisk journal, der ikke kan ændres eller slettes (SQLite-triggers), SHA-256-hashkæde, OCES3/PKCS#12-signatur, dansk normaltid (UTC+1) og 5 års opbevaringslås |
| **Sikkerhed** | Roller (frivillig, kasseansvarlig, administrator, tekniker), PBKDF2-adgangskoder, TOTP-totrinslogin, login med QR-badge og AES-256-krypteret backup |
| **Hardware** | ESC/POS-bonprinter (58/80 mm), pengeskuffe (RJ11), A4-printer, 2×20 VFD/LCD-kundedisplay (CP865) eller kundeskærm på en ekstra skærm |
| **Mobilscanner** | Indbygget HTTP/HTTPS-server: telefonens kamera bruges som stregkode- og QR-scanner efter parring med QR-kode |
| **Bon-editor** | Logo (1-bit Floyd-Steinberg), sidehoved og sidefod, returregler med Code-128-stregkode og kampagne-QR. Den lovpligtige kerne er låst |
| **Drift** | Isoleret demo-mode, skjult teknikermenu (Ctrl/Cmd+Shift+T) og automatisk systemtjek (`--selftest`) |

Hele brugergrænsefladen bygges i kode (ingen designer-formularer), og alle beløb regnes i øre
(`Int64`) for at undgå afrundingsfejl.

---

## Kom i gang

### Krav

- [Lazarus](https://www.lazarus-ide.org/) 3.x/4.x med **FPC 3.2.2** eller nyere (udviklet med Lazarus 4.8)
- **SQLite 3** (64-bit) — `sqlite3.dll` på Windows, `libsqlite3` på Linux/macOS
- **OpenSSL 3** (valgfrit, men nødvendigt for OCES3-signering og HTTPS-scanner)
  - Windows: `libcrypto-3-x64.dll` og `libssl-3-x64.dll`
  - macOS: `brew install openssl@3`
  - Linux: `libssl3` / `openssl` 3.x fra distributionen

Programmet bruger kun standard-units fra FPC og LCL. Der er ingen tredjepartspakker.

### Byg

```bash
lazbuild CashRegisterPOS.lpi                 # Release
lazbuild --bm=Debug CashRegisterPOS.lpi      # Debug med heaptrace (-gh -gl)
```

Byggetilstande til krydskompilering: `Win64`, `Linux64-GTK2`, `macOS-Cocoa`.

### Biblioteker ved siden af programmet (Windows)

Læg disse filer i samme mappe som `CashRegisterPOS.exe` (eller i `.\libs\`):

```
sqlite3.dll              (https://sqlite.org/download.html — 64-bit DLL)
libcrypto-3-x64.dll      (OpenSSL 3, 64-bit)
libssl-3-x64.dll
```

DLL-filerne ligger ikke i dette repository. Hent de officielle versioner. Uden OpenSSL
kører kassen videre med en lokal test-signatur og viser en advarsel.

### Kør

```bash
CashRegisterPOS               # Produktion (data/pos_prod.db)
CashRegisterPOS --training    # Træningstilstand: salg tæller ikke og trækker ikke fra lageret
CashRegisterPOS --demo        # Ny, isoleret demodatabase med eksempeldata
CashRegisterPOS --selftest    # Automatisk systemtjek uden GUI; exit-kode 0 = bestået
```

Ved første start oprettes database, standardbrugere og demovarer automatisk.
**Skift standard-PIN og adgangskoder med det samme** under *Indstillinger → Brugere*.

Data gemmes i `./data/`, `./backups/`, `./exports/` og `./certs/` ved siden af programmet, hvis
mappen er skrivbar (portabel tilstand). Ellers bruges `%LOCALAPPDATA%`, `~/.config` eller
`~/Library/Application Support`.

### Mobilscanner

1. Gå til *Indstillinger → Mobilscanner* og tryk **Start/stop server**.
2. Skærmen viser kassens IP-adresse (f.eks. `https://192.168.0.175:8443`) og en parrings-QR.
3. Scan QR-koden med en telefon på **samme Wi-Fi**. Kameraet bruges derefter som scanner.

Husk at åbne port 8080/8443 i firewallen. Kameraet kræver HTTPS i de fleste browsere. Kassen
laver selv et selvsigneret certifikat, som telefonen skal acceptere én gang.

---

## Systemtjek

```bash
CashRegisterPOS --selftest
```

Testen kører 15 delsystemer (`ST-01` … `ST-15`, 77 kontroller) i isolerede testdatabaser:
SQLite-opsætning, journal-triggers, opbevaringslås, tid, signaturkæde, lager, betaling, retur,
træning, X/Z-rapport, regnskabs-CSV, Excel/SAF-T, bon-editor, scannerserver og kundedisplay.
Rapporten gemmes i `exports/selftest_report.txt`.

---

## Projektstruktur

```
CashRegisterPOS.lpi / .lpr   Lazarus-projekt og hovedprogram (--selftest, --demo, --training)
src/
  uTypes, uMoneyTime          Fælles typer, øre-aritmetik, dansk formatering og tid
  uDatabase*, uOps*, uDemoSeed  SQLite, skema og triggers, salg, lager og demodata
  uJournal, uCryptoOCES, uOpenSSL3, uAES256, uBackupArchive
                              Elektronisk journal, signaturkæde, OpenSSL 3 og krypteret backup
  uSecurityAuth, uAuthPrimitives  Brugere, roller, PBKDF2, TOTP og QR-badges
  uQR*, uCode128, uReedSolomon, uBarcode*  QR- og Code-128-generering og -dekodning
  uPaymentMobilePay, uMobilePay*  MobilePay-klient og simulator
  uScannerServer, uScannerNet, uScannerWebClient  Mobilscanner-server (HTTP/HTTPS)
  uReceipt*, uDitherImaging, uPrinterPorts  Bon-editor, ESC/POS og printerporte
  uCustomerDisplay, uDisplayVFD  Kundedisplay (VFD/LCD og ekstra skærm)
  uExport*, uAccountingVouchers, uEInvoiceUBL  Rapporter og regnskabseksport
  uSystemSelfTest, uSelfTest*  Selvtestmotor
  uMainForm, uTab*, uPOS*, uTouch*, uSettingsUsers, uTechnicianMenu  Brugergrænseflade (kun kode)
MANUAL.md                     Brugermanual
kravspecifikation.txt         Kravspecifikation (SRS-POS-LZR-2026-V1.3)
```

Arkitekturregler: højst 600 linjer pr. `.pas`-fil, kun `Align`/`Anchors` i GUI'en (ingen faste
koordinater), ingen `TThread.Synchronize` i servertråde og danske kommentarer. Se
[CONTRIBUTING.md](CONTRIBUTING.md).

---

## Dokumentation

- [MANUAL.md](MANUAL.md) — brugermanual til kasse, køkken, lager, rapporter, hardware og teknikermenu
- [kravspecifikation.txt](kravspecifikation.txt) — de fulde krav med ID'er (`[LEG-*]`, `[FR-*]` …)
- [CHANGELOG.md](CHANGELOG.md) — ændringer

## Licens

MIT — se [LICENSE.md](LICENSE.md) (engelsk) og [LICENS.md](LICENS.md) (dansk), inkl. ansvarsfraskrivelse
vedrørende bogførings- og kasselovgivningen.

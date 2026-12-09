# Ændringslog

Formatet følger [Keep a Changelog](https://keepachangelog.com/da/1.1.0/), og versionerne følger
[Semantic Versioning](https://semver.org/lang/da/).

## [1.3.0] — 2026-12-08

Første offentlige udgave (SRS-POS-LZR-2026-V1.3). Alle 6 udviklingsfaser er afsluttet.

### Tilføjet
- **Datalag:** SQLite med WAL, `foreign_keys` og `busy_timeout`. Elektronisk journal, der ikke
  kan ændres eller slettes (triggers), 5 års opbevaringslås, atomiske salg, opskrifter og menuer
  med lagertræk, hel og delvis retur, kloning af events og isoleret demodatabase.
- **Sikkerhed:** Roller og rettigheder (frivillig, kasseansvarlig, administrator, tekniker),
  PBKDF2-HMAC-SHA256, TOTP-totrinslogin (RFC 6238), login med QR-badge, OpenSSL 3-loader til
  Windows/macOS/Linux, signering med OCES3/PKCS#12, SHA-256-hashkæde, dansk normaltid
  (UTC+1) med `TIME_ADJUST` og AES-256-krypteret backup.
- **Stregkoder og betaling:** QR- og Code-128-generator og -dekoder, USB HID-scanner,
  kamera-capture, MobilePay (simulator og Vipps MobilePay ePayment), delbetaling og nød-MobilePay.
- **Mobilscanner:** HTTP/HTTPS-server med parring via engangskode, webklient i browseren og
  trådsikker scanningskø.
- **Udskrift og visning:** Bon-editor med Floyd-Steinberg-dithering og låst lovpligtig kerne,
  ESC/POS-udskrift (`GS v 0`), pengeskuffe, A4-udskrift, 2×20 VFD/LCD-kundedisplay (CP865) og
  kundeskærm på en ekstra skærm.
- **Regnskab:** X- og Z-rapport med kassedifference, CSV til Dinero, Billy, e-conomic, Numina,
  WebFinance og Dynaccount, "Tast-selv", Excel-regnskab med 5 faneblade, SAF-T Cash Register
  og OIOUBL 2.1 / Peppol BIS 3.0.
- **GUI:** Brugergrænseflade bygget helt i kode med touch-knapper og numpad, 8 faner,
  skift mellem Ren kasse, Træning og Fuld administration, demo-banner og skjult teknikermenu.
- **Systemtjek:** `--selftest` med 15 delsystemer og 77 kontroller.
- Træningsordrer kommer i køkkenkøen med egen nummerserie (`K1-T#001`) og `[TRÆNING]`-mærke.
- *Indstillinger → Mobilscanner* viser kassens fulde IP-adresse og URL'er. Man kan vælge
  netværkskort, og parrings-adressen kan kopieres.

### Verificeret
- 0 fejl og 0 advarsler i Release- og Debug-build. 0 hukommelseslækager i heaptrace-build
  (`-gh -gl`) under selvtest og GUI-opstart (Windows 64-bit).

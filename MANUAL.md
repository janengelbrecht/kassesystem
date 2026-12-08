# Brugermanual og systemvejledning: Mobilt kasse-, lager- og regnskabssystem

**Dokument-ID:** MAN-POS-LZR-2026-V1.3  
**Systemreference:** SRS-POS-LZR-2026-V1.3  
**Platform:** Windows, Linux og macOS (Lazarus / Free Pascal + SQLite)  
**Målgruppe:** Frivillige kasseekspedienter, bar- og madbodsansvarlige, kasserere, administratorer og teknikere  

---

## Indholdsfortegnelse

1. [Introduktion og systemoversigt](#1-introduktion-og-systemoversigt)
2. [Førstegangsopsætning og klargøring før arrangement](#2-førstegangsopsætning-og-klargøring-før-arrangement)
3. [Login, roller, Demo-mode og skærmtilstande](#3-login-roller-demo-mode-og-skærmtilstande)
4. [Daglig betjening ved kassen (Fane 1)](#4-daglig-betjening-ved-kassen-fane-1)
5. [Køkken og udlevering (Fane 2)](#5-køkken-og-udlevering-fane-2)
6. [Trådløs mobilscanner (QR og stregkoder)](#6-trådløs-mobilscanner-qr-og-stregkoder)
7. [Varer, opskrifter og lagerstyring (Fane 3 og 4)](#7-varer-opskrifter-og-lagerstyring-fane-3-og-4)
8. [Kasseafstemning, X- og Z-rapport (Fane 5)](#8-kasseafstemning-x--og-z-rapport-fane-5)
9. [Regnskab, Excel, udlæg og SAF-T (Fane 6)](#9-regnskab-excel-udlæg-og-saf-t-fane-6)
10. [Kassebonsdesigner / Bon-editor (Fane 7)](#10-kassebonsdesigner--bon-editor-fane-7)
11. [Lovkrav, datasikkerhed og backup (Fane 8)](#11-lovkrav-datasikkerhed-og-backup-fane-8)
12. [Teknikermenu og indbygget systemtjek](#12-teknikermenu-og-indbygget-systemtjek)
13. [Tilslutning og opsætning af kundedisplay](#13-tilslutning-og-opsætning-af-kundedisplay)
14. [Hardwareudvidelser og fysisk opstilling](#14-hardwareudvidelser-og-fysisk-opstilling)

---

## 1. Introduktion og systemoversigt

Systemet er en lokal, offline-først kasse-, lager- og regnskabsløsning udviklet til foreninger, pop-up shops, koncerter og mindre detailsteder. Hele applikationen afvikles lokalt på én bærbar computer eller touch-terminal med en indbygget SQLite-database, så salget fortsætter uhindret selv uden internetforbindelse.

### Hovedfunktioner i overblik
* **100 % offline kassedrift:** Vareopslag, lagertræk, kontantsalg og køkkenstyring fungerer uden internetforbindelse.
* **Dansk lovgivning indbygget:** Overholder Bogføringsloven (5-års opbevaringslås), Momsbekendtgørelsen og Kasselovens skærpede krav (uforanderlig elektronisk journal, OCES3 digital signaturkæde, dansk normaltid UTC+1 og SAF-T XML-eksport).
* **Multi-kasse via Terminal-ID:** Ved flere kasser på samme arrangement tildeles hver enhed et unikt Terminal-ID (f.eks. `K1`, `K2`, `BAR-NORD`), som automatisk præfikser alle bonnumre, ordrenumre og Z-rapporter.
* **Dedikeret kundedisplay:** Indbygget understøttelse af både klassiske 2×20 tegns VFD/LCD-kundedisplays via USB/COM og sekundære HDMI/USB-C kundeskærme med live kurv og MobilePay-QR.
* **Direkte regnskabsintegration:** CSV-eksport uden manuel Excel-redigering til Dinero Pro, Billy (inkl. Billy Gratis), e-conomic, Numina (`numina.app`), WebFinance og Dynaccount, samt printervenlig "Tast-selv" bilagsoversigt og komplet 5-faneblades Excel-regnskab.

---

## 2. Førstegangsopsætning og klargøring før arrangement

Før kassen åbnes for første gang, gennemgår administratoren disse trin i **Fane 8 (Indstillinger & Sikkerhed)**:

1. **Stamdata og Terminal-ID:** Indtast foreningens eller virksomhedens juridiske navn, adresse og 8-cifrede CVR-nummer. Angiv kassens unikke `Terminal-ID` (standard er `K1`).
2. **Valg af regnskabssystem:** Vælg foreningens regnskabsprogram i rullemenuen (*Dinero Pro*, *Dinero Starter*, *Billy / Billy Gratis*, *e-conomic*, *Numina*, *WebFinance* eller *Dynaccount*). Systemet indlæser automatisk tilhørende standardkonti og momskoder.
3. **Printer-, skuffe- og kundedisplayopsætning:** Vælg om kassen skal køre papirfrit (digital kvittering på skærm/QR/e-mail/SMS), på en termisk bonprinter (58 mm eller 80 mm) eller på en almindelig A4-kontorprinter, og aktivér eventuelt kundedisplay (se [afsnit 13](#13-tilslutning-og-opsætning-af-kundedisplay)). Udfør en prøveudskrift og displaytest.
4. **Klargøring af event:**
   * Gå til **Fane 3 (Varer & Opskrifter)** for at oprette varer manuelt eller klik på **Importer varer fra CSV** for at indlæse et helt varekatalog på én gang.
   * Ved tilbagevendende koncerter eller markeder kan du klikke på **Klon event** i topbjælken for at kopiere varesortiment, knapfarver og priser fra et tidligere arrangement med ét tryk.

---

## 3. Login, roller, Demo-mode og skærmtilstande

Systemet kræver personligt login før enhver ekspedition, så alle transaktioner kan spores entydigt til den enkelte ekspedient.

### Brugerroller og adgangsniveauer

| Rolle | Kodeord / QR | Tilgængelige faner | Typisk anvendelse |
| :--- | :--- | :--- | :--- |
| **Frivillig (`rvVolunteer`)** | PIN eller QR-badge | Kun Fane 1 (Kasse) og Fane 2 (Køkken) | Bar- og madbodspersonale under travlhed |
| **Kasseansvarlig (`rvManager`)** | Kodeord/PIN + valgfri 2FA | Fane 1 til 5 samt udlægsregistrering | Vagtledere der åbner/lukker kassen og godkender retur |
| **Administrator (`rvAdmin`)** | Kodeord/PIN + valgfri 2FA | Alle 8 faner inkl. Bon-editor, SAF-T og brugere | Kasserer og systemansvarlig |
| **Tekniker (`rvTechnician`)** | Tekniker-PIN/QR | Alle 8 faner + skjult Teknikermenu | Service, hardwareopsætning og systemtjek |

### Hurtigt skift med QR-badge (Webcam / Scanner)
1. Under **Fane 8** kan administratoren generere og udskrive et personligt medarbejder-QR-kort (`POSAUTH:...`) til hver frivillig.
2. Ved vagtskifte trykkes på **Scan QR-login** i topbjælken, hvorefter den nye ekspedient holder sit QR-kort op foran kameraet eller scanner det med stregkodescanneren.
3. Bliver et QR-kort væk, kan administratoren øjeblikkeligt tilbagekalde kortet under brugerstyringen.

### Skærmtilstande i topbjælken og ved opstart
* **Ren Kasse-tilstand (Kiosk-mode):** Skjuler alle administrative faner (Fane 3–8), så skærmen fungerer som et enkelt, fejlfrit touch-kasseapparat med 70 % vareknapper til venstre og 30 % kassebon til højre. Aktiveres automatisk for frivillige.
* **Træningstilstand:** Bruges til oplæring af nye frivillige ved kassen. Alle boner stemples tydeligt med `*** TEST-BON / TRÆNINGSBON - IKKE EN GYLDIG KVITTERING ***`, markerer `[TRÆNING]` på eventuelt kundedisplay, trækker **ikke** varer fra lageret og indgår **ikke** i dagens omsætning eller Z-rapport.
* **Demo-mode (Isoleret præsentationsdatabase):** Startes via knappen **Start Demo-mode** på login-skærmen (eller med parameteren `--demo`). Systemet skifter til en separat demo-database (`pos_demo.db`) fyldt med realistiske eksempelsalg, returboner, køkkenordrer, udlæg og en afsluttet Z-rapport. Her kan du demonstrere hele systemet — inkl. Z-rapport-afslutning, Excel-regnskab og SAF-T-eksport — uden at ændre eller forurene foreningens rigtige regnskab.

---

## 4. Daglig betjening ved kassen (Fane 1)

Brugerfladen er bygget til touch-skærm med store knapper (minimum 64 × 64 px for vareknapper) og et indbygget tal-tastatur (*touch-numpad*), så fysisk tastatur og mus ikke er nødvendige under salg.

### Salg og tilvalg
1. Vælg en kategori i toppen (f.eks. *Alle*, *Drikke*, *Mad*, *Merch*, *Momsfrit*) og tryk på vareknappen (eller brug tastaturgenvejene `F1–F12` / `Ctrl+1..9` / `Cmd+1..9`).
2. Hvis varen har tilknyttede tilpasninger (f.eks. *Uden løg*, *Ekstra ost +10 kr.* eller *Glutenfri bolle*), åbnes automatisk en touch-popup med store valgknapper.
3. Juster antallet i bonoversigten til højre med de store `+` og `-` knapper. Hvis et kundedisplay er tilsluttet, opdateres varenavn, linjepris og løbende total automatisk.

### Særlige kassefunktioner
* **Parker bon / Hent parkeret bon:** Hvis en kunde mangler sin telefon eller skal hente en ven, trykkes på **Parker bon**. Kurven gemmes midlertidigt uden at udskrive bilag, så næste kunde i køen kan betjenes straks. En badge-tæller viser antallet af parkerede boner.
* **B2B / Købers CVR-nummer:** Ved sponsor- eller erhvervskøb trykkes på **B2B / Køber-CVR** for at tilføje kundens firmanavn og CVR-nummer på kvitteringen. Overstiger en bon 5.000,00 kr., minder kassen automatisk ekspedienten om dette felt jf. momsbekendtgørelsen.
* **Udskriv mellemregning:** Udskriver en foreløbig oversigt mærket `*** MELLEMREGNING - IKKE BETALT ***`. Logges i den elektroniske journal uden at bogføre salg.
* **Retur og kreditering (hel eller delvis):**
  * Tryk på **Retur / Krediter bon** for enten at kreditere seneste bon med ét klik eller slå en tidligere bon op via bonnummer eller scanning af bonens returstregkode.
  * Afkryds præcis de varelinjer og antal, der skal returneres (**delvis returnering**). Systemet opretter en OCES3-signeret modpostering, udskriver bon med tydeligt `-` fortegn og lægger varerne tilbage på lager.

### Gennemførelse af betaling
* **Kontant:** Tryk på **KONTANT**, indtast det modtagne beløb på det indbyggede touch-numpad (eller vælg hurtigbeløb), aflæs byttepenge og godkend. Pengeskuffen åbner automatisk, og byttepenge vises på kundedisplayet.
* **MobilePay:** Tryk på **MOBILEPAY**. Skærmen (og en eventuel sekundær kundeskærm) viser en dynamisk MobilePay-QR-kode for det eksakte beløb (ingen manuel beløbsindtastning). Så snart kunden godkender på sin telefon, registreres salget og bonen udskrives. *(Ved dokumenteret internetudfald kan en administrator låse op for Nød-MobilePay med obligatorisk journalnotat).*
* **Delbetaling (Kontant + MobilePay):** Tryk på **DELBETALING**, indtast det kontante beløb på touch-numpad'en, hvorefter systemet automatisk udregner restbeløbet og viser en MobilePay-QR-kode for differencen.

---

## 5. Køkken og udlevering (Fane 2)

Når en kunde køber både færdigpakkede varer (f.eks. en fadøl og en t-shirt) og tilberedt mad (f.eks. en burger) på samme bon, opdeler systemet automatisk ordren:

* **Straks-varer:** Udleveres med det samme ved kassen.
* **Tilberedningsvarer:** Tildeles et fortløbende ordrenummer med Terminal-ID (f.eks. `K1-#042`) og vises på køkkenskærmen (eller sendes til en køkkenprinter).

### Statusflow i køkkenet
Personalet i madboden trykker på ordrekortet for at skifte status:
`Modtaget` → `Tilberedes` → `Klar` → `Udleveret`

I **Fane 1** kan ekspedienten desuden aktivere **Split-screen køkkenkø**, så madbestillingerne kan følges direkte i højre side af kassebilledet.

---

## 6. Trådløs mobilscanner (QR og stregkoder)

Laptoppen fungerer som lokal Wi-Fi-webserver for frivilliges mobiltelefoner — helt uden internetforbindelse og uden installation af apps:

1. Tryk på **Mobilscanner QR** i topbjælken på laptoppen.
2. Scan parrings-QR-koden med mobiltelefonens kamera (iPhone Safari eller Android Chrome) og godkend det lokale sikkerhedscertifikat via den viste 2-trins vejledning.
3. Mobilskærmen åbner en kamera-scanner med indbygget 1,5 sekunders anti-dublet beskyttelse og lyd-/vibrationskvittering.

### Kontekstafhængig scanning
Mobilscanneren tilpasser sig automatisk efter, hvilken fane der er aktiv på laptoppen:
* **Fane 1 (Kasse) aktiv:** Varen lægges direkte i kurven. Scannes returstregkoden fra en gammel bon, åbnes returdialogen for den pågældende bon.
* **Fane 3 (Varer) aktiv:** Den indscannede stregkode indsættes direkte i feltet `SKU / Stregkode` på den vare, der oprettes.
* **Fane 4 (Lager) aktiv:** Hver scanning lægger automatisk `+1` til varetilgangen eller statusoptællingen.

---

## 7. Varer, opskrifter og lagerstyring (Fane 3 og 4)

Systemet håndterer tre varetyper i **Fane 3**:
* **Lagervare (`stocked`):** Færdigpakkede varer (dåser, flasker, billetter, t-shirts i S/M/L/XL), hvor antallet trækkes 1:1 fra lageret.
* **Opskriftsvare (`recipe`):** Tilberedt mad (f.eks. burger), hvor salg automatisk trækker de underliggende råvarer (1 bolle, 1 bøf, 1 emballage) fra lageret.
* **Kombinationsvare (`combo`):** Pakketilbud (f.eks. *Koncertmenu: 1 burger + 1 fadøl + 1 t-shirt*), der trækker alle indgående dele fra lageret og fordeler omsætningen på de rigtige regnskabskonti.

### Lagerstyring og svind (Fane 4)
* **Varetilgang:** Registrér nye leverancer og vedhæft foto/PDF af indkøbsbilag.
* **Spild og personaleudlevering:** Bogfør ødelagte varer eller forplejning til frivillige særskilt, så lagerbeholdningen altid stemmer med virkeligheden.
* **Genbestillingsadvarsel:** Når en vares beholdning når ned på det fastsatte minimumslager, vises et advarselsbadge i topbjælken.

---

## 8. Kasseafstemning, X- og Z-rapport (Fane 5)

### X-rapport (Midtvejsstatus)
Tryk på **Udskriv / Vis X-rapport** for at se dagens aktuelle omsætning fordelt på kontant, MobilePay, moms og pant uden at nulstille dagens tællere.

### Guidet 3-trins kasseafslutning (Z-rapport)
Når salget slutter, gennemgår den kasseansvarlige tre enkle trin:
1. **Trin 1 – Tæl kontanter:** Indtast antallet af danske sedler og mønter (200 kr. ned til 50 øre) via de store `+`/`-` knapper eller touch-numpad'en. Systemet udregner automatisk totalen og sammenholder med forventet kassebeholdning (startbyttepenge + kontantsalg + indbetalinger − udbetalinger).
2. **Trin 2 – Bekræft MobilePay:** Kontrollér dagens samlede MobilePay-salg og eventuelle gebyrer.
3. **Trin 3 – Dan Z-rapport og eksportér:**
   * Hvis der er en kassedifference (`≠ 0,00 kr.`), kræver systemet en obligatorisk tekstforklaring i feltet *Årsag til difference*.
   * Systemet danner en OCES3-signeret Z-rapport med Terminal-ID præfiks (f.eks. `K1-Z104`), nulstiller dagens tællere, genererer CSV-fil til regnskabsprogrammet (eller "Tast-selv" oversigt) og opretter en AES-256 krypteret backup.

---

## 9. Regnskab, Excel, udlæg og SAF-T (Fane 6)

* **CSV-eksport til regnskabssystem:** Eksporterer Z-rapporter og udlæg i semikolon-separeret UTF-8 BOM format med dansk dato (`DD-MM-YYYY`) og dansk decimalkomma (`,`), tilpasset kolonner og momskoder i *Dinero Pro*, *Billy*, *e-conomic*, *Numina* (`numina.app` — indlæses direkte via kassekladdens *Importer data*), *WebFinance* eller *Dynaccount*. Alle flerbenede bilag balancerer matematisk til `0,00`.
* **"Tast-selv" bilagsoversigt:** Printervenlig samleoversigt til brugere af *Dinero Starter* eller gratisplaner med posteringkvoter.
* **Komplet Excel-regnskab (5 faneblade):** Med ét klik genereres et formateret regneark med indbyggede `=SUM()`-formler til bestyrelse og revisor:
  1. *Resultatopgørelse (Overblik)*
  2. *Event- & Afdelingsregnskab*
  3. *Z-rapporter & Kasseafstemning*
  4. *Moms- & Pantopgørelse*
  5. *Kassekladde & Bilagsliste*
* **Frivilliges udlæg:** Registrér udlæg foretaget af frivillige med foto af kvittering, udlæggerens navn og eksport til kassekladden.
* **SAF-T Cash Register XML:** Ved kontrolbesøg fra Skattestyrelsen eksporteres hele den elektroniske journal for valgfri periode i dansk SAF-T XML-format med ét klik (kan også indlæses i systemer med SAF-T-import som f.eks. Numina).

---

## 10. Kassebonsdesigner / Bon-editor (Fane 7)

I administrationspanelet kan du tilpasse kassebonens rammer visuelt med live forhåndsvisning på højre side af skærmen i den valgte printers fysiske bredde (`58 mm`, `80 mm` eller `A4`):

### Tilpasningsmuligheder
* **Logo og grafik (1-bit dithering):** Upload foreningens eller butikkens logo (PNG/JPG/BMP). Systemet skalerer automatisk logoet til termoprinterens opløsning (384 px ved 58 mm, 576 px ved 80 mm) og konverterer det til sort/hvide prikker via *Floyd-Steinberg dithering* med justerbar kontrast.
* **Header og footer:** Frie tekstfelter til kontaktoplysninger, åbningstider, hjemmeside, sociale medier og en afsluttende hilsen.
* **Bytte- og returregler:** Tekstfelt til byttefrister samt afkrydsning for automatisk udskrift af en 1D Code-128 stregkode i bunden af bonen til hurtig returscanning.
* **Kampagner og QR-koder:** Indlejring af QR-kode nederst på bonen til rabatkoder, kundetilfredshedsundersøgelser eller tilmelding til kundeklub/medlemskab.
* **Layout-valg:** Valg af skriftstørrelse (*Lille*, *Normal*, *Stor*), linjeafstand samt om varenumre, rabatter og momsbeløb vises på én eller flere linjer.

### Den faste kerne (Låst efter Skattestyrelsens regler)
Selve transaktionsdelen i midten af bonen er teknisk låst og kan ikke slås fra:
* Virksomhedens/foreningens navn, adresse og CVR-nummer (samt købers firmanavn/CVR ved B2B-køb).
* Terminal-ID + fortløbende bonnummer samt dato og klokkeslæt i dansk normaltid (UTC+1).
* Varelinjer med antal, pris samt tydelig adskillelse og `-` fortegn mellem positive beløb (salg) og negative beløb (returvarer).
* Samlet totalbeløb, udspecificeret momsbeløb, momsfrit pantbeløb samt betalingsmiddel (Kontant, MobilePay eller opdelt Delbetaling).
* Automatisk stempling ved test-/træningsboner, demo-boner og mellemregninger.

---

## 11. Lovkrav, datasikkerhed og backup (Fane 8)

* **5-års opbevaringslås:** Systemet blokerer teknisk enhver sletning af regnskabsdata, Z-rapporter og digitale bilag i 5 år fra udløbet af det pågældende regnskabsår.
* **Uforanderlig elektronisk journal:** SQLite-databasen er beskyttet med databasetriggers (`BEFORE UPDATE` og `BEFORE DELETE`), som forhindrer ændring eller sletning af logposter.
* **OCES3-signaturkæde:** Hver transaktion kædes kryptografisk til den forrige med SHA-256 og signeres digitalt med virksomhedens OCES3 `.p12`-certifikat. Kædens integritet kan verificeres når som helst under **Fane 6**.
* **Krypteret backup:** Ved hver Z-rapport (samt manuelt) oprettes en atomisk databasekopi sammen med alle vedhæftede bilag, krypteret med AES-256 og navngivet med kassens Terminal-ID (f.eks. `K1_backup_20261207_231500.enc`).

---

## 12. Teknikermenu og indbygget systemtjek

Til idriftsættelse, fejlfinding og løbende kvalitetssikring indeholder systemet en skjult **Teknikermenu** samt et automatiseret **Systemtjek**.

### Sådan åbnes Teknikermenuen
* Log ind med teknikerbrugeren (`tech` / standard PIN `9999`), **eller**
* Tryk `Ctrl+Shift+T` (`Cmd+Shift+T` på macOS), **eller**
* Tryk 5 gange hurtigt på versionsnummeret i topbjælken og indtast tekniker-PIN.

### Funktioner i Teknikermenuen
1. **Automatiseret Systemtjek (`[ST-01]` til `[ST-15]`):** Afvikler en komplet selvtest af alle 15 kernefunktioner i en isoleret testdatabase — herunder SQLite WAL/triggers, 5-års opbevaringslås, CET-tidsberegning, OpenSSL 3 & OCES3-signering, lagertræk, delbetaling, delvis retur, CSV-balancering (`0,00`) for Dinero, Billy, e-conomic, Numina, WebFinance og Dynaccount, 5-faneblades Excel, SAF-T XML, Bon-editor dithering, mobilscanner-serveren samt kundedisplay (`[ST-15]`: CP865-encoding, 2×20 linjeformatering og sekundær skærmtilstand). Resultatet vises med grøn/rød status og svartid i millisekunder. *(Kan også køres automatisk fra kommandolinjen med `CashRegisterPOS --selftest`)*.
2. **Hardware- & Porttest:** Afsendelse af direkte ESC/POS-testkommandoer (58/80 mm), papirkut, testprint af 1-bit ditheret testmønster, manuel åbningspuls til pengeskuffen (`#27#112#0#25#250`) samt knappen **Send testtekst til kundedisplay** til verifikation af 2×20 VFD/LCD-display eller skærm nr. 2.
3. **Kryptografi- & OpenSSL-inspektør:** Viser indlæst OpenSSL 3-bibliotekssti, certifikatets serienummer og gyldighedsperiode samt fuld kædeverifikation.
4. **Read-only SQLite-konsol & Databaseinfo:** Viser aktiv databasefil (produktion vs. demo), filstørrelse, WAL-tilstand og mulighed for skrivebeskydtede opslag.
5. **Mobilscanner- & Netværksdiagnostik:** Viser bundne IP-adresser, HTTPS/HTTP-port, aktiv sessionstoken og live log over indkomne scanninger.
6. **Nulstil Demo-database:** Genskaber `pos_demo.db` til ren udgangstilstand med ét klik.

---

## 13. Tilslutning og opsætning af kundedisplay

Systemet har indbygget krydsplatform-understøttelse (Windows, Linux og macOS) af et dedikeret kundedisplay i to valgbare varianter, så kunden altid kan følge med i indscannede varer, priser, totalbeløb, MobilePay-QR og byttepenge.

### 13.1 Variant A: Klassisk 2×20 tegns VFD/LCD-kundedisplay (USB / Seriel)

Et VFD- (Vacuum Fluorescent Display, typisk grøn/blå lysende tekst) eller baggrundsbelyst LCD-kundedisplay på søjle viser 2 linjer à 20 tegn og forsynes direkte via USB-porten uden ekstra strømforsyning.

#### Trin 1: Fysisk tilslutning og portnavn pr. operativsystem
Tilslut kundedisplayets USB-kabel til computeren. Operativsystemet opretter automatisk en virtuel seriel port (typisk via Prolific PL2303, FTDI eller Silicon Labs CP210x USB-to-Serial chip):

* **Windows (10/11):**
  1. USB-to-Serial driveren installeres normalt automatisk via Windows Update.
  2. Åbn **Enhedshåndtering** (*Device Manager*) → udvid **Porte (COM & LPT)** og aflæs portnummeret, f.eks. `COM3` eller `COM4` (internt åbnes porten som `\\.\COM3`).
* **Linux (Ubuntu, Linux Mint, Debian, Fedora):**
  1. Kernen indlæser automatisk driveren uden ekstern installation. Enheden vises typisk som `/dev/ttyUSB0` eller `/dev/ttyACM0`.
  2. Giv brugeren adgang til serielle porte én gang i terminalen og log ud/ind igen:
     ```bash
     sudo usermod -aG dialout $USER
     ```
* **macOS (Intel & Apple Silicon):**
  1. Tilslut displayet og åbn **Terminal** for at finde enhedsnavnet:
     ```bash
     ls /dev/cu.*
     ```
  2. Vælg den oprettede `cu.`-port (ikke `tty.`), f.eks. `/dev/cu.usbserial-0001` eller `/dev/cu.PL2303G-USBtoUART110`.

#### Trin 2: Opsætning i Fane 8 (Indstillinger & Sikkerhed)
1. Gå til **Fane 8** → sektionen **Kundedisplay**.
2. Sæt **Displaytilstand** til **2×20 VFD/LCD (USB / Seriel)**.
3. Vælg den registrerede port under **COM / USB-port** (brug knappen **Opdatér portliste** for automatisk scanning).
4. Kontrollér kommunikationsparametrene:
   * **Baudrate:** `9600` (standard `9600, 8N1` — enkelte modeller bruger `19200` eller `38400`, se displayets DIP-switches/manual).
   * **Protokol:** Vælg **ESC/POS (Epson DM-D110 / Standard)** (anbefalet, sender `ESC @` og `ESC t 2` for dansk CP865-tegntabel) eller **CD5220** (til kompatible ældre displays).
5. Tilpas eventuelt **Velkomsttekst linje 1** (maks. 20 tegn, f.eks. `Velkommen!`) og **Velkomsttekst linje 2** (maks. 20 tegn, f.eks. `Klar til betjening`).
6. Klik på **Gem indstillinger**. Danske bogstaver (`Æ, Ø, Å, æ, ø, å`) konverteres automatisk til hardwarens nordiske **CP865**-tegnsæt.

---

### 13.2 Variant B: Sekundær skærm (HDMI / USB-C / DisplayLink)

Har du en kompakt 7"–15" HDMI- eller USB-C-skærm (eller en ekstra kontorskærm) vendt mod kunden, kan systemet vise et komplet grafisk kundebillede i fuld skærm med live varekurv, priser, totalbeløb, dynamisk MobilePay-QR og digital kvitterings-QR.

#### Trin 1: Opsætning af udvidet skrivebord i operativsystemet
Skærm nr. 2 skal være sat til **Udvid skrivebord** (ikke *Duplikér/Spejl skærm*):
* **Windows:** Højreklik på skrivebordet → **Skærmindstillinger** → rul ned til **Flere skærme** og vælg **Udvid disse skærme**.
* **Linux (Cinnamon / GNOME / KDE):** Åbn **Skærmindstillinger** (*Displays*) → aktivér den eksterne skærm og deaktivér *Spejling* (*Mirror*).
* **macOS:** Åbn **Systemindstillinger** → **Skærme** → vælg den eksterne skærm og sæt **Brug som** til **Udvidet skærm**.

#### Trin 2: Aktivering i Fane 8 (Indstillinger & Sikkerhed)
1. Gå til **Fane 8** → sektionen **Kundedisplay**.
2. Sæt **Displaytilstand** til **Sekundær skærm (HDMI / USB-C)**.
3. Vælg den eksterne skærm under **Skærmnummer** (typisk `Skærm 2`, mens laptoppens indbyggede skærm er `Skærm 1`).
4. Markér **Vis MobilePay- & kvitterings-QR på kundeskærm**, hvis QR-koder skal vises stort ved betaling.
5. Klik på **Gem indstillinger**. Kasseprogrammet åbner straks det kundevendte vindue i fuld skærm på skærm nr. 2 uden vinduesrammer.

---

### 13.3 Test og fejlfinding via Teknikermenuen

Hvis kundedisplayet ikke reagerer eller viser forkerte tegn, kan du fejlfinde direkte i Teknikermenuen (`Ctrl+Shift+T` / `Cmd+Shift+T`):

1. Åbn **Teknikermenuen** → **Pkt. 2: Hardware- & Porttest**.
2. Tryk på knappen **Send testtekst til kundedisplay**.
   * Systemet sender nu en dansk kontrolstreng (`"Test ÆØÅ æøå 123,45"`) og opdaterer begge linjer (eller sekundær skærm).
3. **Typiske årsager og løsninger:**
   * **Ingen reaktion på 2×20 VFD/LCD:** Kontrollér at den rigtige COM-/ttyUSB-/cu.-port er valgt, at intet andet program (f.eks. en seriel terminal) holder porten åben, og prøv at skifte baudrate mellem `9600` og `19200`. På Linux skal brugeren være medlem af gruppen `dialout`.
   * **Mærkelige tegn i stedet for Æ, Ø og Å:** Skift protokol mellem **ESC/POS (Epson DM-D110)** og **CD5220**, eller kontrollér at displayets interne DIP-switches under bunden står til *International / CP865 (Nordic)*.
   * **Kundeskærm vises på laptoppens egen skærm:** Kontrollér i OS'ets skærmindstillinger at skærmene ikke er sat til *Spejling/Duplikering*, og vælg det andet skærmnummer i Fane 8.
   * **Frakoblet display under drift:** Hvis USB-kablet trækkes ud under et travlt arrangement, påvirker det aldrig kassen — salget fortsætter uden fejlmeddelelser eller afbrydelser.

---

## 14. Hardwareudvidelser og fysisk opstilling

Systemet er designet som en modulær løsning, der kan starte helt uden ekstraudstyr på en eksisterende bærbar computer og udbygges trinvist efter behov.

### 14.1 Automatisk pengeskuffe (Åbnes automatisk ved kontantsalg)
En professionel pengeskuffe i stål (typisk 41 × 41 cm eller 33 × 33 cm med udtagelig mønt- og seddelindsats) har en fjederbelastet låsemekanisme, der åbner skuffen automatisk ved elektrisk impuls, mens lukning sker manuelt ved at skubbe skuffen i, til låsen klikker på plads (for at sikre fingre og kontanter mod klemning):
* **Tilslutning via bonprinter (RJ11-port — mest udbredt):** Pengeskuffens RJ11-kabel (ligner et smalt telefonstik) sættes direkte i `DK` (Drawer Kick) porten bag på bonprinteren. Ved kontantsalg eller tryk på **Åbn pengeskuffe** sender programmet automatisk ESC/POS-impulsen (`#27#112#0#25#250`), som udløser magnetspolen i skuffen.
* **Direkte USB-tilslutning (uden bonprinter):** Hvis kassen kører med digitale kvitteringer uden bonprinter, tilsluttes pengeskuffen via en USB-to-RJ11 trigger-adapter, som vælges under **Fane 8** (`cdmDirectUSB`).
* **Sikkerhedslogning:** Enhver åbning af pengeskuffen — både ved kontantsalg og manuel skuffeåbning — logges automatisk i den elektroniske journal (`DRAWER_OPEN`) med bruger-ID og tidsstempel.

### 14.2 Termisk bonprinter (58 mm og 80 mm)
Til hurtig udskrift i baren, madboden eller butikken anvendes en direkte termisk bonprinter (kræver ingen blæk eller toner — kun termoruller):
* **80 mm bonprinter (anbefalet til travle barer og butikker):** Giver 48 tegn pr. linje og 576 pixels bredde til skarpe ditherede logoer, tydelige varelinjer, QR-koder og indbygget automatisk papirkniv (*auto-cutter*).
* **58 mm bonprinter (kompakt/mobil løsning):** Giver 32 tegn pr. linje og 384 pixels bredde — ideel til små salgsdiske eller batteridrevne Bluetooth-printere.
* **Tilslutning:** Understøtter USB, Bluetooth eller seriel COM-port på Windows, Linux og macOS med fuld ESC/POS-understøttelse.

### 14.3 Komplet kasseopstilling: Pengeskuffe + bonprinter + laptop PC ovenpå
Den mest ergonomiske og pladsbesparende fysiske opstilling i en pop-up shop, billetbod eller bar er en klassisk **vertikal POS-stabel**:
1. **Nederst (Base):** Den kraftige pengeskuffe i stål placeres på disken eller bordet. Stålkabinettet er konstrueret til at bære vægten af kasseudstyr ovenpå og sikrer, at skuffen står helt stabilt, når den springer op.
2. **Oven på pengeskuffen:** Laptoppen (eventuelt på en lav, skridsikker laptop-forhøjer eller foldet 180°/360° i touch-tilstand) placeres midt på pengeskuffen, så skærmen er i behagelig arbejdshøjde for ekspedienten.
3. **Ved siden af på skuffen (højre eller venstre side):** Den termiske 80 mm bonprinter placeres på den resterende flade af pengeskuffen (eller lige ved siden af).
4. **Kabelføring:**
   * Pengeskuffens RJ11-kabel føres om bagtil og direkte ind i bonprinterens RJ11-port.
   * Bonprinterens USB-kabel, evt. et USB 2×20 kundedisplay på søjle samt en USB-stregkodescanner tilsluttes laptoppen.
   * Resultatet er en samlet, kompakt kasseenhed på under 45 × 45 cm bordplads, hvor pengeskuffen springer op i samme øjeblik, bonen udskrives.

### 14.4 Yderligere mulige udvidelser
Systemets åbne arkitektur gør det nemt at udbygge opstillingen yderligere:
* **Køkken- og barprinter (Fjernudskrift ved madlavning):** En ekstra netværks- eller USB-bonprinter placeret direkte ved grillen eller køkkenet, som automatisk udskriver køkkenboner for ordrer med `requires_kitchen = 1`, mens kassen udskriver kundens kvittering.
* **Fastmonteret bord-stregkodescanner (Omnidirectional 2D-scanner):** En håndfri præsentationsscanner ved siden af laptoppen, så ekspedienten blot fører varer, medarbejder-QR-badges og returboner forbi scanneren uden at skulle løfte en håndscanner.
* **Etiket- og prisskiltsprinter:** Tilslutning af en termisk labelprinter til udskrift af stregkodeetiketter og prisskilte til hjemmelavede varer, gavekurve eller foreningsmerch uden producentstregkode.
* **Kontant- og mønttællevægt:** En digital pengevægt tilsluttet via USB/seriel port i backoffice, som automatisk overfører optalte mønter og sedler direkte til 3-trins Z-rapport-wizarden i Fane 5.
* **Integreret vægt ved salg i løsvægt:** Tilslutning af en godkendt butiksvægt via seriel port til salg af bland-selv-slik, frugt, kaffe eller delikatessevarer pr. 100 g / kg direkte ind i kassebonen.
* **UPS / Nødstrømsbatteri (Powerbank med 230V/USB-C PD):** Ved udendørs festivaler, markeder eller ustabile generatorer sikrer en kompakt UPS mellem stikkontakt og kasseopstilling (laptop + bonprinter + pengeskuffe) uafbrudt drift ved strømudfald.
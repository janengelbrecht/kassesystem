# MIT-licens

Copyright (c) 2026 Jan Engelbrecht Pedersen

Der gives hermed vederlagsfri tilladelse til enhver person, der erhverver en kopi
af denne software og tilhørende dokumentationsfiler ("Softwaren"), til at råde
over Softwaren uden begrænsninger, herunder uden begrænsning retten til at
bruge, kopiere, ændre, flette, offentliggøre, distribuere, underlicensere og/eller
sælge kopier af Softwaren, samt til at tillade personer, som Softwaren stilles
til rådighed for, at gøre det samme, på følgende betingelser:

Ovenstående ophavsretsmeddelelse og denne tilladelsesmeddelelse skal inkluderes
i alle kopier eller væsentlige dele af Softwaren.

SOFTWAREN STILLES TIL RÅDIGHED "SOM DEN ER OG FOREFINDES" UDEN GARANTI AF NOGEN
ART, HVERKEN UDTRYKKELIG ELLER UNDERFORSTÅET, HERUNDER, MEN IKKE BEGRÆNSET TIL,
GARANTIER FOR SALGBARHED, EGNETHED TIL ET BESTEMT FORMÅL OG IKKE-KRÆNKELSE AF
RETTIGHEDER. OPHAVSMÆNDENE ELLER RETTIGHEDSHAVERNE KAN UNDER INGEN
OMSTÆNDIGHEDER HOLDES ANSVARLIGE FOR NOGET KRAV, ERSTATNINGSANSVAR ELLER ANDET
ANSVAR, HVERKEN I KONTRAKT, UDEN FOR KONTRAKT ELLER PÅ ANDET GRUNDLAG, SOM
OPSTÅR SOM FØLGE AF, UD AF ELLER I FORBINDELSE MED SOFTWAREN ELLER BRUGEN AF
ELLER ANDRE HANDLINGER MED SOFTWAREN.

---

## Dansk ansvarsfraskrivelse og juridisk oplysning

### 1. Ansvarsfraskrivelse og status
- **Ingen garanti og intet erstatningsansvar:** Denne software stilles gratis til rådighed som open source *"som den er og forefindes"* (*"AS IS"*). Ophavsmanden yder ingen garanti for fejlfri drift, oppetid eller egnethed til et bestemt formål og kan ikke gøres erstatningsansvarlig for direkte eller indirekte tab, driftstab, datatab eller regnskabsmæssige fejl som følge af brugen af softwaren.
- **Ikke et registreret standardbogføringssystem:** Softwaren er udviklet som et lokalt kasse- og lagersystem (POS) med eksport til eksterne regnskabsprogrammer og er **ikke** anmeldt eller optaget på Erhvervsstyrelsens fortegnelse over godkendte digitale standardbogføringssystemer.
- **Brugerens eget lovmæssige ansvar:** Enhver forening, organisation eller virksomhed, der downloader, kompilerer eller tager softwaren i brug, anvender den som sin egen specialudviklede løsning og bærer selv det fulde ansvar for, at opsætning og drift overholder gældende lovgivning (herunder bogføringsloven, momsbekendtgørelsen og Skattestyrelsens krav til digitale salgsregistreringssystemer).

---

### 2. Forskellen ved omsætning under og over 300.000 kr. (2 år i træk)

Reglerne i bogføringsloven afhænger af virksomhedens eller foreningens nettoomsætning og regnskabspligt:

- **Under 300.000 kr. i nettoomsætning (2 regnskabsår i træk):**
  - Virksomheder og foreninger, der ikke er omfattet af årsregnskabslovens pligt til at indsende årsrapport (f.eks. personligt ejede virksomheder og almindelige foreninger), og som har en nettoomsætning under **300.000 kr.** i to på hinanden følgende regnskabsår, er **undtaget** fra kravet om at bruge et digitalt bogføringssystem registreret på Erhvervsstyrelsens fortegnelse.
  - Bogføringslovens grundlæggende krav om løbende registrering, bilagsdokumentation, kasseafstemning og **5 års sikker opbevaring** gælder dog stadig fra første krone.
  - **Vigtig særregel ved salg af mad og drikke (Kasseloven):** Hvis aktiviteten falder under restaurations-, café-, bar- eller kioskbranchen, indtræder Skattestyrelsens skærpede tekniske krav (elektronisk journal, OCES3-signaturkæde, integreret betaling og SAF-T XML-eksport) allerede ved en årlig omsætning over **50.000 kr.** (op til 10 mio. kr.) — uanset 300.000 kr.-grænsen i bogføringsloven.

- **Over 300.000 kr. i nettoomsætning (2 regnskabsår i træk) eller årsrapportpligt:**
  - Hvis nettoomsætningen overstiger **300.000 kr.** i to på hinanden følgende regnskabsår (eller hvis virksomheden er et selskab såsom ApS/A/S, der er pligtig til at indsende årsrapport), er det lovpligtigt at bogføre i et **godkendt digitalt bogføringssystem** optaget på Erhvervsstyrelsens fortegnelse — eller i et **specialudviklet system**, der opfylder samtlige tekniske krav i bogføringsloven og bekendtgørelsen om specialudviklede digitale bogføringssystemer.
  - **Anvendelse i praksis:** Så længe dette program udelukkende bruges som kasse- og lagersystem (POS), og dagens Z-rapporter samt udlægsbilag eksporteres og bogføres i et registreret online regnskabsprogram (f.eks. Dinero, Billy, e-conomic, WebFinance eller Dynaccount), ligger selve bogføringsfunktionen i det godkendte regnskabsprogram. Bruges systemet derimod som virksomhedens primære bogføringssystem uden et godkendt regnskabsprogram bagved, skal virksomheden overholde alle krav til specialudviklede bogføringssystemer (herunder indlæsning af gyldigt OCES3-certifikat, 5 års sikker opbevaring/backup samt understøttelse af SAF-T og e-fakturering).

---

### 3. Procedure og krav hvis en bruger selv ønsker systemet registreret hos Erhvervsstyrelsen

Hvis en bruger, forening eller softwareudbyder selv ønsker at videreudvikle, tilpasse og udbyde denne software som et **registreret digitalt standardbogføringssystem** på Erhvervsstyrelsens fortegnelse, skal følgende procedure og lovkrav opfyldes for egen regning og risiko:

1. **Teknisk tilpasning til standardbogføringssystem:**
   - Systemet skal udbygges til et komplet bogføringssystem med fuld finansbogføring, offentlig standardkontoplan, automatisk momsopgørelse, understøttelse af afsendelse og modtagelse af e-fakturaer (OIOUBL og Peppol via Nemhandel), MitID-validering af virksomhed ved oprettelse, automatisk CVR-opslag samt eksport i SAF-T-format.
2. **Sikkerhedsdokumentation og revisorerklæring:**
   - Der skal udarbejdes en formel risikovurdering og dokumenteres et højt it-sikkerhedsniveau (typisk underbygget af en uafhængig revisorerklæring efter **ISAE 3000 / ISAE 3402** eller certificering efter **ISO 27001**).
3. **Etablering af 5-års opbevaringsinfrastruktur:**
   - Udbyderen skal etablere sikker cloud-hosting og backup, der garanterer, at slutbrugernes bogførte transaktioner og digitale bilag opbevares uændret i mindst **5 år** fra udgangen af det pågældende regnskabsår — også selvom en slutbruger opsiger sin aftale.
4. **Anmeldelse hos Erhvervsstyrelsen (Virk.dk):**
   - Systemet anmeldes digitalt til Erhvervsstyrelsen via Virk.dk vedlagt systembeskrivelse, teknisk dokumentation, tro- og loveerklæring samt sikkerheds-/revisordokumentation.
   - Først når Erhvervsstyrelsen har godkendt anmeldelsen og tildelt systemet et registreringsnummer (FOB-nummer) på fortegnelsen, må systemet markedsføres eller udbydes som et godkendt digitalt standardbogføringssystem i Danmark.
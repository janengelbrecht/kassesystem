# Sikkerhedspolitik

## Rapportér en sårbarhed

Opret **ikke** et offentligt issue for sikkerhedsfejl. Brug i stedet GitHubs
**"Report a vulnerability"** (fanen *Security → Advisories*) på dette repository.

Beskriv fejlen, hvordan den kan genskabes, og hvilken version det gælder. Du får svar så hurtigt
som muligt. Projektet vedligeholdes af frivillige, så der er ingen garanteret svartid.

## Understøttede versioner

| Version | Understøttet |
|---|---|
| 1.3.x | ✅ |
| < 1.3 | ❌ |

## Gode råd ved drift

- **Skift standard-PIN og adgangskoder** ved første opstart, og slå TOTP-totrinslogin til for
  administratorer og teknikere.
- Læg **aldrig** `data/`, `certs/`, `backups/` eller `exports/` på GitHub eller andre offentlige
  steder. De indeholder salg, brugere, private nøgler og regnskabsdata.
- Opbevar backup-adgangsfrasen og OCES3-certifikatets adgangskode adskilt fra kassen.
- Mobilscanner-serveren er beregnet til et **lukket lokalnet**. Åbn ikke port 8080/8443 mod
  internettet, og stop serveren, når den ikke bruges.
- Brug officielle og opdaterede versioner af OpenSSL 3 og SQLite.

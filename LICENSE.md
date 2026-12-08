# MIT License

Copyright (c) 2026 Jan Engelbrecht Pedersen

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

---

## Disclaimer and Legal Notice (Danish Bookkeeping & Cash Register Act)

### 1. Disclaimer of Liability and Legal Status
- **No Warranty and No Liability:** This software is provided free of charge as open-source software *"AS IS"* without warranty of any kind. The author makes no guarantees regarding error-free operation, uptime, or fitness for a particular purpose and shall not be held liable for any direct or indirect damages, loss of profits, data loss, or accounting errors arising from the use of this software.
- **Not a Registered Standard Bookkeeping System:** This software is developed as a local point-of-sale (POS) and inventory management system with export capabilities to external accounting platforms. It is **not** registered or listed on the Danish Business Authority's (*Erhvervsstyrelsen*) official register of approved digital standard bookkeeping systems.
- **User's Sole Legal Responsibility:** Any association, organization, or business that downloads, compiles, or deploys this software uses it as its own custom-developed (*specialudviklet*) solution and bears sole legal responsibility for ensuring that configuration and operation comply with applicable legislation (including the Danish Bookkeeping Act, the VAT Executive Order, and the Danish Tax Agency's requirements for digital sales registration systems).

---

### 2. Difference Between Revenue Below and Above DKK 300,000 (Two Consecutive Years)

Under the Danish Bookkeeping Act (*Bogføringsloven*), requirements depend on the entity's net revenue and statutory reporting obligations:

- **Net Revenue Below DKK 300,000 (Two Consecutive Financial Years):**
  - Businesses and associations that are not subject to mandatory annual financial statement filing under the Danish Financial Statements Act (such as sole proprietorships and standard associations) and whose net revenue remains below **DKK 300,000** in two consecutive financial years are **exempt** from the requirement to use a digital bookkeeping system listed on the Danish Business Authority's register.
  - However, the fundamental rules of the Bookkeeping Act—continuous transaction recording, voucher documentation, daily cash reconciliation, and **5-year secure retention**—still apply from day one.
  - **Important Special Rule for Food and Beverage Sales (Cash Register Act):** If the activity falls within the restaurant, café, bar, or kiosk sector, the Danish Tax Agency's (*Skattestyrelsen*) heightened technical requirements (immutable electronic journal, OCES3 signature chain, integrated payment terminal, and SAF-T XML export) apply once annual revenue exceeds **DKK 50,000** (up to DKK 10 million), regardless of the DKK 300,000 threshold in the Bookkeeping Act.

- **Net Revenue Above DKK 300,000 (Two Consecutive Financial Years) or Mandatory Annual Reporting:**
  - If net revenue exceeds **DKK 300,000** in two consecutive financial years (or if the entity is a limited company such as ApS or A/S required to file annual reports), bookkeeping must legally be performed in an **approved digital bookkeeping system** listed on the Danish Business Authority's register—or in a **custom-developed system** (*specialudviklet system*) that complies with all technical requirements of the Bookkeeping Act and its executive orders.
  - **Practical Application:** As long as this software is used solely as a POS and inventory terminal, and daily Z-reports and expense vouchers are exported and posted in an approved online accounting system (e.g., Dinero, Billy, e-conomic, WebFinance, or Dynaccount), the statutory bookkeeping function resides within that approved accounting system. If the software is used as the entity's primary bookkeeping ledger without a registered accounting system behind it, the entity must fulfill all statutory requirements for custom-developed bookkeeping systems (including loading a valid OCES3 company certificate, ensuring 5-year secure retention/backup, and supporting SAF-T and e-invoicing).

---

### 3. Procedure and Requirements if a User Wishes to Register the System with the Danish Business Authority

If a user, association, or software provider wishes to further develop, adapt, and commercially or publicly offer this software as a **registered digital standard bookkeeping system** on the Danish Business Authority's register, the following procedure and statutory requirements must be fulfilled at their own expense and risk:

1. **Technical Adaptation into a Standard Bookkeeping System:**
   - The software must be expanded into a complete accounting system featuring full general ledger bookkeeping, the public standard chart of accounts, automated VAT calculation, sending and receiving of e-invoices (OIOUBL and Peppol via Nemhandel), MitID business validation upon onboarding, automated CVR lookup, and SAF-T export.
2. **IT Security Documentation and Auditor Assurance Report:**
   - A formal risk assessment must be prepared, and a high level of IT security must be documented—typically substantiated by an independent auditor's assurance report under **ISAE 3000 / ISAE 3402** or certification under **ISO 27001**.
3. **Establishment of 5-Year Retention Infrastructure:**
   - The provider must operate secure cloud hosting and backup infrastructure ensuring that end-users' posted transactions and digital vouchers are stored unaltered for at least **5 years** from the end of the relevant financial year, even if an end-user terminates their agreement.
4. **Notification and Registration via Virk.dk:**
   - The system must be formally submitted to the Danish Business Authority (*Erhvervsstyrelsen*) via Virk.dk accompanied by a system description, technical documentation, a solemn declaration, and security/auditor documentation.
   - Only after the Danish Business Authority has approved the submission and assigned a registration number (FOB number) on the official register may the software be marketed or offered as an approved digital standard bookkeeping system in Denmark.
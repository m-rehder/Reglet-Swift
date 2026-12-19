# LibreOffice templates (phase 13c)

Writer templates shipped with LibreOffice 26.8.0.3 (`LibreOffice.app/Contents/Resources/template/common/…`), from the
LibreOffice sources (`extras/source/templates`), licensed under the Mozilla Public License 2.0
(<https://mozilla.org/MPL/2.0/>). The `.odt` files are the templates (`.ott`) copied unchanged under the name of the
document; the `.docx` files are the same templates saved by LibreOffice (`soffice --convert-to docx`).

Chosen because each shows something real documents do and generated ones did not:

| File | Shows |
|------|-------|
| `wizard_fax_pri-fax_f.*` | page-anchored frames at body level, `fo:`/`svg:` in the W3C namespaces, user fields / `DOCVARIABLE` |
| `officorr_Modern_business_letter_sans_serif.*` | placeholders (`text:placeholder`, in DOCX temporary content controls) |
| `styles_Default.odt` | a template of styles only, without `content.xml` |
| `offimisc_Businesscard-with-logo.odt` | a frame holding a section with a table |
| `wizard_agenda_3modern.*`, `wizard_report_cnt-01.odt` | tables, hidden and conditional text |
| `personal_CV.odt`, `personal_Resume1page.odt` | lists, frames, images |
| `internal_idxexample.odt` | indexes |

`LibreOfficeTemplateChecks` (RegletFacadeTests) reads, writes and reads back each of them; in .NET, with `REGLET_SOFFICE` set, `OfficeSmokeChecks`
also lets LibreOffice open what Reglet writes.

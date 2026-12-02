# Security policy

Reglet reads DOCX, ODT, PDF, HTML, XLSX and ODS files, validates DOCX, XLSX, ODT/ODS and PDF
files and creates new documents from its own model. The relevant attack surfaces are ZIP/XML
parsing, HTML parsing, PDF parsing, font handling and, in the MCP server, file paths.

## Supported versions

Security updates are provided for the current minor line of the respectively supported major
version (SemVer, see [docs/versioning.md](docs/versioning.md)).

| Version | Supported |
| --- | --- |
| 1.11.x (current) | yes |
| < 1.11 | no |

## Reporting

Please **do not** report via public issues. Use the repository's private vulnerability
reporting channel or a confidential email to the maintainer (contact in the repository
profile).

Please include: affected version, format (DOCX/ODT/PDF/HTML/XLSX/ODS), write or read path, reproduction and
possible impact.

## Process

- Acknowledge within **5 business days**.
- Assess the report, coordinate disclosure and publish a corrected version (SemVer PATCH or
  MINOR depending on impact).
- Please make the bug public only after coordinated disclosure.

## Hardening

Resource limits (`ResourceLimits`) and the readers' internal limits on decoded size and
nesting depth protect against oversized, deeply nested or hostile input. The shipped targets
use neither reflection nor native libraries and embed no font files (see
[ZERO-DEPENDENCY.md](ZERO-DEPENDENCY.md)).

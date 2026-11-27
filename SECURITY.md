# Security policy

Reglet reads existing DOCX/ODT/PDF files (subset) and creates new documents from an own
model. The relevant attack surfaces are ZIP/XML parsing (DOCX/ODT), PDF parsing and font
handling.

## Supported versions

Security updates are provided for the current minor line of the respectively supported major
version (SemVer, see [docs/versioning.md](docs/versioning.md)).

| Version | Supported |
| --- | --- |
| 1.0.x (current) | yes |
| < 1.0 | no |

## Reporting

Please **do not** report via public issues. Use the repository's private vulnerability
reporting channel or a confidential email to the maintainer (contact in the repository
profile).

Please include: affected version, format (DOCX/ODT/PDF), write or read path, reproduction and
possible impact.

## Process

- Acknowledge within **5 business days**.
- Assess the report, coordinate disclosure and publish a corrected version (SemVer PATCH or
  MINOR depending on impact).
- Please make the bug public only after coordinated disclosure.

## Hardening

Resource limits (`ResourceLimits`) and the reader hardening (`ReaderGuard`, decoded-size and
depth limits) protect against oversized, deeply nested or hostile input. The shipped targets
use neither reflection nor native libraries and embed no font files (see
[ZERO-DEPENDENCY.md](ZERO-DEPENDENCY.md)).

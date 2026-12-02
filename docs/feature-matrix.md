# Feature matrix

The state of every feature per format is kept in one place: the
[feature matrix of Reglet (.NET)](https://github.com/m-rehder/Reglet/blob/main/docs/feature-matrix.md).
The Swift port follows each .NET release (this package is at the version named in the [README](../README.md)), so
the matrix applies here with the Swift names (`camelCase` members, `throws` instead of exceptions,
`RegletError` instead of the .NET exception types).

Each section of the matrix has a line "Swift port". The only open one is for filling AcroForms in existing PDFs, which
is planned in .NET as well and not started there either.

Everything else in the matrix, including the newest features (positioned areas, workbooks, validation and the MCP
server), is in this package. The README's [limitations](../README.md#limitations) name what differs by format.

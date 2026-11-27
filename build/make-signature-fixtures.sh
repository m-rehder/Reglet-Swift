#!/usr/bin/env bash
# Regenerates the signed PDFs and certificates in Tests/RegletPdfTests/Fixtures/signatures with
# the .NET library (needs dotnet and the .NET repository, default ../Reglet).
set -euo pipefail
cd "$(dirname "$0")/.."
reference="${REGLET_DOTNET:-$(cd ../Reglet && pwd)}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
sed "s#__REFERENCE__#$reference#g" tools/signature-fixtures/P.csproj.template > "$work/P.csproj"
cp tools/signature-fixtures/Program.cs "$work/Program.cs"
(cd "$work" && dotnet run -c Release -- "$OLDPWD/Tests/RegletPdfTests/Fixtures/signatures")

# The signing key for the writer tests (a test key, not a secret): PKCS#8 and PKCS#1 PEM and its certificate.
keys="Tests/RegletPdfTests/Fixtures/keys"
mkdir -p "$keys"
# The subject keeps the old name: the checked-in key and certificate were made with it.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$keys/signer-pkcs8.pem" -out "$keys/signer.pem" \
  -days 10950 -subj "/CN=Swift Signer/O=PortableDocs Tests" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=digitalSignature,keyCertSign" 2>/dev/null
openssl rsa -in "$keys/signer-pkcs8.pem" -traditional -out "$keys/signer-pkcs1.pem" 2>/dev/null
openssl x509 -in "$keys/signer.pem" -outform DER -out "$keys/signer.cer"
rm "$keys/signer.pem"

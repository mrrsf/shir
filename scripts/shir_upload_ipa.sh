#!/bin/bash
# Usage: shir_upload_ipa.sh <signed.ipa> <build>
# Uploads the install file to Firebase Storage (US bucket: 100 GB/month of downloads free) and prints its URL.
# With GOOGLE_APPLICATION_CREDENTIALS (a service-account file) it uploads with curl straight to the Storage API,
# so the release doesn't have to install the Google Cloud CLI (~40 s). Otherwise it uses gcloud.
set -euo pipefail
BUCKET="${SHIR_BUCKET:-shir-admin.firebasestorage.app}"
if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
  SA="$GOOGLE_APPLICATION_CREDENTIALS"
  KEY="$(mktemp)"; trap 'rm -f "$KEY"' EXIT
  python3 -c 'import json,sys; open(sys.argv[2],"w").write(json.load(open(sys.argv[1]))["private_key"])' "$SA" "$KEY"
  EMAIL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["client_email"])' "$SA")"
  b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
  NOW=$(date +%s)
  H=$(printf '{"alg":"RS256","typ":"JWT"}' | b64)
  C=$(printf '{"iss":"%s","scope":"https://www.googleapis.com/auth/devstorage.full_control","aud":"https://oauth2.googleapis.com/token","iat":%d,"exp":%d}' "$EMAIL" "$NOW" $((NOW + 600)) | b64)
  S=$(printf '%s.%s' "$H" "$C" | openssl dgst -sha256 -sign "$KEY" | b64)
  TOKEN="$(curl -sf -d grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer -d "assertion=$H.$C.$S" https://oauth2.googleapis.com/token \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["access_token"])')"
  NAME="${SHIR_OBJECT:-ipa/Shir.ipa}"; ENC="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$NAME")"
  curl -sf -X POST -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/octet-stream" --data-binary @"$1" \
    "https://storage.googleapis.com/upload/storage/v1/b/$BUCKET/o?uploadType=media&name=$ENC" >/dev/null
  curl -sf -X PATCH -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -d '{"cacheControl":"no-cache"}' \
    "https://storage.googleapis.com/storage/v1/b/$BUCKET/o/$ENC" >/dev/null
  echo "uploaded $1 to gs://$BUCKET/$NAME" >&2
else
  gcloud storage cp "$1" "gs://$BUCKET/ipa/Shir.ipa" \
    --cache-control="no-cache" --content-type="application/octet-stream" >&2
fi
echo "https://firebasestorage.googleapis.com/v0/b/$BUCKET/o/ipa%2FShir.ipa?alt=media&v=$2"

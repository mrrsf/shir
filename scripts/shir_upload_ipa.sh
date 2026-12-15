#!/bin/bash
# Usage: shir_upload_ipa.sh <signed.ipa> <build>
# Uploads the install file to Firebase Storage (US bucket: 100 GB/month of downloads free) and prints its URL.
set -euo pipefail
BUCKET="${SHIR_BUCKET:-shir-admin.firebasestorage.app}"
gcloud storage cp "$1" "gs://$BUCKET/ipa/Shir.ipa" \
  --cache-control="no-cache" --content-type="application/octet-stream" >&2
echo "https://firebasestorage.googleapis.com/v0/b/$BUCKET/o/ipa%2FShir.ipa?alt=media&v=$2"

#!/bin/bash
# Usage: shir_install_page.sh <signed.ipa> <version> <build>   -> fills install/public/
set -euo pipefail
cd "$(dirname "$0")/.."
IPA="$1"; VER="$2"; BUILD="$3"
SHIR_VERSION="${SHIR_VERSION:-local build}"
NOTES="${SHIR_NOTES:-}"
WHEN="$(TZ=Europe/London date "+%-d %b %Y, %H:%M")"
esc(){ printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }
U="https://site.shir.invalid"
D="install/public"; mkdir -p "$D"
if [ -n "${IPA_URL:-}" ]; then
  # The app file lives in Firebase Storage (free downloads); the page only links to it.
  rm -f "$D/Shir.ipa"
  IPA_HREF="$(printf '%s' "$IPA_URL" | sed 's/&/\&amp;/g')"
else
  cp "$IPA" "$D/Shir.ipa"
  IPA_HREF="$U/Shir.ipa?v=$BUILD"
fi
cp swift/ShirLab/Assets.xcassets/AppIcon.appiconset/AppIcon.png "$D/icon.png"
mkdir -p "$D/.well-known"
echo '{"webcredentials":{"apps":["shir-team-id.com.shirmusic.app","shir-team-id.com.shirmusic.admin"]}}' > "$D/.well-known/apple-app-site-association"   # passkeys
cp install/guides.json "$D/guides.json"   # written "A Guide to …" pages the app downloads
if command -v sips >/dev/null; then sips -z 57 57 "$D/icon.png" --out "$D/icon57.png" >/dev/null; else cp "$D/icon.png" "$D/icon57.png"; fi
cat > "$D/manifest.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array>
<dict><key>kind</key><string>software-package</string><key>url</key><string>$IPA_HREF</string></dict>
<dict><key>kind</key><string>display-image</string><key>url</key><string>$U/icon57.png</string></dict>
<dict><key>kind</key><string>full-size-image</string><key>url</key><string>$U/icon.png</string></dict>
</array>
<key>metadata</key><dict>
<key>bundle-identifier</key><string>com.shirmusic.app</string>
<key>bundle-version</key><string>$VER</string>
<key>kind</key><string>software</string>
<key>title</key><string>Shir</string>
</dict></dict></array></dict></plist>
PL
cat > "$D/index.html" <<HT
<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="format-detection" content="telephone=no"><title>Install Shir</title>
<link rel="apple-touch-icon" href="icon.png">
<style>body{margin:0;min-height:100vh;display:flex;flex-direction:column;align-items:center;justify-content:center;
font-family:-apple-system,system-ui;background:linear-gradient(135deg,#140f46,#6e3ceb 60%,#ff698c);color:#fff;text-align:center}
img{width:120px;border-radius:27px;box-shadow:0 10px 30px #0006}a{display:inline-block;margin-top:28px;padding:16px 40px;
border-radius:30px;background:#fff;color:#4b2bb8;font-weight:700;font-size:19px;text-decoration:none}p{opacity:.85;max-width:300px}.v{font-size:22px;font-weight:700;margin-top:4px}.d{margin:6px 0 0;font-size:14px}.n{margin-top:18px;max-width:300px;padding:12px 16px;border-radius:16px;background:#ffffff22;font-size:14px;line-height:1.4}</style></head>
<body><img src="icon.png"><h1>Shir</h1><div class="v">Version $(esc "$SHIR_VERSION")</div><p class="d">Updated $WHEN (UK time)</p>$( [ -n "$NOTES" ] && printf '<div class="n"><b>What\x27s new</b><br>%s</div>' "$(esc "$NOTES")" )
<a href="itms-services://?action=download-manifest&amp;url=https%3A%2F%2Fsite.shir.invalid%2Fmanifest.plist">Install</a>
<p style="font-size:13px;margin-top:30px">Open in Safari on your iPhone. Only works on phones registered with the developer.</p>
<a style="background:#ffffff22;color:#fff;margin-top:6px;padding:12px 28px;font-size:16px" href="https://github.com/mrrsf/shir/releases/download/android/Shir.apk">Shir for Android</a>
</body></html>
HT
echo "Install page ready in $D"

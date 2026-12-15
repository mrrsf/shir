#!/bin/bash
# Shir (kosher Metrolist fork) - one-click iOS build. Double-click in Finder, or: bash ~/Projects/metrolist-kosher/kosher_build.command
cd "$(dirname "$0")"
LOG="$PWD/kosher_build.log"
exec > >(tee "$LOG") 2>&1
echo "== Shir build started $(date) =="
echo "== step 1/2: dependencies (Java 25 + Android SDK, first run only) =="
if ! bash scripts/deps.sh; then echo "== FAILED at deps =="; exit 1; fi
if [ -f "$HOME/.sdkman/bin/sdkman-init.sh" ]; then set +u; source "$HOME/.sdkman/bin/sdkman-init.sh"; fi
[ -d "$HOME/.sdkman/candidates/java/current" ] && export JAVA_HOME="$HOME/.sdkman/candidates/java/current"
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
java -version
echo "== step 2/2: build unsigned IPA (first build is slow, ~30-60 min) =="
if bash ./scripts/build_ios.sh --ipa; then
  cp dist/Metrolist.ipa "$HOME/Projects/Shir.ipa" && echo "== SUCCESS: ~/Projects/Shir.ipa =="
  open -R "$HOME/Projects/Shir.ipa"
else
  echo "== FAILED at build (see log above) =="
fi

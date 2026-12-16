#!/bin/bash
# Compiles the verbatim Kotlin logic (oracle) and regenerates Tests/ShirKosherTests/Resources/expected.json.
# Needs kotlinc (KOTLINC, default ~/tools/kotlinc/bin/kotlinc) and the kotlinx-serialization jars (KX_DIR).
set -euo pipefail
cd "$(dirname "$0")"
KOTLINC="${KOTLINC:-$HOME/tools/kotlinc/bin/kotlinc}"; KX_DIR="${KX_DIR:-$HOME/tools}"
python3 make_oracle.py
CP="$KX_DIR/kx-json.jar:$KX_DIR/kx-core.jar"
OUT="$(mktemp -d)"
"$KOTLINC" -nowarn -cp "$CP" -d "$OUT/oracle.jar" oracle/Oracle.kt oracle/Main.kt ../../../shared/src/commonMain/kotlin/com/metrolist/shared/kosher/KosherSeed.kt
java -cp "$OUT/oracle.jar:$CP:$(dirname "$KOTLINC")/../lib/kotlin-stdlib.jar" com.metrolist.shared.kosher.MainKt \
  ../Tests/ShirKosherTests/Resources/cases.json ../Tests/ShirKosherTests/Resources/expected.json
echo "expected.json regenerated"

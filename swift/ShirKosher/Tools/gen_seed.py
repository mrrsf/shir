#!/usr/bin/env python3
"""Regenerates Sources/ShirKosher/Resources/kosher_seed.json from the Kotlin KosherSeed.kt (single source of truth)."""
import json, os, re, sys
here = os.path.dirname(os.path.abspath(__file__))
src = os.path.join(here, "../../../shared/src/commonMain/kotlin/com/metrolist/shared/kosher/KosherSeed.kt")
text = open(src, encoding="utf-8").read()
def block(name):
    m = re.search(r"val %s: List<String> = listOf\((.*?)\n    \)" % name, text, re.S)
    lits = re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(1))
    def unesc(s):
        return re.sub(r'\\(u[0-9a-fA-F]{4}|.)', lambda x: chr(int(x.group(1)[1:], 16)) if x.group(1)[0] == 'u' else {'n': '\n', 't': '\t', '"': '"', '\\': '\\', '$': '$', "'": "'"}[x.group(1)], s)
    return [unesc(s) for s in lits]
out = {"artists": block("artists"), "female": block("female")}
dst = os.path.join(here, "../Sources/ShirKosher/Resources/kosher_seed.json")
with open(dst, "w", encoding="utf-8") as f:
    json.dump(out, f, ensure_ascii=False, indent=0)
print(len(out["artists"]), "artists,", len(out["female"]), "female")

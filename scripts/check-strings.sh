#!/bin/zsh
# Compares every translatable string in the code with the catalog. Fails when one has no Chinese translation.
set -euo pipefail
cd "${0:A:h}/.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
swift build --product Paperwall >/dev/null
FLAGS=(-swift-version 6 -target arm64-apple-macosx26.0 -sdk "$(xcrun --show-sdk-path)" -c -wmo -parse-as-library -emit-localized-strings)
mkdir "$TMP/app" "$TMP/core"
xcrun swiftc $FLAGS -module-name PaperwallCore -emit-localized-strings-path "$TMP/core" -o "$TMP/core.o" Sources/PaperwallCore/*.swift &
xcrun swiftc $FLAGS -module-name Paperwall -I "$(swift build --show-bin-path)" -emit-localized-strings-path "$TMP/app" -o "$TMP/app.o" Sources/Paperwall/*.swift &
wait
python3 -I - "$TMP" <<'P'
import glob, json, sys
used = {e["key"] for f in glob.glob(sys.argv[1] + "/*/*.stringsdata") for t in json.load(open(f))["tables"].values() for e in t}
assert used, "no strings were extracted"
catalog = json.load(open("Localization/Localizable.xcstrings"))["strings"]
missing = sorted(k for k in used if "zh-Hans" not in catalog.get(k, {}).get("localizations", {}))
unused = sorted(set(catalog) - used)
for k in missing: print("missing:", k)
for k in unused: print("unused: ", k)
print(f"{len(used)} strings, {len(missing)} missing, {len(unused)} unused")
sys.exit(bool(missing))
P

#!/bin/zsh
# Static checks for shipping Swift code (tests are exempt).
# Fails on: force try, force cast, force unwrap, print(), TODO/FIXME, DispatchQueue.main.async, and the
# Console Noir design rules below.
set -u
cd "$(dirname "$0")/.."
files=(${(f)"$(find Packages App Extensions -name '*.swift' -not -path '*/Tests/*' -not -path '*/.build/*' -not -path '*/UITests/*' 2>/dev/null)"})
fail=0
report() { echo "✘ $1"; echo "$2" | head -40; fail=1 }
out=$(grep -nE 'try!' $files 2>/dev/null); [[ -n $out ]] && report "force try" "$out"
out=$(grep -nE '\bas! ' $files 2>/dev/null); [[ -n $out ]] && report "force cast" "$out"
# Postfix `!` after an identifier, ) or ] followed by . ) , ] space or EOL — but not `!=`.
out=$(grep -nE '[A-Za-z0-9_\)\]]!([\.\)\],;: ]|$)' $files 2>/dev/null | grep -vE '^\S+:[0-9]+:\s*(//|///|\*)' | grep -v '!=' ); [[ -n $out ]] && report "force unwrap" "$out"
out=$(grep -nE '(^|[^A-Za-z_\.])print\(' $files 2>/dev/null | grep -vE '//.*print\('); [[ -n $out ]] && report "print()" "$out"
out=$(grep -nE 'TODO|FIXME' $files 2>/dev/null); [[ -n $out ]] && report "TODO/FIXME" "$out"
out=$(grep -nE 'DispatchQueue\.main\.async' $files 2>/dev/null); [[ -n $out ]] && report "DispatchQueue.main.async" "$out"
# No em dashes in text people read (a lone "—" as an empty value is fine).
out=$(grep -nE '"[^"]* — [^"]*"' $files 2>/dev/null | grep -vE '^\S+:[0-9]+:\s*(//|///|\*)'); [[ -n $out ]] && report "em dash in a string (use a full stop or a colon)" "$out"
# Console Noir design rules (BUILD_PROMPT §3.2) for SoniqueUI and the app: radii come only from the design
# system; colours only from Noir tokens; no system dividers or grouped forms. Files still being rebuilt are
# listed in `pending` (now none) and leave the list as each phase lands.
ui=Packages/SoniqueUI/Sources/SoniqueUI
pending=(
 )
design=()
for f in $files; do
  [[ $f == $ui/DesignSystem/* ]] && continue
  [[ $f == $ui/* || $f == App/* ]] || continue
  rel=${f#$ui/}
  (( ${pending[(Ie)$rel]} )) && continue
  design+=$f
done
if (( ${#design} )); then
  out=$(grep -nE 'cornerRadius: *[0-9]' $design 2>/dev/null); [[ -n $out ]] && report "corner radius literal (use Noir.radiusTag/Key/Card/Panel/Sheet or a capsule)" "$out"
  out=$(grep -nE '\.(secondary|primary|tertiary|quaternary)\b|Color\.accentColor|Color\.(red|green|orange|yellow)\b|(foregroundStyle|fill|tint|background|stroke|foregroundColor)\( *\.(red|green|orange|yellow)\b' $design 2>/dev/null); [[ -n $out ]] && report "system colour (use Noir tokens)" "$out"
  out=$(grep -nE 'Divider\(\)|formStyle\(\.grouped\)' $design 2>/dev/null); [[ -n $out ]] && report "system divider or grouped form (use Noir.line / NoirSection)" "$out"
fi
if (( fail )); then echo "Static checks failed."; exit 1; fi
echo "✔ Static checks passed (${#files} files)."

#!/usr/bin/env bash
set -euo pipefail

repo=${1:?usage: widget-c-proof.sh <shipline checkout> <output dir> [states...]}
out=${2:?usage: widget-c-proof.sh <shipline checkout> <output dir> [states...]}
shift 2
states=("$@")
[[ ${#states[@]} -gt 0 ]] || states=(demo one-today one-later none)
mkdir -p "$out"
out=$(cd "$out" && pwd)
sim="$repo/scripts/sim"

step() { printf '\n== %s\n' "$*"; }
on_sim() { "$sim" exec "$1" >/dev/null 2>&1 || true; }

write_snapshot() {
  local filter=$1
  "$sim" exec "xcrun simctl terminate \$SIM com.scowalt.shipline 2>/dev/null || true
f=\$(find \"\$(xcrun simctl getenv \$SIM HOME)/Containers/Shared/AppGroup\" -path '*/Snapshots/snapshot-app.json' | head -1)
/usr/bin/python3 - \"\$f\" '$filter' <<'PY'
import json, sys
path, keep = sys.argv[1], sys.argv[2]
data = json.load(open(sys.argv[1] + '.demo'))
data['deliveries'] = [d for d in data['deliveries'] if keep == 'all' or d['id'] == keep]
json.dump(data, open(path, 'w'), indent=2)
print(path, len(data['deliveries']), 'deliveries:', [d['title'] for d in data['deliveries']])
PY"
}

show_home_widgets() {
  on_sim 'axe button home --udid $SIM; sleep 2'
  for _ in 1 2 3; do
    if "$sim" ui 2>/dev/null | awk -F'\t' '$2 == "Shipline" && $3 == "Widget" { split($4, xy, ","); if (xy[1] >= 0 && xy[1] < 402) found = 1 } END { exit !found }'; then return 0; fi
    on_sim 'axe swipe --start-x 360 --start-y 600 --end-x 40 --end-y 600 --duration 0.4 --delta 10 --udid $SIM; sleep 2'
  done
  echo "the Shipline widgets are not on screen" >&2
  return 1
}

capture() {
  local name=$1
  show_home_widgets
  sleep 2
  "$sim" screenshot "$out/$name-home.png"
  local locked=
  for _ in 1 2 3; do
    on_sim 'axe button lock --udid $SIM; sleep 2; axe button home --udid $SIM; sleep 3'
    if "$sim" ui 2>/dev/null | grep -q 'Shipline, Deliveries Widget'; then locked=1; break; fi
    on_sim 'axe button home --udid $SIM; sleep 2'
  done
  [[ -n $locked ]] || { echo "the simulator did not show the Lock Screen" >&2; return 1; }
  "$sim" screenshot "$out/$name-lock.png"
  on_sim 'axe swipe --start-x 200 --start-y 860 --end-x 200 --end-y 250 --duration 0.3 --delta 10 --udid $SIM; sleep 2'
}

reload_widgets() {
  "$sim" install >/dev/null
  sleep 6
}

step "build, install and launch with -demo so the app writes the 7-delivery snapshot"
"$sim" build
"$sim" ship
"$sim" boot >/dev/null
"$sim" install
on_sim 'rm -rf "$(xcrun simctl getenv $SIM HOME)"/Containers/Shared/AppGroup/*/Snapshots'
"$sim" launch -demo
"$sim" smoke
"$sim" snapshot >"$out/snapshot-demo.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(len(d["deliveries"]), "deliveries:", [x["title"] for x in d["deliveries"]])' "$out/snapshot-demo.json"
"$sim" exec 'f=$(find "$(xcrun simctl getenv $SIM HOME)/Containers/Shared/AppGroup" -path "*/Snapshots/snapshot-app.json" | head -1); cp "$f" "$f.demo"'
sleep 4

for state in "${states[@]}"; do
  case $state in
    demo) filter=all ;;
    one-today) filter=demo_out_for_delivery ;;
    one-later) filter=demo_in_transit ;;
    one-pickup) filter=demo_ready_for_pickup ;;
    none) filter=none ;;
    *) echo "unknown state $state" >&2; exit 2 ;;
  esac
  step "state $state"
  write_snapshot "$filter"
  reload_widgets
  capture "$state"
done

step "screenshots"
ls -1 "$out"/*.png

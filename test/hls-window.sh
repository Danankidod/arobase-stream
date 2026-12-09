#!/bin/sh
# P3 (09/12, mission intégration) : la fenêtre HLS doit tenir le plus long retard des spectateurs
# (90 s, borne de S17-1 dans arobase-live) plus les 10 s de dérive avant recalage du lecteur, et le
# muxer doit tourner sans lecteur (hlsAlwaysRemux), sinon le premier spectateur attend tout le retard.
# Usage : sh test/hls-window.sh <mediamtx.yml> expect-short|expect-window
set -eu
python3 - "$1" "$2" <<'PY'
import re, sys, yaml
cfg, expect = sys.argv[1], sys.argv[2]
c = yaml.safe_load(open(cfg))
count = int(c.get("hlsSegmentCount", 7))  # défaut MediaMTX
m = re.fullmatch(r"(\d+(?:\.\d+)?)(ms|s)", str(c.get("hlsSegmentDuration", "1s")))
window = count * float(m.group(1)) / (1000 if m.group(2) == "ms" else 1)
remux = c.get("hlsAlwaysRemux", False) is True
ok = window >= 100 and remux
print(f"{cfg}: fenêtre >= {window:g} s, hlsAlwaysRemux {remux}")
if expect == "expect-window" and not ok:
    sys.exit("ÉCHEC : fenêtre < 100 s ou muxer pas toujours actif")
if expect == "expect-short" and ok:
    sys.exit("ÉCHEC : la config figée d'avant P3 devrait être trop courte")
print("OK")
PY

#!/bin/sh
# Chemin de TEST de l'usine (15/12). test/usine n'est ouvert qu'à l'utilisateur usine-test
# (STREAM_TEST_PUBLISH_HASH), en plus du publisher historique. Il n'enregistre rien et ne
# prévient pas arobase-live. Config réelle générée par start.sh, vrai MediaMTX, vrai ffmpeg.
#   (a) bon mot de passe sur test/usine          → publication acceptée, playlist HLS servie
#   (b) mauvais mot de passe                     → refusé
#   (c) identifiants usine-test sur live/<clé>   → refusé
#   (d) test/usine : aucun enregistrement, aucun webhook (témoin live/ctrl : les deux)
#   (e) sans STREAM_TEST_PUBLISH_HASH            → refusé
#   (f) hash invalide (tentative d'injection YAML) → refusé, valeur absente de la config et du log
# Usage : MEDIAMTX_BIN=<mediamtx 1.19.1> sh test/test-publisher.sh <mediamtx.yml> <start.sh> expect-dedicated|expect-missing
#   expect-missing : config figée d'avant le chemin de test, le cas (a) doit échouer.
set -u
abs() { (cd "$(dirname "$1")" && printf '%s/%s' "$(pwd)" "$(basename "$1")"); }
cfg=$(abs "$1"); start=$(abs "$2"); expect=${3:-expect-dedicated}
mtx=${MEDIAMTX_BIN:?MEDIAMTX_BIN : chemin du binaire MediaMTX 1.19.1}
P_RTMP=29350; P_RTMPS=29360; P_HLS=29889; P_PB=29998; P_API=29997
w=$(mktemp -d); mpid=
mkdir -p "$w/bin"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/nginx"; cp "$w/bin/nginx" "$w/bin/mediamtx"; chmod +x "$w/bin/"*
printf '#!/bin/sh\necho "$1 $MTX_PATH" >> %s/hooks.log\n' "$w" > "$w/hook.sh"; chmod +x "$w/hook.sh"
: > "$w/hooks.log"

pw=$(openssl rand -hex 24)
hash=$(printf '%s' "$pw" | openssl dgst -sha256 -binary | openssl base64 -A)
legacy=ctl$(openssl rand -hex 8)
bad=$(printf '%s\n  - user: injecte-zz9' "$hash")

stop_mtx() { [ -n "$mpid" ] && { kill "$mpid" 2>/dev/null; wait "$mpid" 2>/dev/null; }; mpid=; }
trap 'stop_mtx; rm -rf "$w"' EXIT INT TERM

gen() { # <STREAM_TEST_PUBLISH_HASH, vide = absente>
  rm -f "$w/rt.yml"
  ( unset STREAM_TEST_PUBLISH_HASH STREAM_PUBLISH_MASTER STREAM_PUBLISH_KEYS CF_Token CF_Zone_ID
    [ -n "$1" ] && export STREAM_TEST_PUBLISH_HASH="$1"
    PATH="$w/bin:$PATH" STREAM_PUBLISH_PASSWORD="$legacy" RECORDINGS_DIR="$w/absent" \
      MEDIAMTX_CONFIG="$cfg" RUNTIME_CONFIG="$w/rt.yml" sh "$start" > "$w/start.log" 2>&1 ) || true
  sed -e "s|^rtmpAddress: .*|rtmpAddress: :$P_RTMP|" -e "s|^rtmpsAddress: .*|rtmpsAddress: :$P_RTMPS|" \
      -e "s|^hlsAddress: .*|hlsAddress: :$P_HLS|" -e "s|^playbackAddress: .*|playbackAddress: :$P_PB|" \
      -e "s|^apiAddress: .*|apiAddress: 127.0.0.1:$P_API|" \
      -e "s|^  recordPath: .*|  recordPath: $w/rec/%path/%Y-%m-%d_%H-%M-%S_%f|" \
      -e "s|/notify.sh |$w/hook.sh |" "$w/rt.yml" > "$w/rt.test.yml"
}
run_mtx() {
  "$mtx" "$w/rt.test.yml" > "$w/mtx.log" 2>&1 & mpid=$!
  i=0; until grep -q -E "\[RTMP\] (started|listener opened)" "$w/mtx.log"; do
    i=$((i + 1)); [ "$i" -gt 50 ] && { echo "MediaMTX ne démarre pas :"; tail -n 5 "$w/mtx.log"; exit 2; }
    sleep 0.2
  done
}
# Le verdict vient du log de MediaMTX, pas du code de sortie de ffmpeg : depuis 1.19.1, un refus
# d'authentification n'arrive qu'après un délai anti-force-brute (4 à 5 s mesurés), et un ffmpeg
# plus court sort en 0 sans l'avoir vu.
push() { # <chemin> <user> <pass> <secondes> → 0 si MediaMTX a accepté la publication
  b_ok=$(grep -c "is publishing to path '$1'" "$w/mtx.log"); b_ko=$(grep -c "authentication failed" "$w/mtx.log")
  ffmpeg -hide_banner -loglevel error -re -f lavfi -i testsrc=size=320x240:rate=15 -t "$4" \
    -c:v libx264 -preset ultrafast -tune zerolatency -g 15 \
    -f flv "rtmp://127.0.0.1:$P_RTMP/$1?user=$2&pass=$3" > /dev/null 2>&1 & fp=$!
  ( sleep 25; kill "$fp" 2>/dev/null ) & kp=$!
  wait "$fp"; ff=$?
  kill "$kp" 2>/dev/null; wait "$kp" 2>/dev/null
  i=0
  while :; do
    ok=$(( $(grep -c "is publishing to path '$1'" "$w/mtx.log") - b_ok ))
    ko=$(( $(grep -c "authentication failed" "$w/mtx.log") - b_ko ))
    if [ "$ok" -gt 0 ] || [ "$ko" -gt 0 ] || [ "$i" -ge 40 ]; then break; fi
    i=$((i + 1)); sleep 0.25
  done
  echo "publication acceptée=$ok, refus d'authentification=$ko, ffmpeg exit=$ff" > "$w/last"
  [ "$ok" -gt 0 ]
}

fails=0; a_ok=no
check() { # <cas> <libellé> <0 = OK> <détail>
  if [ "$3" -eq 0 ]; then echo "OK    ($1) $2 · $4"; else echo "ÉCHEC ($1) $2 · $4"; fails=$((fails + 1)); fi
}

echo "config : $1 ; start.sh : $2 ; MediaMTX $("$mtx" --version 2>&1 | head -n 1)"

gen "$hash"
echo "start.sh, hash valide : utilisateurs usine-test générés = $(grep -c 'user: usine-test' "$w/rt.yml")"
run_mtx
push test/usine usine-test "$pw" 8 & pp=$!
sleep 6
code=$(curl -s -o "$w/pl.m3u8" -w '%{http_code}' "http://127.0.0.1:$P_HLS/test/usine/index.m3u8?cookieCheck=1")
wait "$pp"; rc=$?
[ "$rc" -eq 0 ] && [ "$code" = 200 ] && grep -q '#EXTM3U' "$w/pl.m3u8"; r=$?
[ "$r" -eq 0 ] && a_ok=yes
check a "bon mot de passe sur test/usine : publié, HLS servi" "$r" "$(cat "$w/last"), HLS HTTP $code"

push test/usine usine-test "wrong$pw" 3; rc=$?
[ "$rc" -ne 0 ]; check b "mauvais mot de passe : refusé" $? "$(cat "$w/last")"

push live/marque-x usine-test "$pw" 3; rc=$?
[ "$rc" -ne 0 ]; check c "usine-test sur live/marque-x : refusé" $? "$(cat "$w/last")"

push test/usine publisher "$legacy" 4; rc1=$?
push live/ctrl publisher "$legacy" 4; rc2=$?
sleep 2
rec_test=$(find "$w/rec/test" -type f 2>/dev/null | wc -l | tr -d ' ')
rec_ctrl=$(find "$w/rec/live/ctrl" -type f 2>/dev/null | wc -l | tr -d ' ')
hook_test=$(grep -c ' test/usine$' "$w/hooks.log")
hook_ctrl=$(grep -c ' live/ctrl$' "$w/hooks.log")
[ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && [ "$rec_test" -eq 0 ] && [ "$hook_test" -eq 0 ] && [ "$rec_ctrl" -gt 0 ] && [ "$hook_ctrl" -gt 0 ]
check d "test/usine : ni enregistrement ni webhook (témoin live/ctrl : oui)" $? \
  "fichiers test/usine=$rec_test, webhooks test/usine=$hook_test ; témoin : fichiers=$rec_ctrl, webhooks=$hook_ctrl ; verdict des publications (0 = acceptée) : test/usine=$rc1, live/ctrl=$rc2"
stop_mtx

gen ""
n=$(grep -c 'user: usine-test' "$w/rt.yml")
run_mtx
push test/usine usine-test "$pw" 3; rc=$?; last=$(cat "$w/last")
stop_mtx
[ "$n" -eq 0 ] && [ "$rc" -ne 0 ]; check e "sans STREAM_TEST_PUBLISH_HASH : refusé" $? "usine-test générés=$n, $last"

gen "$bad"
n=$(grep -c 'user: usine-test' "$w/rt.yml"); inj=$(grep -c 'injecte-zz9' "$w/rt.yml")
leak=$(grep -c -F "$hash" "$w/start.log"); logged=$(grep -c 'STREAM_TEST_PUBLISH_HASH invalide' "$w/start.log")
run_mtx
push test/usine usine-test "$pw" 3; rc=$?; last=$(cat "$w/last")
stop_mtx
[ "$n" -eq 0 ] && [ "$inj" -eq 0 ] && [ "$leak" -eq 0 ] && [ "$rc" -ne 0 ]
check f "hash invalide (injection) : refusé, valeur ni dans la config ni dans le log" $? \
  "usine-test=$n, injecté=$inj, valeur dans le log=$leak, ligne de log=$logged, $last"

echo "échecs : $fails / 6"
case "$expect" in
  expect-missing) [ "$a_ok" = no ] && { echo "OK : la config d'avant n'a pas de chemin de test dédié"; exit 0; }
                  echo "ÉCHEC : la config figée d'avant devrait refuser usine-test"; exit 1 ;;
  *) [ "$fails" -eq 0 ] && { echo "TOUT OK"; exit 0; }; exit 1 ;;
esac

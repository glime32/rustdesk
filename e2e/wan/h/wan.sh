#!/bin/bash
# wan.sh SECRET WORK OUT TAG: file transfers between this runner and three hosts on another machine across the internet
# (the 1.5.5 release, the base build, the build under test), WebRTC forced as the only direct transport.
#   Released receiver: base and combo send to 1.5.5, in both directions, alternating. New receiver: both ends one build.
# Prints times, transports and counts only. Uploads are timed on the receiving machine.
set -uo pipefail
S=$1; W=$2; OUT=$3; TAG=$4; HERE=$(cd "$(dirname "$0")" && pwd)
mapfile -t L < "$S"; IP=${L[0]}; KEY=${L[1]}; PW=${L[2]}; declare -A ID=([r155]=${L[3]} [base]=${L[4]} [combo]=${L[5]})
MB=${MB:-128}; ROUNDS=${ROUNDS:-5}; NEWROUNDS=${NEWROUNDS:-2}
mkdir -p "$OUT" "$W/run" "$W/data"; chmod 777 "$W/run"; cp "$HERE"/{xw.py,loginctl,reorder.py} "$W/run/"; chmod +x "$W/run/loginctl"
docker build -q -t rdwre "$HERE" > /dev/null || { echo "image build failed"; exit 1; }
docker run -d --name ctl --network host --shm-size=512m \
  --add-host rs-ny.rustdesk.com:127.0.0.1 --add-host rs-sg.rustdesk.com:127.0.0.1 --add-host rs-cn.rustdesk.com:127.0.0.1 --add-host rs-ph.rustdesk.com:127.0.0.1 \
  --add-host api.rustdesk.com:127.0.0.1 --add-host admin.rustdesk.com:127.0.0.1 \
  -v "$W:/work" -v "$W/run/loginctl:/usr/bin/loginctl:ro" rdwre sleep infinity > /dev/null
X()  { docker exec    --user 1000 -e HOME=/home/ubuntu -e DISPLAY=:99 -e LIBGL_ALWAYS_SOFTWARE=1 ctl bash -c "$*"; }
XD() { docker exec -d --user 1000 -e HOME=/home/ubuntu -e DISPLAY=:99 -e LIBGL_ALWAYS_SOFTWARE=1 ctl bash -c "$*"; }
RL="debug,reqwest=warn,hyper_util=warn,rustls=warn,webrtc=warn,webrtc_dtls=debug"
X "C=\$HOME/.config/rustdesk; mkdir -p \$C/peers \$HOME/logs \$HOME/recv
printf \"rendezvous_server = ''\nnat_type = 0\nserial = 0\n\n[options]\ncustom-rendezvous-server = '$IP:48116'\nrelay-server = '$IP:48117'\nkey = '$KEY'\nenable-lan-discovery = 'N'\nenable-check-update = 'N'\n\" > \$C/RustDesk2.toml
printf \"[options]\nenable-webrtc = 'Y'\nenable-udp-punch = 'N'\nenable-ipv6-punch = 'N'\nenable-tcp-punch = 'N'\n\" > \$C/RustDesk_local.toml
(Xvfb :99 -screen 0 1280x800x24 -nolisten tcp > /dev/null 2>&1 &); sleep 1; (openbox > /dev/null 2>&1 &)"
head -c $((MB * 1048576)) /dev/urandom > "$W/data/up.bin"; chmod a+r "$W/data/up.bin"
UPSHA=$(sha256sum "$W/data/up.bin" | cut -c1-16); echo "$TAG upload source sha=$UPSHA" >> "$OUT/xfer.txt"
IF=$(ip -4 route get "$IP" | sed -n 's/.* dev \([^ ]*\).*/\1/p'); TX=/sys/class/net/$IF/statistics/tx_bytes
RTT=$(python3 - "$IP" <<'PY'
import socket, sys, time
b = 9e9
for _ in range(7):
    t = time.monotonic(); s = socket.create_connection((sys.argv[1], 48117), 10); b = min(b, time.monotonic() - t); s.close()
print('%.1f' % (b * 1000))
PY
)
echo "$TAG cpu=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | xargs) cpus=$(nproc) tcp_connect_ms=$RTT" | tee -a "$OUT/xfer.txt"
stop() { X "pkill -9 -x rustdesk; pkill -f xw.p[y]; true" 2> /dev/null; }
# xfer NAME CONTROLLER-BUILD HOST-BUILD down|up
xfer() {
  local n=$TAG-$1 c=$2 h=$3 dir=$4 id=${ID[$3]} res sha=- jobs json cap=
  stop; X "rm -rf \$HOME/.local/share/logs/RustDesk \$HOME/recv/*; : > \$HOME/logs/ctl.log"; rm -f "$W/run/xw.txt"
  if [ $dir = down ]; then jobs=write_jobs; json="{\"id\":1,\"remote\":\"/work/data/f$MB.bin\",\"to\":\"/home/ubuntu/recv/$n.bin\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":true,\"auto_start\":true}"
  else jobs=read_jobs; json="{\"id\":1,\"remote\":\"/home/ubuntu/recv/$n.bin\",\"to\":\"/work/data/up.bin\",\"show_hidden\":false,\"file_num\":0,\"is_remote\":false,\"auto_start\":true}"; fi
  printf "[info]\nusername = 'ubuntu'\nhostname = 'host'\nplatform = 'Linux'\n\n[transfer]\n%s = ['%s']\n" "$jobs" "$json" | docker exec -i --user 1000 ctl bash -c "cat > /home/ubuntu/.config/rustdesk/peers/$id.toml"
  if [ $dir = down ] && [ -n "${CAP:-}" ]; then sudo tcpdump -q -n -i "$IF" -s 80 -B 32768 -w "$W/cap.pcap" "udp and src host $IP" > /dev/null 2>&1 & sleep 1; fi
  local t0=$(date +%s) x0=$(cat $TX)
  [ $dir = down ] && XD "exec python3 /work/run/xw.py /home/ubuntu/recv/$n.bin /work/run/xw.txt 400"
  XD "cd \$HOME && RUST_LOG=$RL exec /work/app-$c/usr/share/rustdesk/rustdesk --file-transfer $id --password $PW >> \$HOME/logs/ctl.log 2>&1"
  if [ $dir = down ]; then
    while [ $(( $(date +%s) - t0 )) -lt 420 ]; do [ -s "$W/run/xw.txt" ] && break; sleep 0.5; done
    res=$(cat "$W/run/xw.txt" 2> /dev/null || echo "secs=none"); sha=$(X "sha256sum \$HOME/recv/$n.bin 2> /dev/null | cut -c1-16")
  else
    # finished: the whole file has left this machine and the interface has been quiet for 4 s
    local q=0 a b; a=$(cat $TX)
    while [ $(( $(date +%s) - t0 )) -lt 420 ]; do sleep 1; b=$(cat $TX); if [ $((b - x0)) -gt $((MB * 1048576)) ] && [ $((b - a)) -lt 30000 ]; then q=$((q + 1)); else q=0; fi; a=$b; [ $q -ge 4 ] && break; done
    res="sent_mib=$(( (b - x0) / 1048576 ))"; [ $q -lt 4 ] && res="$res not_quiet_after_420s"
  fi
  if [ $dir = down ] && [ -n "${CAP:-}" ]; then sleep 1; sudo pkill -x tcpdump; sleep 1; cap=" capture: $(sudo python3 "$W/run/reorder.py" "$W/cap.pcap")"; sudo rm -f "$W/cap.pcap"; fi
  local logs; logs=$(X "cat \$HOME/logs/ctl.log \$(find \$HOME/.local/share/logs/RustDesk -name '*.log')" 2> /dev/null)
  if ! grep -a -q 'rendezvous server:' <<< "$logs" || grep -a 'rendezvous server:' <<< "$logs" | grep -q 'rustdesk\.com'; then echo "configuration not in effect, stopping"; stop; exit 1; fi
  local tr disc; tr=$(grep -a -o -E 'used to establish [A-Za-z0-9/ ]* connection' <<< "$logs" | tail -1 | sed 's/used to establish //; s/ connection//; s/ /_/g')
  disc=$(X "cat \$(find \$HOME/.local/share/logs/RustDesk -name '*.log')" 2> /dev/null | grep -a -c 'discarded duplicated packet')
  X "cat \$(find \$HOME/.local/share/logs/RustDesk -name '*.log')" 2> /dev/null | grep -a -v 'discarded duplicated' | tail -n 400 > "$OUT/$n.log"
  stop
  echo "xfer name=$n ctl=$c host=$h dir=$dir mb=$MB transport=${tr:-none} $res sha=$sha discarded_here=$disc$cap" | tee -a "$OUT/xfer.txt"
}
if [ "${MODE:-}" = three ]; then
  # three builds send to the 1.5.5 host, the order rotating
  V=(base nop4 combo)
  for r in $(seq $ROUNDS); do for k in 0 1 2; do v=${V[$(( (r + k) % 3 ))]}; xfer up-$v-$r $v r155 up; done; done
  docker rm -f ctl > /dev/null 2>&1
  echo "transfers: $(grep -c '^xfer' "$OUT/xfer.txt"), over WebRTC: $(grep -c 'transport=WebRTC' "$OUT/xfer.txt")"; exit 0
fi
if [ "${MODE:-}" = uponly ]; then
  # this runner sends to the 1.5.5 host only; the build that goes first alternates
  for r in $(seq $ROUNDS); do
    if [ $((r % 2)) = 1 ]; then o="base combo"; else o="combo base"; fi
    for v in $o; do xfer up-$v-$r $v r155 up; done
  done
  docker rm -f ctl > /dev/null 2>&1
  echo "transfers: $(grep -c '^xfer' "$OUT/xfer.txt"), over WebRTC: $(grep -c 'transport=WebRTC' "$OUT/xfer.txt")"; exit 0
fi
for r in $(seq $ROUNDS); do
  xfer up-base-$r base r155 up; xfer up-combo-$r combo r155 up
  xfer down-base-$r r155 base down; xfer down-combo-$r r155 combo down
done
CAP=1; xfer cap-base r155 base down; xfer cap-combo r155 combo down; CAP=
for r in $(seq $NEWROUNDS); do for v in base combo; do xfer new-up-$v-$r $v $v up; xfer new-down-$v-$r $v $v down; done; done
docker rm -f ctl > /dev/null 2>&1
echo "transfers: $(grep -c '^xfer' "$OUT/xfer.txt"), over WebRTC: $(grep -c 'transport=WebRTC' "$OUT/xfer.txt")"

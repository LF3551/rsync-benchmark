#!/usr/bin/env bash
# rsync flags, scp, tar and rclone over SSH between two containers, at four link speeds.
# Prints one tab-separated line per run: test, link, method, seconds, megabytes sent by the source.
#   ./setup.sh && ./bench.sh | tee results.tsv
#   TESTS="tree text" LINKS="lan 100mbit" ./bench.sh      # run a part of it
#   SKIP='scp -r|rclone, ' ./bench.sh                     # leave out methods by name (regex)
set -euo pipefail
TESTS="${TESTS:-tree text random rerun delta cipher}"
LINKS="${LINKS:-lan 1gbit 100mbit 20mbit}"
FAST_RUNS="${FAST_RUNS:-3}"     # repeats on the two fast links; slow links are bandwidth-bound

src() { docker exec rsb-src bash -c "$1"; }
dst() { docker exec rsb-dst bash -c "$1"; }

# Shape both directions: rate limit plus half of the round-trip delay on each side.
link() {
  local spec
  case "$1" in
    lan)     spec="" ;;
    1gbit)   spec="rate 1gbit delay 0.5ms" ;;
    100mbit) spec="rate 100mbit delay 10ms" ;;
    20mbit)  spec="rate 20mbit delay 25ms" ;;
    *) echo "unknown link $1" >&2; exit 1 ;;
  esac
  for c in rsb-src rsb-dst; do
    docker exec "$c" tc qdisc del dev eth0 root 2>/dev/null || true
    if [ -n "$spec" ]; then docker exec "$c" tc qdisc add dev eth0 root netem $spec limit 100000; fi
  done
}
runs_for() { case "$1" in lan|1gbit) echo "$FAST_RUNS" ;; *) echo 1 ;; esac; }
median() { sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}'; }

# measure <test> <link> <method> <prepare-on-dst> <command-on-src>
measure() {
  local test="$1" lnk="$2" method="$3" prep="$4" cmd="$5" n t0 t1 b0 b1 times="" bytes=""
  if [[ -n "$skip" && "$method" =~ $skip ]]; then return 0; fi
  n=$(runs_for "$lnk")
  for _ in $(seq "$n"); do
    dst "$prep; sync"
    b0=$(src 'cat /sys/class/net/eth0/statistics/tx_bytes')
    t0=$(src 'date +%s.%N')
    src "$cmd" >/dev/null
    t1=$(src 'date +%s.%N')
    b1=$(src 'cat /sys/class/net/eth0/statistics/tx_bytes')
    times+="$(echo "$t1 - $t0" | bc -l)"$'\n'
    bytes+="$(echo "($b1 - $b0) / 1048576" | bc -l)"$'\n'
  done
  printf '%s\t%s\t%s\t%.1f\t%.1f\n' "$test" "$lnk" "$method" \
    "$(printf '%s' "$times" | median)" "$(printf '%s' "$bytes" | median)"
}

CLEAN='rm -rf /dest/* /dest/.[!.]* 2>/dev/null; mkdir -p /dest'
RCLONE=':sftp,host=dst,user=root,key_file=/root/.ssh/id_ed25519,shell_type=unix:/dest/tree'

for lnk in $LINKS; do
  link "$lnk"
  # scp -r and rclone need hours on the slowest link, so they are left out there unless SKIP says otherwise.
  skip="${SKIP:-}"
  if [ "$lnk" = 20mbit ]; then skip="${SKIP:-scp -r|rclone, }"; fi

  if [[ " $TESTS " == *" tree "* ]]; then      # first copy of 21,000 small files
    measure tree "$lnk" "rsync -a"              "$CLEAN" 'rsync -a /data/tree dst:/dest/'
    measure tree "$lnk" "rsync -a --zc=zlib"    "$CLEAN" 'rsync -a -z --zc=zlib /data/tree dst:/dest/'
    measure tree "$lnk" "rsync -az (zstd)"      "$CLEAN" 'rsync -a -z /data/tree dst:/dest/'
    measure tree "$lnk" "rsync -a --zc=lz4"     "$CLEAN" 'rsync -a -z --zc=lz4 /data/tree dst:/dest/'
    measure tree "$lnk" "5 rsync in parallel"   "$CLEAN" 'cd /data && ls -d tree/*/ | xargs -P 5 -I{} rsync -aR {} dst:/dest/'
    measure tree "$lnk" "scp -r"                "$CLEAN" 'scp -q -r /data/tree dst:/dest/'
    measure tree "$lnk" "scp -r -O (legacy)"    "$CLEAN" 'scp -q -r -O /data/tree dst:/dest/'
    measure tree "$lnk" "scp -r -C (zlib)"      "$CLEAN" 'scp -q -r -C /data/tree dst:/dest/'
    measure tree "$lnk" "tar | ssh"             "$CLEAN" 'tar -C /data -cf - tree | ssh dst "tar -C /dest -xf -"'
    measure tree "$lnk" "tar | zstd | ssh"      "$CLEAN" 'tar -C /data -cf - tree | zstd -3 -T0 -c | ssh dst "zstd -dc | tar -C /dest -xf -"'
    measure tree "$lnk" "rclone, 4 transfers"   "$CLEAN" "rclone sync -q /data/tree '$RCLONE' --transfers 4 --checkers 8"
    measure tree "$lnk" "rclone, 16 transfers"  "$CLEAN" "rclone sync -q /data/tree '$RCLONE' --transfers 16 --checkers 16"
  fi

  if [[ " $TESTS " == *" text "* ]]; then      # one 300 MB file of source code
    measure text "$lnk" "rsync -a"              "$CLEAN" 'rsync -a /data/text.bin dst:/dest/'
    measure text "$lnk" "rsync -a --zc=zlib"    "$CLEAN" 'rsync -a -z --zc=zlib /data/text.bin dst:/dest/'
    measure text "$lnk" "rsync -az (zstd)"      "$CLEAN" 'rsync -a -z /data/text.bin dst:/dest/'
    measure text "$lnk" "rsync -a --zc=lz4"     "$CLEAN" 'rsync -a -z --zc=lz4 /data/text.bin dst:/dest/'
    measure text "$lnk" "scp"                   "$CLEAN" 'scp -q /data/text.bin dst:/dest/'
    measure text "$lnk" "scp -C"                "$CLEAN" 'scp -q -C /data/text.bin dst:/dest/'
  fi

  if [[ " $TESTS " == *" random "* ]]; then    # one 300 MB file that does not compress
    measure random "$lnk" "rsync -a"            "$CLEAN" 'rsync -a /data/random.bin dst:/dest/'
    measure random "$lnk" "rsync -az (zstd)"    "$CLEAN" 'rsync -a -z /data/random.bin dst:/dest/'
    if [ "$lnk" != 20mbit ]; then
      measure random "$lnk" "rsync -a --zc=zlib" "$CLEAN" 'rsync -a -z --zc=zlib /data/random.bin dst:/dest/'
      measure random "$lnk" "scp"                "$CLEAN" 'scp -q /data/random.bin dst:/dest/'
    fi
  fi

  if [[ " $TESTS " == *" rerun "* ]]; then     # second run, nothing changed
    dst "$CLEAN"; src 'rsync -a /data/tree dst:/dest/'
    measure rerun "$lnk" "rsync -a"             'true' 'rsync -a /data/tree dst:/dest/'
    measure rerun "$lnk" "rsync -a --checksum"  'true' 'rsync -a -c /data/tree dst:/dest/'
    measure rerun "$lnk" "rclone sync"          'true' "rclone sync -q /data/tree '$RCLONE' --transfers 4 --checkers 8"
  fi

  if [[ " $TESTS " == *" delta "* ]]; then     # a 300 MB file already on the other side, then changed
    src 'cp /data/random.bin /data/changed.bin && head -c 1M /dev/urandom | dd of=/data/changed.bin bs=1M seek=150 conv=notrunc status=none'
    src '{ head -c 1K /dev/urandom; cat /data/random.bin; } > /data/shifted.bin'
    SEED='rm -rf /dest/*; cp /seed/random.bin /dest/changed.bin; cp /seed/random.bin /dest/shifted.bin'
    dst 'mkdir -p /seed'; src 'rsync -a /data/random.bin dst:/seed/'
    measure delta "$lnk" "1 MB overwritten, delta"       "$SEED" 'rsync -a /data/changed.bin dst:/dest/'
    measure delta "$lnk" "1 MB overwritten, --whole-file" "$SEED" 'rsync -a -W /data/changed.bin dst:/dest/'
    measure delta "$lnk" "1 MB overwritten, --inplace"   "$SEED" 'rsync -a --inplace /data/changed.bin dst:/dest/'
    measure delta "$lnk" "1 KB inserted at start, delta" "$SEED" 'rsync -a /data/shifted.bin dst:/dest/'
  fi

  if [[ " $TESTS " == *" cipher "* && "$lnk" == lan ]]; then   # CPU cost of the SSH cipher
    for c in chacha20-poly1305@openssh.com aes128-gcm@openssh.com aes256-gcm@openssh.com aes128-ctr; do
      measure cipher "$lnk" "$c" "$CLEAN" "rsync -a -e 'ssh -c $c' /data/random.bin dst:/dest/"
    done
  fi
done
link lan

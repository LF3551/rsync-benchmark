#!/usr/bin/env bash
# Builds the image, starts two containers on their own network and prepares the public test data.
#   ./setup.sh        then ./bench.sh, ./verify-behavior.sh, and ./teardown.sh at the end
set -euo pipefail
KERNEL_URL="${KERNEL_URL:-https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.tar.xz}"
TREE_DIRS="${TREE_DIRS:-include fs net kernel Documentation}"
BIG_MB="${BIG_MB:-300}"

docker build -q -t rsync-bench .
docker network create rsync-bench-net >/dev/null 2>&1 || true
for name in src dst; do
  docker rm -f "rsb-$name" >/dev/null 2>&1 || true
  docker run -d --name "rsb-$name" --hostname "$name" --network rsync-bench-net --cap-add NET_ADMIN rsync-bench >/dev/null
done

# Throwaway key pair that exists only inside these two containers.
docker exec rsb-src ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519
docker exec rsb-src cat /root/.ssh/id_ed25519.pub | docker exec -i rsb-dst sh -c 'cat > /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys'
docker exec rsb-src ssh dst true

docker exec -e KERNEL_URL="$KERNEL_URL" -e TREE_DIRS="$TREE_DIRS" -e BIG_MB="$BIG_MB" rsb-src bash -euo pipefail -c '
  cd /data
  curl -fsSL -o linux.tar.xz "$KERNEL_URL"
  mkdir -p full && tar -xf linux.tar.xz -C full --strip-components=1
  mkdir -p tree && for d in $TREE_DIRS; do mv "full/$d" tree/; done
  # One large compressible file: the rest of the source tree as an uncompressed tar, cut to size.
  { tar -cf - -C full . 2>/dev/null || true; } | head -c "${BIG_MB}M" > text.bin
  # One large file that does not compress.
  head -c "${BIG_MB}M" /dev/urandom > random.bin
  rm -rf full linux.tar.xz
  echo "tree: $(find tree -type f | wc -l) files, $(du -sm tree | cut -f1) MB"
  ls -l text.bin random.bin | awk "{print \$9, \$5/1048576 \" MB\"}"
  rsync --version | head -1; ssh -V 2>&1; rclone version | head -1
'

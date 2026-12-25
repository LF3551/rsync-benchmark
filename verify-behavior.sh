#!/usr/bin/env bash
# Behaviour checks for rsync 3.x in a throwaway container: every claim prints its command and output.
#   ./verify-behavior.sh        (needs the image built by ./setup.sh)
set -euo pipefail
docker run --rm -i rsync-bench bash -s <<'EOS'
set -uo pipefail
cd "$(mktemp -d)"
say() { printf '\n=== %s\n' "$*"; }
run() { printf '$ %s\n' "$*"; eval "$*" 2>&1 | sed 's/^/  /'; }

say "1. Trailing slash on the source"
mkdir -p photos && echo a > photos/a.jpg
run "rsync -a photos backup1/ && ls backup1"
run "rsync -a photos/ backup2/ && ls backup2"

say "2. No deletion by default; --delete removes; -n previews"
mkdir -p src dst && echo keep > src/keep.txt && rsync -a src/ dst/ && echo extra > dst/extra.txt
run "rsync -a src/ dst/ && ls dst"
run "rsync -a --delete -n -v src/ dst/ | grep -i delet; ls dst"
run "rsync -a --delete src/ dst/ && ls dst"

say "3. --delete with an empty source, and --max-delete as a brake"
mkdir -p empty full && for i in $(seq 1 50); do echo x > full/f$i; done
run "rsync -a --delete --max-delete=10 empty/ full/; echo exit=\$?; ls full | wc -l"
run "rsync -a --delete empty/ full/; echo exit=\$?; ls full | wc -l"

say "4. -a does not keep hard links; -H does"
mkdir -p hl && echo data > hl/one && ln hl/one hl/two
run "rsync -a hl/ hl_a/ && stat -c '%h links %n' hl_a/one"
run "rsync -aH hl/ hl_h/ && stat -c '%h links %n' hl_h/one"

say "5. Quick check: same size and same mtime means 'unchanged'"
mkdir -p q && echo AAAA > q/f && rsync -a q/ q_dst/
cp -p q/f stamp && echo BBBB > q/f && touch -r stamp q/f
run "rsync -a -i q/ q_dst/; cat q_dst/f"
run "rsync -a -c -i q/ q_dst/; cat q_dst/f"

say "6. Without -t (or -a) every later run copies everything again"
mkdir -p nt && for i in 1 2 3; do echo x > nt/f$i; done && touch -d '2020-01-01' nt/f*
run "rsync -r nt/ nt_dst/ && rsync -r -i nt/ nt_dst/ | wc -l"
run "rsync -a nt/ nt_dst2/ && rsync -a -i nt/ nt_dst2/ | wc -l"

say "7. A renamed folder is sent again in full"
mkdir -p ren/old && head -c 5M /dev/urandom > ren/old/big.bin && rsync -a ren/ ren_dst/
mv ren/old ren/new
run "rsync -a --delete --stats ren/ ren_dst/ | grep -E 'Total transferred file size|Literal data'"

say "8. Local copies skip the delta algorithm unless told otherwise"
mkdir -p loc && head -c 20M /dev/urandom > loc/big.bin && rsync -a loc/ loc_dst/ && sleep 1.1
printf 'x' | dd of=loc/big.bin bs=1 seek=1000 conv=notrunc status=none
run "rsync -a --stats loc/ loc_dst/ | grep -E 'Literal data|Matched data'"
sleep 1.1; printf 'y' | dd of=loc/big.bin bs=1 seek=2000 conv=notrunc status=none
run "rsync -a --no-whole-file --stats loc/ loc_dst/ | grep -E 'Literal data|Matched data'"

say "9. Interrupted transfer: default drops the partial file, --partial keeps it"
mkdir -p part && head -c 30M /dev/urandom > part/big.bin
run "timeout 2 rsync -a --bwlimit=5000 part/ part_a/; ls -la part_a 2>/dev/null | grep -c big.bin"
run "timeout 2 rsync -a --partial --bwlimit=5000 part/ part_b/; ls -la part_b | grep big.bin | awk '{print \$5, \$9}'"

say "10. Exclude patterns: anchored and unanchored"
mkdir -p ex/node_modules ex/app/node_modules && echo x > ex/node_modules/a && echo x > ex/app/node_modules/b && echo x > ex/app/main.js
run "rsync -a --exclude=node_modules ex/ ex1/ && find ex1 -type f"
run "rsync -a --exclude=/node_modules ex/ ex2/ && find ex2 -type f"

say "11. What -z picks when both sides are rsync 3.2 or newer"
run "rsync --version | grep -A2 -i 'compress list'"
EOS

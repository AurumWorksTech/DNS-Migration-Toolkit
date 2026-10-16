#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TESTDIR="$(mktemp -d)"
trap 'rm -rf -- "$TESTDIR"' EXIT
mkdir -p "$TESTDIR/bin"
cat > "$TESTDIR/bin/dig" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
name='' type='' short=0
for arg in "$@"; do
  case "$arg" in
    +short) short=1 ;;
    @*|+*) ;;
    *) if [[ -z "$name" ]]; then name="$arg"; else type="$arg"; fi ;;
  esac
done
if (( short )); then
  [[ "$type" == NS ]] && printf 'ns1.example.org.\n'
  exit 0
fi
if [[ "$type" == AXFR ]]; then
  printf '; Transfer failed.\n' >&2
  exit 9
fi
if [[ "${MOCK_FAIL:-}" == 1 && "$name" == www.example.org && "$type" == A ]]; then
  printf ';; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 100\n;; flags: qr aa; QUERY: 1\n'
  exit 0
fi
if [[ "$name" == example.org && "$type" == A ]]; then
  addr='192.0.2.10'
  [[ "${MOCK_STAGE:-old}" != new ]] || addr='192.0.2.20'
  printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 100\n;; flags: qr aa; QUERY: 1\nexample.org. 300 IN A %s\n' "$addr"
elif [[ "$name" == example.org && "$type" == TXT ]]; then
  printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 100\n;; flags: qr aa; QUERY: 1\nexample.org. 300 IN TXT "v=spf1 include:_spf.test -all"\n'
elif [[ "$name" == _dmarc.example.org && "$type" == TXT ]]; then
  printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 100\n;; flags: qr aa; QUERY: 1\n_dmarc.example.org. 300 IN TXT "v=DMARC1; p=reject"\n'
elif [[ "$name" == selector1._domainkey.example.org && "$type" == TXT ]]; then
  printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 100\n;; flags: qr aa; QUERY: 1\nselector1._domainkey.example.org. 300 IN TXT "v=DKIM1; p=ABC"\n'
else
  printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 100\n;; flags: qr aa; QUERY: 1\n'
fi
MOCK
chmod +x "$TESTDIR/bin/dig"
export PATH="$TESTDIR/bin:$PATH"
SCRIPT="$ROOT/dns-migrate.sh"
run_ok() { "$@" > "$TESTDIR/log" 2>&1 || { cat "$TESTDIR/log" >&2; return 1; }; }
run_code() {
  local want="$1" got=0; shift
  "$@" > "$TESTDIR/log" 2>&1 || got=$?
  if [[ "$got" -ne "$want" ]]; then printf 'Expected code %s, got %s\n' "$want" "$got" >&2; cat "$TESTDIR/log" >&2; return 1; fi
}

run_ok "$SCRIPT" snapshot example.org --output "$TESTDIR/old.tsv"
[[ -s "$TESTDIR/old.tsv" ]]
grep -q $'example.org\tA\t192.0.2.10' "$TESTDIR/old.tsv"
grep -q $'_dmarc.example.org\tTXT\t"v=DMARC1; p=reject"' "$TESTDIR/old.tsv"
run_ok "$SCRIPT" compare "$TESTDIR/old.tsv" "$TESTDIR/old.tsv"
run_code 2 "$SCRIPT" snapshot example.org --output "$TESTDIR/old.tsv"

MOCK_STAGE=new run_ok "$SCRIPT" snapshot example.org --ns ns2.provider.test --output "$TESTDIR/new.tsv"
run_code 1 "$SCRIPT" compare "$TESTDIR/old.tsv" "$TESTDIR/new.tsv" --output "$TESTDIR/changes.txt"
grep -q '192.0.2.10' "$TESTDIR/changes.txt"
grep -q '192.0.2.20' "$TESTDIR/changes.txt"

cat > "$TESTDIR/names.txt" <<'NAMES'
# Add selectors and internal business hostnames you know exist.
selector1._domainkey TXT
portal A AAAA CNAME
NAMES
run_ok "$SCRIPT" snapshot example.org --include "$TESTDIR/names.txt" --output "$TESTDIR/extra.tsv"
grep -q $'selector1._domainkey.example.org\tTXT\t"v=DKIM1; p=ABC"' "$TESTDIR/extra.tsv"
run_code 2 "$SCRIPT" compare "$TESTDIR/old.tsv" "$TESTDIR/extra.tsv"

run_code 2 env MOCK_FAIL=1 "$SCRIPT" snapshot example.org --output "$TESTDIR/failed.tsv"
[[ ! -e "$TESTDIR/failed.tsv" ]]
run_code 2 "$SCRIPT" axfr example.org --ns ns1.example.org --output "$TESTDIR/zone.txt"
[[ ! -e "$TESTDIR/zone.txt" ]]

if grep -R -En 'rsa\.local|bca\.local|10\.10\.10\.' "$ROOT" --exclude='test.sh' | grep -v '^$'; then
  printf 'Potential customer-identifying data found in repository!\n' >&2
  exit 1
fi
printf 'PASS: snapshots, record parsing, DKIM selector list, compare, query failures, AXFR handling, no customer names\n'

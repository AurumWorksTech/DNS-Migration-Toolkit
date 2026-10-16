#!/usr/bin/env bash
# DNS Migration Toolkit - portable, provider-independent DNS snapshots and comparisons.
# Copyright (c) 2026 AurumWorksTech. MIT License.
set -euo pipefail

VERSION='1.0.0-rc1'
export LC_ALL=C
DNS_SERVER=''
RESOLVER=''
DOMAIN=''
OUTPUT=''
INCLUDE=''
IGNORE_TYPES=''
TIMEOUT=3
TRIES=1
MODE=''
ARGS=()
TMPFILES=()

cleanup() { local f; for f in "${TMPFILES[@]}"; do [[ ! -e "$f" ]] || rm -f -- "$f"; done; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
fatal() { printf 'ERROR: %s\n' "$*" >&2; exit 2; }
warn() { printf 'WARN: %s\n' "$*" >&2; }
info() { printf '%s\n' "$*" >&2; }
new_temp() { local f; f="$(mktemp)" || fatal 'Cannot create temporary file'; TMPFILES+=("$f"); REPLY="$f"; }

usage() {
  cat <<'HELP'
DNS Migration Toolkit - public DNS inventory, snapshot, and comparison

USAGE
  dns-migrate.sh snapshot DOMAIN --output FILE [options]
  dns-migrate.sh compare BEFORE.tsv AFTER.tsv [--ignore-types LIST] [--output FILE]
  dns-migrate.sh axfr DOMAIN --ns SERVER --output FILE [options]

SNAPSHOT OPTIONS
  --ns HOST             Query a specific authoritative DNS server (ideal before cutover).
                        Otherwise discover an authoritative NS from current delegation.
  --resolver HOST       DNS resolver for nameserver discovery and parent DS lookup.
  --include FILE        Additional names and query types (see examples/names.txt).
  --timeout SECONDS     Query timeout, default 3.
  --tries N             Attempts per DNS query, default 1.
  --output FILE         Required output path (refuses to overwrite an existing file).

COMPARE OPTIONS
  --ignore-types TYPES  Comma-separated types to ignore, e.g. SOA,NS,DNSKEY.
  --output FILE         Optionally save diff report; otherwise print to terminal.

GENERAL OPTIONS
  -h, --help            This help.
  --version             Print version.

EXAMPLES
  ./dns-migrate.sh snapshot example.org --output before.tsv
  ./dns-migrate.sh snapshot example.org --ns ns1.new-provider.example --output new.tsv
  ./dns-migrate.sh snapshot example.org --include names.txt --output before.tsv
  ./dns-migrate.sh compare before.tsv new.tsv --ignore-types SOA,NS
  ./dns-migrate.sh axfr example.org --ns ns1.example.org --output transfer.txt

NOTICE
  Public DNS cannot be completely enumerated without a provider export or an
  authorized zone transfer. Include custom hostnames and DKIM selectors yourself.
  This tool does not alter DNS, update registrar settings, or change nameservers.
HELP
}

require_commands() {
  local cmd
  for cmd in dig awk sort mktemp date grep sed; do
    command -v "$cmd" >/dev/null 2>&1 || fatal "Missing '$cmd'. On Alpine: apk add bind-tools; Debian/Ubuntu: apt install dnsutils; Fedora: dnf install bind-utils."
  done
}

validate_domain() {
  local name="$1" label
  local -a labels=()
  name="${name%.}"
  [[ ${#name} -le 253 && "$name" == *.* ]] || fatal "Invalid domain '$name'"
  [[ "$name" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]] || fatal "Invalid domain '$name'"
  local IFS='.'
  read -ra labels <<< "$name"
  for label in "${labels[@]}"; do
    [[ ${#label} -ge 1 && ${#label} -le 63 && "$label" != -* && "$label" != *- ]] || fatal "Invalid domain label in '$name'"
  done
  DOMAIN="${name,,}"
}

validate_server() {
  local server="$1"
  [[ -n "$server" && "$server" =~ ^[a-zA-Z0-9.:_-]+$ ]] || fatal "Invalid DNS server '$server'"
  [[ "$server" != -* ]] || fatal "Invalid DNS server '$server'"
}

normalize_name() {
  local input="$1" full absolute=0
  [[ "$input" != *. ]] || absolute=1
  input="${input%.}"
  [[ -n "$input" ]] || fatal 'Empty DNS name in include file'
  if [[ "$input" == '@' ]]; then
    full="$DOMAIN"
  elif [[ "$input" == *.* && ( "${input,,}" == "$DOMAIN" || "${input,,}" == *."$DOMAIN" ) ]]; then
    full="$input"
  elif (( absolute )); then
    fatal "Fully-qualified include name '$input.' is outside $DOMAIN"
  else
    full="$input.$DOMAIN"
  fi
  [[ ${#full} -le 253 && "$full" =~ ^[a-zA-Z0-9_*-]+(\.[a-zA-Z0-9_*-]+)+$ ]] || fatal "Invalid DNS name '$full'"
  [[ "$full" != -* ]] || fatal "Invalid DNS name '$full'"
  printf '%s' "${full,,}"
}

valid_type() {
  case "$1" in
    A|AAAA|CNAME|MX|NS|SOA|TXT|CAA|SRV|HTTPS|SVCB|DNSKEY|DS|TLSA|NAPTR|PTR) return 0 ;;
    *) return 1 ;;
  esac
}

prepare_plan() {
  local plan="$1" extra="$2" row name typ raw line_number=0
  : > "$plan"
  # Curated, public-facing defaults; not an exhaustive enumeration.
  cat > "$plan" <<EOF_PLAN
$DOMAIN A
$DOMAIN AAAA
$DOMAIN MX
$DOMAIN NS
$DOMAIN SOA
$DOMAIN TXT
$DOMAIN CAA
$DOMAIN HTTPS
$DOMAIN SVCB
$DOMAIN DNSKEY
www.$DOMAIN A
www.$DOMAIN AAAA
www.$DOMAIN CNAME
www.$DOMAIN HTTPS
mail.$DOMAIN A
mail.$DOMAIN AAAA
mail.$DOMAIN CNAME
autodiscover.$DOMAIN A
autodiscover.$DOMAIN AAAA
autodiscover.$DOMAIN CNAME
autoconfig.$DOMAIN A
autoconfig.$DOMAIN AAAA
autoconfig.$DOMAIN CNAME
_dmarc.$DOMAIN TXT
_mta-sts.$DOMAIN TXT
_smtp._tls.$DOMAIN TXT
_acme-challenge.$DOMAIN TXT
_sip._tcp.$DOMAIN SRV
_sips._tcp.$DOMAIN SRV
_sip._tls.$DOMAIN SRV
_submission._tcp.$DOMAIN SRV
_imaps._tcp.$DOMAIN SRV
_pop3s._tcp.$DOMAIN SRV
EOF_PLAN
  if [[ -n "$extra" ]]; then
    [[ -r "$extra" ]] || fatal "Cannot read include file '$extra'"
    while IFS= read -r row || [[ -n "$row" ]]; do
      ((line_number+=1))
      row="${row%%#*}"
      [[ -n "${row//[[:space:]]/}" ]] || continue
      local parts=()
      read -ra parts <<< "$row"
      [[ ${#parts[@]} -ge 2 ]] || fatal "Include line $line_number requires NAME TYPE [TYPE ...]"
      name="$(normalize_name "${parts[0]}")"
      for raw in "${parts[@]:1}"; do
        typ="${raw^^}"
        valid_type "$typ" || fatal "Invalid DNS type '$typ' on include line $line_number"
        printf '%s %s\n' "$name" "$typ" >> "$plan"
      done
    done < "$extra"
  fi
  sort -u "$plan" -o "$plan"
}

# Only use resolver to discover nameservers; snapshot records are queried at an authority.
discover_ns() {
  local response ns
  local dig_args=( +short +time="$TIMEOUT" +tries="$TRIES" )
  [[ -z "$RESOLVER" ]] || dig_args+=( "@$RESOLVER" )
  response="$(dig "${dig_args[@]}" "$DOMAIN" NS 2>/dev/null)" || fatal "Could not discover authoritative nameservers for $DOMAIN"
  ns="$(printf '%s\n' "$response" | awk '/^[a-zA-Z0-9][a-zA-Z0-9.-]*\.?$/ { print tolower($0) }' | sort -u | head -n 1)"
  [[ -n "$ns" ]] || fatal "No delegated NS found for $DOMAIN; provide --ns explicitly"
  DNS_SERVER="${ns%.}"
}

# Output normalized TSV records, without TTL. Fail closed on SERVFAIL, REFUSED, timeout or non-authoritative response.
query_records() {
  local owner="$1" typ="$2" result status
  local opts=( +noall +answer +comments +norecurse +time="$TIMEOUT" +tries="$TRIES" )
  result="$(dig "@$DNS_SERVER" "$owner" "$typ" "${opts[@]}" 2>&1)" || { warn "DNS lookup failed: $owner $typ at $DNS_SERVER: ${result:0:160}"; return 1; }
  status="$(printf '%s\n' "$result" | sed -n 's/.*status: \([A-Z]*\),.*/\1/p' | head -n 1)"
  [[ "$status" == 'NOERROR' || "$status" == 'NXDOMAIN' ]] || { warn "DNS status ${status:-unknown}: $owner $typ at $DNS_SERVER"; return 1; }
  # A missing hostname naturally returns NXDOMAIN; require authoritative response in normal zone queries.
  if ! printf '%s\n' "$result" | grep -Eq 'flags: .*\baa\b'; then
    warn "Non-authoritative answer: $owner $typ at $DNS_SERVER. Verify --ns is an authoritative DNS server."
    return 1
  fi
  printf '%s\n' "$result" | awk '
    BEGIN { OFS="\t" }
    /^;/ || /^$/ { next }
    $2 ~ /^[0-9]+$/ && $3 == "IN" && NF >= 5 {
      owner=tolower($1); sub(/\.$/, "", owner)
      type=toupper($4)
      data=""
      for (i=5;i<=NF;i++) data=data (i==5 ? "" : " ") $i
      if (type=="CNAME" || type=="NS" || type=="PTR") data=tolower(data)
      print owner, type, data
    }
  '
}

# DS lives in the parent zone, so query the recursive resolver rather than the child authoritative server.
query_parent_ds() {
  local result status
  local opts=( +noall +answer +comments +time="$TIMEOUT" +tries="$TRIES" )
  [[ -z "$RESOLVER" ]] || opts+=( "@$RESOLVER" )
  result="$(dig "$DOMAIN" DS "${opts[@]}" 2>&1)" || { warn "DS lookup failed: $DOMAIN"; return 1; }
  status="$(printf '%s\n' "$result" | sed -n 's/.*status: \([A-Z]*\),.*/\1/p' | head -n 1)"
  [[ "$status" == 'NOERROR' || "$status" == 'NXDOMAIN' ]] || { warn "DS lookup returned ${status:-unknown}"; return 1; }
  printf '%s\n' "$result" | awk '
    BEGIN { OFS="\t" }
    /^;/ || /^$/ { next }
    $2 ~ /^[0-9]+$/ && $3=="IN" && $4=="DS" && NF>=5 {
      owner=tolower($1); sub(/\.$/, "", owner)
      data=""; for (i=5;i<=NF;i++) data=data (i==5 ? "" : " ") $i
      print owner, "DS", data
    }
  '
}

snapshot() {
  [[ -n "$OUTPUT" ]] || fatal 'snapshot requires --output FILE'
  [[ ! -e "$OUTPUT" ]] || fatal "Refusing to overwrite '$OUTPUT'"
  require_commands
  validate_domain "$DOMAIN"
  [[ -z "$DNS_SERVER" ]] || validate_server "$DNS_SERVER"
  [[ -z "$RESOLVER" ]] || validate_server "$RESOLVER"
  [[ "$TIMEOUT" =~ ^[1-9][0-9]*$ && "$TRIES" =~ ^[1-9][0-9]*$ ]] || fatal 'Timeout and tries must be positive integers'
  [[ -z "$DNS_SERVER" ]] && discover_ns
  info "Domain: $DOMAIN | Authoritative DNS: $DNS_SERVER"
  new_temp; local plan="$REPLY"
  new_temp; local records="$REPLY"
  new_temp; local staged="$REPLY"
  prepare_plan "$plan" "$INCLUDE"
  : > "$records"
  local owner typ failures=0 queries=0
  while read -r owner typ; do
    ((queries+=1))
    if ! query_records "$owner" "$typ" >> "$records"; then ((failures+=1)); fi
  done < "$plan"
  if ! query_parent_ds >> "$records"; then ((failures+=1)); fi
  if (( failures > 0 )); then
    fatal "$failures DNS queries failed. No snapshot saved (avoids misleading missing-record diffs)."
  fi
  {
    printf '# dns-migrate-format: 1\n'
    printf '# domain: %s\n' "$DOMAIN"
    printf '# captured-utc: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '# authoritative-server: %s\n' "$DNS_SERVER"
    printf '# parent-ds-source: %s\n' "${RESOLVER:-system resolver}"
    while read -r owner typ; do printf '# query\t%s\t%s\n' "$owner" "$typ"; done < "$plan"
    printf '# query\t%s\tDS\n' "$DOMAIN"
    printf 'name\ttype\tvalue\n'
    sort -u "$records"
  } > "$staged"
  mkdir -p -- "$(dirname -- "$OUTPUT")" || fatal "Cannot create output directory"
  mv -n -- "$staged" "$OUTPUT" || fatal "Could not save '$OUTPUT'"
  info "Snapshot saved: $OUTPUT | queries: $((queries+1)) | records: $(sort -u "$records" | awk 'END {print NR+0}')"
}

validate_snapshot() {
  local file="$1"
  [[ -r "$file" ]] || fatal "Cannot read snapshot '$file'"
  grep -qx '# dns-migrate-format: 1' "$file" || fatal "Not a supported snapshot: $file"
  grep -q '^# domain: ' "$file" || fatal "Missing domain header: $file"
  grep -q $'^name\ttype\tvalue$' "$file" || fatal "Missing TSV header: $file"
}

extract_records() {
  local file="$1" ignore="$2" formatted list
  list=",${ignore^^},"
  awk -F '\t' -v exclusions="$list" '
    /^#/ || $0=="name\ttype\tvalue" || NF<3 { next }
    index(exclusions, "," toupper($2) ",") == 0 { print }
  ' "$file" | sort -u
}

compare() {
  [[ ${#ARGS[@]} -eq 2 ]] || fatal 'compare requires BEFORE.tsv AFTER.tsv'
  local before="${ARGS[0]}" after="${ARGS[1]}" domain_before domain_after
  validate_snapshot "$before"
  validate_snapshot "$after"
  domain_before="$(sed -n 's/^# domain: //p' "$before" | head -n 1)"
  domain_after="$(sed -n 's/^# domain: //p' "$after" | head -n 1)"
  [[ "$domain_before" == "$domain_after" ]] || fatal "Snapshot domains differ: $domain_before vs $domain_after"
  if [[ -n "$IGNORE_TYPES" ]]; then
    local t
    local ignore_parts=()
    IFS=',' read -ra ignore_parts <<< "$IGNORE_TYPES"
    for t in "${ignore_parts[@]}"; do valid_type "${t^^}" || fatal "Unknown ignored type '$t'"; done
  fi
  new_temp; local old_records="$REPLY"
  new_temp; local new_records="$REPLY"
  new_temp; local report="$REPLY"
  extract_records "$before" "$IGNORE_TYPES" > "$old_records"
  extract_records "$after" "$IGNORE_TYPES" > "$new_records"
  local removed added
  removed="$(comm -23 "$old_records" "$new_records")"
  added="$(comm -13 "$old_records" "$new_records")"
  # Different query plans can make a comparison incomplete even without apparent changes.
  new_temp; local old_plan="$REPLY"
  new_temp; local new_plan="$REPLY"
  grep '^# query' "$before" | sort -u > "$old_plan"
  grep '^# query' "$after" | sort -u > "$new_plan"
  local plan_mismatch=0
  cmp -s "$old_plan" "$new_plan" || plan_mismatch=1
  {
    printf 'DNS Migration Comparison: %s\n' "$domain_before"
    printf 'Before: %s\nAfter:  %s\n' "$before" "$after"
    [[ -z "$IGNORE_TYPES" ]] || printf 'Ignored types: %s\n' "$IGNORE_TYPES"
    (( plan_mismatch == 0 )) || printf 'WARNING: Query plans differ; some records may not have been queried in both snapshots.\n'
    printf '\nREMOVED / CHANGED FROM:\n'
    if [[ -z "$removed" ]]; then printf '  (none)\n'; else printf '%s\n' "$removed" | sed 's/^/  - /'; fi
    printf '\nADDED / CHANGED TO:\n'
    if [[ -z "$added" ]]; then printf '  (none)\n'; else printf '%s\n' "$added" | sed 's/^/  + /'; fi
  } > "$report"
  if [[ -n "$OUTPUT" ]]; then
    [[ ! -e "$OUTPUT" ]] || fatal "Refusing to overwrite '$OUTPUT'"
    mkdir -p -- "$(dirname -- "$OUTPUT")"
    cp -n -- "$report" "$OUTPUT"
    info "Comparison saved: $OUTPUT"
  else cat "$report"; fi
  if (( plan_mismatch )); then return 2; fi
  if [[ -n "$removed" || -n "$added" ]]; then return 1; fi
  return 0
}

axfr() {
  [[ -n "$OUTPUT" && -n "$DNS_SERVER" ]] || fatal 'axfr requires --ns SERVER --output FILE'
  [[ ! -e "$OUTPUT" ]] || fatal "Refusing to overwrite '$OUTPUT'"
  require_commands
  validate_domain "$DOMAIN"
  validate_server "$DNS_SERVER"
  new_temp; local temp="$REPLY"
  if ! dig "@$DNS_SERVER" "$DOMAIN" AXFR +time="$TIMEOUT" +tries="$TRIES" > "$temp" 2>&1; then
    warn 'AXFR refused or unavailable (normal for most public zones). Nothing saved.'
    return 2
  fi
  # dig might exit successfully without returning actual records on some servers.
  if ! grep -Eq "^[^;[:space:]][^[:space:]]*[[:space:]]+[0-9]+[[:space:]]+IN[[:space:]]+SOA" "$temp"; then
    warn 'AXFR returned no verifiable zone data. Nothing saved.'
    return 2
  fi
  mkdir -p -- "$(dirname -- "$OUTPUT")"
  cp -n -- "$temp" "$OUTPUT"
  info "Zone transfer captured: $OUTPUT (verify contents manually)"
}

[[ $# -ge 1 ]] || { usage; exit 2; }
case "$1" in
  -h|--help) usage; exit 0 ;;
  --version) printf '%s\n' "$VERSION"; exit 0 ;;
  snapshot|compare|axfr) MODE="$1"; shift ;;
  *) usage >&2; fatal "Unknown command: $1" ;;
esac
while (($#)); do
  case "$1" in
    --output|--ns|--resolver|--include|--timeout|--tries|--ignore-types)
      (($# >= 2)) || fatal "Missing value for $1"
      option="$1"; value="$2"; shift 2
      case "$option" in
        --output) OUTPUT="$value" ;;
        --ns) DNS_SERVER="$value" ;;
        --resolver) RESOLVER="$value" ;;
        --include) INCLUDE="$value" ;;
        --timeout) TIMEOUT="$value" ;;
        --tries) TRIES="$value" ;;
        --ignore-types) IGNORE_TYPES="$value" ;;
      esac ;;
    -h|--help) usage; exit 0 ;;
    --*) fatal "Unknown option: $1" ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
case "$MODE" in
  snapshot|axfr)
    [[ ${#ARGS[@]} -eq 1 ]] || fatal "$MODE requires exactly one DOMAIN"
    DOMAIN="${ARGS[0]}"
    [[ -z "$IGNORE_TYPES" ]] || fatal '--ignore-types is only valid for compare'
    if [[ "$MODE" == snapshot ]]; then snapshot; else axfr; fi ;;
  compare)
    [[ -z "$DNS_SERVER" && -z "$RESOLVER" && -z "$INCLUDE" ]] || fatal 'DNS query options are not valid for compare'
    compare ;;
esac

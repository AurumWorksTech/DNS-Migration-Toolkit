# DNS Migration Toolkit

**Provider-independent, public DNS snapshots and before/after comparisons.** A small Bash CLI for sysadmins who need evidence of publicly resolvable records before switching DNS providers or nameservers. No Cloudflare, GoDaddy, Route 53, or other provider API required.

> **Not a full DNS-zone backup.** Public DNS is not enumerable by default. Unknown hostnames, private/internal DNS, many DKIM selectors, and other records will not be discovered automatically. **Export the full zone from your current DNS provider** when possible, and use this tool as an additional independent public-facing audit.

## Features

- Query a currently delegated authoritative nameserver, or a specified `--ns` for a future provider **before cutover**.
- Save normalized DNS answers in plain TSV (TTL ignored to minimize diff noise).
- Snapshot typical records: A, AAAA, MX, TXT (including SPF), CAA, NS, SOA, HTTPS, SVCB, DNSKEY, plus DMARC, MTA-STS, TLS-RPT, autodiscover, autoconfig, basic SRV and ACME challenge names.
- Query delegation DS through a recursive resolver (DS belongs to the parent zone, not the delegated child).
- Add any number of known names, DKIM selectors, or vendor validation records with `--include`.
- Compare two snapshots, highlighting added, removed, and changed records; CI-friendly exit codes.
- Refuse to create a snapshot when a DNS query fails, preventing false reports of deletions due to timeouts or SERVFAIL.
- Optional explicit AXFR attempt for authorized zones; most public servers block it.
- Read-only: never edits DNS records, registrar delegation, or mail configuration.

## Requirements

Bash 4+ and BIND's `dig` utility. Uses basic coreutils. **No Python, jq, account, or API key required.**

| System | Install |
| --- | --- |
| Alpine Linux | `doas apk add bash bind-tools` |
| Fedora / RHEL | `sudo dnf install bind-utils` |
| Debian / Ubuntu | `sudo apt install dnsutils` |

## Quick start

```bash
chmod +x dns-migrate.sh
./dns-migrate.sh snapshot example.org --output before.tsv
# Add a names file for real customer records, including DKIM selector names.
./dns-migrate.sh snapshot example.org --include examples/names.txt --output before-full.tsv

# Snapshot the intended DNS provider directly BEFORE changing registrar nameservers.
./dns-migrate.sh snapshot example.org --ns ns1.new-provider.example --include examples/names.txt --output new-provider.tsv

# Compare only actual service records, ignoring expected SOA/NS changes.
./dns-migrate.sh compare before-full.tsv new-provider.tsv --ignore-types SOA,NS,DNSKEY
```

The **names/query plan must be the same** for a complete comparison. The tool warns and returns exit code 2 when two snapshots used different plans. The selected authoritative server itself does not have to be the same. Comparison output is directional: `REMOVED / CHANGED FROM` and `ADDED / CHANGED TO`.

Use a real domain and **your provider's actual authoritative server** in place of the example domain and placeholder nameserver.

### Snapshot after nameserver cutover

```bash
./dns-migrate.sh snapshot example.org --include examples/names.txt --output after.tsv
./dns-migrate.sh compare before-full.tsv after.tsv --ignore-types SOA,NS,DNSKEY
```

If different recursive resolvers still cache the old delegation, explicitly supply `--ns` to pin the expected provider while verifying. This tool is not a global DNS propagation monitor.

### Include more names

Create a file in this format (see `examples/names.txt`):

```text
# NAME TYPE [TYPE ...]
portal A AAAA CNAME HTTPS
mail._domainkey TXT
selector1._domainkey TXT
_sipfederationtls._tcp SRV
```

This is a **query inventory**, not a source of record values. Full names within the scanned domain and relative names are accepted. Use separate invocations for different zones. Custom names are essential for accurate migrations.

### Optional zone transfer

```bash
./dns-migrate.sh axfr example.org --ns ns1.example.org --output example.org.axfr
```

Most public authoritative servers refuse AXFR, which is normal. Only attempt AXFR where you are authorized to inspect the zone. A successful transfer can reveal records unavailable through individual public queries; it does not include hidden provider configuration and is not a substitute for the provider's export.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | Snapshot successful, AXFR captured, or comparison identical |
| `1` | Comparison found differences |
| `2` | Input/configuration/DNS query failure, unequal query plans, or AXFR refused |

Snapshots are deliberately **not written** if a query times out, returns SERVFAIL/REFUSED, or lacks an authoritative response. This avoids mistaking DNS failures for lost records.

## Limitations & safe handling

- No public tool can reliably discover every hostname, selector, SRV name, DNS-provider forwarding setting, wildcard policy, secondary zone, internal split-horizon record, or registrar-specific setup. Always obtain a provider export and review `docs/migration-checklist.md`.
- DNS TXT records may include verification material and hostnames may reveal infrastructure. **Never commit real customer snapshots** to a public Git repository. Snapshot and report file patterns are in `.gitignore`, but inspect `git status` before pushing.
- Some authoritative servers restrict or alter replies; DNS views and split-horizon rules may affect comparisons.
- CNAME answers and TXT multi-string formatting can generate differences even when semantically equivalent. Review diffs instead of treating them as automatic failures.
- SOA serials, NS delegations, and DNSKEYs often change normally during migrations.
- DS is obtained from the current recursive resolver (not pinned to `--ns`); parent-side DS is updated separately through the registrar. Validate DNSSEC carefully to avoid outages.
- No guarantee of support for exotic DNS RR types or zone transfer edge cases. Always test critical services after cutover.

## Development

```bash
bash -n dns-migrate.sh tests/test.sh
./tests/test.sh
shellcheck dns-migrate.sh tests/test.sh
```

Tests mock `dig` and run offline; GitHub Actions runs ShellCheck and the offline suite. Run real-environment integration tests before the first stable release.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Please use fake/example domains in issues and pull requests. Security reporting: [SECURITY.md](SECURITY.md).

## License

MIT — see [LICENSE](LICENSE). Copyright © 2026 AurumWorksTech.

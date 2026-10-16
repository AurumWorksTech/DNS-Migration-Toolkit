# DNS migration checklist

## Before changing nameservers

1. Export **all** DNS records from the current provider or obtain an authorized AXFR. Preserve exact record names, values, types, priorities, routing policies, proxies, and TTLs.
2. Inventory all non-obvious records: DKIM selectors, SPF includes, DMARC (`_dmarc`), vendor TXT verification, SRV, CAA, ACME, VPN, autodiscover, MTA-STS, TLS-RPT, IPv6, custom subdomains, and wildcard records.
3. Run `dns-migrate.sh snapshot` against current authority with an include file that covers the inventory. Preserve output off GitHub.
4. Create the same records on the destination provider. Review DNSSEC DNSKEY/DS and registrar-side DS separately.
5. Query the **new provider's authoritative NS** with `--ns` before switching the registrar's delegation. Compare both snapshots. Ignore expected provider SOA/NS changes explicitly.
6. Verify web, mail delivery, VPN, VoIP/SRV, certificates, and third-party integrations using direct tests.
7. Plan for DNS cache TTLs and rollback. Changing the delegation at the registrar is a separate operation.

## After cutover

1. Confirm parent NS delegation and DS records at the registrar, then query expected authoritative servers.
2. Snapshot DNS again with the exact same include/query plan.
3. Compare results. Investigate any unexpected additions, removals, or changes.
4. Test inbound and outbound mail (MX, SPF, DKIM, DMARC), HTTPS endpoints, ACME validation, and service discovery.
5. Keep the old DNS provider available through the rollback window where feasible.

## What this tool cannot know

Records not publicly disclosed through queried names cannot be found by guessing. Advanced DNS-provider features (proxy modes, redirects, geo-DNS, health checks, DNS firewall settings, ALIAS flattening) are also not represented completely by a TSV record inventory. Provider-side exports and configuration review are essential.

# Contributing

PRs are welcome for portability, record normalization, documentation, and testing.

- Keep the default utility provider-agnostic and read-only.
- Preserve Bash 4+ compatibility (Alpine, Fedora, Debian).
- Run `bash -n dns-migrate.sh tests/test.sh` and `./tests/test.sh`.
- Add offline tests with a mocked `dig` for bug fixes.
- Do not submit real customer domains, IP addresses, DNS snapshots, provider access tokens, or internal infrastructure details. Use RFC 2606 example names and RFC 5737 documentation IP ranges.
- Open an issue before introducing new runtime dependencies or features requiring provider credentials.

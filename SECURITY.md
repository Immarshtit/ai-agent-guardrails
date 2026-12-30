# Security Policy

## Reporting a vulnerability

Please report security issues **privately** through GitHub's "Report a vulnerability" (Security Advisories) on this
repository. Do not open a public issue for security problems, and never include real API keys, tokens, or personal data
in a report — use placeholders. We aim to acknowledge reports within 7 days.

## Supported versions

Only the latest commit on the default branch is supported.

## Security boundaries

- `Test-RepoGuard.ps1` is read-only: it lists git-tracked files and reads them; secret files are detected **by name only** and never opened.
- Findings never print secret values — only the file, line, and rule name.
- The test suite works only on throw-away git repositories it creates under `-WorkDir` and deletes afterwards.
- The skills forbid sending secret files, API keys, e-mail addresses, private IPs, or personal domains to external models.

## Out of scope

- Secrets that you commit to your own fork or configuration.
- Behaviour of third-party CLIs and services this project calls (report those to their vendors).

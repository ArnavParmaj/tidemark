# Security policy

Tidemark removes files, so we take bugs that could delete the wrong thing as seriously as classic security issues.

## Reporting a vulnerability

Please **do not open a public issue**. Report privately through GitHub:

1. Go to the repository's **Security** tab.
2. Click **Report a vulnerability**.
3. Describe the problem, the macOS version, and steps to reproduce.

Please report privately:

- a rule or code path that could remove files the user did not select,
- a way to escape a rule's allowed folders (symlinks, mounts and similar),
- command injection, or a tampered update being accepted.

We aim to reply within 7 days and will credit you in the release notes unless you prefer otherwise.

## Supported versions

Until 1.0, only the latest release receives fixes.

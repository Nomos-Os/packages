# Security

## Reporting a vulnerability

Please do not open a public issue. Report it privately on GitHub:
[report a vulnerability](https://github.com/Project-Sanguine/packages/security/advisories/new).

Helpful details: the affected package and version, what can happen, and how to reproduce it.
NomOS is maintained by one person. The goal is a first answer within a week.

**In scope:** the package build and signing of this repository, `nomos-base`, `nomos-keyring` and
everything NomOS configures itself.

**Better reported to the project itself:** vulnerabilities in the packaged programs, for example in a
browser. NomOS ships them unchanged, except for two small patches to yami in `pkg/yami-bin/files`; where they come from is listed on the
[release page](https://github.com/Project-Sanguine/packages/releases/tag/x86_64). If NomOS does not ship a fix
that is already available, report that here.

Only the current state of the repository is supported.

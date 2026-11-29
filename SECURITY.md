# Security

This public preview runs a root helper to manage this app's PF anchor and protected-process state. No claim of a full process sandbox, complete anonymity or protection before service startup is made.

Report a security issue privately through GitHub private vulnerability reporting when available, or contact the maintainer using the contact information on the linked GitHub profile. Do not publish credentials, raw account configuration, packet captures or unredacted logs in an issue. There is no promised response-time SLA for this preview.

Useful reports identify the version, macOS version, a concrete trigger and expected/observed behavior. Redact identifiers and unrelated application data. Do not disable the system firewall or other protections to reproduce an issue.

Security-relevant boundaries include privilege installation/update/uninstallation, IPC peer authorization, PF rule validation, safe process resume, IPv4/IPv6 coverage, and fail-closed IP verification. Root operations and disruptive manual tests must not be run in ordinary CI.

Current distribution uses a local ad-hoc signature, without Developer ID or notarization. Public source checks detect common credential formats and private/generated paths; they are a precaution, not a proof that arbitrary future changes contain no secrets.

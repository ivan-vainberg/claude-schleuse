# Google filtering

The default remains **Strict: Google ranges**. Older configurations retain that
default when updated. This blocks the Google network ranges used by Gemini and
Antigravity, including unrelated services such as Google Search on those ranges.

**AI addresses (DNS)** is an explicit, confirmed alternative. It omits broad
Google ranges and blocks resolved IPv4/IPv6 addresses of the selected Google AI
profiles, including their shared sign-in endpoints. Other profiles retain their
strict ranges. No search IP, hostname or browser process is allow-listed above
protected destinations. Direct gateway exceptions still do not override shared
protected IPs.

This is not hostname-aware enforcement. Search works only while its addresses
are distinct from protected AI addresses. Unknown, hard-coded, differently
resolved or newly rotated AI addresses can connect directly before discovery.
Changing DNS settings or using browser DoH can produce different answers. The
confirmation and settings text explicitly disclose this reduced coverage.

While active, the helper refreshes addresses every 60 seconds, retains discovered
addresses until the selection changes, and clears existing states to newly
protected Google destinations. Both IP families are blocked on physical
interfaces by the existing PF rules. IP pinning still closes both tunnel and
physical access to protected destinations when required by its existing policy.

If a selected profile's primary endpoints cannot be resolved to public addresses,
the helper temporarily restores that profile's broad Google ranges. Private,
loopback, mapped IPv4 and VPN fake-IP answers cannot establish public coverage.
The UI shows an orange warning. This fallback is kept separate from the address
cache so that successful DNS recovery can remove the temporary broad ranges.
Failed state cleanup is reported and retried; it cannot produce a confirmed
green result.

The current implementation uses PF and the system resolver without installing a
proxy, root certificate, alternate DNS server or additional background service.
Apple's supported Network Extension filters are a separate implementation path
and require the appropriate signing and provisioning setup for distribution:
[Network Extensions entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.networkextension),
[provider deployment](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment).

## Validation

Build 1.5 (26) passed 82 Swift tests and 12 isolated maintenance tests. On the
development Mac, after the user explicitly selected resolved-address mode,
IPv4 HTTPS probes bound to the physical Wi-Fi interface produced these results
without switching off the VPN or guard:

- `www.google.com`: HTTP 200.
- `gemini.google.com`, `generativelanguage.googleapis.com`,
  `cloudcode-pa.googleapis.com`, `api.anthropic.com`: TCP connection refused.
- Helper state: active, 48 PF rules, no error and no DNS fallback.
- All preceding preferences were preserved apart from the approved Google mode.

These are point-in-time checks of known addresses, not proof of complete hostname
coverage. Live IPv6, DNS outage/recovery, disruptive VPN failure and shared-IP
collisions remain separate runtime scenarios; deterministic tests cover the
IPv4/IPv6 rule policy, DNS fallback and keeping other profiles strict.

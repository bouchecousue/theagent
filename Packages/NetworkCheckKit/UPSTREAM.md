# Provenance

This package is vendored from `apple/NetworkCheckKit` in
`https://github.com/bouchecousue/bouchecousue-network-check.git` at commit
`4a11ffde48124a4a95044c17b6bec756d55ea316` (2026-08-14).

It is kept as a separate local Swift package so the technician application can
reuse the bounded, tested public connectivity, DNS, captive-portal and
performance probes without coupling its runtime to another checkout.

Before syncing a newer snapshot, verify that the upstream package has no local
changes and run both packages' test suites.

## Local delta

The vendored engine replaces upstream ASN enrichment with a bounded read-only
flow. For each validated public address it performs one Team Cymru origin TXT
lookup, then one ASN-description TXT lookup bound to the returned ASN and
registry. The origin ASN, canonical BGP prefix and routing registry are retained
for all five regional registries. Only a `ripencc` result may trigger RIPE
Database REST GET requests: exactly one `aut-num`, then at most one referenced
`organisation`. A failed RIPE Database enrichment never erases the Team Cymru
origin result. HTTP redirects are rejected before following and response bytes
are bounded while streaming. No RIPEstat endpoint, parser or strategy is
included in the package.

The local engine also bounds automatic path-change restarts to three so an
oscillating interface cannot keep a diagnostic alive indefinitely.

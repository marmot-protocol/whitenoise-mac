# Remote media transport

Every peer-controlled remote URL the app fetches itself — images through
`RemoteImageLoader.image(for:maxPixelSize:)` (link-preview and article covers, group image
search tiles), source bytes through `data(for:)` (group image search, GIPHY) and link-preview
pages through `page(for:)` — goes through one pinned HTTPS client, `RemoteMediaTransport`, in
`whitenoise-mac/Core/RemoteMediaTransport/`. Profile pictures (kind:0 `picture` URLs) are not
among them: MDK fetches those (`downloadProfileImage`, through `ProfileImageLoader`), as on iOS. There is no
`URLSession` fallback: if the transport ever has to be switched off, stop remote downloads
instead. The design is a port of the iOS app's `PinnedHTTPSFetcher`.

## Threat model

Remote media URLs come from untrusted Nostr metadata. A URL can aim the viewer's client at
their own network (SSRF): `https://192.168.1.1/`, or a public-looking name that resolves to a
private address (DNS rebinding). Checking the URL text is not enough, because `URLSession`
resolves the name again on its own and offers no hook to check the resolved address before it
connects.

## What one fetch does

1. **Admission.** `RemoteImageURLPolicy.isAllowed`: https only, no userinfo, no local names,
   no private, loopback, link-local, CGNAT, multicast, reserved or non-global IANA
   special-purpose address (IPv4 or IPv6, including IPv4 embedded in IPv6).
   `RemoteMediaRequestTarget` then refuses anything it cannot represent exactly: zone ids,
   non-canonical numeric hosts (`134744072`, `8.8.8.010`), non-ASCII or malformed names.
2. **Slot and deadline.** At most 6 fetches per host are in flight; the rest queue in order,
   and every redirect hop queues again. One 60 s budget covers DNS, every address and every
   redirect hop, and runs only while the fetch holds a slot, so a fetch queued behind slow ones
   does not time out before it connects. The queue itself has no time limit: each holder ahead
   of it is bounded by its own budget, and a caller that gives up cancels. A 15 s idle limit
   applies to each network step and is reset only by real progress.
3. **Resolution.** A numeric literal is dialed directly. A name is resolved once with
   `getaddrinfo` on a background worker, with at most 6 resolutions in flight process-wide
   (a slot is freed only when the worker returns) and at most 128 callers queued.
4. **Answer admission.** The *whole* answer set is rejected if it is empty, larger than 64,
   contains non-canonical text, or contains *any* address step 1 would reject. A public
   answer next to a private one is an attack, not a fallback.
5. **Connection.** Network.framework TLS over TCP to an admitted address. `NWEndpoint.Host` is
   built from the address bytes, never from a string. For a name origin,
   `sec_protocol_options_set_tls_server_name` keeps the original hostname for SNI and
   certificate verification; for a literal origin the certificate must carry that IP. System
   trust is never replaced; TLS 1.2 minimum, ALPN `http/1.1`. System proxies are honored, as
   they were under `URLSession`; the proxy receives the admitted numeric endpoint.
6. **Request.** `GET` with the original `Host`, `User-Agent: WhiteNoise`, an `Accept` value
   (`*/*` by default; link previews ask for HTML), `Accept-Encoding: identity` and
   `Connection: close`. No cookies, credentials, referrer or `Accept-Language`.
7. **Response.** `RemoteMediaHTTPResponseParser` checks every bound before buffering: 8 MiB
   body, 64 KiB of heads and of chunk framing, 8 informational responses. Ambiguous framing
   (duplicate or conflicting `Content-Length`/`Transfer-Encoding`, bare CR/LF, obs-fold,
   bytes after the message, early EOF) is rejected.
8. **Status.** `2xx` except `206` succeeds. Redirects are followed at most 5 times, closing
   right after the head; every hop repeats steps 1–4. Everything else fails.
9. **Retry.** The next admitted address is tried only after a failure before any response
   byte (connect, TLS, send, stall). Size, framing, admission, cancellation and deadline
   errors end the fetch.

Cancellation and timeouts go through one once-only gate, so the caller never waits for DNS or
a socket to wind down, and a late DNS answer can never start a connection. A privacy wipe
(`RemoteImageLoader.clearCache()`) cancels every in-flight download and refuses its bytes.

## Deliberate compatibility refusals

These fail closed — the image simply does not load:

- **Close-delimited bodies.** A body must be framed by `Content-Length` or `chunked`;
  Network.framework can report a truncated TLS stream as a clean EOF, so "read until close"
  cannot tell a complete image from a cut one.
- **Content encodings** other than `identity`; we ask for `identity`.
- **`206 Partial Content`**; no range was requested.
- **Fake-IP DNS proxies and VPNs.** Clients running in fake-IP DNS mode (such as Clash/ClashX,
  Surge enhanced mode, sing-box, or Stash) answer hostnames with synthetic addresses in
  `198.18.0.0/15` or an IPv6 ULA (`fc00::/7`). Because answer admission applies the same
  non-public address policy to every resolved address to block DNS rebinding, those resolutions
  are rejected with `unsafeResolution` and remote media fails to load.

## Known limits

- One fresh DNS + TCP + TLS handshake per uncached fetch: no connection reuse, HTTP/2 or Happy
  Eyeballs. Addresses are tried in order, so a black-holed first address can spend the 15 s
  idle budget before the next one is tried.
- Image source bytes that decoded are cached in memory per URL up to 16 MiB
  (`RemoteImageLoader`) and dropped on `clearCache()`, so another pixel size, or a re-decode
  after decoded-cache eviction, reuses them while they stay cached. `data(for:)` and
  `page(for:)` results are never cached.
- VPN or router remapping of public destinations, NAT64 prefixes other than the well-known
  one, tracking by the image host, and image-decoder hardening are out of scope.
- `NIP05Resolver` still uses `URLSession` on peer-controlled domains.

## Diagnostics

When `RemoteImageLoader.download(_:)` (backing `image(for:maxPixelSize:)` and `data(for:)`) or
`RemoteImageLoader.page(for:)` catches a transport failure other than cancellation, it emits a
unified log warning under subsystem `com.whitenoise.media`, category `RemoteImageLoader` in the
form `remote_media_fetch_failed operation=<download|page> reason=<reason>` (for example
`unsafeResolution`, `unsupportedFraming`, or `httpStatus(404)`). The log never includes the URL,
hostname, resolved IP address, or account metadata.

## Testing

Transport behavior is tested deterministically with fakes injected through the
initialisers production also uses (`RemoteMediaTransport(resolver:connectionFactory:clock:dnsSlots:fetchSlots:)`,
`RemoteImageLoader(transport:)`): a virtual clock, a holdable resolver and scripted
connections. No test sleeps or opens a socket. See `RemoteMediaHTTPParserTests`,
`RemoteMediaResolutionTests`, `RemoteMediaTransportTests` and the `remoteImageLoader…` tests in
`MediaTests`.

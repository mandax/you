# Changelog

Notable changes per release, with anything that needs operator action called
out first: under "Requires your attention" to 0.5.0, and under "⚠ BREAKING
CHANGES" after it. The GitHub [Releases](https://github.com/mandax/you/releases) page
carries the same notes in fuller prose; this file exists so they travel with
the source, including into an air-gapped checkout.

**Before upgrading**, read the entry for every version between yours and the
one you are moving to — not only the newest. `docker compose pull` crosses all
of them at once.

## [0.9.0](https://github.com/mandax/you/compare/v0.8.0...v0.9.0) (2026-12-28)


### ⚠ BREAKING CHANGES

* The new `docker-compose.yml` needs version 0.7.0 or newer. Version 0.6.2 and older do not start with it: to go back to them, use the `docker-compose.yml` of that version. `docker cp` does not see files in `/tmp` and cannot copy a file to it: use `/data/you` for a backup. A restart empties `/tmp`, also of a crash dump: to keep the dumps, set `ERL_CRASH_DUMP` to a file in `/data/you`.

### Features

* run the container with a read-only root and no capability ([64155f6](https://github.com/mandax/you/commit/64155f68d04a0598e8a2164fd1e697033fdfe63d))


### Bug Fixes

* **deps:** update tailwind so that its download from GitHub works ([#217](https://github.com/mandax/you/issues/217)) ([948d5f2](https://github.com/mandax/you/commit/948d5f240100e673d1996f2dd0f75709972cce22))
* run the release commands next to an instance that runs ([#219](https://github.com/mandax/you/issues/219)) ([b7ca418](https://github.com/mandax/you/commit/b7ca418a745c4a6dc96b0322cb0c5e1e197b5172))

## [0.8.0](https://github.com/mandax/you/compare/v0.7.5...v0.8.0) (2026-12-27)


### ⚠ BREAKING CHANGES

* The deactivated state has its own field. After the upgrade, make your directory send `active: false` again for each deactivated user, to fill the field. SCIM applies the `Operations` of a PATCH, answers 400 with a `scimType` to a bad value or operation, and answers 409 to `active: false` for the last admin who can log in. Userinfo and introspection refuse the token of a user who cannot log in. The headless log in can answer 403 `user_deactivated`.

### Bug Fixes

* keep a user that SCIM deactivates out until `active` is true again ([267ec12](https://github.com/mandax/you/commit/267ec124cf47865f996edb830ffa52a67bbd55af))

## [0.7.5](https://github.com/mandax/you/compare/v0.7.4...v0.7.5) (2026-12-27)


### Bug Fixes

* **console:** check the session and the admin role at each mount ([#213](https://github.com/mandax/you/issues/213)) ([1308635](https://github.com/mandax/you/commit/1308635a4360d0de87089f4251bf9967ce24db2e))

## [0.7.4](https://github.com/mandax/you/compare/v0.7.3...v0.7.4) (2026-12-27)


### Bug Fixes

* make each passkey challenge valid one time and ask for a recent log in ([#209](https://github.com/mandax/you/issues/209)) ([5284c0b](https://github.com/mandax/you/commit/5284c0b00383c5e9cc4c315f32154ee412e48f22))

## [0.7.3](https://github.com/mandax/you/compare/v0.7.2...v0.7.3) (2026-12-26)


### Bug Fixes

* make passkey registration and passkey log in work in a browser ([#207](https://github.com/mandax/you/issues/207)) ([7fbec74](https://github.com/mandax/you/commit/7fbec746963f9d3bfdaa9834ffffc4b12543493e))

## [0.7.2](https://github.com/mandax/you/compare/v0.7.1...v0.7.2) (2026-12-26)


### Bug Fixes

* **deps:** update the packages with open security advisories ([#205](https://github.com/mandax/you/issues/205)) ([54cdb9c](https://github.com/mandax/you/commit/54cdb9c3447f682df90d825aaceca4c7a748c71f))

## [0.7.1](https://github.com/mandax/you/compare/v0.7.0...v0.7.1) (2026-12-26)


### Bug Fixes

* **docker:** update Erlang so that the image starts on processors with a large signal stack ([#203](https://github.com/mandax/you/issues/203)) ([6c0597e](https://github.com/mandax/you/commit/6c0597e147a5ddce0b1ebd6b2ce6389aed1ca0cc))

## [0.7.0](https://github.com/mandax/you/compare/v0.6.2...v0.7.0) (2026-12-26)


### ⚠ BREAKING CHANGES

* Read "Upgrade from version 0.6.2 or older" in `docs/ops/deploy.md` before you upgrade. The audit files move from `/app/priv/log` in the container to `/var/log/you`: copy the old files out first, and get the new `docker-compose.yml`, which adds the `you-logs` volume. A host folder on `/var/log/you` must belong to `10001:10001`. The app cannot write to `/app`, so `DATABASE_PATH` must be an absolute path in a volume. The image does not have `bash` and `openssl`.

### Bug Fixes

* write the audit files to /var/log/you and build the image on Alpine 3.24 ([ac0440b](https://github.com/mandax/you/commit/ac0440bdcd75c03b1f61acec5e3e499b2e5fa62d))

## [0.6.2](https://github.com/mandax/you/compare/v0.6.1...v0.6.2) (2026-12-16)


### Bug Fixes

* refuse an authorization code with no app ([#165](https://github.com/mandax/you/issues/165)) ([#195](https://github.com/mandax/you/issues/195)) ([575a6bd](https://github.com/mandax/you/commit/575a6bd21dab0db547a9dfc2378ec0b9934a7b47))

## [0.6.1](https://github.com/mandax/you/compare/v0.6.0...v0.6.1) (2026-12-16)


### Bug Fixes

* store the app of a token by its id, not by its slug ([#189](https://github.com/mandax/you/issues/189)) ([#191](https://github.com/mandax/you/issues/191)) ([36506e0](https://github.com/mandax/you/commit/36506e068d8a082243fa2f57d4004683f495bb04))

## [0.6.0](https://github.com/mandax/you/compare/v0.5.0...v0.6.0) (2026-12-16)


### ⚠ BREAKING CHANGES

* A config bundle with an identity provider, a webhook endpoint or an email template that is not valid no longer imports in part. The preview and the import name the item and change nothing. Run the preview of each stored bundle before you rely on it.

### Bug Fixes

* refuse a bundle import that contains an item that is not valid ([#133](https://github.com/mandax/you/issues/133)) ([186bc03](https://github.com/mandax/you/commit/186bc0345249d8da2dd1db7b0d459d00e88f23ee))

## 0.5.0 — Native apps, device login, and tokens bound to their app

### Requires your attention

- **A refresh token with no app works only through `You.IAM.Server`.** A
  refresh token from before refresh tokens named their app gets
  `invalid_grant` from `/oauth/token` for each client, also one that sends
  its `client_secret`: the user never chose that app. Users of an HTTP
  client sign in again. The in-process refresh of `You.IAM.Server` still
  rotates such a token, and the chain stays without an app. The in-process
  code exchange now refuses a code with no app (`{:error, :no_app}`).

- **A public code exchange must send `client_id`.** An SPA or a mobile app
  that exchanges its code with the PKCE `code_verifier` and no secret must
  now also send its `client_id` (RFC 6749 section 4.1.3). A request with a
  verifier and no `client_id` gets `400 invalid_request`, and the code
  stays unused. Add `client_id` to the exchange request before you upgrade.
- **The `launch_url` of an app must be an http(s) URL with a host**, the same
  as its `logo_url`, `tos_url` and `privacy_url`. You refuses another value in
  the console and the API. A bundle import and a first boot with such a
  `SINGLE_APP_LAUNCH_URL` do not create the app. An app that already has one
  opens at the origin of its callback URL; a native app gets no link. The host
  is a new condition for the other three URLs too. Correct the values before
  you upgrade.
- **A new slug or a delete of an app now stops its refresh tokens** and its
  unused authorization codes. They name the app by its slug, so a later app
  with that slug could use them. Users of an app with a new slug sign in
  again. `POST /oauth/token` already refused these tokens for the new slug; the
  in-process refresh of `You.IAM.Server` accepted them.
- **A build of main with native apps:** a native app's refresh token from
  the in-process exchange of such a build no longer refreshes with the
  `client_id` alone. Its users sign in again.

- **An app that is not valid refuses the full bundle import.** The preview and
  the import now name the app and change nothing. Before, the import skipped
  the app and reported success. Run the preview before you rely on a stored
  bundle: an old bundle can hold an app that the rules of this version refuse.

### Added

- **Native apps (RFC 8252).** An app can have the application type `native`:
  a CLI or a desktop app. It is a public client with no client secret, PKCE
  is required, and its loopback callback (`http://127.0.0.1/<path>`) matches
  on any port. Choose the type in the console, the management API
  (`application_type`) or a config bundle. Existing apps are `web` and do
  not change. See `docs/integration.md`, section 1.6.
- **Device authorization grant (RFC 8628)** for native apps:
  `POST /oauth/device_authorization`, the `/device` verification page, and
  the `urn:ietf:params:oauth:grant-type:device_code` grant on
  `/oauth/token`. The discovery document names the endpoint and the grant.
  Two new rate-limit keys, `device_authorization` and `device_verification`,
  allow 10 requests a minute for each IP.

- **Public revocation (RFC 7009).** `/oauth/revoke` accepts a client by
  `client_id` alone: a native app, or a web app after a PKCE exchange with
  no secret. A native app revokes its refresh tokens and JWTs. A web app
  with no secret revokes only the refresh tokens of its public exchanges:
  never a refresh token that needs the secret, and never a JWT. A
  `client_id` with no secret that names no app gets 200 and revokes
  nothing. A `client_id` is public, the same as in OAuth. `/oauth/revoke` now also
  revokes refresh tokens.
  The discovery document lists `revocation_endpoint_auth_methods_supported`.

### Changed

- **A native app always shows the consent page.** A signed-in user no longer
  skips consent for a `first_party` app when the app is `native`: any local
  program can start a flow on its own loopback port (RFC 8252 section 8.6).
  Also a sign-in (password, magic link, TOTP, social login) or a password
  reset in the flow of a native app ends at the consent page, not at the
  loopback.
- **A native app becomes `web` only with a new client secret.** The console
  button "Change to web app", `PATCH /api/v1/apps/:id` with
  `application_type=web`, and a config bundle import make the secret. The
  console and the API show it one time. Other updates refuse the change.
  The bundle preview marks such an app, and each new web app, as privileged
  (`creates_secret`). When the change also updates other fields, the audit
  trail gets `update_app` too.
- The summary of a config bundle import names each app that got a new
  client secret (`rotate_secrets`): a new web app, or a native app that
  becomes web. The bundle carries no secret, so rotate the secret of each
  of these apps after the import. The preview names them too, in the
  console, the mix task, the release task and the API.
- The refresh tokens of `You.IAM.Server` (the in-process code exchange and
  the headless grants) record how the client authenticates: public for a
  native app, and confidential for any other app, because the trusted
  in-process caller acts as its confidential client. A native app can
  refresh and revoke them with its `client_id`. A token that records
  nothing is never public, and each rotation records the client that the
  check allowed.
- A `null` or empty `application_type` in the API or a bundle is the
  default (`web` for a new app, no change for an existing app). Before, a new app with
  `null` failed with a database error.
- A code exchange with the `client_id` of another app gets `invalid_grant`,
  and the code stays valid for its own app. Before, the wrong client used
  up the code.
- `POST /oauth/device_authorization` reads the client from HTTP Basic too,
  the same as the token endpoint.
- A public refresh token records the application type of its app. After an
  admin changes a native app to `web`, its old tokens no longer refresh with
  a `client_id` alone.
- One loopback address belongs to one app: a web app with a loopback
  callback (for example `http://127.0.0.1:8080/cb`) and a native app with
  the same loopback form (`http://127.0.0.1/cb`) cannot both exist.

- Each JWT that You issues for an app now carries the RFC 9068 `client_id`
  claim with the app slug. `client_id` is now a reserved claim name: an app
  can no longer declare a custom claim with that name, and You drops one that
  an app declared before.
- `/oauth/revoke` revokes a token only when it was issued to the client that
  asks: the refresh token's app, or the JWT's `client_id` or `aud` claim. A
  confidential client can still revoke a token that names no client (a JWT
  with neither claim, or a refresh token with no app, from before this
  release). The answer stays 200 in all cases.
- **The refresh grant needs the client of a bound refresh token.** A refresh
  token with an app now goes only to that app. The token records how the
  client authenticated at the code exchange (OAuth 2.1): after an exchange
  with the client secret, a refresh needs the secret; after a public
  exchange (PKCE with no secret, or a native app), the `client_id` is
  enough. Before, a request with no
  client, or with the `client_id` of a web app and no secret, got new
  tokens. A refused request leaves the refresh token valid for its own app.
  Check that each app sends its credentials on the refresh request.
- An empty `client_secret` (in the body, or HTTP Basic with an empty
  password) now counts as absent on `/oauth/token` and `/oauth/revoke`
  (RFC 6749 section 2.3.1). A native app then takes the public path. A web
  app still gets `invalid_client`. `/oauth/revoke` now also accepts HTTP
  Basic credentials.
- The device-code grant reads the client from HTTP Basic or the body, the
  same as the other grants. An unknown client, a web app, or a request with
  a secret gets `invalid_client` (401) before the poll.
- A request to the sign-up or reset page with a new `callback_url` starts a
  clean flow: the `code_challenge` and the `state` of an earlier flow in the
  session no longer stay.
- An authorization request for a native app with no PKCE challenge now ends
  at the start, on each entry point (login, magic link, registration,
  password reset, social login), with `invalid_request` to the callback.

### Fixed

- **The account hub keeps a connected app until the user revokes it.** The
  hub hid each app when its consent passed `expires_at`, which is the JWT
  lifetime of the app (1 hour by default). The user then had to sign in to
  the app again to see its card. Hidden cards come back after the upgrade.
  No migration.
- The button that removes an app from the account hub is now visible on a
  touch screen and on keyboard focus, not only on mouse hover. It no longer
  covers the arrow of the card. On a narrow screen, the account navigation is
  now above the page, so the cards fit the screen.
- **The remove button of the account hub now stops the access of the app.**
  It deleted only the consent, so the app could still refresh its tokens. It
  now also deletes the refresh tokens, the unused authorization codes and the
  approved device requests of that user for that app. A JWT that the app
  already has stays valid until it expires (1 hour by default).
- A revoked consent now sends the `consent:revoke` event, which the webhook
  documentation promised. `consent:grant` now carries `app_slug`.
- The token endpoint bound the first refresh token of a code exchange to no
  app. A refreshed token then lost the per-app role, and another client
  could redeem it.
- A callback URL with a query got a second `?` in the code and error
  redirects. You now adds `code`, `state` and `error` to the query of the
  callback, and keeps each pair of that query as it is (no decode, no
  re-encode), so a bad percent-encoding in a callback causes no error.
- The sign-up and password-reset emails, the Sign up and Forgot password
  links, and the links back to the login page now carry the
  `code_challenge` and the `state` of the app flow, the same as the magic
  link. A request that repeats the `callback_url` of the session continues
  that flow. Before, a link
  that the user opened in another browser lost them.

## 0.4.1 — Per-app hostnames, console navigation, and auth-boundary hardening

### Requires your attention

- **Security updates for the HTTP server and the framework dependencies.
  Upgrade every instance.** `mix deps.get` reported 42 public advisories in
  13 locked packages. This release moves each package to the lowest version
  that closes all of its advisories. No configuration change, no migration.
  - **Bandit 1.12.1 → 1.14.1**, the HTTP server. 12 HIGH, mostly HTTP/2 flow
    control, request bodies and header blocks that let a client hold
    processes or memory: EEF-CVE-2026-74836, -105659, -108525, -108529,
    -109584, -110499, -111101, -111103, -113436, -114213, -115269, -116078.
    3 MEDIUM: EEF-CVE-2026-75484 (HTTP/2 header values with CR, LF or NUL),
    -105660 (an unvalidated HTTP/1 request-target authority lets a client
    choose `conn.host`, which the per-app hostname routing of #121 reads),
    -110314 (WebSocket frames still reach the handler after a server close).
  - **Phoenix 1.8.9 → 1.8.17**, 2 HIGH: EEF-CVE-2026-128361 (an unsanitized
    Presence key crashes the Presence tracker), EEF-CVE-2026-129344 (a client
    that selects the V1 serializer can deny service to all clients of a
    shared topic with a binary broadcast).
  - **Phoenix LiveView 1.1.30 → 1.1.35**: EEF-CVE-2026-126334 (a join with
    no `"url"` skips the `live_session` `on_mount` hooks), EEF-CVE-2026-144442
    (XSS in `dynamic_tag/1` through the tag name), EEF-CVE-2026-64941 (open
    redirect in `redirect/2` through ASCII tab, LF and CR).
  - **Phoenix.HTML 4.3.0 → 4.4.0**: EEF-CVE-2026-117645 (attribute injection
    through unvalidated attribute names).
  - **Plug 1.20.3 → 1.20.4**: EEF-CVE-2026-120287 (the multipart `:length`
    limit does not count part and header framing). **Plug.Crypto 2.2.0 →
    2.2.1**: EEF-CVE-2026-105963 (the secret key base can appear in a stack
    trace).
  - **DBConnection 2.10.1 → 2.10.3**, HIGH: EEF-CVE-2026-133555. **Ecto
    3.14.0 → 3.14.3**, HIGH: EEF-CVE-2026-118391. **Decimal 3.1.1 → 3.1.2**:
    EEF-CVE-2026-97853.
  - **JOSE 1.11.12 → 1.11.13**, the JWT library: EEF-CVE-2026-65625 to
    -65632 (eight advisories, -65629 HIGH).
  - **Mint 1.9.3 → 1.10.2**, the HTTP client of outbound requests: 2 HIGH,
    EEF-CVE-2026-82728 and -91043; 4 MEDIUM, -82672, -82729, -92103, -94194.
  - **IDNA 7.1.0 → 8.0.0**: EEF-CVE-2026-117678. It needs Swoosh 1.26.3 →
    1.30.0. See "Changed" for the email rule that comes with it.
  - **lazy_html 0.1.11 → 0.1.13**, test only: EEF-CVE-2026-92106.

- **Password reset redirected to an unvalidated `callback_url` (#140) —
  account takeover for any instance with more than one registered app (or
  one leaked app secret), open redirect otherwise. Exposure window is
  narrower than the bug's age, in your favour: read both severity notes
  below before deciding whether to act.**
  `UserSessionController`'s login path only ever redirects to a
  `callback_url` that matches a registered app
  (`YouWeb.OAuthFlow.safe_callback_url/1`); `UserResetPasswordController`
  read the session value straight and redirected to it regardless, and
  `create/2` propagated an attacker-chosen `callback_url` into the reset
  link it emailed. A `GET /users/reset-password?callback_url=https://evil…`
  followed by the victim genuinely resetting their own password ended with
  their browser sent to the attacker's host carrying a fresh authorization
  code.
  - **How bad, corrected**: our first read was that this was "only" an open
    redirect plus a leaked code, because the emailed link never carries
    `code_challenge`, so the code has no PKCE binding — reasoning we
    verified against `Accounts.consume_auth_code/3` and confirmed as far as
    it went. It stops short: a PKCE-less code still redeems for *any*
    client that authenticates with *a* `client_secret`, not specifically
    the one the code was minted for — `YouWeb.OIDCController`'s
    `issued_to?(nil, _client_id), do: true` waves through a code whose
    `app` is `nil`, which is exactly what a leak to an *unregistered*
    callback produces (`app_slug_for_callback/1` returns `nil` for an
    unregistered URL). So any party holding any registered app's own
    secret — a second app on the same instance, or a first app whose
    secret leaked elsewhere — could redeem a code that was never theirs
    and obtain the victim's identity plus a durable refresh token. That is
    account takeover, not merely a leak. The gap is in the token endpoint's
    audience check, not in this reset flow specifically, so it's tracked
    and will be fixed separately as **#165** — it is live on `main` today
    regardless of this fix, for any code minted without an `app` bound
    (which a legitimate first-party login can also produce).
  - **How exposed, corrected**: on `main`, this path has been unreachable
    since 0.3.0 for an unrelated reason — the crash fixed below runs first
    and aborts the request before an authorization code is ever minted, so
    no redirect and no leak actually occurred on 0.3.0 through 0.4.0.
    **0.2.1 and earlier are the versions where this was live and
    exploitable**; if you're running one of those, rotate every app's
    `client_secret` and invalidate existing sessions/refresh tokens.
    0.3.0–0.4.0 need this fix (defense in depth: #165 remains open
    regardless) but were not reachable via this path.
  - **Fix**: route the reset controller's completion through the same
    `safe_callback_url/1` and `redirect_with_code/4` the login path already
    uses, instead of a second, unvalidated copy of the same logic. An
    unregistered `callback_url` now falls back to the ordinary post-reset
    destination and clears the session's flow keys either way; a
    registered app's still receives its code exactly as before, with
    consent now recorded the same way the login path records it.
- **Password reset has been crashing outright since 0.3.0 — fixed (#164).**
  `PUT /users/reset-password/:token` matched `Accounts.update_user_password/2`
  against an `{:ok, user}` return shape and then called
  `Accounts.delete_all_user_tokens/1` on the result a second time, but
  `update_user_password/2` deletes every token itself and returns
  `{:ok, {user, expired_tokens}}` (the shape `user_settings_controller.ex`'s
  password-change action already matched) — this controller was never
  updated to match. Every real password reset has 500'd on the final step:
  `update_user_password` had already run, so the password *did* change, but
  the user never saw success and never reached wherever they should have
  landed next. This is also why #140 above was unreachable on 0.3.0–0.4.0:
  the crash happens before an authorization code is ever minted.

- **Rate limits keyed on `X-Forwarded-For` are now bypassable only up to a
  hop count you set (#141).** `YouWeb.Plugs.RateLimit` used to trust
  `X-Forwarded-For` verbatim, so anyone could rotate that header on every
  request and get a fresh bucket each time — the limits guarding login,
  registration, password reset, TOTP, email 2FA, and social-login flow
  creation were decorative for any client willing to send a header. Fixed by
  a new environment variable, `TRUSTED_PROXY_HOPS` (`config/runtime.exs`,
  environment-only like `WEBAUTHN_RP_ID` and `APP_HOSTNAME_TEMPLATE` — a
  value the login-guarding limits depend on can't sit behind the console
  they guard, capped at 20 with a boot error naming the cap on anything
  higher). It defaults to **0**: the header is ignored entirely and every
  limit keys on `conn.remote_ip`, the actual TCP peer, which can't be
  spoofed. **If you run behind a reverse proxy or tunnel — the documented
  shape for `docker-compose.yml` — and do nothing, every caller behind that
  proxy now shares its one bucket instead of getting their own; a single
  slow client can trip the limit for everyone else behind the same proxy.**
  There is no single value that's right for every deployment — one reverse
  proxy reached directly is `1`, but a CDN or edge proxy (Cloudflare's
  orange-cloud proxy, say) in front of that same reverse proxy is a second
  *appending* hop and needs `2`, while a tunnel client that just relays
  bytes (`cloudflared`) doesn't add a hop of its own at all. A new
  `TRUSTED_PROXY_HOPS_DEBUG` flag logs the raw header and resolved IP per
  request so you can confirm the count against a real request rather than
  guess. See docs/ops/deploy.md#determining-your-hop-count,
  docs/ops/docker.md, and docs/quickstart.md.

- **`APP_HOSTNAME_TEMPLATE` (#121) reached `docker-compose.yml`'s allowlist
  (#163).** Anyone
  who set it in `.env` on an unreleased build and ran `docker compose up` got no
  per-app hostnames and no error explaining why — the variable was
  documented but never added to the compose file's `environment:` block,
  which silently drops anything absent from it. Fixed; no action needed
  unless you already worked around the gap by injecting the variable some
  other way, which you can now remove.

- **A build from source downloads the Tailwind CLI from GitHub releases.**
  Only for an Operator who builds the image or a release, on a host with an
  egress allowlist. `mix assets.setup` (which the Dockerfile runs) now
  fetches the Tailwind binary from `github.com`, which redirects to
  `release-assets.githubusercontent.com`. Allow both hosts. Keep
  `registry.npmjs.org`: the esbuild binary still comes from there. No action
  is needed for the published image.

- **Per-app hostnames (#121, #123): off by default, and a two-step turn-on
  split across the Operator and the Admin.** Apps can now be served on their
  own hostname (`acme.example.com`) instead of sharing the canonical host,
  gated by a new environment variable, `APP_HOSTNAME_TEMPLATE` (one `{label}`
  placeholder, e.g. `{label}.example.com`) — environment-only, like
  `WEBAUTHN_RP_ID` and `PHX_HOST`, since it gates which hosts an emailed link
  may point at and which origins a LiveView socket accepts, values a login
  depends on. Console-editable settings can't hold it. Unset by default, and
  a malformed value (not exactly one `{label}`) fails boot with an error
  naming the mistake. Also requires a new "Per-app hostnames" feature switch
  (Features, console/Admin-owned) — **both required together**: either one
  missing and behaviour is byte-identical to today. Turning it on:
  1. Point DNS for every hostname you intend to use at this instance (and,
     if you terminate TLS yourself, get a certificate that covers them —
     a wildcard for the template's suffix is the simplest way).
  2. Set `APP_HOSTNAME_TEMPLATE` and restart.
  3. Give the apps you want on their own host a "Hostname label" (their own
     console page — optional, blank by default, offered the app's slug as a
     placeholder only). An app with no label keeps sharing the canonical
     host exactly as before. Run `mix you.audit_hostname_labels` after
     configuring or changing the template, or after renaming `PHX_HOST` —
     it reports any existing label that would now resolve to your own
     canonical host, the same class of check `mix you.audit_slugs` already
     does for `slug`.
  4. Switch the "Per-app hostnames" feature on in the console.
  An unrecognised `Host` — anything pointing DNS here that isn't a
  configured app hostname — never brands, **including via `?app=` or a
  `callback_url`**: it serves You's own unbranded pages and selects no app
  at all, and is logged (sampled) as a possible impersonation probe.
  Discovery, JWKS, and the OAuth token/introspect/revoke endpoints stay
  canonical-only once the feature is on: discovery and JWKS 302 to
  canonical, the POST endpoints refuse with a 4xx instead, so there is
  exactly one issuer regardless of how many hostnames are configured.
  `/console` and `/users/settings/*` also redirect to canonical (refusing
  with a 4xx instead for anything but a GET/HEAD, rather than silently
  dropping the body of a mutation), so the admin console is never reachable
  under an app's branded hostname.
  `check_origin` (the LiveView WebSocket handshake check) now reads
  `You.Hosting`'s own-host predicate instead of defaulting to canonical-only
  or (in dev) being switched off outright — dev no longer accepts a
  WebSocket handshake from an arbitrary origin either; set `PHX_HOST` if you
  develop against something other than `localhost`.
- **The WebAuthn relying-party ID is now pinned, decoupled from `PHX_HOST`.**
  `config :wax_, rp_id: :auto` derived the RP ID from the configured origin —
  resolved per challenge, but from that boot-fixed config rather than the
  live request, which in practice means `PHX_HOST` with any port stripped. So
  the RP ID silently moved whenever `PHX_HOST` did: repointing the instance
  at a new public hostname stranded every passkey already registered, with
  nothing to say so. `WEBAUTHN_RP_ID` now pins it explicitly and
  independently. Unset reproduces today's derived value
  exactly, so a single-host deployment is unchanged. It is environment-only,
  like `PHX_HOST` — no console path can set it — and **changing it strands
  every passkey already registered, in both directions**: an existing
  credential's RP ID no longer matches, and a credential registered under the
  new RP ID is not recognized if you change it back. Treat it as a deployment
  operation with a maintenance window, not a setting to toggle. A host only
  offers passkeys when it equals `WEBAUTHN_RP_ID` or is a subdomain of it;
  other hosts hide the passkey option and fall back to the app's other
  enabled sign-in methods, and cannot complete a ceremony even if asked to
  directly — `origin_verify_fun` enforces the same rule `Wax` checks against.
- **Adding a passkey has been crashing outright since 0.1 — fixed.**
  `POST /users/settings/passkeys/register/start` built the WebAuthn `user.id`
  handle with `Base.url_encode64(user.id, ...)`, which requires a binary;
  `users.id` is an integer primary key, so every real "Add passkey" attempt
  500'd. If you or your users wondered why registering a passkey never
  worked, this was why — nothing else needed to change; it now encodes
  `to_string(user.id)`. Existing passkeys (registered before this bug was
  introduced, or via direct API use) are unaffected.
- **App slugs are now validated, and `new` is reserved.** `slug` doubles as
  the OAuth `client_id`, a segment of every authorize URL, and half of the
  role-resolution key, but was checked for uniqueness only — `foo.bar`, `My
  App!` and `Slug With Spaces` were all legal. It is now held to lowercase
  letters, digits, hyphens and underscores, at most 64 characters, and `new`
  is refused outright — `/console/apps/new` (below) claims that address for
  app registration ahead of `/console/apps/:slug`. A row written before
  either rule existed keeps its slug until something touches the slug
  itself, but from here on: renaming that app fails validation, **a
  configuration bundle exported from a pre-validation instance silently
  skips such an app on import** — the import reports success with an app
  count one short rather than raising, so check the count against what you
  exported — and, specifically for a legacy app slugged `new`,
  `/console/apps/new` now resolves to the registration page instead of it,
  so it becomes unreachable from the console until renamed. Run `mix
  you.audit_slugs` (`bin/you eval 'You.Release.audit_slugs()'` in a
  release) right after upgrading, before renaming anything, to find out
  which apps are affected.
- **Registering an app moved off the apps list into its own page,**
  `/console/apps/new`. The old dialog minted a client secret shown exactly
  once, and a dialog that closes on a stray click was a bad place for the
  only copy of a credential. Nothing about the fields collected changed;
  only where you go to fill them in — the apps list's "New app" button
  still starts it, it just navigates now instead of opening a dialog.
- **Console sections and tabs are now addressed by path, not query string.**
  `/console?view=settings&tab=mail` is now `/console/settings/mail`, and
  `/console/apps/solo?tab=members` is now `/console/apps/solo/members`. Old
  links in either shape — a bookmark, a link in your own docs — still work
  for this release: they redirect (302) to the path form. That redirect is
  temporary; update any saved links to the path form before the next release
  removes it.
- **An unknown console section now 404s instead of silently showing the
  overview.** `/console/not-a-real-section` used to render the overview at
  200 — there was no path to be wrong about before this release, only a
  query param that could name nothing. A stale link to a section your
  instance no longer has (a feature you turned off, a mode you left) now
  answers honestly rather than looking like it worked.
- **The `login:attempt` and `login:totp` audit events gained a
  `request_host_claimed` field, including on the copies streamed to your
  configured webhooks.** It is the `Host` header as the client sent it,
  recorded unvalidated for forensics — not the (allowlisted) host any link
  was actually built with. If you consume these webhook events, expect the
  new field in the payload.

### Added

- **`hostname_label` on apps** (#121): a nullable, unique, DNS-label
  constrained column, set on an app's own console page. Never auto-filled
  from `slug` — the slug is the OAuth `client_id`, so a public hostname has
  to be free to change without touching every consumer's configuration. A
  label that would render (through the configured template) to this
  instance's own canonical host is rejected at write time — that would be a
  takeover of the front door, not a naming collision.
- **An app's page (#124) now states its actual hostname status**, not just
  the label field: a saved label with per-app hostnames fully configured
  shows the resolved hostname as a copyable value next to the form; a label
  saved while the feature or template isn't configured says so explicitly
  instead of silently behaving as if blank (the two used to render
  identically); no label states plainly that the app is reachable only on
  the canonical host, naming it, with `?app=<slug>` as the fallback for
  previewing without DNS.
- **`You.Hosting`**: the one place that answers "is this request host one of
  You's own, and if so which app" — `YouWeb.RequestURL.allowed_hosts/0`,
  `check_origin`, and app resolution (`YouWeb.AuthMethods.app_for/1`) all
  defer to it, so they cannot drift apart into disagreeing about the same
  host. `YouWeb.AuthMethods.app_for/1`'s moduledoc states the full
  three-way precedence between an OAuth `callback_url`, a resolved host, and
  `?app=`/`branding_app_slug` in one place — all three now share a
  prerequisite the *request host itself* must satisfy first: `?app=` and a
  `callback_url` only ever name an app on a host You recognises (canonical,
  or a host that resolves to a configured app). #121's own acceptance
  criteria stated both "`?app=` still works, on any host" and "an
  unrecognised host ... selects no app" — those cannot both hold, and the
  impersonation argument in #121's own "Why unknown hosts must not brand"
  section is the one that wins.
- **`mix you.audit_hostname_labels`** (and `You.Release.audit_hostname_labels/0`):
  reports an app whose `hostname_label` would now render, under the
  currently configured `APP_HOSTNAME_TEMPLATE`, to this instance's own
  canonical host — the write-time guard above only ever checks against the
  template and `PHX_HOST` in force at the moment a label is saved, so a
  label that becomes colliding later (the template configured afterward, or
  `PHX_HOST` renamed) is never re-checked without this. Mirrors
  `mix you.audit_slugs` (#119) for the same reason.
- **The social sign-in button on an app host links to canonical carrying a
  signed `ctx`,** rather than `/auth/:provider` on that same host — the
  upstream provider's registered `redirect_uri` is canonical-only, so a
  ceremony started on an app host could never complete there. Uses the
  `ctx` carrier #132 built and left unlinked; on the canonical host the
  button is unchanged, a plain relative link reading this page's own
  session.
- **The Emails section is now tabbed, one template per tab,** addressed at
  `/console/emails/:tab` — the same standard `/console/settings/:tab` and
  `/console/apps/:slug/:tab` already follow. It used to render all six
  templates as stacked forms on one scrolling page; now only the template
  you're looking at is on screen, and each keeps its own default badge and
  "Reset to default" action. Tab labels and order still come straight from
  `EmailTemplates.definitions/0`, so a new template gets a tab automatically.
- **Email links follow the host a flow started on, when that host is one
  You knows about.** Magic link, confirmation, password reset, email-change
  and invitation links now build against an allowlisted request host
  instead of always the instance-wide canonical host. Today the allowlist
  is exactly the canonical host, so this changes nothing you'll see yet —
  it's the groundwork for per-app hostnames. A request host that is *not*
  allowlisted (a forged `Host` header, for instance) falls back to
  canonical rather than being used.
- **Social login's OIDC `state` no longer trusts the session — it's bound to
  the browser with a dedicated cookie.** The IdP round trip used to pin its
  CSRF check to the session that started it, which per-app hostnames would
  have broken outright (login starts on an app host, the IdP returns to
  canonical, a different session) and an earlier design for fixing that would
  have quietly dropped the CSRF defence to restore functionality: a signed,
  self-contained `state` proves You minted it, but proves nothing about which
  browser is presenting it back. `/auth/:provider` now hands the IdP an
  opaque `state` keyed to a single-use, short-lived, hashed-at-rest flow
  record (new `federated_login_flows` table, modelled on the existing
  auth-code pattern) and sets a narrowly-scoped, HttpOnly binding cookie; the
  callback refuses unless that cookie's hash matches what's on the record. A
  missing, tampered, replayed, expired, or wrong-browser `state` is refused
  identically, and audited identically to any other failed login attempt.
  Nothing you do changes: social login on the canonical host behaves exactly
  as before. Ground-laying for #121 — an app-host social button will link to
  canonical carrying a short-lived signed `ctx` instead of relying on a
  shared session, which `/auth/:provider` already accepts.
- **The "Per-app hostnames" toggle in Features now shows its own
  prerequisite and can check it** (#127). `APP_HOSTNAME_TEMPLATE` is
  environment-only (#121) — the Admin who flips this switch cannot set the
  template and may have no way to see whether the Operator has set one, so
  the toggle now shows the template read-only: where it comes from, whether
  it is set, and whether it is well-formed (`You.Hosting.template_valid?/0`,
  new). A "Check" button next to any app with a hostname label runs a
  preflight (`You.Hosting.Preflight`, timed-out DNS lookup plus an HTTPS
  request to the app's own `/.well-known/openid-configuration`) and reports
  one of: no DNS record, certificate does not cover the name, traffic
  reaching something else, or reachable — worded for an Admin to hand
  straight to the Operator, since every failure it can find is
  infrastructure only the Operator can act on. It only ever reports, never
  gates the toggle, and explicitly does not treat "no response" as proof of
  a problem: a healthy instance can legitimately fail to reach itself by its
  own public name (hairpin routing). The panel also surfaces any app whose
  `hostname_label` has become colliding with the canonical host since it was
  saved — the same check `mix you.audit_hostname_labels` (#121) makes,
  read live here so an Admin sees it without a shell. Links to
  `docs/ops/app-hostnames.md` (#128) rather than restating it. The preflight
  only ever checks a real, stored app's own hostname label — never an
  arbitrary string an event could carry — and does not follow redirects, so
  a hostname that merely 302s toward this instance's real discovery
  document (a parked domain, a catch-all vhost) reports as traffic reaching
  something else rather than a false "reachable".

### Changed

- **A `release` branch follows the newest published image.** The Docker
  workflow moves it to the tagged commit after it pushes the image. A
  platform that deploys on a push to a branch (for example a Coolify app
  with auto-deploy) can follow it. See "Deploy each published image" in
  `docs/ops/deploy.md`.
- **`docker-compose.yml` takes the values of an existing deployment.**
  `DATABASE_PATH`, `YOU_MODE`, `SECRET_KEY_BASE`, `JWT_SIGNING_KEY`,
  `JWT_KEY_ID`, `ANALYTICS_SRC`, `ANALYTICS_DOMAIN`, `RELEASE_DISTRIBUTION`,
  `RELEASE_NODE`, `RELEASE_COOKIE` and `ERL_EPMD_PORT` are now variables.
  Each default is the value of the earlier file, so an install that does not
  set them does not change.

- **Registration and the other email inputs now refuse an address whose
  domain has an empty label** (a leading dot, a trailing dot, or two dots in
  a row, as in `a@b..c`). The IDNA library that the mailer uses since this
  release stops on such a domain, so a registration or a password reset with
  one gave a 500 on an instance that sends mail over SMTP. The same rule
  applies to invitations, SCIM, the API, the change-email form and the
  first-admin task. An existing account with such an address keeps it, but
  mail to it still fails. The user can change the address in the account
  settings, or a SCIM client can replace it.

- **The CSS build no longer uses Node.** The `tailwind` hex package now runs
  the standalone Tailwind CLI, as the `esbuild` package already does for the
  JavaScript. `package.json`, `package-lock.json` and the `nodejs`/`npm`
  packages of the Docker build stage are gone. The version is now pinned in
  `config/config.exs` at 4.3.5, the version that the published image already
  used: the Docker build ran `npm install` without the lockfile, so it took
  the newest 4.x and not the 4.3.0 of `package-lock.json`. The CSS in the
  image is byte-for-byte the same. The Docker build now checks the SHA-256
  of the downloaded Tailwind binary against `config/tailwind.sha256`, and
  stops when it does not match.

## 0.4.0 — Per-app context, invitations, guests, and auth hardening

### Requires your attention

- **A second factor now applies to every sign-in method.** Only the password
  path checked it, so an account with an authenticator enrolled could be
  signed into with a magic link, or through any enabled identity provider,
  without meeting it. Since 0.3.0 made SMTP settings-writable, anyone able to
  change settings could redirect mail and use the magic-link path to bypass
  2FA on any account.
  - **Users** with 2FA enrolled are now challenged after clicking a magic link
    or returning from a provider.
  - **Headless consumers**: `POST /api/auth/login` enforced TOTP but let an
    email-2FA account straight through. It now sends the code and answers
    `401 mfa_required` until the client resubmits with `email_2fa_code`, as it
    already did for `totp_code`. A first-party app whose users have email 2FA
    enabled must handle that round trip.
  - Passkeys are deliberately outside this gate.
- **The OIDC `id_token` now carries the per-app role.** It was built without
  the app it was for, so with the `roles` scope it fell back to the account's
  global admin flag: an `id_token` said `role: "admin"` for a You admin who is
  an ordinary user of the app that asked, while the access token in the same
  response said `"user"`. **A consumer that gates on `id_token.role` will see
  different values for accounts that are You admins.** The access token was
  always correct and is unchanged.
- **Three config keys moved to settings.** `config :you, :mode`,
  `config :you, :api_token` and `config :you, :analytics` no longer exist.
  `YOU_MODE`, `API_TOKEN`, `ANALYTICS_SRC` and `ANALYTICS_DOMAIN` seed the
  corresponding settings on first boot and the console owns them afterwards.
  If you set these in a config file rather than the environment, move them.

No migration is destructive and all five are reversible; an existing instance
upgrades without operator action beyond the above.

### Added

- **Per-app token lifetimes.** `jwt_expiry_hours` and `code_expiry_minutes`
  become per-app overrides, `null` following the instance. Bounded at 720
  hours and 60 minutes. `session_expiry_hours` stays instance-wide — it is the
  You portal cookie, one per browser across every app.
- **Custom JWT claims per app.** An app declares static claims — tenant id,
  plan, feature flags — merged into every token issued for it. Additive only:
  reserved names are refused at write time and filtered again at build time,
  so an app cannot rewrite the identity, the role a consumer authorizes on, or
  its own expiry. Capped at 32 claims and 1024 bytes.
- **Invitations.** An admin invites by email from an app's Members tab with a
  role, and can withdraw what is pending. See `docs/authkit.md`.
- **Guest accounts.** A first-party app can create an anonymous account and
  upgrade it in place, keeping the same user id. Off by default
  (`feature_guest_login`). See `docs/authkit.md`.
- **Editable transactional emails.** The six templates are editable in the
  console; only overrides are stored, so an untouched template keeps tracking
  the default. Overrides travel in configuration bundles.
- **Configuration bundles over HTTP and the command line.** Three POST
  endpoints under `/api/v1/config/bundle`, plus `mix you.bundle` and
  `You.Release.export_bundle/2`. The password never comes from argv — it
  resolves from `YOU_BUNDLE_PASSWORD_FILE`, then `YOU_BUNDLE_PASSWORD`, then a
  prompt. See `docs/api.md`.
- **Cluster-wide cache invalidation** over PubSub, so a settings or app change
  on one node reaches the others rather than waiting for a restart.

### Changed

- Sessions on the account page group by the sign-in they came from. A You
  session is still one cookie across every app; the page says so rather than
  implying per-app revocation.
- Single mode drops the app dimension from the roles UI, and its account area
  is `/users/settings` — which now honours `SINGLE_APP_LAUNCH_URL` with an
  "Open &lt;app&gt;" button. Every entry point goes there directly instead of
  redirecting through `/users/dashboard`.
- Configuration bundles now carry email templates as well as settings, apps,
  identity providers and webhook endpoints. Bundle exports contain
  operator-authored email copy; check what yours say before sharing one.

### Fixed

- TOTP logins emitted no audit event, though the event name was already wired
  into the handler, the streamer and the webhook surface.
- `token:refresh`, `user.registered` and `user.anonymized` were emitted but
  never written to the durable audit log.
- Invitations are audited at all three points — issued, withdrawn, accepted.
- JTI blocklist retention is measured against the longest lifetime any app can
  produce. On the instance default alone it would drop a revocation while a
  longer-lived token carrying that JTI was still valid, and a revoked token
  would start working again.
- An authorization code refused on its app's clock is now spent rather than
  left for a second attempt.
- A whitespace-only `api_token` disables the management API instead of
  becoming a credential nobody can see.
- `enable_totp/2` returned the pre-update user, so callers saw
  `totp_enabled: false` on a user who had just enabled it.

### Removed

- The organizations model, already dropped in 0.3.0, is now also gone from the
  documented domain. There is no grouping of users above the App; see
  **Tenant** in `CONTEXT.md` for the criteria under which one would return.

## 0.3.0 and earlier

See the [Releases](https://github.com/mandax/you/releases) page. 0.3.0 carries
a breaking change of its own: `POST /oauth/token` began requiring client
authentication or PKCE.

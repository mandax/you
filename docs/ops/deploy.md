# Deploy: Production Deployment Guide

How to run You IAM in production: required configuration, mail setup, HTTPS,
database, first admin, and a minimal runbook. For Docker specifics see
[docker.md](docker.md).

## Environment variables

All runtime configuration is read from environment variables in
`config/runtime.exs`. In production, missing required variables abort the boot.

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `DATABASE_PATH` | Yes | (none) | Path to the SQLite database file (e.g. `/data/you/prod.db`) |
| `SECRET_KEY_BASE` | No | generated | Phoenix secret key. When unset it is generated on first boot and persisted to `$(dirname DATABASE_PATH)/secret_key_base` with mode 0600. Set it explicitly if you manage secrets outside the data volume |
| `PHX_HOST` | Yes | `example.com` | Public hostname. Drives generated URLs (magic links, OIDC discovery, WebAuthn origin) |
| `PHX_SCHEME` | No | `https` | Scheme for generated URLs. Leave unset behind Cloudflare or any TLS proxy. `http` is for localhost or a private network; it also drops the `secure` flag from the session cookie, since a `secure` cookie is never sent over plaintext. Anything else aborts the boot |
| `PHX_URL_PORT` | No | `443`/`80` | Port in generated URLs, when the public port is not the scheme's default |
| `PORT` | No | `4000` | HTTP port the app listens on |
| `POOL_SIZE` | No | `10` | Ecto connection pool size |
| `PHX_SERVER` | No | (none) | Set to `true` to start the HTTP server (already set in the Docker image) |
| `RELEASE_NODE` | No | `you@$HOSTNAME` | Erlang node name (Erlang distribution) |
| `RELEASE_COOKIE` | No | random per boot | Erlang cookie bootstrap value: a random value when unset (fail closed), overridden at boot by the `erlang_cookie` setting in the database (see [erlang-distribution.md](erlang-distribution.md)) |
| `DNS_CLUSTER_QUERY` | No | (none) | DNS cluster query for distributed Erlang |
| `WEBAUTHN_RP_ID` | No | derived from `PHX_HOST` | The WebAuthn relying-party id passkeys are bound to. Environment-only — no console path can set it. Unset reproduces the value derived from `PHX_HOST` today, so a single-host deployment is unchanged, but from then on `PHX_HOST` and the RP ID can move independently: changing this value (or, while it stays unset, changing `PHX_HOST`) strands every passkey already registered, in both directions. A host offers passkeys only when it equals `WEBAUTHN_RP_ID` or is a subdomain of it |
| `APP_HOSTNAME_TEMPLATE` | No | unset | The pattern app hostnames take, one `{label}` placeholder — e.g. `{label}.example.com`. Environment-only, same reasoning as `WEBAUTHN_RP_ID`: it gates which hosts an emailed link may point at and which origins a LiveView socket accepts, values a login depends on. A malformed value (not exactly one `{label}`) fails the boot with an error naming the mistake. Unset or missing the "Per-app hostnames" feature switch (console, Admin-owned): per-app hostnames are off, byte-identical to today. See [app-hostnames.md](app-hostnames.md) |
| `TRUSTED_PROXY_HOPS` | No | `0` | How many reverse proxies in front of this instance are known to *append to*, not replace, `X-Forwarded-For` — the login-guarding rate limits (`YouWeb.Plugs.RateLimit`) use this many entries counted from the right of that header as the caller's address, and ignore the rest as attacker-supplied. `0` ignores the header entirely and keys on `conn.remote_ip` instead — safe when reachable directly, wrong behind any proxy: every caller then shares that proxy's one bucket. There is no single "common case" value — see "Determining your hop count" below. Capped at 20; a boot error names the cap rather than silently disabling the header on a typo (a stray digit, a port pasted into the wrong line). Environment-only, same reasoning as `WEBAUTHN_RP_ID`. A non-integer or negative value fails the boot with an error naming the mistake |
| `TRUSTED_PROXY_HOPS_DEBUG` | No | unset | Temporary diagnostic, not a setting to leave on: any non-empty value logs the raw `X-Forwarded-For` entries and the resolved client IP for every rate-limited request, so you can check `TRUSTED_PROXY_HOPS` against a real request through your real chain. See "Determining your hop count" below |

Set `PHX_HOST` to the hostname users actually reach You on. It is used to build
the OIDC issuer URL and the WebAuthn origin (`https://<PHX_HOST>`), so a wrong
value breaks magic-link emails, discovery documents, and passkeys.

Planning to give apps their own login hostnames rather than one shared
`PHX_HOST`? Read [app-hostnames.md](app-hostnames.md) first — the pattern you
pick fixes what `PHX_HOST`, `WEBAUTHN_RP_ID`, and `APP_HOSTNAME_TEMPLATE` have
to be, and it is far cheaper to decide before any of them is live.

### Determining your hop count

`TRUSTED_PROXY_HOPS` is the number of proxies that *append* to
`X-Forwarded-For` between the internet and this instance — not the number of
network hops, and not always `1`:

- **One reverse proxy, directly exposed** (nginx, Caddy, or Traefik on the
  same box or LAN, with nothing else in front): `1`. It receives the
  connection straight from the client and appends the client's address.
- **A CDN or edge proxy in front of that same reverse proxy** — Cloudflare's
  orange-cloud proxy pointed at your own nginx or Caddy, rather than a tunnel
  — is **two** appending hops, not one: the edge appends the client's
  address, then your reverse proxy appends the edge's address on top. Set
  `1` here and every request keys on the edge's own address instead of the
  caller's — and because a given edge PoP serves many clients through a
  handful of addresses, one client behind that PoP tripping a limit takes
  the limit down for everyone else behind it too, which is close to the
  denial of service this feature exists to prevent.
- **A tunnel client** (`cloudflared` and similar) that relays bytes to this
  instance rather than terminating and re-proxying HTTP does not append
  anything itself — it forwards whatever `X-Forwarded-For` the edge already
  set. If the edge is the only thing that appends, that's `1`, the same as
  the plain-reverse-proxy case above, even though there are two processes in
  the path.

The distinction that matters is which hops *rewrite the HTTP request*
(append) versus which just *relay the connection* (don't) — not how many
things a packet passes through. Don't guess: set `TRUSTED_PROXY_HOPS_DEBUG=1`,
send one real request through your real chain from outside your network, and
read the logged `X-Forwarded-For` entries and resolved client IP. The
resolved IP should be the address you actually made the request from. If it's
a proxy's address instead, the count is too low; if it's an entry your own
client sent (or the log shows the fallback to `remote_ip`), it's too high.
Turn the flag back off once you've confirmed it.

## Mail (SMTP)

You sends transactional email (magic links, confirmation) via Swoosh. In
production, point it at your SMTP relay:

| Variable | Description |
|----------|-------------|
| `SMTP_HOST` | SMTP server hostname |
| `SMTP_PORT` | SMTP port (typically `587` for STARTTLS, `465` for TLS) |
| `SMTP_USERNAME` | SMTP auth username |
| `SMTP_PASSWORD` | SMTP auth password |
| `MAIL_FROM` | Sender address, default `no-reply@<PHX_HOST>` |

`SMTP_USERNAME` and `SMTP_PASSWORD` are optional as a pair: omit both for an
unauthenticated relay. TLS (STARTTLS) is always enforced.

Without `SMTP_HOST` the boot does not abort: mail is kept in an in-memory
mailbox that admins can read at `/console/mailbox`, and the console overview
says the instance is not production ready. That exists so an evaluation can
exercise magic links and email 2FA, not so an install can run without mail —
the mailbox is lost on restart and no user ever receives anything. Password and
passkey logins still work either way.

## JWT signing keys

Access tokens and id_tokens are Ed25519-signed JWTs. When `JWT_SIGNING_KEY` is
unset You generates a key on first boot and persists it to
`$(dirname DATABASE_PATH)/jwt_signing_key` (mode 0600), so tokens survive
restarts. Set it explicitly when you manage secrets outside the data volume, or
when several replicas must sign with the same key without sharing a volume:

| Variable | Required | Description |
|----------|----------|-------------|
| `JWT_SIGNING_KEY` | No | base64url-encoded 32-byte Ed25519 seed. Generate: `mix run -e ':crypto.strong_rand_bytes(32) \|> Base.url_encode64(padding: false) \|> IO.puts()'` |
| `JWT_KEY_ID` | No | Key id stamped into token headers and JWKS. Default `you-ed25519-v1` |
| `JWT_PREVIOUS_KEYS` | No | Comma-separated `kid:seed` pairs kept for verification only, during rotation |

Rotation: generate a new seed, move the old `kid:seed` pair into
`JWT_PREVIOUS_KEYS`, point `JWT_KEY_ID`/`JWT_SIGNING_KEY` at the new key, and
drop the old pair once every token it signed has expired
(`jwt_expiry_hours` setting). Consumers pick up new keys automatically from
`/.well-known/jwks.json`.

## HTTPS

Run You **behind a reverse proxy** (nginx, Caddy, Traefik, a load balancer)
that terminates TLS. The app itself listens on plain HTTP (`PORT`, default
`4000`) and binds to all interfaces in production.

The endpoint is compiled with `force_ssl` using
`rewrite_on: [:x_forwarded_proto]`, so:

- The proxy **must** set `X-Forwarded-Proto: https` on forwarded requests.
- HTTP requests are redirected to HTTPS and HSTS is set automatically.
- `localhost` / `127.0.0.1` are excluded from the redirect (health checks).

`config/runtime.exs` sets the endpoint URL from `PHX_SCHEME`/`PHX_HOST`
(`https://<PHX_HOST>:443` unless you say otherwise), so all generated links use
that scheme regardless of the internal port, and the session cookie is marked
`secure` whenever the scheme is https.

Set `TRUSTED_PROXY_HOPS` to match this chain (see "Determining your hop
count" above — it is not always `1`, and is 2 if a CDN or edge proxy sits in
front of this same reverse proxy): login/registration/password-reset/2FA/passkey
rate limiting depends on it being named correctly. Leaving it unset behind a
proxy does not fail loudly — it just means every request through that proxy
counts against one shared bucket, so a credential-testing bot behind it moves
as freely as if there were no limit at all. Getting the count too high is
its own failure, just as silent: every request then falls back to
`remote_ip`, the same one shared bucket by a different route.

## Database

You uses a single SQLite file at `DATABASE_PATH`. The file, its WAL, and its
backups are the entire persistent state of the system.

- Put `DATABASE_PATH` on persistent storage (a volume, not container-local
  disk).
- See [backup.md](backup.md) for the backup script, retention, and restore
  procedure.

## First admin

You ships with no users. Bootstrap the first admin before inviting anyone else.

From a checkout (development):

```bash
mix you.bootstrap_admin
```

The task prompts for email and password interactively and is idempotent.

From a release (production, no Mix):

```bash
bin/you eval 'You.Release.bootstrap_admin("admin@example.com", "your-password")'
```

`You.Release.bootstrap_admin/2` runs migrations first, then creates the admin.
With Docker:

```bash
docker exec <container> bin/you eval \
  'You.Release.bootstrap_admin("admin@example.com", "your-password")'
```

## Deploy each published image

The Docker workflow moves the `release` branch to the commit of each image
that it publishes (pre-release tags excepted). A platform that deploys on a
push to a branch can follow `release`. It then deploys each new image after
it is published, with the `docker-compose.yml` of the same commit.

For a Coolify app:

1. Make a Docker Compose app from this repository, branch `release`,
   compose file `/docker-compose.yml`.
2. Set the values of your deployment as Coolify environment variables, not
   in the file.
3. Turn on auto-deploy, and add the repository webhook that Coolify gives.

Read `CHANGELOG.md` before each release reaches `release`: an auto-deploy
does not stop for a "Requires your attention" item.

## Runbook

### Start

```bash
# Release
bin/you start        # daemon
bin/server           # foreground with PHX_SERVER=true

# Docker
docker run -d --name you \
  -e DATABASE_PATH=/data/you/prod.db \
  -e SECRET_KEY_BASE="$(openssl rand -base64 48)" \
  -e PHX_HOST=you.example.com \
  -v you-data:/data/you \
  -v you-logs:/var/log/you \
  -p 4000:4000 \
  ghcr.io/mandax/you:latest
```

### Migrate

```bash
bin/migrate
# or explicitly
bin/you eval 'You.Release.migrate()'
```

Run migrations after every upgrade, before (or as part of) starting the new
version. `bootstrap_admin/2` also runs migrations.

### Upgrade from version 0.6.2 or older

1. Those versions write the audit files in the container, at `/app/priv/log`.
   A new container does not have them. To keep them, copy them out before the
   upgrade:

   ```bash
   docker compose cp you:/app/priv/log ./you-audit-before-upgrade
   ```

2. If you mount a host folder on `/var/log/you`, give it to the user of the
   image: `sudo chown -R 10001:10001 <folder>`. A named volume needs no change.
3. If you start the container with another `--user`, that user must be able to
   write to `/data/you` and `/var/log/you`.
4. `DATABASE_PATH` must be an absolute path in a volume, for example
   `/data/you/prod.db`. The app cannot write to `/app`, so a relative path stops
   the boot.
5. If your own scripts run `bash` or `openssl` in the container, use `sh`, or
   run `openssl` on the host. The image does not have them.
6. Give `/var/log/you` a volume. With Docker Compose, get the new
   `docker-compose.yml`, which adds `you-logs`. With `docker run`, add
   `-v you-logs:/var/log/you`.

The `docker-compose.yml` gives the container a read-only root file system, a
`/tmp` in memory and no Linux capability:

- It needs an image newer than 0.6.2. Version 0.6.2 and older do not start with
  it.
- `docker cp` and `docker compose cp` do not see files in `/tmp`, and cannot copy
  a file to it. Use `/data/you`, as the backup of the
  [quickstart](../quickstart.md#7-back-it-up) does.
- A restart empties `/tmp`, so a crash dump of the Erlang VM
  (`/tmp/erl_crash.dump`) goes away with it. To keep the dumps, set
  `ERL_CRASH_DUMP` to a file in `/data/you`. A dump can contain secrets.
- Root in the container (`docker compose exec -u 0`) cannot read the files of
  You. Use the default user.

To go back to version 0.6.2:

1. Set `YOU_VERSION=0.6.2`, and deploy with the `docker-compose.yml` of that
   version. With `docker run`, use the tag `0.6.2`, with no `--read-only`.
2. Version 0.6.2 writes the audit files in the container again, at
   `/app/priv/log`. Copy them out before the next deploy, as in step 1 of the
   upgrade.
3. When you upgrade again, set `YOU_VERSION` back to `latest`, or to the new
   version. Until then, You gets no update.

### Return to version 0.6.0

Version 0.6.0 runs on a database with the migration `20261216161829`, so do not
undo it. A refresh token or a code that version 0.6.0 makes on that database
stops after the next upgrade, and its user signs in again.

### Logs

The release logs to stdout; collect it with your container runtime or process
manager. Audit events are additionally written as JSONL under `/var/log/you`;
mount that directory to persist them, and include it in backups (see
[backup.md](backup.md)). The user that runs You must be able to write there
(UID `10001` in the Docker image). If it cannot, You logs an error at boot and
writes the files to the `audit` folder next to the database.

`bin/backup.sh` copies only `AUDIT_LOG_DIR` (default `/var/log/you`). While You
uses the `audit` folder, the backup does not have the new audit events. Correct
the owner of `/var/log/you` and restart, then copy the files of the `audit`
folder yourself.

### Inspect a running node

```bash
bin/you pid          # is it up?
bin/you remote       # remote IEx console
bin/you eval 'You.Release.migrate()'
```

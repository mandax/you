# Integrating an App with You

You is an OpenID Connect identity provider. Any app that can do an HTTP
redirect and verify a JWT can integrate: no Elixir or Erlang required. Apps
running on the BEAM (Elixir/Erlang) have a second, lower-latency option:
`You.SDK` over Erlang distribution.

The OIDC path is the standard, recommended integration. Use the SDK only for
trusted first-party services inside your own cluster.

---

## 1. OIDC (standard, any language)

### 1.1 Discovery

You publishes a standard discovery document:

```
GET /.well-known/openid-configuration
```

It advertises the authorization endpoint (`/users/log-in`), the token endpoint
(`/oauth/token`), the JWKS URI (`/.well-known/jwks.json`), supported scopes
(`email`, `profile`, `roles`), PKCE (`S256`), and the signing algorithm
(`EdDSA`, Ed25519).

### 1.2 Authorization (authorization_code + PKCE)

Register your app in the You console, then redirect the user's browser:

```
GET /users/log-in
  ?callback_url=https://app.example.com/oauth/callback
  &scope=email profile
  &state=<random-opaque-string>
  &code_challenge=base64url(sha256(code_verifier))
  &code_challenge_method=S256
```

- `callback_url` must exactly match a callback URL registered for your app.
- `state` is echoed back; verify it on the callback (CSRF protection).
- Always send a PKCE challenge; only `S256` is supported.

The user authenticates on You (password, magic link, passkey, or social
login), approves the consent screen, and You redirects back:

```
GET https://app.example.com/oauth/callback?code=ya29.xxx&state=<same-state>
```

The code is single-use and expires after 5 minutes.

### 1.3 Token exchange

```
POST /oauth/token
Content-Type: application/json

{
  "code": "ya29.xxx",
  "code_verifier": "<the-raw-pkce-verifier>",
  "client_id": "<your-app-slug>"
}
```

Success (`200`):

```json
{
  "access_token": "eyJ...",
  "token_type": "Bearer",
  "expires_in": 86400,
  "refresh_token": "rt_..."
}
```

Failure (`400`): `{"error": "invalid_grant", "error_description": "..."}`.

#### Client authentication is required

Every code exchange must prove the caller is the client the code was issued
to. There are two accepted proofs, and a request carrying neither is rejected
with `401 {"error": "invalid_client"}`:

- **Public clients** (SPA, mobile) send the PKCE `code_verifier` and their
  `client_id`, as above (RFC 6749 section 4.1.3). The code must have been
  minted from an authorize request carrying a `code_challenge`. A request
  with a verifier and no `client_id` gets `400 {"error": "invalid_request"}`.
- **Confidential clients** (server-side apps) send `client_id` +
  `client_secret`, either as HTTP Basic (RFC 6749 §2.3.1) or in the body:

  ```http
  POST /oauth/token
  Authorization: Basic base64(client_id:client_secret)
  Content-Type: application/json

  {"code": "ya29.xxx"}
  ```

A code minted **without** a PKCE challenge can only be redeemed with the client
secret. A code minted for one app cannot be redeemed by another: a mismatched
`client_id` fails with `invalid_grant`.

The **refresh_token grant** is also supported: POST the `refresh_token` to
`/oauth/token` to get a new access token with no action from the user. A
refresh token belongs to the app that got it, and only that app can use it:

- A client that exchanged its code with its client secret sends the secret
  again (HTTP Basic or the body).
- A client that exchanged its code with PKCE and no secret (a native app,
  section 1.6, or a public web app such as an SPA) sends its `client_id`.
  The app must still have the application type that it had at the
  exchange: after an admin changes a native app to `web`, its old refresh
  tokens no longer refresh with a `client_id` alone. A native app becomes
  `web` only with a new client secret: the console button "Change to web
  app", or `PATCH /api/v1/apps/:id` with `application_type=web`, makes the
  secret and returns it one time.
- A request with no client, with another client, or with the `client_id` of a
  web app and no secret gets `invalid_grant`. The refresh token stays valid
  for its own app.

A refresh token from before this release names no app. `/oauth/token` gives
it to no client, also not to one that proves its secret: the user never
chose that app, so the user signs in again. Only the in-process refresh of
`You.IAM.Server` (section 2) still rotates such a token, and the chain stays
without an app.

### 1.4 Verifying the JWT locally, with no call to You

The access token is a JWT signed with **EdDSA (Ed25519)**. You's public key is
published at `/.well-known/jwks.json`. Verification is entirely local: fetch
the JWKS once, cache it, and verify signatures in your app. **You is not
involved per request.**

Claims in the token: `sub` (user id), `app` (`"you"`), `jti`, `iat`, `exp`,
plus the scope claims from the table below.

Complete Elixir example using JOSE:

```elixir
defmodule MyApp.YouTokens do
  @moduledoc "Verifies You-issued JWTs locally against You's JWKS."

  @jwks_url "https://you.example.com/.well-known/jwks.json"
  @cache_ttl :timer.hours(1)

  def verify(token) do
    with {:ok, keys} <- jwks(),
         {:ok, claims} <- verify_with(keys, token),
         {:ok, claims} <- check_expiry(claims) do
      {:ok, claims}
    end
  end

  # The JWKS can hold several keys during rotation, so pick by the token's
  # `kid` header (fall back to trying all keys) and pin the algorithm.
  defp verify_with(keys, token) do
    kid = kid_of(token)

    keys
    |> Enum.filter(fn {k, _jwk} -> is_nil(kid) or k == kid end)
    |> Enum.find_value({:error, :invalid_signature}, fn {_k, jwk} ->
      case JOSE.JWT.verify_strict(jwk, ["EdDSA"], token) do
        {true, jwt, _jws} -> {:ok, JOSE.JWT.to_map(jwt)}
        _ -> nil
      end
    end)
  end

  defp kid_of(token) do
    [header | _] = String.split(token, ".")

    header
    |> Base.url_decode64!(padding: false)
    |> Jason.decode!()
    |> Map.get("kid")
  end

  # Fetch and cache the JWKS. Refresh it periodically (key rotation) or
  # on :invalid_signature if you want to tolerate rotation immediately.
  defp jwks do
    case :persistent_term.get({__MODULE__, :jwks}, nil) do
      {fetched_at, keys} when fetched_at > System.monotonic_time(:millisecond) - @cache_ttl ->
        {:ok, keys}

      _ ->
        with %{status: 200, body: %{"keys" => keys}} <- Req.get!(@jwks_url) do
          keys = Map.new(keys, fn k -> {k["kid"], JOSE.JWK.from_map(k)} end)
          :persistent_term.put({__MODULE__, :jwks}, {System.monotonic_time(:millisecond), keys})
          {:ok, keys}
        end
    end
  end

  defp check_expiry({_protected, %{"exp" => exp} = claims}) do
    if DateTime.to_unix(DateTime.utc_now()) > exp do
      {:error, :expired}
    else
      {:ok, claims}
    end
  end
end
```

Any JWT library with Ed25519/EdDSA support works the same way in other
languages: point it at the JWKS URL and validate `exp`.

> Note: tokens currently do not carry an `iss` claim; the issuer is documented
> in the discovery document. Verify signature and `exp`; if You adds `iss`
> later, check it against the discovery document's `issuer`.

### 1.5 Revocation and introspection

Local verification proves a token is authentic and unexpired, but it does not
know whether the token was revoked (You keeps a JTI blocklist) or whether its
user can still log in. When you need that check:

- `POST /oauth/introspect`: RFC 7662 token introspection. Client-authenticated
  (`client_id` + `client_secret`); returns whether the token is active and its
  claims. Use sparingly, since it costs a round trip to You per call.
- `POST /oauth/revoke`: RFC 7009 token revocation of a refresh token or a
  JWT. Call this when a user signs out of your app and you want the token
  dead immediately. A client revokes only its own tokens: You checks the
  refresh token's app, or the JWT's `client_id` (RFC 9068) or `aud` claim.
  The answer is 200 also for a token of another client, and for a
  `client_id` with no secret that names no app (RFC 7009 section 2.2). A
  `client_id` is public, the same as in OAuth: do not use it as a secret.
  Only a wrong secret, no `client_id` at all, or an empty `client_id` gets
  `401 invalid_client`. A client
  with no secret (a native app, section 1.6, or a web app after a PKCE
  exchange with no secret) sends `client_id` only. A native app then revokes
  its refresh tokens and JWTs. A web app with no secret revokes only the
  refresh tokens of its public exchanges: never a refresh token that needs
  the secret, and never a JWT. Its JWTs end at their expiry.
- `GET /oauth/userinfo`: returns the user's profile claims for a valid
  access token.

For most requests, local verification plus short token lifetimes
(`expires_in`) is enough; introspect only for high-value operations.

### 1.6 Native apps: CLIs and desktop apps

A CLI or a desktop app runs on the user's device and cannot keep a secret.
Register it with the application type **Native app**. You then treats it as a
public client (RFC 8252):

- It has no client secret. PKCE (`S256`) is required: You sends no code to a
  native app that started the flow without a `code_challenge`.
- Its callback is a loopback URL, for example
  `http://127.0.0.1/oauth/callback`. You stores it without the port.
- It can use the device authorization grant (RFC 8628) on a machine with no
  browser.

Pick a path that no other native app on the instance uses: the port does not
count, so two native apps cannot share one loopback path.

#### Login with a browser on the same machine (loopback)

1. Open a listener on a free port of `127.0.0.1` (or `[::1]`).
2. Open the browser on `/users/log-in`, with your loopback URL and that port
   as `callback_url`, a PKCE challenge and a `state`:

   ```
   GET /users/log-in
     ?callback_url=http://127.0.0.1:53682/oauth/callback
     &scope=email roles
     &state=<random>
     &code_challenge=<base64url(sha256(code_verifier))>
     &code_challenge_method=S256
   ```

3. You redirects the browser to
   `http://127.0.0.1:53682/oauth/callback?code=…&state=…`. Check the `state`.
4. Exchange the code with the verifier and your `client_id`, without a secret:

   ```sh
   curl -X POST https://you.example.com/oauth/token \
     -d grant_type=authorization_code -d code=<code> \
     -d code_verifier=<verifier> -d client_id=example-cli
   ```

You accepts the loopback callback on any port, on `127.0.0.1` or `[::1]`. The
scheme, the path and the query must match the registered URL. You does not
accept `localhost`, because a resolver can send it off the machine
(RFC 8252, section 8.3).

#### Login on a machine with no browser (device grant)

1. Ask for a device code:

   ```sh
   curl -X POST https://you.example.com/oauth/device_authorization \
     -d client_id=example-cli -d "scope=email roles"
   ```

   ```json
   {
     "device_code": "…",
     "user_code": "BCDF-GHJK",
     "verification_uri": "https://you.example.com/device",
     "verification_uri_complete": "https://you.example.com/device?user_code=BCDF-GHJK",
     "expires_in": 600,
     "interval": 10
   }
   ```

2. Show the `user_code` and the `verification_uri` to the user. The user
   opens the URL on any device, signs in, checks the app name, and approves.
3. Poll the token endpoint each `interval` seconds:

   ```sh
   curl -X POST https://you.example.com/oauth/token \
     -d grant_type=urn:ietf:params:oauth:grant-type:device_code \
     -d device_code=<device_code> -d client_id=example-cli
   ```

| Answer | What to do |
| -- | -- |
| `authorization_pending` (400) | Poll again after `interval` seconds. |
| `slow_down` (400) | Add 5 seconds to the interval, then poll again. |
| `access_denied` (400) | Stop. The user denied the request. |
| `expired_token` (400) | Stop. Start a new request. |
| Token set (200) | Done. The device code no longer works. |

The interval starts at 10 seconds, not the 5 seconds of the RFC default: the
token endpoint has a per-IP rate limit of 10 requests a minute for all grants.

Refresh the tokens with the `refresh_token` grant and your `client_id`, also
without a secret.

#### Logout

Revoke the refresh token (and, if you want, the access token) with your
`client_id` and no secret:

```sh
curl -X POST https://you.example.com/oauth/revoke \
  -d client_id=example-cli -d token=<refresh_token>
```

You revokes a token only when it was issued to your `client_id`. The answer
is always 200 (RFC 7009), so delete the local copy of the tokens too.

---

## 2. Erlang distribution (expert option, trusted BEAM nodes only)

> **Read this before choosing this path.** Erlang distribution is **full
> trust by design**: every connected node can execute arbitrary code on every
> other connected node. There is no authorization layer, no sandbox, no
> per-app credential. The shared cookie is the only gate, and holding it
> means owning You's host and database. This is inherent to OTP, not a
> limitation You can patch. If you are not comfortable reasoning about that
> threat model, use the OIDC path above; it is the default for a reason.

Elixir/Erlang apps running in the same cluster can call You directly over
Erlang distribution via `You.SDK` (no HTTP, no JSON):

```elixir
config :you_sdk, node: :"you@you.example.com"

You.SDK.exchange_code(code, code_verifier: verifier)
# => {:ok, %{user_id: 1, email: "alice@example.com", jwt: "eyJ..."}}
# A code with no app => {:error, :no_app}

You.SDK.verify_token(jwt)
# => {:ok, %{user_id: 1, email: "...", role: "user"}}

You.SDK.get_user(42)
# => {:ok, %{id: 42, email: "..."}}

You.SDK.revoke_token(jwt)
```

Calls return `{:error, :unreachable}` when You is down or the node can't be
reached, and `{:error, :server_error}` when the call fails inside You.

The rules are non-negotiable:

- **Only connect nodes you fully control.** Never connect a third party's
  node; you would be handing them root on your IAM.
- **Only connect to a You instance you operate.** The trust is mutual: the
  IAM's operator can execute code on your node and sees the credentials
  that flow through it. Integrating with someone else's You? Use OIDC.
- **Never expose EPMD (port 4369) or the distribution ports** to anything
  but your consumer nodes. Never to the public internet.
- **Traffic is not encrypted by default.** Credentials and tokens cross the
  wire in the clear. Only use this over a network you already trust
  (private LAN, WireGuard/Tailscale), or configure TLS distribution.
- **Keep the cookie secret**; treat it like a root credential shared by
  every consumer.

`{:refresh, refresh_token}` does no client check, unlike the refresh grant
of `/oauth/token` (section 1.3). The message names no client, and a
connected node can already run any code in You, so a client check adds no
protection there. The message keeps its contract so that existing
`You.SDK` callers continue to work.

Operational details (ports, cookie rotation, firewalling) are in
[ops/erlang-distribution.md](ops/erlang-distribution.md).

---

## 3. Grant scopes

Scopes are requested at authorize time and decide which claims end up in the
JWT (see `You.IAM.Claims`). Defaults to `email`.

| Scope | Claims added to the JWT |
|-------|-------------------------|
| `email` | `email`: the user's email address |
| `profile` | `email`, `name`: display name (currently the email address) |
| `roles` | `email`, `role`: the user's role in the app the token was issued for (per-app assignment, `"user"` when unassigned). First-party tokens without an app fall back to the account's admin flag |

Every token also carries `sub` (user id), `app` (`"you"`), `jti`, `iat`, and
`exp` regardless of scope. A token issued for an app also carries
`client_id`: the app slug (RFC 9068).

# AuthKit: Integrating with You

> See also [integration.md](integration.md) for the OIDC endpoints, JWKS
> verification, and the Erlang distribution path.

You is the identity provider. An app integrates in one of two ways: the **redirect
(OAuth) flow** (works for any app, including third-party) or the **headless
(invisible) flow** (trusted first-party apps only). Signed-in users can manage
their connected apps at the account hub.

---

## 1. Redirect / OAuth flow

Any registered app can use this flow. The browser mediates every step. You owns
the login page, the consent screen, and the redirect back to the app.

### 1.1 Start the flow

Redirect the user's browser to You's login page with these query parameters:

```
GET /users/log-in
  ?callback_url=https://app.example.com/oauth/callback
  &scope=email profile
  &state=random-opaque-string
  &code_challenge=base64url(sha256(code_verifier))
  &code_challenge_method=S256
```

| Param                 | Notes |
|-----------------------|-------|
| `callback_url`        | Must match the registered callback URL of one of your apps (exact match prevents open redirects). |
| `scope`               | Space-separated. Supported: `email`, `profile`, `roles`. Defaults to `email`. |
| `state`               | Opaque value echoed back to your callback; use for CSRF / routing. |
| `code_challenge`      | PKCE code challenge (S256). |
| `code_challenge_method` | Must be `S256`. |

> PKCE (S256) is supported and advertised at `/.well-known/openid-configuration`.
> The plain method is not supported; failing to send a challenge results in a
> non-PKCE code that still works but with weaker security.

> Some instances also serve login pages on a hostname of their own per app
> (`acme.example.com` instead of `?app=acme` on You's own address). If yours
> does, your users may land there instead of on the operator's canonical
> host — that doesn't change anything above; `callback_url` still identifies
> your app the same way. See [app-hostnames.md](ops/app-hostnames.md) if
> you're curious how that's decided.

### 1.2 User authenticates

The user lands on You's login page (branded with your app's name, which You
resolves from the callback URL, or from the request's own hostname when this
instance serves your app on its own — see the note above). They authenticate
with any supported method:

- **Password**,
- **Magic link** (sent to their email),
- **Passkey** (WebAuthn; a security key must be able to store the passkey),
- **Social login**: "Sign in with Google / GitHub / …" (see section 6).

If the account has a second factor enrolled — TOTP or an emailed code — it is
met before any authorization code is issued, whichever of these the user
picked. A second factor belongs to the account, not to the method that proved
the first one. Passkeys are the exception: a passkey is already a possession
factor with user verification, so it stands alone. A passkey log in without
user verification (a security key without a PIN) meets the second factor.

After authenticating, the user sees a consent screen listing the scopes your app
requested. They approve it, and You redirects back to your `callback_url`:

```
GET https://app.example.com/oauth/callback?code=ya29.xxx&state=random-opaque-string
```

Verify `state` matches the value you sent. Then exchange `code` for tokens.

### 1.3 Exchange the code

You offers two code-exchange paths. Pick the one that fits your stack.

#### Via Erlang distribution

Add `:you_sdk` as a dependency and connect to You's Erlang node. Then:

```elixir
You.SDK.exchange_code(code, code_verifier: verifier)
# => {:ok, %{user_id: 1, email: "alice@example.com", jwt: "eyJ..."}}
# => {:error, :invalid_grant}   # expired code or PKCE mismatch
# => {:error, :unreachable}     # node not reachable
```

Configure the node in your app's config:

```elixir
config :you_sdk, node: :"you@you.example.com"
```

#### Via HTTP

`POST /oauth/token` with a JSON body:

```http
POST /oauth/token
Content-Type: application/json

{
  "code": "ya29.xxx",
  "code_verifier": "the-raw-pkce-verifier",
  "client_id": "your-app-slug"
}
```

Success response (`200`):

```json
{
  "access_token": "eyJ...",
  "token_type": "Bearer",
  "expires_in": 86400,
  "refresh_token": "rt_..."
}
```

Error response (`400`):

```json
{
  "error": "invalid_grant",
  "error_description": "The authorization code is invalid or has expired."
}
```

The token endpoint requires the client to authenticate. Public clients (SPA,
mobile) do it with the PKCE `code_verifier` and their `client_id` shown above;
confidential clients do
it with `client_id` + `client_secret`, as HTTP Basic or in the body. A request
with neither is rejected with `401 {"error": "invalid_client"}`, and so is a code
redeemed by an app other than the one it was issued to. The Erlang-distribution
path needs no credentials: distribution is already full trust.

### 1.4 OIDC discovery

You exposes standard OpenID Connect discovery at:

```
GET /.well-known/openid-configuration
```

This advertises the authorization endpoint, token endpoint, JWKS URI, supported
scopes, PKCE support (`S256`), and the EdDSA signing algorithm. JWT verification
keys are at:

```
GET /.well-known/jwks.json
```

---

## 2. Headless / invisible flow (first-party only)

Trusted apps that **own their login UI** can authenticate users directly against
You's API: no redirect, no You-branded page. The user never knows You is involved.

**Security model:**

- Only apps flagged **first-party** in the console may use this flow.
- The app authenticates itself with its `client_id` + `client_secret`.
- MFA is enforced: if the user has TOTP enabled, the first call returns
  `mfa_required`; the app must re-call with a valid `totp_code`.
- Third-party apps **must** use the redirect flow.

### 2.1 Via Erlang distribution

```elixir
You.SDK.password_login(client_id, client_secret, %{
  email: "alice@example.com",
  password: "s3cret",
  scopes: ["email", "profile"],
  totp_code: "123456"         # optional unless MFA is required
})
# => {:ok, %{user_id: 1, email: "alice@example.com", jwt: "eyJ...", refresh_token: "rt_..."}}
# => {:error, :invalid_client}
# => {:error, :not_first_party}
# => {:error, :invalid_credentials}
# => {:error, :mfa_required}
# => {:error, :invalid_mfa}
```

### 2.2 Via HTTP

```
POST /api/auth/login
```

**Client authentication** (choose one):

- **HTTP Basic:** `Authorization: Basic base64(client_id:client_secret)`
- **Body params:** `client_id` + `client_secret` in the JSON body (fallback if no
  Basic header is present).

**Body parameters:**

```json
{
  "email": "alice@example.com",
  "password": "s3cret",
  "scope": "email profile",
  "totp_code": "123456"
}
```

| Field        | Notes |
|--------------|-------|
| `email`      | Required. |
| `password`   | Required. |
| `scope`      | Space-separated scopes. Defaults to `email`. |
| `totp_code`  | Required only if the user has TOTP MFA enabled. |

**Success response** (`200`):

```json
{
  "access_token": "eyJ...",
  "token_type": "Bearer",
  "refresh_token": "rt_...",
  "user": {
    "id": 1,
    "email": "alice@example.com"
  }
}
```

**Error responses:**

| Reason | HTTP status | Body |
|--------|-------------|------|
| `:invalid_client` | `401` | `{"error": "invalid_client"}` |
| `:not_first_party` | `403` | `{"error": "unauthorized_client", "error_description": "This client may not use the headless password grant."}` |
| `:invalid_credentials` | `401` | `{"error": "invalid_credentials"}` |
| `:user_deactivated` | `403` | `{"error": "account_deactivated", "error_description": "This account is deactivated."}` |
| `:mfa_required` | `401` | `{"error": "mfa_required", "error_description": "A TOTP code is required."}` |
| `:invalid_mfa` | `401` | `{"error": "invalid_mfa", "error_description": "The TOTP code is invalid."}` |

On `mfa_required`, re-submit the same request with the user's TOTP code in
`totp_code`. On `invalid_mfa`, let the user retry.

On `mfa_required` from an account using emailed 2FA rather than TOTP, the code
has already been sent; re-submit with it in `email_2fa_code`.

### Guest accounts

Off by default. Switch **Guest accounts** on at `/console/features` first;
it mints user rows on request, so it is an operator's decision.

```
POST /api/auth/guest
```

Same client auth as `/api/auth/login`, no user credentials. Returns `201` with
the same bundle shape, and a JWT carrying `"guest": true` — a real account
carries no `guest` claim at all, so `payload["guest"]` is the whole check. An
app can hold a cart, a draft, or a game in progress against that user id
before anyone has typed an email.

```
POST /api/auth/upgrade
Authorization: Bearer <the guest's access token>
```

Body: `email`, `password`, plus client auth. The guest's own token is the
credential — it is the only one a guest has. Returns a fresh bundle for **the
same user id**, which is the point: roles, consents, and every row the app
wrote against that id survive the signup, with nothing to merge.

| Reason | HTTP status | Body |
|--------|-------------|------|
| `:guests_disabled` | `403` | `{"error": "guests_disabled"}` |
| `:invalid_token` | `401` | `{"error": "invalid_token"}` |
| `:not_a_guest` | `409` | `{"error": "not_a_guest"}` |
| `:email_taken` | `409` | `{"error": "email_taken"}` |

A guest has no login: the token issued at creation is the only way back to
that identity, so an app that loses it has lost the guest. That is the trade
for not asking anyone to prove anything. Guests never upgraded are deleted
after 30 days.

---

## 3. Invitations (admin-driven onboarding)

Registration is self-service and SCIM is a push from an upstream directory.
Neither lets an operator onboard one named person, which is what invitations
are for.

An admin invites from an app's **Members** tab in the console: an email
address and a role from the app's `allowed_roles`. You emails a single-use
link, valid 7 days, and the pending invitation is listed there until it is
accepted or withdrawn.

**What acceptance does.** Opening the link proves control of the mailbox —
the same proof the magic-link login rests on — so accepting confirms the
account, creating a passwordless one if that email has none, and signs the
user in. What the invitation adds on top is the role.

**Your app does not need to do anything special**, with one caveat worth
knowing: an invitation is a *first factor*, not a login. An invitee whose
account already has TOTP or email 2FA enrolled meets it before any
authorization code is issued, exactly as they would arriving by password or
magic link. If the invitation
began from your app's login flow, the code comes back to your callback as
usual; otherwise the invitee lands in You's own account area.

Accepting is a `POST`. The `GET /invitations/:token` only renders what is
being accepted, so a mail client prefetching the link cannot spend a
single-use invitation before the person has seen it.

**Audit.** Issuing, withdrawing and accepting each emit
`[:you, :audit, :admin, :action]` (`invite_user`, `revoke_invitation`,
`accept_invitation`) carrying the inviter, the app, the target email and the
role — so a webhook subscriber or the audit log can reconstruct who granted
what to whom. The `set_role` event that acceptance also fires does not say an
invitation was behind it, which is why the three are recorded separately.

Invitations are not affected by `feature_guest_login` and have no feature
switch of their own; the console gates them behind admin access.

---

## 4. Making an app first-party

An app must be flagged first-party before it can use the headless flow. In the
admin console at `/console/apps`:

1. Find your app in the table and click **Edit**.
2. Tick the **First-party app** checkbox.
3. (Optional) Set a **Launch URL**. This is the destination when a user clicks
   the app's card on the account hub dashboard.
4. Click **Save**.

The flag and the client secret together gate the headless flow. A third-party
app (first-party unchecked) calling `POST /api/auth/login` gets a `403`.

---

## 5. The account hub

Signed-in users land at `/users/dashboard`. This page shows a grid of app cards,
one for every app the user has previously granted consent to (via the redirect
flow). Each card:

- **Opens the app** at its launch URL (or the origin of its callback URL).
  Because the user is already signed into You, the app can immediately start an
  OAuth flow and the user skips the login step (single sign-on).
- **Has a revoke button** (on hover, keyboard focus or a touch screen).
  Revoking deletes the consent, the refresh tokens, the unused codes and the
  approved device requests of the user for that app. The app then needs a new
  sign-in of the user to get a token. A first-party web app shows no consent
  screen, so a user who is still signed in to You connects it again when they
  open it. A JWT that the app already has stays valid until it expires.

> The account hub is **optional**. In the headless flow, the user never needs to
> visit You at all; the app owns the entire experience.

---

## 6. Social login

"Sign in with Google" (or any configured upstream OIDC provider) works in both
flows:

- **Redirect flow:** If the user clicks a social provider on You's login page,
  they are redirected to the upstream IdP, authenticate there, and come back to
  You. You completes the login by handing an authorization code back to the
  requesting app, exactly like password or magic-link login. The app never
  deals with the upstream provider directly.

- **Plain login:** If there is no OAuth consumer in play (the user went directly
  to `/users/log-in`), the social login signs them into You itself.

**Takeover protection:** When a social identity is presented, You only
auto-links it to an existing account if the upstream IdP reports the user's
email as **verified** (`email_verified` claim is `true` or `"true"`). If the
email isn't verified, You refuses the link and tells the user to sign in with
their existing method first, then link the provider from account settings. This
prevents an attacker from hijacking an account by creating a social identity
with a matching-but-unverified email address.

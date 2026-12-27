# You: Identity and Access Management

Cross-app identity, authentication, authorization, and user settings platform. Every service delegates user management to You.

## Language

**User**:
A person with an account. Has an email, password hash, and optional second factors. A user's access is `(app_slug, user_id) → role_name` and nothing else — there is no grouping above the App (see **Tenant**). May be a [[Guest]]: an account with no credentials yet.
_Avoid_: Account, member

**Admin**:
A User with `is_admin = true`. Gates access to You's admin panel (`/admin`) and instance configuration. Bootstrap via `mix you.bootstrap_admin`. Only an existing admin can promote others.
_Avoid_: Superuser, root, and **operator** when an Admin is what is meant — an [[Operator]] is a different person with a different kind of authority.

**Operator**:
Whoever deploys and runs an instance. Sets `PHX_HOST` and `WEBAUTHN_RP_ID`, holds the `.env`, runs `mix you.audit_slugs`, chooses the app hostname pattern, and takes the maintenance window. Distinct from an Admin in the source of their authority: an Admin's comes from a row in You's own database and can be granted and revoked inside the product, whereas an Operator's comes from shell access to the host and cannot. An Operator need not have a You account at all, and an Admin with no server access is not an Operator.

The distinction is why some values are environment-only and deliberately not console-editable (`Settings.forbidden_keys/0`): the values a login depends on must not sit behind that login. Those are the Operator's to set, and the console can at most show them read-only.

Documentation aimed at deploying or upgrading is written for the Operator; documentation about managing users and apps is written for the Admin.
_Avoid_: Using this for a User with `is_admin = true` — that is an Admin

**You Session**:
The browser cookie that proves the user authenticated with You, scoped to the host that served the login — no `:domain` is set, so it does not span other hosts. Database-backed via `users_tokens` (context: "session"). Used to skip the login form on a subsequent app authorization flow served from that *same* host; an app on its own hostname does not share sign-in state and shows the login form again even to a user already signed in elsewhere. Deliberate: a shared cookie domain would be writable, not just readable, by every co-tenant host, and would widen the session-derived CSRF token to match — see `YouWeb.Endpoint`. Separate from any app JWT: signing out of You does not invalidate app JWTs.
_Avoid_: Auth token, login cookie, global session

**App JWT**:
A per-app credential issued to a specific service. Carries `sub` (user ID), `email`, `app` (which app it's for), `role`, `jti`, `iat`, `exp`. Obtained by exchanging an auth code. Revocable individually via the JTI blocklist.

How long it lives is the app's decision (`jwt_expiry_hours` on the app row), falling back to the instance setting when the app has not pinned one.

**Custom claim**: a static value an app declares in `custom_claims` and You merges into every JWT it issues for that app — a tenant id, a plan, feature flags — so the app reads them from the token instead of a second round-trip. Additive only: the claims above are refused as names and applied on top regardless, so an app can never rewrite the identity, the role a consumer authorizes on, or its own expiry. Scalars and flat lists only; anything with a shape belongs behind userinfo.
_Avoid_: Session token, bearer token, access token

**Role**:
A named set of permissions scoped to a specific app. Example: `(myapp, user-42) → admin`. Roles are always `(app_slug, user_id) → role_name`, never global. Each app has a `default_role` (`"user"` by default) that unassigned users resolve to — a fallback for users who have no explicit tuple.
_Avoid_: Permission, scope, privilege

**App**:
A service that integrates with You for authentication. Each app has an API key for server-to-server communication and a configured set of allowed roles.
_Avoid_: Service, client, integration

**Native app**:
An **App** whose `application_type` is `native`: a CLI or a desktop app on the user's device (RFC 8252). It is a public client: no client secret, PKCE required. Its callback is a loopback URL (`http://127.0.0.1/<path>`) that matches on any port and on `127.0.0.1` or `[::1]`; every other app keeps the exact callback match. Only a native app can use the **Device Authorization** grant. The other type is `web`, the default: a confidential client with a client secret.
_Avoid_: public app, mobile app, CLI client

**App hostname**:
The hostname a given app's browser-facing auth pages are served on: `hostname_label` (a nullable column on the app, DNS-label constrained, unique, empty by default) spliced into the console-configured hostname template. Deliberately **not** derived from `slug` — the slug is the OAuth `client_id`, and tying a cosmetic hostname to a protocol identifier would mean the public hostname can't change without breaking every consumer's configuration. Replaces `?app=<slug>` as the primary way You knows which app a flow belongs to, with `?app=` kept as a fallback for an app with no label (#121).

Gated by two console-owned settings that must both be set — `feature_app_hostnames` and the template — or behaviour is byte-identical to today. Resolution (`You.Hosting`, the one place that decides whether a request host is canonical, a recognised app, or neither) and the routing rules below share that one gate, so resolution cannot go live without the rules that keep an app host from also answering as an alternate issuer.

A request `Host` that resolves to no app is never branded — it serves You's own unbranded pages — because resolution runs only against labels You holds, never the header alone: anything pointing DNS at the instance otherwise gets to choose which app's branding and sign-in methods it's shown.

**The pattern is a dedicated domain for You** (#125). Canonical host at `id.<domain>`; app hosts at `<slug>.<domain>`. Chosen over hanging app hosts off an existing shared domain because You is its own thing rather than one service among several, and over nesting them two labels deep under the canonical host because that needs a paid certificate add-on where a dedicated registration does not.

Two consequences follow from that choice and are load-bearing:

- **Passkeys work on app hosts.** `WEBAUTHN_RP_ID` is the domain, of which every app host is a registrable suffix, so a credential registered on one host is usable on the others. This is the reason `You.WebAuthn` gates on a suffix check rather than on host equality (#120).
- **Sessions do not follow.** The session cookie is host-local by construction, so signing in on one app host does not sign you in on another. Accepted deliberately: a widened cookie would let any host in the zone set it (cookie tossing) and would widen the CSRF token with it. Anything that must cross hosts carries its state explicitly instead — see #123 and the federated login flow (#132).

Machine endpoints stay on the canonical host regardless: `iss`, JWKS, discovery, and the token endpoint are contracts consumers pin. Discovery and JWKS 302 to canonical; the token/introspect/revoke endpoints refuse a non-canonical request with a 4xx instead, since a redirect on a POST is not safe for most OAuth clients to follow. `/console` and `/users/settings/*` also redirect to canonical — You's own surfaces, not an app's (#123).

**Identity Provider**:
An upstream OIDC or non-OIDC service (Google, Microsoft, GitHub, Discord, etc.) that users can authenticate through. Each provider has its own row in the `identity_providers` table with an encrypted `client_secret`, editable at runtime rather than through config. Providers were migrated from `config :you, :oidc_providers` (which is still seeded on boot for backward compatibility). Non-OIDC providers (GitHub, Discord) route through dedicated adapters instead of the generic userinfo fetch.
_Avoid_: IdP, connection, social provider, SSO provider

"Social login" is the *method* a user picks on the login page (one of password, magic link, passkey, social); an Identity Provider is the upstream service behind it. "OIDC provider" narrows to the subset that speaks OIDC, so it is wrong for GitHub and Discord — use it only where the OIDC-ness is the point (`oidc_providers`, `feature_social_login`, `FederatedAuthController` predate this entry and keep their names).

**Tenant** (deliberately absent):
There is no grouping of users above the App. An `organizations` table and console screen existed briefly and were removed: they carried no JWT claim, took no part in role resolution, and gated nothing, so membership meant only that two users appeared in the same list.

The App is the isolation boundary. A user's access is `(app_slug, user_id) → role_name` and nothing else; a consumer app that needs to scope its own data by customer holds that in its own schema. Reintroduce a tenant only for the case that actually requires one: two customer companies signing in through You to the same app deployment, needing their data kept apart. That means an `org` claim in the App JWT and a rule for which tenant a session is acting for — decide both before adding a table, since the claim is a contract that consumer apps will depend on.

Billing follows the same reasoning: per-team quotas and plans need a tenant to hang off, so they are out of scope until one exists.
_Avoid_: Organization, workspace, group, team

**API Key** (machine-to-machine):
A Bearer token used by apps to call You's internal endpoints (token validation, user lookup). Not to be confused with an app's own API keys (e.g., `sk_` keys for content extraction).
_Avoid_: Token, secret, credential

**Two-Factor Authentication (2FA)**:
An optional second factor on login using TOTP (time-based one-time passwords) or a code emailed after the first factor. Recovery codes (8 single-use bcrypt-hashed codes) are generated at TOTP setup as a fallback.

A second factor belongs to the *account*, not to the method that proved the first one. Every first factor meets it: password, magic link, and any identity provider all pass through `YouWeb.SecondFactor` before an authorization code is issued, and the headless grant refuses with `mfa_required` until the client resubmits with `totp_code` or `email_2fa_code`. Until #112 only the password path checked, which made a magic link a way around an enrolled authenticator.

Passkeys are the exception: a passkey is already a possession factor with user verification, so it stands alone rather than being a first factor awaiting a second. When the authenticator reports no user verification, the exception does not apply, and the account's second factor is met.
_Avoid_: MFA, two-step verification

**Guest**:
An account with `is_guest` set, a placeholder address at `anonymous.you` that receives no mail, and no password — created by a first-party app so it can hold state for someone before they sign up. Its JWT carries `guest: true`; a real account carries no `guest` claim at all, and `guest` is a reserved claim name so an app cannot forge one.

Upgrading sets a real email and password on **the same row**, so the user id a consumer app has already written into its own schema does not change. That is the whole feature: without it the app has two identities to merge.

A guest has no login — the token issued at creation is the only way back to that identity. Guests never upgraded are deleted after 30 days. Off by default (`feature_guest_login`): it mints user rows on request.
_Avoid_: Anonymous user, temp account, pre-auth session

**Invitation**:
An admin-issued offer for a named email to join an app, optionally with a role. The only way to onboard one person deliberately — registration is self-service, and SCIM is a push from an upstream directory. Emailed as a single-use link, stored as a SHA-256 hash, valid 7 days.

Accepting proves control of the mailbox, so it is treated exactly like a [[Magic Link]]: it confirms the account (creating a passwordless one if there is none) and signs the user in through `YouWeb.SecondFactor`, so an enrolled second factor is still met. What the invitation adds on top is the role. Accepting is a POST, not the GET that opens the link — a mail client prefetching a URL must not spend a single-use invitation.
_Avoid_: Invite code, signup link, referral

**Email Template**:
The copy of one of the six transactional emails You sends (magic link, confirmation, password reset, email change, invitation, 2FA code). Only *overrides* are stored: a template nobody has edited has no row and uses the copy compiled into `You.EmailTemplates`, so an instance that never opens the screen keeps picking up improvements to the default wording, and "reset to default" is a delete. Bodies interpolate `{{name}}` placeholders by string replacement, never evaluation; the ones a template cannot do without (`url` in a magic link, `code` in a 2FA email) are required by the changeset.
_Avoid_: Email layout, mailer template, notification

**Magic Link**:
A passwordless login flow. The user enters their email, You sends a short-lived signed link (15 min), and clicking it exchanges the link token for a JWT. Single-use, consumed on first click. A *first* factor, not a login: an account with a second factor enrolled still meets it after the link is clicked.
_Avoid_: Passwordless login, email auth, one-time link

**Authorization Code**:
A single-use, short-lived (5 min) opaque string exchanged for an App JWT. Generated by You after successful authentication + optional 2FA. Sent via redirect URL callback. SHA-256 hashed in `users_tokens` (context: "oauth_code"). The app calls `You.SDK.exchange_code(code)` over Erlang distribution to obtain the JWT.
_Avoid_: Auth token, one-time code, magic link

**Device Authorization** (`device_authorizations` table):
One request of the device authorization grant (RFC 8628). A **Native app** on a device with no browser asks for it and gets a `device_code` (only the app sees it) and a `user_code` (`XXXX-XXXX`, letters with no vowels). The user types the user code on `/device`, sees the app name, and approves or denies. The app polls the token endpoint with the device code until it gets the tokens (one time), `access_denied` or `expired_token`. You stores both codes only as SHA-256 hashes. A request lives 10 minutes, and the cleanup deletes it one hour after its expiry.
_Avoid_: device login, device flow, pairing code

**Login Flow** (`federated_login_flows` table):
A single-use, short-lived (10 min) record binding an in-flight federated login to the browser that started it. `/auth/:provider` mints an opaque `state` — sent upstream to the Identity Provider as the OIDC `state` param — and a random nonce set as a binding cookie on the initiating browser; the flow record holds both, hashed at rest, alongside the `callback_url`/`scopes`/`code_challenge`/`branding_app_slug`/`state` (the consumer app's own OAuth CSRF token, not the OIDC one) the flow started with. The callback looks the record up by `state` and refuses unless the presented nonce cookie matches its stored hash — that comparison, not the `state` value itself, is the CSRF defence RFC 9700 requires for the round trip to an Identity Provider and back. Modelled on the Authorization Code's pattern (hashed, single-use, short-lived) rather than a second one; unlike an Authorization Code it exists before a user, so it lives in its own table rather than `users_tokens`.
_Avoid_: OIDC state, session state

**SDK** (`You.SDK`):
The official library for integrating apps with You. Apps add it as a path or Hex dependency. Provides functions that call You's `You.IAM.Server` via Erlang distribution. Handles node resolution, timeout, and returns `{:error, :unreachable}` when You is down.
_Avoid_: HTTP client, REST wrapper, direct GenServer calls

**Erlang Distribution**:
The communication channel between You and apps. Connected BEAM nodes exchange process messages. You registers `You.IAM.Server`, a GenServer that handles `{:verify_token, jwt}`, `{:exchange_code, code}`, `{:get_user, user_id}`, `{:revoke_token, jwt}`. Apps use `You.SDK` which wraps these calls.
_Avoid_: RPC, REST, node coupling

**Grant Scope**:
A declared permission an app requests during authorization. Controls what claims go into the App JWT. Values: `email` (user_id + email), `profile` (adds name, avatar), `roles` (adds role assignments). The app passes `scope` in the redirect URL; can only self-limit, never escalate. 
_Avoid_: Permission, claim, data access level

**Consent**:
A record that a user authorized an app with specific grant scopes. Stored in the `consents` table. The account hub lists an app while its consent row exists, until the user revokes it. `expires_at` follows the App JWT lifetime and does not remove the app from the hub.
_Avoid_: Authorization grant, permission record, approval

**Anonymization**:
The LGPD-compliant deletion method: personal fields (email, password hash, TOTP secret) are nulled or replaced with redacted values. Passkeys, tokens and identity provider links are deleted. The user row stays for referential integrity with app caches. No login possible after anonymization: a later login with the same identity provider makes a new account.
_Avoid_: Hard delete, cascade delete, account removal

**Deactivation**:
The state of an account whose `active` an upstream directory set to `false` over SCIM (`users.deactivated_at`). The user gets no session and no token by any log in, and the sessions, codes and refresh tokens of before are deleted. The email, password, passkeys, identity provider links and roles stay, so `active: true` gives the same access back. It is not the same as an account with no confirmed email, which can log in. You refuses to deactivate the last admin who can log in.
_Avoid_: Suspension, lock, unconfirmed

**IAM Token Cache** (`iam_tokens` table in each app, optional):
Lightweight local cache stored in each app's database. Stores `you_user_id`, username, email, role, and last validated timestamp. Used for display and graceful degradation when You is unreachable.
_Avoid_: User table, user cache, auth table

## Context Map

You is the center of a hub-and-spoke architecture:

```
You ──── auth, users, roles, billing, settings
   │
   ├── myapp ─── validates You JWTs via Erlang distribution
   └── (future app) ─── same pattern

Apps redirect users to You's login UI. Users authenticate through You.
You issues per-app JWTs via auth code exchange over Erlang distribution.
```

Apps never touch You's database. All communication goes through You's API.

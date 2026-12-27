defmodule YouWeb.Router do
  use YouWeb, :router

  import YouWeb.UserAuth
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :browser_session
  end

  # The JSON requests that a page of You sends with `fetch`
  # (`assets/js/webauthn.js`). They get the session, the CSRF protection and
  # the secure headers of `:browser`. Only the accepted format is different.
  pipeline :browser_json do
    plug :accepts, ["json"]
    plug :browser_session
  end

  pipeline :browser_session do
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {YouWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
    plug YouWeb.Plugs.ResolveAppHost
  end

  # #123: routes that must answer on the canonical host only. Two shapes —
  # a browser GET redirects (there is somewhere else to send it), a machine
  # POST refuses outright (a redirect on a POST fails silently for most
  # OAuth clients). Both no-op when `You.Hosting.enabled?/0` is false; see
  # `YouWeb.Plugs.CanonicalHostRedirect`'s moduledoc.
  pipeline :canonical_host_redirect do
    plug YouWeb.Plugs.CanonicalHostRedirect
  end

  pipeline :require_canonical_host do
    plug YouWeb.Plugs.RequireCanonicalHost
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :scim do
    plug :accepts, ["json"]
    plug YouWeb.SCIM.BearerAuth
  end

  pipeline :require_local_mailbox do
    plug :ensure_local_mailbox
  end

  pipeline :rate_limit_login do
    plug YouWeb.Plugs.RateLimit, key: :login
  end

  # The two requests of a ceremony (start and finish) share one bucket. It is
  # apart from the bucket of the password log in.
  pipeline :rate_limit_passkey_login do
    plug YouWeb.Plugs.RateLimit, key: :passkey_login
  end

  pipeline :rate_limit_passkey_registration do
    plug YouWeb.Plugs.RateLimit, key: :passkey_registration
  end

  pipeline :rate_limit_registration do
    plug YouWeb.Plugs.RateLimit, key: :registration
  end

  pipeline :rate_limit_password_reset do
    plug YouWeb.Plugs.RateLimit, key: :password_reset
  end

  pipeline :rate_limit_totp do
    plug YouWeb.Plugs.RateLimit, key: :totp
  end

  pipeline :rate_limit_email_2fa do
    plug YouWeb.Plugs.RateLimit, key: :email_2fa
  end

  pipeline :rate_limit_headless_login do
    plug YouWeb.Plugs.RateLimit, key: :headless_login
  end

  pipeline :rate_limit_headless_register do
    plug YouWeb.Plugs.RateLimit, key: :headless_register
  end

  pipeline :rate_limit_oauth_token do
    plug YouWeb.Plugs.RateLimit, key: :oauth_token
  end

  # A device authorization request writes a row, and the verification page
  # checks a user code: both get a bucket of their own, apart from the token
  # endpoint that the device polls.
  pipeline :rate_limit_device_authorization do
    plug YouWeb.Plugs.RateLimit, key: :device_authorization
  end

  pipeline :rate_limit_device_verification do
    plug YouWeb.Plugs.RateLimit, key: :device_verification
  end

  pipeline :rate_limit_social_login do
    plug YouWeb.Plugs.RateLimit, key: :social_login
  end

  pipeline :console_legacy_redirect do
    plug YouWeb.Plugs.ConsoleLegacyRedirect
  end

  scope "/", YouWeb do
    pipe_through :browser

    live_session :public, on_mount: {YouWeb.UserAuth, :default} do
      live "/", LandingLive, :index
    end
  end

  # No pipeline: crawlers get no session cookie, and neither file needs one.
  scope "/", YouWeb do
    get "/robots.txt", SEOController, :robots
    get "/sitemap.xml", SEOController, :sitemap
  end

  # Admin-only and local-transport-only: it holds magic links and 2FA codes,
  # and Swoosh runs no storage process when mail goes out over SMTP.
  #
  # Declared ahead of the `/:view` catch-all below: both are a single path
  # segment under `/console`, and the literal `/mailbox` must win the match
  # or every hit here would be read as the console view named "mailbox".
  scope "/console" do
    pipe_through [
      :browser,
      :canonical_host_redirect,
      :require_authenticated_user,
      :require_admin,
      :require_local_mailbox
    ]

    forward "/mailbox", Plug.Swoosh.MailboxPreview
  end

  # Console sections and Settings/app tabs are path segments, not query
  # params (`/console/settings/mail`, `/console/apps/solo/members`) — a place
  # is a path. Order is load-bearing:
  #
  #   - `/apps/:slug` must precede `/:view/:tab`, or `/console/apps/solo`
  #     resolves as the `apps` *view* with a tab named `solo` instead of the
  #     per-app page.
  #   - `/apps/new` (app creation, #130) must precede `/apps/:slug`, or
  #     `new` is read as a slug rather than the registration page. #119's
  #     slug format would otherwise allow an app literally slugged `new`,
  #     which would then have no address of its own — resolved by reserving
  #     `new` in `You.Admin.App.changeset/2` (`@reserved_slugs`), not by
  #     routing tricks, so the rejection is a validation error rather than a
  #     page that silently becomes unreachable.
  #
  # Consequence to accept: the apps registry can never have tabs of its own,
  # since `/console/apps/<x>` is already claimed by the per-app page. That is
  # fine — it is a list, and lists do not need tabs.
  scope "/console", YouWeb do
    pipe_through [
      :browser,
      :canonical_host_redirect,
      :require_authenticated_user,
      :require_admin,
      :console_legacy_redirect
    ]

    live_session :admin, on_mount: {YouWeb.UserAuth, :require_admin} do
      live "/", ConsoleLive, :index
      live "/apps/new", AppLive.New, :new
      live "/apps/:slug", AppLive.Show, :show
      live "/apps/:slug/:tab", AppLive.Show, :show
      live "/:view", ConsoleLive, :index
      live "/:view/:tab", ConsoleLive, :index
    end

    post "/backup/export", ConsoleBackupController, :export
  end

  defp ensure_local_mailbox(conn, _opts) do
    if You.Mailer.transport() == :local do
      conn
    else
      conn
      |> Phoenix.Controller.put_flash(
        :error,
        "The mailbox only exists while mail is unconfigured; this instance delivers over SMTP."
      )
      |> Phoenix.Controller.redirect(to: "/console")
      |> halt()
    end
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:you, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: YouWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## OIDC: public JSON endpoints for standard OpenID Connect discovery and
  ## token exchange. These allow non-BEAM consumers to integrate without
  ## Erlang distribution.

  # #123: there is exactly one issuer. Discovery and JWKS 302 to canonical
  # rather than serve on an app host — even with `iss` correctly canonical,
  # a discovery document reachable there invites a consumer to configure the
  # app host as its issuer. The token/introspect/revoke endpoints refuse
  # outright instead (`:require_canonical_host`): a redirect on a POST is
  # not safe for most OAuth clients to follow.
  scope "/", YouWeb do
    pipe_through [:api, :canonical_host_redirect]

    get "/.well-known/openid-configuration", OIDCController, :discovery
    get "/.well-known/jwks.json", OIDCController, :jwks
  end

  scope "/", YouWeb do
    pipe_through [:api, :require_canonical_host]

    scope "/" do
      pipe_through :rate_limit_oauth_token
      post "/oauth/token", OIDCController, :create_token
    end

    scope "/" do
      pipe_through :rate_limit_device_authorization
      post "/oauth/device_authorization", OIDCController, :device_authorization
    end

    post "/oauth/introspect", OIDCController, :introspect
    post "/oauth/revoke", OIDCController, :revoke
  end

  scope "/", YouWeb do
    pipe_through :api

    get "/oauth/userinfo", OIDCController, :userinfo
  end

  ## Headless auth API: first-party apps authenticate users directly (no
  ## redirect / no You UI). Client-authenticated by client_id + client_secret.

  scope "/api/auth", YouWeb do
    pipe_through :api

    scope "/" do
      pipe_through :rate_limit_headless_login
      post "/login", HeadlessAuthController, :login
    end

    scope "/" do
      pipe_through :rate_limit_headless_register
      post "/register", HeadlessAuthController, :register
      # Both mint or claim an account, so they share the registration bucket.
      post "/guest", HeadlessAuthController, :guest
      post "/upgrade", HeadlessAuthController, :upgrade
    end
  end

  ## Management REST API: bearer-token automation for admins (see
  ## docs/api.md). Token-authenticated, rate-limited per IP.

  pipeline :api_management do
    plug :accepts, ["json"]
    plug YouWeb.Plugs.ManagementAuth
    plug YouWeb.Plugs.RateLimit, key: :api_mgmt
  end

  scope "/api/v1", YouWeb.API.V1 do
    pipe_through :api_management

    get "/users", UsersController, :index
    post "/users", UsersController, :create
    get "/users/:id", UsersController, :show
    post "/users/:id/logout", UsersController, :logout
    delete "/users/:id", UsersController, :delete

    get "/apps", AppsController, :index
    post "/apps", AppsController, :create
    patch "/apps/:id", AppsController, :update
    delete "/apps/:id", AppsController, :delete
    put "/apps/:id/roles/:user_id", AppsController, :set_role
    delete "/apps/:id/roles/:user_id", AppsController, :remove_role

    get "/audit", AuditController, :index

    # POST throughout, export included: a bundle password in a query string
    # would land in access logs and browser history.
    post "/config/bundle", ConfigController, :export
    post "/config/bundle/preview", ConfigController, :preview
    post "/config/bundle/import", ConfigController, :import
  end

  ## Authentication routes

  scope "/", YouWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated]

    get "/users/register", UserRegistrationController, :new
    get "/users/reset-password", UserResetPasswordController, :new

    scope "/" do
      pipe_through :rate_limit_registration
      post "/users/register", UserRegistrationController, :create
    end

    scope "/" do
      pipe_through :rate_limit_password_reset
      post "/users/reset-password", UserResetPasswordController, :create
    end
  end

  scope "/", YouWeb do
    pipe_through [:browser, :require_authenticated_user]

    get "/users/dashboard", UserDashboardController, :index
    delete "/users/dashboard/apps/:app_id", UserDashboardController, :revoke
  end

  # #123: You's own account-management surface, not an app's — same
  # canonical-only rule as `/console/*`, kept as its own scope (rather than
  # folded into the one above) so the redirect never reaches `/users/
  # dashboard`, which stays reachable wherever it's asked for.
  scope "/", YouWeb do
    pipe_through [:browser, :canonical_host_redirect, :require_authenticated_user]

    get "/users/settings", UserSettingsController, :edit
    put "/users/settings", UserSettingsController, :update
    get "/users/settings/confirm-email/:token", UserSettingsController, :confirm_email
    get "/users/settings/access_data", UserSettingsController, :access_data
    delete "/users/settings/sessions", UserSettingsController, :revoke_other_sessions
    delete "/users/settings/sessions/:id", UserSettingsController, :revoke_session
    delete "/users/settings/federated/:id", UserSettingsController, :unlink_identity

    get "/users/settings/passkeys", WebAuthnController, :index
    delete "/users/settings/passkeys/:id", WebAuthnController, :delete_passkey

    get "/users/settings/totp", UserSettingsController, :totp_setup
    post "/users/settings/totp", UserSettingsController, :totp_enable
    delete "/users/settings/totp", UserSettingsController, :totp_disable
    post "/users/settings/totp/recovery-codes", UserSettingsController, :regenerate_recovery_codes
    post "/users/settings/email-2fa", UserSettingsController, :email_2fa_enable
    delete "/users/settings/email-2fa", UserSettingsController, :email_2fa_disable
  end

  scope "/", YouWeb do
    pipe_through [
      :browser_json,
      :canonical_host_redirect,
      :require_authenticated_user,
      :rate_limit_passkey_registration
    ]

    post "/users/settings/passkeys/register/start", WebAuthnController, :start_registration
    post "/users/settings/passkeys/register/finish", WebAuthnController, :finish_registration
  end

  # RFC 8628 verification page: You's own surface, so canonical only, the
  # same as `/users/settings`. A signed-in user approves the request of a
  # device. Each POST checks a user code, so both share one rate limit.
  scope "/", YouWeb do
    pipe_through [:browser, :canonical_host_redirect, :require_authenticated_user]

    get "/device", DeviceController, :new

    scope "/" do
      pipe_through :rate_limit_device_verification
      post "/device", DeviceController, :confirm
      post "/device/decision", DeviceController, :decide
    end
  end

  scope "/", YouWeb do
    pipe_through [:browser]

    get "/auth/:provider/callback", FederatedAuthController, :callback

    scope "/" do
      pipe_through :rate_limit_social_login
      # A flow record (and a nonce cookie) is minted per request here, unlike
      # the callback right above — bounded by TTL and hourly cleanup either
      # way, but there's no reason to let an anonymous GET write rows faster
      # than a real login flow ever would.
      get "/auth/:provider", FederatedAuthController, :authorize
    end

    get "/users/log-in", UserSessionController, :new
    # Static /users/log-in/* sub-paths MUST precede the dynamic /:token
    # (magic-link) route. Phoenix matches in definition order, so otherwise
    # e.g. /users/log-in/totp is captured as token="totp".
    get "/users/log-in/totp", UserSessionController, :totp
    get "/users/log-in/totp/recovery", UserSessionController, :recovery_code
    get "/users/log-in/email-2fa", UserSessionController, :email_2fa
    post "/users/log-in/authorize", UserSessionController, :authorize_action
    get "/users/log-in/:token", UserSessionController, :confirm
    # Accepting is the POST: a mail client prefetching the link must not spend
    # a single-use invitation before the invitee has seen what it grants.
    get "/invitations/:token", InvitationController, :show
    post "/invitations/:token", InvitationController, :accept
    get "/users/reset-password/:token", UserResetPasswordController, :edit
    put "/users/reset-password/:token", UserResetPasswordController, :update
    delete "/users/log-out", UserSessionController, :delete

    scope "/" do
      pipe_through :rate_limit_totp
      post "/users/log-in/totp", UserSessionController, :verify_totp
      post "/users/log-in/totp/recovery", UserSessionController, :verify_recovery_code
    end

    scope "/" do
      pipe_through :rate_limit_email_2fa
      post "/users/log-in/email-2fa", UserSessionController, :verify_email_2fa
      post "/users/log-in/email-2fa/resend", UserSessionController, :resend_email_2fa
    end

    scope "/" do
      pipe_through :rate_limit_login
      post "/users/log-in", UserSessionController, :create
    end
  end

  scope "/", YouWeb do
    pipe_through [:browser_json, :rate_limit_passkey_login]

    post "/users/log-in/passkey/start", WebAuthnController, :start_authentication
    post "/users/log-in/passkey/finish", WebAuthnController, :finish_authentication
  end

  scope "/scim/v2", YouWeb.SCIM do
    pipe_through :scim

    get "/Users", UsersController, :index
    get "/Users/:id", UsersController, :show
    post "/Users", UsersController, :create
    put "/Users/:id", UsersController, :update
    patch "/Users/:id", UsersController, :patch
    delete "/Users/:id", UsersController, :delete
  end
end

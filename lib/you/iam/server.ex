defmodule You.IAM.Server do
  @moduledoc """
  GenServer that handles Erlang distribution messages from consumer apps.

  Registered as `You.IAM.Server`. Apps send messages via:

      GenServer.call({You.IAM.Server, you_node}, {:verify_token, jwt})

  Supported messages:

    - `{:verify_token, jwt}` → `{:ok, %{user_id, email, role}}` | `{:error, reason}`
    - `{:get_user, user_id}` → `{:ok, %{id, email}}` | `{:error, :not_found}`
    - `{:revoke_token, jwt}` → `:ok`
    - `{:exchange_code, code}` / `{:exchange_code, code, code_verifier}` →
      `{:ok, %{user_id, email, jwt, refresh_token}}` | `{:error, reason}`
    - `{:refresh, refresh_token}` →
      `{:ok, %{user_id, email, jwt, refresh_token}}` | `{:error, :invalid}`
    - `{:client_credentials, client_id, client_secret}` →
      `{:ok, %{jwt: jwt}}` | `{:error, :invalid_client}`
    - `{:password_login, client_id, client_secret, params}` →
      `{:ok, %{user_id, email, jwt, refresh_token}}` | `{:error, reason}`
      (first-party apps only)
    - `{:register, client_id, client_secret, params}` →
      `{:ok, %{user_id, email, jwt, refresh_token}}` | `{:error, reason}`
      (first-party apps only)
  """

  use GenServer

  alias You.JWT
  alias You.Repo
  alias You.Accounts
  alias You.Admin.App
  alias You.IAM.Claims

  # Client

  @doc """
  Validates a JWT. Returns `{:ok, %{user_id, email, role}}` or `{:error, reason}`.
  """
  def verify_token(jwt) do
    GenServer.call(__MODULE__, {:verify_token, jwt})
  end

  @doc """
  Looks up a user by ID. Returns `{:ok, %{id, email}}` or `{:error, :not_found}`.
  """
  def get_user(user_id) do
    GenServer.call(__MODULE__, {:get_user, user_id})
  end

  @doc """
  Revokes a JWT. Returns `:ok`.
  """
  def revoke_token(jwt) do
    GenServer.call(__MODULE__, {:revoke_token, jwt})
  end

  @doc """
  Exchanges an authorization code for a JWT + refresh token.

  Pass `code_verifier` when the code was issued with a PKCE challenge; it must
  satisfy `base64url(sha256(code_verifier)) == code_challenge`.

  Callers reach this over Erlang distribution, which is full trust (the caller
  already holds the distribution cookie), so the exchange counts as an
  authenticated client and needs no `client_secret`.

  Returns `{:ok, %{user_id, email, jwt, refresh_token}}` or `{:error, reason}`
  (`:invalid_grant` on PKCE failure).
  """
  def exchange_code(code, code_verifier \\ nil) do
    GenServer.call(__MODULE__, {:exchange_code, code, code_verifier})
  end

  @doc """
  Rotates a refresh token for a new JWT + refresh token.
  Returns `{:ok, %{user_id, email, jwt, refresh_token}}` or `{:error, :invalid}`.
  """
  def refresh(refresh_token) do
    GenServer.call(__MODULE__, {:refresh, refresh_token})
  end

  @doc """
  Client-credentials (M2M) grant. Verifies the app slug and secret, and on
  success issues a service JWT with `type: "service"` and no user identity.

  Returns `{:ok, %{jwt: jwt}}` or `{:error, :invalid_client}`.
  """
  def client_credentials(client_id, client_secret)
      when is_binary(client_id) and is_binary(client_secret) do
    GenServer.call(__MODULE__, {:client_credentials, client_id, client_secret})
  end

  @doc """
  Headless password login for a trusted **first-party** app: authenticates the
  end user directly and returns a token bundle: no browser redirect, no You
  login page, so the consumer app owns the whole experience ("invisible You").

  `params` is a map (atom or string keys) with `email`, `password`, optional
  `scopes` (list or space string), and optional `totp_code` for MFA.

  Returns `{:ok, %{user_id, email, jwt, refresh_token}}` or `{:error, reason}`
  where reason is `:invalid_client` | `:not_first_party` | `:invalid_credentials`
  | `:mfa_required` | `:invalid_mfa`. Only apps flagged `first_party` may use
  this; third-party apps must go through the redirect + consent flow.
  """
  def password_login(client_id, client_secret, params)
      when is_binary(client_id) and is_binary(client_secret) and is_map(params) do
    GenServer.call(__MODULE__, {:password_login, client_id, client_secret, params})
  end

  @doc """
  Headless registration (sign-up) for a trusted **first-party** app: creates a
  new user with the given email + password and returns a token bundle, so the
  consumer app owns the whole sign-up experience ("invisible You").

  The created user is **unconfirmed** (`confirmed_at: nil`) because the email is
  not yet verified at sign-up.  `params` is a map (atom or string keys) with
  `email`, `password`, and optional `scopes` (list or space string).

  Returns `{:ok, %{user_id, email, jwt, refresh_token}}` or `{:error, reason}`
  where reason is `:invalid_client` | `:not_first_party` |
  `:email_taken` | `:invalid_registration`.  Only apps flagged `first_party`
  may use this; third-party apps must go through the redirect + consent flow.
  """
  def register(client_id, client_secret, params)
      when is_binary(client_id) and is_binary(client_secret) and is_map(params) do
    GenServer.call(__MODULE__, {:register, client_id, client_secret, params})
  end

  @doc """
  Creates an anonymous account for a trusted **first-party** app and returns a
  token bundle, so the app can hold state for someone before they sign up.

  The bundle's JWT carries `guest: true`. Returns `{:ok, bundle}` or
  `{:error, :invalid_client | :not_first_party | :guests_disabled}`; guest
  accounts are off by default (`feature_guest_login`).
  """
  def guest_login(client_id, client_secret, params \\ %{})
      when is_binary(client_id) and is_binary(client_secret) and is_map(params) do
    GenServer.call(__MODULE__, {:guest_login, client_id, client_secret, params})
  end

  @doc """
  Turns the guest identified by `jwt` into a real account with the given
  `email` and `password`, keeping the same user id, roles and consents.

  Returns a fresh token bundle — the old one still carries `guest: true` — or
  `{:error, reason}` where reason is `:invalid_client` | `:not_first_party` |
  `:invalid_token` | `:not_a_guest` | `:email_taken` | `:invalid_registration`.
  """
  def upgrade_guest(client_id, client_secret, jwt, params)
      when is_binary(client_id) and is_binary(client_secret) and is_binary(jwt) and
             is_map(params) do
    GenServer.call(__MODULE__, {:upgrade_guest, client_id, client_secret, jwt, params})
  end

  # Server

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts), do: {:ok, opts}

  @impl true
  def handle_call({:verify_token, jwt}, _from, state) do
    result =
      with {:ok, claims} <- JWT.verify(jwt),
           %{email: email} when not is_nil(email) <- Repo.get(Accounts.User, claims["sub"]),
           false <- String.starts_with?(email, "redacted-") do
        {:ok, %{user_id: claims["sub"], email: claims["email"], role: claims["role"]}}
      else
        {:error, reason} -> {:error, reason}
        _ -> {:error, :not_found}
      end

    {:reply, result, state}
  end

  @impl true
  def handle_call({:get_user, user_id}, _from, state) do
    result =
      case Repo.get(Accounts.User, user_id) do
        %{email: email} when not is_nil(email) ->
          if String.starts_with?(email, "redacted-") do
            {:error, :not_found}
          else
            {:ok, %{id: user_id, email: email}}
          end

        _ ->
          {:error, :not_found}
      end

    {:reply, result, state}
  end

  @impl true
  def handle_call({:revoke_token, jwt}, _from, state) do
    JWT.revoke(jwt)
    {:reply, :ok, state}
  end

  @impl true
  def handle_call({:exchange_code, code}, from, state) do
    # Backward-compatible with pre-PKCE clients that send the 2-tuple message.
    handle_call({:exchange_code, code, nil}, from, state)
  end

  def handle_call({:exchange_code, code, code_verifier}, _from, state) do
    redeem = fn ->
      Accounts.consume_auth_code(code, code_verifier, client_authenticated: true)
    end

    result =
      case Accounts.redeem_grant(redeem, &issue_exchange_token/3) do
        # A code with no app would mint a refresh token with no app, which
        # no HTTP client can use. Each flow that mints a code names its app.
        {:ok, _user, _scopes, nil, _refresh} ->
          :telemetry.execute(
            [:you, :audit, :token, :exchange],
            %{},
            %{result: :failure, reason: :no_app}
          )

          {:error, :no_app}

        {:ok, user, scopes, app_slug, refresh} ->
          :telemetry.execute(
            [:you, :audit, :token, :exchange],
            %{},
            %{user_id: user.id, scopes: scopes}
          )

          {:ok, token_bundle(user, scopes, refresh, app_slug)}

        {:error, reason} ->
          :telemetry.execute(
            [:you, :audit, :token, :exchange],
            %{},
            %{result: :failure, reason: reason}
          )

          {:error, reason}
      end

    {:reply, result, state}
  end

  def handle_call({:refresh, refresh_token}, _from, state) do
    result =
      case Accounts.rotate_refresh_token(refresh_token) do
        {:ok, user, scopes, new_refresh, app_slug} ->
          scopes = scopes || ["email"]

          :telemetry.execute([:you, :audit, :token, :refresh], %{}, %{user_id: user.id})

          {:ok, token_bundle(user, scopes, new_refresh, app_slug)}

        {:error, _reason} ->
          :telemetry.execute([:you, :audit, :token, :refresh], %{}, %{result: :failure})
          {:error, :invalid}
      end

    {:reply, result, state}
  end

  @doc false
  def handle_call({:client_credentials, client_id, client_secret}, _from, state) do
    result =
      case Repo.get_by(App, slug: client_id) do
        nil ->
          :telemetry.execute(
            [:you, :audit, :token, :client_credentials],
            %{},
            %{result: :failure, reason: :unknown_client}
          )

          {:error, :invalid_client}

        %App{client_secret_hash: nil} ->
          :telemetry.execute(
            [:you, :audit, :token, :client_credentials],
            %{},
            %{result: :failure, reason: :no_secret}
          )

          {:error, :invalid_client}

        %App{client_secret_hash: hash, slug: slug} ->
          if :crypto.hash_equals(hash, :crypto.hash(:sha256, client_secret)) do
            jwt_expiry = You.Admin.jwt_expiry_seconds(slug)

            service_claims =
              Map.merge(Claims.custom_claims(slug), %{sub: slug, app: "you", type: "service"})

            {:ok, jwt} = JWT.sign(service_claims, jwt_expiry)

            :telemetry.execute([:you, :audit, :token, :client_credentials], %{}, %{
              client_id: slug,
              result: :success
            })

            {:ok, %{jwt: jwt}}
          else
            :telemetry.execute(
              [:you, :audit, :token, :client_credentials],
              %{},
              %{result: :failure, reason: :invalid_secret}
            )

            {:error, :invalid_client}
          end
      end

    {:reply, result, state}
  end

  @doc false
  def handle_call({:password_login, client_id, client_secret, params}, _from, state) do
    scopes = normalize_scopes(params)

    result =
      with {:ok, _app} <- verify_first_party_client(client_id, client_secret),
           {:ok, user} <- authenticate_credentials(params),
           :ok <- verify_login_mfa(user, params),
           {:ok, refresh} <-
             first_party_refresh_token(user, scopes, client_id, client_secret) do
        :telemetry.execute([:you, :audit, :login, :attempt], %{}, %{
          user_id: user.id,
          email: user.email,
          method: "headless:#{client_id}",
          result: :success
        })

        {:ok, token_bundle(user, scopes, refresh, client_id)}
      end

    with {:error, reason} <- result do
      :telemetry.execute([:you, :audit, :login, :attempt], %{}, %{
        method: "headless:#{client_id}",
        result: :failure,
        reason: reason
      })
    end

    {:reply, result, state}
  end

  @doc false
  def handle_call({:guest_login, client_id, client_secret, params}, _from, state) do
    scopes = normalize_scopes(params)

    result =
      with {:ok, _app} <- verify_first_party_client(client_id, client_secret),
           {:ok, user} <- You.Guests.create(),
           {:ok, refresh} <-
             first_party_refresh_token(user, scopes, client_id, client_secret) do
        :telemetry.execute([:you, :audit, :login, :attempt], %{}, %{
          user_id: user.id,
          method: "guest:#{client_id}",
          result: :success
        })

        {:ok, token_bundle(user, scopes, refresh, client_id)}
      end

    with {:error, reason} <- result do
      :telemetry.execute([:you, :audit, :login, :attempt], %{}, %{
        method: "guest:#{client_id}",
        result: :failure,
        reason: reason
      })
    end

    {:reply, result, state}
  end

  @doc false
  def handle_call({:upgrade_guest, client_id, client_secret, jwt, params}, _from, state) do
    scopes = normalize_scopes(params)

    result =
      with {:ok, _app} <- verify_first_party_client(client_id, client_secret),
           {:ok, guest} <- guest_from_token(jwt),
           {:ok, user} <- upgrade(guest, params),
           {:ok, refresh} <-
             first_party_refresh_token(user, scopes, client_id, client_secret) do
        {:ok, token_bundle(user, scopes, refresh, client_id)}
      end

    {:reply, result, state}
  end

  @doc false
  def handle_call({:register, client_id, client_secret, params}, _from, state) do
    email = params[:email] || params["email"]
    password = params[:password] || params["password"]
    scopes = normalize_scopes(params)

    result =
      with {:ok, _app} <- verify_first_party_client(client_id, client_secret),
           {:ok, user} <- create_user(email, password),
           {:ok, refresh} <-
             first_party_refresh_token(user, scopes, client_id, client_secret) do
        :telemetry.execute([:you, :audit, :login, :attempt], %{}, %{
          user_id: user.id,
          email: user.email,
          method: "headless-register:#{client_id}",
          result: :success
        })

        {:ok, token_bundle(user, scopes, refresh, client_id)}
      end

    with {:error, reason} <- result do
      :telemetry.execute([:you, :audit, :login, :attempt], %{}, %{
        method: "headless-register:#{client_id}",
        result: :failure,
        reason: reason
      })
    end

    {:reply, result, state}
  end

  # The guest's own token is the proof: it is the only credential a guest has,
  # and it is what the app was handed when the guest was created.
  defp guest_from_token(jwt) do
    with {:ok, %{"sub" => sub}} <- JWT.verify(jwt),
         %{} = user <- Repo.get(You.Accounts.User, sub) do
      if You.Guests.guest?(user), do: {:ok, user}, else: {:error, :not_a_guest}
    else
      _ -> {:error, :invalid_token}
    end
  end

  defp upgrade(guest, params) do
    case You.Guests.upgrade(guest, params) do
      {:ok, user} -> {:ok, user}
      {:error, :not_a_guest} -> {:error, :not_a_guest}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, registration_error(changeset)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp registration_error(changeset) do
    taken? =
      Enum.any?(changeset.errors, fn
        {:email, {"has already been taken", _}} -> true
        _ -> false
      end)

    if taken?, do: :email_taken, else: :invalid_registration
  end

  # Creates a user with the given email and password inside a transaction.
  # The user is created unconfirmed (confirmed_at nil). Returns
  # `{:ok, user}` or `{:error, :email_taken | :invalid_registration}`.
  defp create_user(email, password) do
    # Hashing and the pwned-password check happen before the write lock: both
    # are slow, and SQLite has a single writer.
    prepared = Accounts.prepare_password(%{password: password})

    Repo.transact(fn ->
      with {:ok, user} <- Accounts.register_user(%{email: email}),
           {:ok, {user, _tokens}} <- Accounts.apply_password(user, prepared) do
        {:ok, user}
      else
        {:error, changeset} ->
          reason =
            if Enum.any?(changeset.errors, fn
                 {:email, {"has already been taken", _}} -> true
                 _ -> false
               end),
               do: :email_taken,
               else: :invalid_registration

          {:error, reason}
      end
    end)
  end

  defp issue_exchange_token(_user, _scopes, nil), do: nil

  defp issue_exchange_token(user, scopes, app_slug) do
    Accounts.create_refresh_token(user, scopes, app_slug, exchange_client_auth(app_slug))
  end

  # The client_auth of a refresh token from the in-process exchange comes
  # from the app type, never from the verifier: a native app has no secret
  # and records :public. For any other app the trusted in-process caller
  # acts as the confidential client.
  defp exchange_client_auth(app_slug) do
    case You.Admin.get_app_by_slug(app_slug) do
      %App{application_type: :native} -> :public
      _app -> :confidential
    end
  end

  # Verifies the app slug + secret AND that the app is trusted first-party.
  defp verify_first_party_client(client_id, client_secret) do
    case verify_client_secret(client_id, client_secret) do
      {:ok, %App{first_party: true} = app} -> {:ok, app}
      {:ok, %App{}} -> {:error, :not_first_party}
      error -> error
    end
  end

  # An admin can delete the app, or change its slug, while the server checks a
  # password. The write lock keeps the app as it is from this second client
  # check to the insert, so no token names an app that is gone.
  defp first_party_refresh_token(user, scopes, client_id, client_secret) do
    Repo.transact(fn ->
      with {:ok, _app} <- verify_first_party_client(client_id, client_secret) do
        {:ok, Accounts.create_refresh_token(user, scopes, client_id, :confidential)}
      end
    end)
  end

  # Constant-time app secret check, shared with the OAuth HTTP endpoints.
  defp verify_client_secret(client_id, client_secret) do
    You.OIDC.authenticate_client(client_id, client_secret)
  end

  defp authenticate_credentials(params) do
    email = params[:email] || params["email"]
    password = params[:password] || params["password"]

    case Accounts.get_user_by_email_and_password(email, password) do
      nil -> {:error, :invalid_credentials}
      user -> {:ok, user}
    end
  end

  defp verify_login_mfa(%{totp_enabled: true} = user, params) do
    case params[:totp_code] || params["totp_code"] do
      code when is_binary(code) and code != "" ->
        if Accounts.verify_totp(user, code), do: :ok, else: {:error, :invalid_mfa}

      _ ->
        {:error, :mfa_required}
    end
  end

  # Email 2FA needs a round trip the headless API has no page for, so the
  # first call sends the code and refuses; the client resubmits with
  # `email_2fa_code` the way it would with `totp_code`.
  defp verify_login_mfa(%{email_2fa_enabled: true} = user, params) do
    case params[:email_2fa_code] || params["email_2fa_code"] do
      code when is_binary(code) and code != "" ->
        with {:error, :invalid_code} <- Accounts.verify_email_2fa_code(user, code) do
          {:error, :invalid_mfa}
        end

      _ ->
        Accounts.send_email_2fa_code(user)
        {:error, :mfa_required}
    end
  end

  defp verify_login_mfa(_user, _params), do: :ok

  defp normalize_scopes(params) do
    case params[:scopes] || params["scopes"] || params[:scope] || params["scope"] do
      list when is_list(list) -> list
      str when is_binary(str) -> String.split(str, " ", trim: true)
      _ -> ["email"]
    end
  end

  # Signs a scoped JWT and returns the token bundle handed back to consumers.
  defp token_bundle(user, scopes, refresh_token, app_slug) do
    jwt_expiry = You.Admin.jwt_expiry_seconds(app_slug)
    {:ok, jwt} = JWT.sign(Claims.build_scoped_claims(user, scopes, app_slug), jwt_expiry)
    %{user_id: user.id, email: user.email, jwt: jwt, refresh_token: refresh_token}
  end
end

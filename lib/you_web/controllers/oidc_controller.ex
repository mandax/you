defmodule YouWeb.OIDCController do
  use YouWeb, :controller

  require Logger

  alias You.Accounts
  alias You.Admin
  alias You.DeviceAuthorizations
  alias You.JWT
  alias You.OIDC

  @device_code_grant "urn:ietf:params:oauth:grant-type:device_code"

  @doc """
  GET /.well-known/openid-configuration

  Returns the OIDC Discovery Document so third-party consumers can discover
  endpoints programmatically.

  # JWKS note

  The provider signs JWTs with **Ed25519** (EdDSA). The `jwks_uri` exposes the
  public verification keys as a standard JWK Set (OKP / Ed25519).
  """
  def discovery(conn, _params) do
    base = YouWeb.Endpoint.url()

    config = %{
      issuer: base,
      authorization_endpoint: "#{base}/users/log-in",
      token_endpoint: "#{base}/oauth/token",
      userinfo_endpoint: "#{base}/oauth/userinfo",
      introspection_endpoint: "#{base}/oauth/introspect",
      revocation_endpoint: "#{base}/oauth/revoke",
      device_authorization_endpoint: "#{base}/oauth/device_authorization",
      jwks_uri: "#{base}/.well-known/jwks.json",
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code", "refresh_token", @device_code_grant],
      code_challenge_methods_supported: ["S256"],
      scopes_supported: ["email", "profile", "roles"],
      id_token_signing_alg_values_supported: ["EdDSA"],
      subject_types_supported: ["public"],
      token_endpoint_auth_methods_supported: [
        "client_secret_basic",
        "client_secret_post",
        "none"
      ],
      revocation_endpoint_auth_methods_supported: [
        "client_secret_basic",
        "client_secret_post",
        "none"
      ],
      claims_supported: [
        "iss",
        "sub",
        "aud",
        "exp",
        "iat",
        "email",
        "name",
        "role",
        "client_id"
      ]
    }

    json(conn, config)
  end

  @doc """
  GET /.well-known/jwks.json

  Returns the public verification keys (current and previous) as a JWK Set.

  The signing keys are Ed25519 (asymmetric), so each JWK carries the public
  part of a key pair under the OKP key type with curve Ed25519. The algorithm
  is EdDSA.
  """
  def jwks(conn, _params) do
    json(conn, JWT.public_jwks())
  end

  @doc """
  POST /oauth/token

  Handles two grants:

    * `authorization_code`: exchanges an authorization code for an access
      token, id_token, and refresh token. The `grant_type` parameter may be
      omitted for backward compatibility. This is the HTTP twin of the
      Erlang-distribution `exchange_code` call on `You.IAM.Server`, which is
      trusted by transport and needs no credentials.
    * `refresh_token`: rotates a refresh token (single-use) and issues a
      fresh token set for the same user and scopes.
    * `urn:ietf:params:oauth:grant-type:device_code` (RFC 8628): one poll of
      a device authorization request. A native app sends `device_code` and
      `client_id`. Until a user approves the request, the answer is
      `authorization_pending`, or `slow_down` when the app polls faster
      than the `interval`. Then the answer is the token set (one time), or
      `access_denied` or `expired_token`.

  ## Client authentication

  The authorization-code grant requires the client to prove it is the one the
  code was issued to, either way round:

    * **Confidential clients** send `client_id` + `client_secret`, as HTTP
      Basic (RFC 6749 §2.3.1) or in the body (`client_secret_post`).
    * **Public clients** (SPA, mobile) send the PKCE `code_verifier` for a code
      that was bound to a `code_challenge` at authorization time.

  An exchange presenting neither is rejected with `invalid_client`, and so is a
  code redeemed by a client other than the one it was issued to.
  """
  def create_token(conn, %{"grant_type" => @device_code_grant} = params) do
    with %{"device_code" => device_code} when is_binary(device_code) <- params,
         client_id when is_binary(client_id) <- device_client_id(conn, params),
         {:ok, app} <- OIDC.authenticate_public_client(client_id) do
      device_code
      |> DeviceAuthorizations.poll(app.slug)
      |> device_token_response(conn)
    else
      {:error, :invalid_client} ->
        reject_client(conn, "Only a native app can use the device code grant.")

      _ ->
        invalid_request(conn, "Missing required parameter: device_code or client_id.")
    end
  end

  def create_token(conn, %{"grant_type" => "refresh_token"} = params) do
    with {:ok, client} <- token_client(conn, params),
         %{"refresh_token" => refresh_token} <- params do
      exchange_refresh_token(conn, refresh_token, client)
    else
      {:error, :invalid_client} ->
        reject_client(conn, "Client authentication failed.")

      _ ->
        invalid_request(conn, "Missing required parameter: refresh_token.")
    end
  end

  def create_token(conn, %{"code" => code} = params) do
    verifier = params["code_verifier"]

    case authenticate_token_client(conn, params) do
      {:ok, app} ->
        exchange_auth_code(conn, code, verifier, app.slug, true)

      {:public, client_id} when is_binary(verifier) ->
        exchange_auth_code(conn, code, verifier, client_id, false)

      :none when is_binary(verifier) ->
        case params["client_id"] do
          client_id when is_binary(client_id) ->
            exchange_auth_code(conn, code, verifier, client_id, false)

          _ ->
            invalid_request(
              conn,
              "A public client must send client_id with the code_verifier (RFC 6749 section 4.1.3)."
            )
        end

      {:public, _client_id} ->
        exchange_failure(conn, :no_client_auth)

      :none ->
        exchange_failure(conn, :no_client_auth)

      {:error, :invalid_client} ->
        exchange_failure(conn, :bad_client_credentials)
    end
  end

  def create_token(conn, _params) do
    invalid_request(conn, "Missing required parameter: code.")
  end

  @doc """
  POST /oauth/device_authorization

  RFC 8628 section 3.1: a native app asks for a device code and a user code.
  The app shows the user code and `verification_uri` to the user, and then
  polls the token endpoint with the device code.

  Only a `native` app can use the grant. A native app is a public client, so
  `client_id` alone identifies it.
  """
  def device_authorization(conn, params) do
    case device_client_id(conn, params) do
      client_id when is_binary(client_id) -> start_device_authorization(conn, client_id, params)
      {:error, :invalid_client} -> reject_client(conn, "Only a native app can use this grant.")
      nil -> invalid_request(conn, "Missing required parameter: client_id.")
    end
  end

  defp start_device_authorization(conn, client_id, params) do
    case DeviceAuthorizations.start(client_id, params["scope"]) do
      {:ok, started} ->
        verification_uri = YouWeb.Endpoint.url() <> "/device"

        json(conn, %{
          device_code: started.device_code,
          user_code: started.user_code,
          verification_uri: verification_uri,
          verification_uri_complete:
            verification_uri <> "?" <> URI.encode_query(user_code: started.user_code),
          expires_in: started.expires_in,
          interval: started.interval
        })

      {:error, :invalid_client} ->
        reject_client(conn, "Unknown client.")

      {:error, :unauthorized_client} ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          error: "unauthorized_client",
          error_description: "Only a native app can use the device authorization grant."
        })

      {:error, :user_code_unavailable} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{
          error: "temporarily_unavailable",
          error_description: "No free user code. Try again."
        })

      {:error, %Ecto.Changeset{} = changeset} ->
        # Only the fields and messages: the changes hold the code hashes.
        errors = Enum.map(changeset.errors, fn {field, {message, _opts}} -> {field, message} end)

        Logger.error("device authorization insert failed for #{client_id}: #{inspect(errors)}")

        conn
        |> put_status(:internal_server_error)
        |> json(%{
          error: "server_error",
          error_description: "The server could not start the device authorization."
        })
    end
  end

  @doc """
  GET /oauth/userinfo

  Returns the scoped identity claims for a valid Bearer access token. The JTI
  blocklist is enforced, so revoked tokens are rejected.
  """
  def userinfo(conn, _params) do
    with [token] <- bearer_tokens(conn),
         {:ok, claims} <- OIDC.userinfo_claims(token) do
      json(conn, claims)
    else
      _ ->
        conn
        |> put_status(:unauthorized)
        |> put_resp_header("www-authenticate", ~s(Bearer error="invalid_token"))
        |> json(%{error: "invalid_token"})
    end
  end

  @doc """
  POST /oauth/introspect

  RFC 7662 token introspection. Requires client authentication via
  `client_id`/`client_secret` in the POST body (`client_secret_post`).
  """
  def introspect(conn, params) do
    with {:ok, _app} <- OIDC.authenticate_client(params["client_id"], params["client_secret"]),
         {:ok, token} <- fetch_token_param(params) do
      json(conn, OIDC.introspect(token))
    else
      {:error, :invalid_client} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "invalid_client"})

      {:error, :missing_token} ->
        invalid_request(conn, "Missing required parameter: token.")
    end
  end

  @doc """
  POST /oauth/revoke

  RFC 7009 token revocation of a refresh token or a JWT (`OIDC.revoke/3`).

    * A confidential client authenticates with `client_id` + `client_secret`,
      in HTTP Basic or in the body, as at the token endpoint.
    * A public client sends `client_id` alone: a `native` app (its refresh
      tokens and JWTs), or a web app after a PKCE exchange with no secret
      (only the refresh tokens of its public exchanges).

  A client revokes only its own tokens. The spec makes the response 200 for
  each authenticated client, also when the token is unknown, malformed,
  already revoked, or the token of another client. A `client_id` with no
  secret that names no app also gets 200 and revokes nothing (RFC 7009
  section 2.2). A `client_id` is a public identifier, the same as in OAuth
  (RFC 6749 section 2.2): other endpoints show which apps exist. Only a
  wrong secret, no `client_id` at all, or an empty `client_id` gets 401
  `invalid_client`.
  """
  def revoke(conn, params) do
    case revoking_client(conn, params) do
      {:ok, client_id, kind} ->
        OIDC.revoke(params["token"], client_id, kind)
        json(conn, %{})

      # RFC 7009 section 2.2: an unknown client_id with no secret revokes
      # nothing, and gets the 200 of an invalid token.
      :unknown_public_client ->
        json(conn, %{})

      {:error, :invalid_client} ->
        conn
        |> put_status(:unauthorized)
        |> json(%{error: "invalid_client"})
    end
  end

  defp revoking_client(conn, params) do
    case presented_credentials(conn, params) do
      {:public, client_id} ->
        public_revoking_client(client_id)

      {client_id, secret} ->
        with {:ok, app} <- OIDC.authenticate_client(client_id, secret),
             do: {:ok, app.slug, :confidential}

      :none ->
        public_revoking_client(params["client_id"])
    end
  end

  # A client with no secret: a native app, or a web app that revokes the
  # tokens of its public (PKCE) exchanges. `OIDC.revoke/3` decides which
  # tokens a public client can revoke.
  # An unknown `client_id` revokes nothing, with the answer of a known one.
  # An empty one is no client at all.
  defp public_revoking_client(""), do: {:error, :invalid_client}

  defp public_revoking_client(client_id) when is_binary(client_id) do
    case Admin.get_app_by_slug(client_id) do
      %Admin.App{slug: slug} -> {:ok, slug, :public}
      nil -> :unknown_public_client
    end
  end

  defp public_revoking_client(_client_id), do: {:error, :invalid_client}

  defp exchange_auth_code(conn, code, verifier, client_id, authenticated?) do
    # The client check comes before the code is used up, so a wrong
    # client_id never spends the code of another app.
    case Accounts.consume_auth_code(code, verifier,
           client_authenticated: authenticated?,
           client_id: client_id
         ) do
      {:ok, user, scopes, app_slug} ->
        client_auth = OIDC.exchange_client_auth(authenticated?)

        response =
          OIDC.issue_token_response(user, scopes, client_id, nil, app_slug, client_auth)

        :telemetry.execute([:you, :audit, :token, :exchange], %{}, %{
          user_id: user.id,
          scopes: scopes
        })

        conn
        |> put_status(:ok)
        |> json(response)

      {:error, reason} ->
        exchange_failure(conn, reason)
    end
  end

  defp exchange_failure(conn, reason) do
    :telemetry.execute([:you, :audit, :token, :exchange], %{}, %{
      result: :failure,
      reason: reason
    })

    case reason do
      :no_client_auth ->
        reject_client(
          conn,
          "The token endpoint requires either client_secret authentication or a " <>
            "PKCE code_verifier."
        )

      :bad_client_credentials ->
        reject_client(conn, "Client authentication failed.")

      :invalid_client ->
        reject_client(
          conn,
          "The authorization code was not bound to a PKCE challenge, so it can only be " <>
            "redeemed by a client authenticating with its client_secret."
        )

      :client_mismatch ->
        invalid_grant(conn, "The authorization code was issued to a different client.")

      :invalid_grant ->
        invalid_grant(conn, "PKCE verification failed.")

      :not_found ->
        invalid_grant(conn, "The authorization code is invalid or has expired.")
    end
  end

  defp device_token_response({:ok, user, scopes, app_slug}, conn) do
    response = OIDC.issue_token_response(user, scopes, app_slug, nil, app_slug, :public)

    :telemetry.execute([:you, :audit, :token, :exchange], %{}, %{
      user_id: user.id,
      scopes: scopes,
      grant: "device_code"
    })

    json(conn, response)
  end

  # `authorization_pending` and `slow_down` come back at each poll, so only
  # the final answers go into the audit trail.
  defp device_token_response({:error, reason}, conn) do
    if reason in [:access_denied, :expired_token, :invalid_grant, :unauthorized_client] do
      :telemetry.execute([:you, :audit, :token, :exchange], %{}, %{
        result: :failure,
        reason: reason,
        grant: "device_code"
      })
    end

    conn
    |> put_status(:bad_request)
    |> json(%{error: Atom.to_string(reason)})
  end

  defp exchange_refresh_token(conn, refresh_token, client) do
    case Accounts.rotate_refresh_token(refresh_token, client) do
      {:ok, user, scopes, new_refresh_token, app_slug} ->
        response =
          OIDC.issue_token_response(
            user,
            scopes,
            refresh_audience(app_slug, client),
            new_refresh_token,
            app_slug
          )

        :telemetry.execute([:you, :audit, :token, :refresh], %{}, %{
          user_id: user.id,
          scopes: scopes
        })

        conn
        |> put_status(:ok)
        |> json(response)

      {:error, :client_mismatch} ->
        :telemetry.execute([:you, :audit, :token, :refresh], %{}, %{
          result: :failure,
          reason: :client_mismatch
        })

        invalid_grant(conn, "The refresh token was issued to a different client.")

      {:error, :invalid} ->
        invalid_grant(conn, "The refresh token is invalid or has expired.")
    end
  end

  # The app of the new tokens. A bound token names its app, and the client
  # check passed. A token with no app (from before refresh tokens named their
  # app) gets the claims of an app only when the client proved its secret,
  # never from a `client_id` alone.
  defp refresh_audience(nil, {:confidential, slug}), do: slug
  defp refresh_audience(nil, _client), do: nil
  defp refresh_audience(app_slug, _client), do: app_slug

  # The client of a refresh request: `{:confidential, slug}` when a secret
  # proves it, `{:public, client_id}` when it sends only its `client_id`, or
  # nil. `Accounts.rotate_refresh_token/2` decides if the token accepts it.
  defp token_client(conn, params) do
    case authenticate_token_client(conn, params) do
      {:ok, app} -> {:ok, {:confidential, app.slug}}
      {:public, client_id} -> {:ok, {:public, client_id}}
      :none -> {:ok, public_client(params["client_id"])}
      error -> error
    end
  end

  # A native app has no secret: it sends its `client_id` in the body, or in
  # HTTP Basic with an empty password. A request with a secret is not from a
  # native app.
  defp device_client_id(conn, params) do
    case presented_credentials(conn, params) do
      {:public, client_id} -> client_id
      :none -> with {:public, client_id} <- public_client(params["client_id"]), do: client_id
      {_client_id, _secret} -> {:error, :invalid_client}
    end
  end

  defp public_client(client_id) when is_binary(client_id), do: {:public, client_id}
  defp public_client(_client_id), do: nil

  defp authenticate_token_client(conn, params) do
    case presented_credentials(conn, params) do
      {:public, client_id} -> {:public, client_id}
      :none -> :none
      {client_id, client_secret} -> OIDC.authenticate_client(client_id, client_secret)
    end
  end

  # The client credentials of a request: HTTP Basic first, then the body.
  # Returns `{client_id, client_secret}`, `{:public, client_id}` for an empty
  # secret, or `:none`. RFC 6749 section 2.3.1 allows an empty secret, and
  # many libraries send one for a public client, so it counts as absent.
  defp presented_credentials(conn, params) do
    credentials =
      case Plug.BasicAuth.parse_basic_auth(conn) do
        {client_id, client_secret} ->
          {decode_credential(client_id), decode_credential(client_secret)}

        :error ->
          body_credentials(params)
      end

    case credentials do
      {client_id, ""} -> {:public, client_id}
      credentials -> credentials
    end
  end

  defp body_credentials(%{"client_id" => client_id, "client_secret" => client_secret})
       when is_binary(client_id) and is_binary(client_secret),
       do: {client_id, client_secret}

  defp body_credentials(_params), do: :none

  defp decode_credential(value) do
    URI.decode_www_form(value)
  rescue
    ArgumentError -> value
  end

  defp bearer_tokens(conn) do
    for header <- get_req_header(conn, "authorization"),
        ["Bearer", token] <- [String.split(header, " ", parts: 2)] do
      token
    end
  end

  defp fetch_token_param(%{"token" => token}) when is_binary(token), do: {:ok, token}
  defp fetch_token_param(_params), do: {:error, :missing_token}

  defp invalid_request(conn, description) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "invalid_request", error_description: description})
  end

  defp reject_client(conn, description) do
    conn
    |> put_status(:unauthorized)
    |> maybe_challenge_basic()
    |> json(%{error: "invalid_client", error_description: description})
  end

  defp maybe_challenge_basic(conn) do
    case Plug.BasicAuth.parse_basic_auth(conn) do
      :error -> conn
      _ -> put_resp_header(conn, "www-authenticate", ~s(Basic realm="oauth"))
    end
  end

  defp invalid_grant(conn, description) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: "invalid_grant", error_description: description})
  end
end

defmodule You.OIDC do
  @moduledoc """
  OpenID Connect protocol layer on top of `You.JWT` and `You.Accounts`:
  id_token issuance, userinfo claims, token introspection, and client
  authentication for the OAuth endpoints.
  """

  alias You.Accounts
  alias You.Accounts.User
  alias You.Admin.App
  alias You.IAM.Claims
  alias You.JWT
  alias You.Repo

  @id_token_exp 3_600
  @userinfo_claims ["sub", "email", "name", "role"]

  @doc """
  Issues the full token-endpoint response for a user: access token, id_token,
  and a refresh token.

  `client_id` becomes the id_token audience; pass `nil` when the client did
  not identify itself and the id_token is issued without `aud`. Pass
  `refresh_token` to reuse one just issued by refresh-token rotation instead
  of creating another. `app_slug` binds per-app role claims to the app the
  auth code was issued for, falling back to `client_id`. `client_auth` is
  `:confidential` when the client proved its secret, else `:public`. A new
  refresh token records it, so that a refresh asks for the same proof.
  """
  def issue_token_response(
        %User{} = user,
        scopes,
        client_id \\ nil,
        refresh_token \\ nil,
        app_slug \\ nil,
        client_auth \\ :confidential
      ) do
    app_slug = app_slug || client_id
    jwt_expiry = You.Admin.jwt_expiry_seconds(app_slug)
    {:ok, access_token} = JWT.sign(Claims.build_scoped_claims(user, scopes, app_slug), jwt_expiry)
    {:ok, id_token} = id_token(user, scopes, app_slug)

    refresh_token =
      refresh_token || Accounts.create_refresh_token(user, scopes, app_slug, client_auth)

    %{
      access_token: access_token,
      token_type: "Bearer",
      expires_in: jwt_expiry,
      refresh_token: refresh_token,
      id_token: id_token
    }
  end

  @doc """
  Signs an OIDC id_token for the user: `iss` is the provider URL, `sub` the
  user id, `aud` the app, plus the scoped identity claims.

  The app is passed down to the claim builder, not only used as `aud`. Without
  it the `roles` scope fell back to the account's global admin flag, so an
  id_token said `role: "admin"` for a You admin who is an ordinary user of the
  app that asked — roles here are `(app_slug, user_id)`, never global. It also
  left the app's own `custom_claims` out of the id_token while the access
  token carried them.
  """
  def id_token(%User{} = user, scopes, app_slug) do
    claims =
      user
      |> Claims.build_scoped_claims(scopes, app_slug)
      |> Map.put(:iss, YouWeb.Endpoint.url())
      |> maybe_put_aud(app_slug)

    JWT.sign(claims, @id_token_exp)
  end

  @doc """
  Returns the userinfo claims for a valid access token, or
  `{:error, reason}` when the token is invalid, expired, or revoked, or its
  user is gone or cannot log in.
  """
  def userinfo_claims(access_token) when is_binary(access_token) do
    with {:ok, claims, _user} <- Accounts.verify_user_token(access_token) do
      {:ok, Map.take(claims, @userinfo_claims)}
    end
  end

  @doc """
  RFC 7662 introspection: `active: true` plus the token claims for a valid
  token, `active: false` for anything else (invalid, expired, revoked, or of a
  user who is gone or cannot log in).
  """
  def introspect(token) when is_binary(token) do
    case Accounts.verify_user_token(token) do
      {:ok, claims, _user} -> Map.merge(%{"active" => true}, claims)
      {:error, _reason} -> %{"active" => false}
    end
  end

  @doc """
  Authenticates a confidential client by slug + secret (constant-time SHA-256
  comparison, same scheme as `You.Admin.create_app/1`).

  Returns `{:ok, app}` or `{:error, :invalid_client}`.
  """
  def authenticate_client(client_id, client_secret)
      when is_binary(client_id) and is_binary(client_secret) do
    case Repo.get_by(App, slug: client_id) do
      %App{client_secret_hash: hash} = app when is_binary(hash) ->
        if :crypto.hash_equals(hash, :crypto.hash(:sha256, client_secret)) do
          {:ok, app}
        else
          {:error, :invalid_client}
        end

      _ ->
        # Hash anyway so unknown clients cost the same as wrong secrets.
        :crypto.hash(:sha256, client_secret)
        {:error, :invalid_client}
    end
  end

  def authenticate_client(_client_id, _client_secret), do: {:error, :invalid_client}

  @doc """
  How a code exchange authenticated its client, for the refresh token that
  it gets (OAuth 2.1): `:confidential` when the client proved its secret,
  `:public` when it redeemed the code with a PKCE verifier and no secret.
  Only the token endpoint uses it: the in-process exchange of
  `You.IAM.Server` takes client_auth from the app type.
  """
  def exchange_client_auth(true), do: :confidential
  def exchange_client_auth(false), do: :public

  @doc """
  Identifies a public client by `client_id` alone: only a `native` app has no
  secret to present. Returns `{:ok, app}` or `{:error, :invalid_client}`.
  """
  def authenticate_public_client(client_id) when is_binary(client_id) do
    case Repo.get_by(App, slug: client_id) do
      %App{application_type: :native} = app -> {:ok, app}
      _ -> {:error, :invalid_client}
    end
  end

  def authenticate_public_client(_client_id), do: {:error, :invalid_client}

  @doc """
  RFC 7009 revocation of `token` for an authenticated client.

    * You revokes a refresh token when its app is `client_id`. For a
      `:public` client (`client_id` only), the token must also come from a
      public (PKCE) exchange: a public client never revokes a refresh token
      that needs the secret.
    * You revokes a JWT when its `client_id` (RFC 9068) or `aud` claim
      names `client_id`. For a `:public` client, the app must also be
      `native`: a JWT does not record how the client authenticated at the
      exchange, and each token of a native app comes from a public exchange.
      A web app with no secret thus revokes only its public refresh tokens.
    * A token that names no client (a refresh token with no app, or a JWT
      with neither claim, from before You bound tokens to their client)
      goes away only for a `:confidential` client, as before: a public
      client proves no secret, so it gets no unbound token.

  One client never revokes a token that names another. Unknown, malformed
  and foreign tokens change nothing. Always returns `:ok`.
  """
  def revoke(token, client_id, kind) when is_binary(token) and kind in [:confidential, :public] do
    Accounts.revoke_refresh_token(token, client_id, kind)

    case JWT.verify(token) do
      {:ok, claims} -> if jwt_revocable?(claims, client_id, kind), do: JWT.revoke(token)
      {:error, _reason} -> nil
    end

    :ok
  end

  def revoke(_token, _client_id, _kind), do: :ok

  defp jwt_revocable?(claims, client_id, kind) do
    case claims["client_id"] || claims["aud"] do
      nil -> kind == :confidential
      bound -> bound == client_id and (kind == :confidential or native_app?(client_id))
    end
  end

  defp native_app?(slug), do: match?({:ok, _app}, authenticate_public_client(slug))

  defp maybe_put_aud(claims, nil), do: claims
  defp maybe_put_aud(claims, client_id), do: Map.put(claims, :aud, client_id)
end

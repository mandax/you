defmodule YouWeb.OIDCControllerTest do
  use YouWeb.ConnCase, async: false

  alias You.Accounts
  alias You.AccountsFixtures
  alias You.Admin
  alias You.JWT

  defp app_fixture do
    n = System.unique_integer([:positive])

    {:ok, app, secret} =
      Admin.create_app(%{
        slug: "test-app-#{n}",
        name: "Test App",
        callback_url: "http://localhost/callback-#{n}"
      })

    {app, secret}
  end

  defp pkce_pair do
    verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    {verifier, :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)}
  end

  defp basic_auth(conn, client_id, client_secret) do
    put_req_header(
      conn,
      "authorization",
      "Basic " <> Base.encode64("#{client_id}:#{client_secret}")
    )
  end

  # Exchanges a code as a confidential client: the supported way to redeem a
  # code that carries no PKCE challenge.
  defp exchange_code(conn, user, scopes, extra_params \\ %{}) do
    {app, secret} = app_fixture()
    {:ok, code} = Accounts.generate_auth_code(user, scopes, nil, app.slug)

    params =
      Map.merge(%{code: code, client_id: app.slug, client_secret: secret}, extra_params)

    conn
    |> post(~p"/oauth/token", params)
    |> json_response(200)
    |> Map.merge(%{"app" => app, "secret" => secret})
  end

  describe "GET /.well-known/openid-configuration" do
    test "returns discovery document with expected JSON shape", %{conn: conn} do
      conn = get(conn, ~p"/.well-known/openid-configuration")

      assert %{
               "issuer" => issuer,
               "authorization_endpoint" => auth_endpoint,
               "token_endpoint" => token_endpoint,
               "userinfo_endpoint" => userinfo_endpoint,
               "introspection_endpoint" => introspection_endpoint,
               "revocation_endpoint" => revocation_endpoint,
               "device_authorization_endpoint" => device_endpoint,
               "jwks_uri" => jwks_uri,
               "response_types_supported" => ["code"],
               "grant_types_supported" => grant_types,
               "code_challenge_methods_supported" => ["S256"],
               "scopes_supported" => ["email", "profile", "roles"],
               "id_token_signing_alg_values_supported" => ["EdDSA"],
               "subject_types_supported" => ["public"],
               "token_endpoint_auth_methods_supported" => auth_methods,
               "revocation_endpoint_auth_methods_supported" => revocation_methods,
               "claims_supported" => claims_supported
             } = json_response(conn, 200)

      assert String.starts_with?(issuer, "http://")
      assert auth_endpoint == "#{issuer}/users/log-in"
      assert token_endpoint == "#{issuer}/oauth/token"
      assert userinfo_endpoint == "#{issuer}/oauth/userinfo"
      assert introspection_endpoint == "#{issuer}/oauth/introspect"
      assert revocation_endpoint == "#{issuer}/oauth/revoke"
      assert jwks_uri == "#{issuer}/.well-known/jwks.json"
      assert device_endpoint == "#{issuer}/oauth/device_authorization"

      assert Enum.sort(grant_types) == [
               "authorization_code",
               "refresh_token",
               "urn:ietf:params:oauth:grant-type:device_code"
             ]

      assert "client_secret_basic" in auth_methods
      assert "client_secret_post" in auth_methods
      assert "none" in auth_methods

      assert Enum.sort(revocation_methods) == [
               "client_secret_basic",
               "client_secret_post",
               "none"
             ]

      assert "iss" in claims_supported
      assert "aud" in claims_supported
    end
  end

  describe "GET /.well-known/jwks.json" do
    test "returns JWKS with an Ed25519 public key", %{conn: conn} do
      conn = get(conn, ~p"/.well-known/jwks.json")

      assert %{"keys" => [key | _]} = json_response(conn, 200)
      assert key["kty"] == "OKP"
      assert key["crv"] == "Ed25519"
      assert key["alg"] == "EdDSA"
      assert key["use"] == "sig"
      assert key["kid"] == "you-ed25519-v1"
      assert is_binary(key["x"])
      refute Map.has_key?(key, "d")

      # Verify the x value is valid base64url
      assert {:ok, decoded} = Base.url_decode64(key["x"], padding: false)
      assert byte_size(decoded) == 32
    end
  end

  describe "POST /oauth/token (authorization_code)" do
    setup do
      user = AccountsFixtures.user_fixture()
      {app, secret} = app_fixture()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)
      %{user: user, app: app, secret: secret, code: code}
    end

    test "returns access_token, id_token and refresh_token for a valid auth code", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret,
      code: code
    } do
      conn =
        post(conn, ~p"/oauth/token", code: code, client_id: app.slug, client_secret: secret)

      assert %{
               "access_token" => access_token,
               "id_token" => id_token,
               "token_type" => "Bearer",
               "expires_in" => expires_in,
               "refresh_token" => refresh_token
             } = json_response(conn, 200)

      assert is_binary(access_token)
      assert is_integer(expires_in)
      assert expires_in > 0
      assert is_binary(refresh_token)

      # Verify the token is valid and belongs to the right user
      assert {:ok, claims} = JWT.verify(access_token)
      assert claims["sub"] == user.id

      assert {:ok, id_claims} = JWT.verify(id_token)
      assert id_claims["sub"] == user.id
      assert id_claims["iss"] == YouWeb.Endpoint.url()
    end

    test "accepts client credentials as HTTP Basic", %{
      conn: conn,
      app: app,
      secret: secret,
      code: code
    } do
      conn =
        conn
        |> basic_auth(app.slug, secret)
        |> post(~p"/oauth/token", code: code)

      assert %{"access_token" => _, "id_token" => id_token} = json_response(conn, 200)
      assert {:ok, id_claims} = JWT.verify(id_token)
      assert id_claims["aud"] == app.slug
    end

    test "id_token carries the client_id as audience and scoped claims", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      {:ok, code} = Accounts.generate_auth_code(user, ["email", "profile"], nil, app.slug)

      conn =
        post(conn, ~p"/oauth/token", code: code, client_id: app.slug, client_secret: secret)

      assert %{"id_token" => id_token} = json_response(conn, 200)
      assert {:ok, id_claims} = JWT.verify(id_token)
      assert id_claims["aud"] == app.slug
      assert id_claims["email"] == user.email
      assert id_claims["name"] == user.email
    end

    # The id_token used to be built without the app, so its `role` was the
    # account's global admin flag rather than the role that app grants —
    # backwards for a You admin who is an ordinary user of the app asking.
    test "id_token carries the per-app role, not the global admin flag", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      You.Admin.promote_admin!(user)
      {:ok, code} = Accounts.generate_auth_code(user, ["roles"], nil, app.slug)

      conn =
        post(conn, ~p"/oauth/token", code: code, client_id: app.slug, client_secret: secret)

      assert %{"id_token" => id_token, "access_token" => access_token} = json_response(conn, 200)
      assert {:ok, id_claims} = JWT.verify(id_token)
      assert {:ok, access_claims} = JWT.verify(access_token)

      assert id_claims["role"] == "user"
      assert id_claims["role"] == access_claims["role"]
    end

    test "id_token carries the app's custom claims, as the access token does", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      {:ok, _app} = You.Admin.update_app(app, %{"custom_claims" => %{"tenant_id" => "acme"}})
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)

      conn =
        post(conn, ~p"/oauth/token", code: code, client_id: app.slug, client_secret: secret)

      assert %{"id_token" => id_token} = json_response(conn, 200)
      assert {:ok, id_claims} = JWT.verify(id_token)
      assert id_claims["tenant_id"] == "acme"
    end

    test "the code of another app stays valid for its own app", %{
      conn: conn,
      app: app,
      secret: secret,
      code: code
    } do
      {other, other_secret} = app_fixture()

      assert %{"error" => "invalid_grant"} =
               conn
               |> post(~p"/oauth/token",
                 code: code,
                 client_id: other.slug,
                 client_secret: other_secret
               )
               |> json_response(400)

      assert %{"access_token" => _} =
               conn
               |> post(~p"/oauth/token", code: code, client_id: app.slug, client_secret: secret)
               |> json_response(200)
    end

    test "returns invalid_client for a wrong client_secret", %{
      conn: conn,
      app: app,
      code: code
    } do
      conn =
        post(conn, ~p"/oauth/token",
          code: code,
          client_id: app.slug,
          client_secret: "wrong-secret"
        )

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end

    test "returns invalid_client for an unknown client_id", %{conn: conn, code: code} do
      conn =
        post(conn, ~p"/oauth/token",
          code: code,
          client_id: "no-such-app",
          client_secret: "whatever"
        )

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end

    test "returns invalid_client when neither a secret nor a verifier is presented", %{
      conn: conn,
      code: code
    } do
      conn = post(conn, ~p"/oauth/token", code: code)

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end

    test "returns invalid_client for a client_id with no secret at all", %{
      conn: conn,
      app: app,
      code: code
    } do
      conn = post(conn, ~p"/oauth/token", code: code, client_id: app.slug)

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end

    test "a code minted without a challenge is refused to a client with no secret", %{
      conn: conn,
      user: user,
      app: app
    } do
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)

      conn =
        post(conn, ~p"/oauth/token", code: code, client_id: app.slug, code_verifier: "anything")

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end

    test "a code minted for app A is refused to app B", %{conn: conn, user: user, app: app} do
      {other, other_secret} = app_fixture()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)

      conn =
        post(conn, ~p"/oauth/token",
          code: code,
          client_id: other.slug,
          client_secret: other_secret
        )

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "returns invalid_grant for an invalid auth code", %{
      conn: conn,
      app: app,
      secret: secret
    } do
      conn =
        post(conn, ~p"/oauth/token",
          code: "this-code-does-not-exist",
          client_id: app.slug,
          client_secret: secret
        )

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "returns invalid_request when code parameter is missing", %{conn: conn} do
      conn = post(conn, ~p"/oauth/token", %{})

      assert %{"error" => "invalid_request"} = json_response(conn, 400)
    end

    test "auth code is single-use", %{conn: conn, app: app, secret: secret, code: code} do
      params = %{code: code, client_id: app.slug, client_secret: secret}

      assert json_response(post(conn, ~p"/oauth/token", params), 200)

      assert %{"error" => "invalid_grant"} =
               json_response(post(conn, ~p"/oauth/token", params), 400)
    end

    test "public client: PKCE alone authenticates the exchange", %{
      conn: conn,
      user: user,
      app: app
    } do
      {verifier, challenge} = pkce_pair()

      {:ok, bad} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)
      resp = post(conn, ~p"/oauth/token", code: bad, code_verifier: "nope", client_id: app.slug)
      assert %{"error" => "invalid_grant"} = json_response(resp, 400)

      {:ok, good} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)

      resp =
        post(conn, ~p"/oauth/token", code: good, code_verifier: verifier, client_id: app.slug)

      assert %{"access_token" => _} = json_response(resp, 200)
    end

    test "public client: an exchange with no client_id is invalid_request (RFC 6749 section 4.1.3)",
         %{conn: conn, user: user, app: app} do
      {verifier, challenge} = pkce_pair()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)

      resp = post(conn, ~p"/oauth/token", code: code, code_verifier: verifier)

      assert %{"error" => "invalid_request", "error_description" => description} =
               json_response(resp, 400)

      assert description =~ "client_id"

      resp =
        post(conn, ~p"/oauth/token", code: code, code_verifier: verifier, client_id: app.slug)

      assert %{"access_token" => _} = json_response(resp, 200)
    end

    test "public client: a PKCE code with no verifier is refused", %{
      conn: conn,
      user: user,
      app: app
    } do
      {_verifier, challenge} = pkce_pair()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)

      conn = post(conn, ~p"/oauth/token", code: code, client_id: app.slug)

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end
  end

  describe "POST /oauth/token (refresh_token grant)" do
    setup do
      user = AccountsFixtures.user_fixture()
      %{user: user}
    end

    test "rotates the refresh token and issues a fresh token set", %{conn: conn, user: user} do
      first = exchange_code(conn, user, ["email"])

      conn =
        post(conn, ~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: first["refresh_token"],
          client_id: first["app"].slug,
          client_secret: first["secret"]
        )

      assert %{
               "access_token" => access_token,
               "id_token" => id_token,
               "refresh_token" => new_refresh_token
             } = json_response(conn, 200)

      assert {:ok, claims} = JWT.verify(access_token)
      assert claims["sub"] == user.id
      assert {:ok, _} = JWT.verify(id_token)
      assert is_binary(new_refresh_token)
      refute new_refresh_token == first["refresh_token"]
    end

    test "old refresh token cannot be reused after rotation", %{conn: conn, user: user} do
      first = exchange_code(conn, user, ["email"])

      params = %{
        grant_type: "refresh_token",
        refresh_token: first["refresh_token"],
        client_id: first["app"].slug,
        client_secret: first["secret"]
      }

      assert json_response(post(conn, ~p"/oauth/token", params), 200)

      assert %{"error" => "invalid_grant"} =
               json_response(post(conn, ~p"/oauth/token", params), 400)
    end

    test "returns invalid_grant for an unknown refresh token", %{conn: conn} do
      conn =
        post(conn, ~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: "not-a-real-token"
        )

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "returns invalid_request when refresh_token parameter is missing", %{conn: conn} do
      conn = post(conn, ~p"/oauth/token", grant_type: "refresh_token")

      assert %{"error" => "invalid_request"} = json_response(conn, 400)
    end

    test "rejects presented client credentials that do not verify", %{conn: conn, user: user} do
      {app, _secret} = app_fixture()
      first = exchange_code(conn, user, ["email"])

      conn =
        post(conn, ~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: first["refresh_token"],
          client_id: app.slug,
          client_secret: "wrong-secret"
        )

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end

    test "a refresh token from the code exchange stays bound to its app", %{
      conn: conn,
      user: user
    } do
      first = exchange_code(conn, user, ["email"])
      {other, other_secret} = app_fixture()

      conn =
        post(conn, ~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: first["refresh_token"],
          client_id: other.slug,
          client_secret: other_secret
        )

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "a refresh token bound to an app needs the client to identify itself", %{
      conn: conn,
      user: user
    } do
      first = exchange_code(conn, user, ["email"])
      params = %{grant_type: "refresh_token", refresh_token: first["refresh_token"]}

      assert %{"error" => "invalid_grant"} =
               json_response(post(conn, ~p"/oauth/token", params), 400)
    end

    test "a web app proves its secret, the client_id alone is not enough", %{
      conn: conn,
      user: user
    } do
      first = exchange_code(conn, user, ["email"])

      conn =
        post(conn, ~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: first["refresh_token"],
          client_id: first["app"].slug
        )

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "a refused refresh request leaves the token valid for its own client", %{
      conn: conn,
      user: user
    } do
      first = exchange_code(conn, user, ["email"])
      {other, other_secret} = app_fixture()
      refresh = %{grant_type: "refresh_token", refresh_token: first["refresh_token"]}

      for client <- [
            %{},
            %{client_id: first["app"].slug},
            %{client_id: other.slug, client_secret: other_secret}
          ] do
        assert %{"error" => "invalid_grant"} =
                 json_response(post(conn, ~p"/oauth/token", Map.merge(refresh, client)), 400)
      end

      own = %{client_id: first["app"].slug, client_secret: first["secret"]}

      assert %{"refresh_token" => _} =
               json_response(post(conn, ~p"/oauth/token", Map.merge(refresh, own)), 200)
    end

    test "a public refresh stops when the app changes its application type", %{
      conn: conn,
      user: user
    } do
      {:ok, native, nil} =
        Admin.create_app(%{
          slug: "type-cli",
          name: "Type CLI",
          callback_url: "http://127.0.0.1/type",
          application_type: "native"
        })

      {verifier, challenge} = pkce_pair()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, native.slug)

      %{"refresh_token" => refresh} =
        conn
        |> post(~p"/oauth/token", code: code, code_verifier: verifier, client_id: native.slug)
        |> json_response(200)

      {:ok, _web, _secret} = Admin.convert_to_web_app(native, %{})

      conn =
        post(conn, ~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: refresh,
          client_id: native.slug
        )

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end

    test "a token from a public PKCE exchange refreshes with the client_id alone", %{
      conn: conn,
      user: user
    } do
      {app, _secret} = app_fixture()
      {verifier, challenge} = pkce_pair()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)

      %{"refresh_token" => refresh} =
        conn
        |> post(~p"/oauth/token", code: code, code_verifier: verifier, client_id: app.slug)
        |> json_response(200)

      refresh_params = %{grant_type: "refresh_token", refresh_token: refresh}

      assert %{"error" => "invalid_grant"} =
               json_response(post(conn, ~p"/oauth/token", refresh_params), 400)

      assert %{"refresh_token" => next} =
               conn
               |> post(~p"/oauth/token", Map.put(refresh_params, :client_id, app.slug))
               |> json_response(200)

      assert %{"refresh_token" => _} =
               conn
               |> post(~p"/oauth/token", %{
                 grant_type: "refresh_token",
                 refresh_token: next,
                 client_id: app.slug
               })
               |> json_response(200)
    end

    test "a refresh token with no app refreshes only for a client that proves its secret", %{
      conn: conn,
      user: user
    } do
      {app, secret} = app_fixture()
      unbound = Accounts.create_refresh_token(user, ["email"])

      for params <- [%{client_id: app.slug}, %{}] do
        assert %{"error" => "invalid_grant"} =
                 conn
                 |> post(
                   ~p"/oauth/token",
                   Map.merge(%{grant_type: "refresh_token", refresh_token: unbound}, params)
                 )
                 |> json_response(400)
      end

      %{"access_token" => access, "id_token" => id_token} =
        conn
        |> post(~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: unbound,
          client_id: app.slug,
          client_secret: secret
        )
        |> json_response(200)

      assert {:ok, %{"client_id" => client_id}} = JWT.verify(access)
      assert {:ok, %{"aud" => aud}} = JWT.verify(id_token)
      assert {client_id, aud} == {app.slug, app.slug}
    end

    test "the first refresh of a token with no app binds the chain to that app", %{
      conn: conn,
      user: user
    } do
      {app_a, secret_a} = app_fixture()
      {app_b, secret_b} = app_fixture()
      unbound = Accounts.create_refresh_token(user, ["email"])

      %{"refresh_token" => bound} =
        conn
        |> post(~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: unbound,
          client_id: app_a.slug,
          client_secret: secret_a
        )
        |> json_response(200)

      assert Accounts.rotate_refresh_token(bound, {:confidential, app_b.slug}) ==
               {:error, :client_mismatch}

      assert %{"error" => "invalid_grant"} =
               conn
               |> post(~p"/oauth/token",
                 grant_type: "refresh_token",
                 refresh_token: bound,
                 client_id: app_b.slug,
                 client_secret: secret_b
               )
               |> json_response(400)

      assert {:ok, _user, _scopes, _new, slug} =
               Accounts.rotate_refresh_token(bound, {:confidential, app_a.slug})

      assert slug == app_a.slug
    end

    test "a refresh token bound to app A is refused to app B", %{conn: conn, user: user} do
      {app, secret} = app_fixture()
      refresh_token = Accounts.create_refresh_token(user, ["email"], "some-other-app")

      conn =
        post(conn, ~p"/oauth/token",
          grant_type: "refresh_token",
          refresh_token: refresh_token,
          client_id: app.slug,
          client_secret: secret
        )

      assert %{"error" => "invalid_grant"} = json_response(conn, 400)
    end
  end

  describe "GET /oauth/userinfo" do
    setup do
      user = AccountsFixtures.user_fixture()
      %{user: user}
    end

    test "returns scoped claims for a valid access token", %{conn: conn, user: user} do
      %{"access_token" => access_token} = exchange_code(conn, user, ["email", "roles"])

      conn =
        conn
        |> put_req_header("authorization", "Bearer #{access_token}")
        |> get(~p"/oauth/userinfo")

      assert %{"sub" => sub, "email" => email, "role" => "user"} = json_response(conn, 200)
      assert sub == user.id
      assert email == user.email
    end

    test "returns 401 without an Authorization header", %{conn: conn} do
      conn = get(conn, ~p"/oauth/userinfo")

      assert %{"error" => "invalid_token"} = json_response(conn, 401)
      assert get_resp_header(conn, "www-authenticate") != []
    end

    test "returns 401 for a garbage token", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer garbage")
        |> get(~p"/oauth/userinfo")

      assert %{"error" => "invalid_token"} = json_response(conn, 401)
    end

    test "returns 401 for an expired token", %{conn: conn, user: user} do
      {:ok, expired} = JWT.sign(%{sub: user.id, email: user.email}, -3600)

      conn =
        conn
        |> put_req_header("authorization", "Bearer #{expired}")
        |> get(~p"/oauth/userinfo")

      assert %{"error" => "invalid_token"} = json_response(conn, 401)
    end

    test "returns 401 for a revoked token", %{conn: conn, user: user} do
      %{"access_token" => access_token} = exchange_code(conn, user, ["email"])
      :ok = JWT.revoke(access_token)

      conn =
        conn
        |> put_req_header("authorization", "Bearer #{access_token}")
        |> get(~p"/oauth/userinfo")

      assert %{"error" => "invalid_token"} = json_response(conn, 401)
    end
  end

  describe "POST /oauth/introspect" do
    setup do
      user = AccountsFixtures.user_fixture()
      {app, secret} = app_fixture()
      %{user: user, app: app, secret: secret}
    end

    test "returns active with claims for a valid token", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      %{"access_token" => access_token} = exchange_code(conn, user, ["email"])

      conn =
        post(conn, ~p"/oauth/introspect",
          client_id: app.slug,
          client_secret: secret,
          token: access_token
        )

      assert %{"active" => true, "sub" => sub, "email" => email} = json_response(conn, 200)
      assert sub == user.id
      assert email == user.email
    end

    test "returns active false for invalid, expired, and revoked tokens", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      auth = %{client_id: app.slug, client_secret: secret}
      %{"access_token" => access_token} = exchange_code(conn, user, ["email"])
      :ok = JWT.revoke(access_token)
      {:ok, expired} = JWT.sign(%{sub: user.id}, -3600)

      for token <- ["garbage", access_token, expired] do
        conn = post(conn, ~p"/oauth/introspect", Map.put(auth, :token, token))
        assert %{"active" => false} = json_response(conn, 200)
      end
    end

    test "returns 401 for invalid client credentials", %{conn: conn, app: app} do
      conn =
        post(conn, ~p"/oauth/introspect",
          client_id: app.slug,
          client_secret: "wrong-secret",
          token: "whatever"
        )

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end

    test "returns 400 when the token parameter is missing", %{
      conn: conn,
      app: app,
      secret: secret
    } do
      conn = post(conn, ~p"/oauth/introspect", client_id: app.slug, client_secret: secret)

      assert %{"error" => "invalid_request"} = json_response(conn, 400)
    end
  end

  describe "POST /oauth/revoke" do
    setup do
      user = AccountsFixtures.user_fixture()
      {app, secret} = app_fixture()
      %{user: user, app: app, secret: secret}
    end

    test "reads the client from HTTP Basic", %{conn: conn, user: user, app: app, secret: secret} do
      token = Accounts.create_refresh_token(user, ["email"], app.slug, :confidential)

      conn
      |> put_req_header("authorization", "Basic " <> Base.encode64("#{app.slug}:#{secret}"))
      |> post(~p"/oauth/revoke", token: token)
      |> json_response(200)

      assert Accounts.rotate_refresh_token(token) == {:error, :invalid}
    end

    test "revokes a token so userinfo and verification reject it", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)

      %{"access_token" => access_token} =
        conn
        |> post(~p"/oauth/token", code: code, client_id: app.slug, client_secret: secret)
        |> json_response(200)

      conn =
        post(conn, ~p"/oauth/revoke",
          client_id: app.slug,
          client_secret: secret,
          token: access_token
        )

      assert json_response(conn, 200)
      assert {:error, :revoked} = JWT.verify(access_token)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{access_token}")
        |> get(~p"/oauth/userinfo")

      assert %{"error" => "invalid_token"} = json_response(conn, 401)
    end

    test "always returns 200 for unknown or malformed tokens", %{
      conn: conn,
      app: app,
      secret: secret
    } do
      for token <- ["not-a-token", ""] do
        conn =
          post(conn, ~p"/oauth/revoke",
            client_id: app.slug,
            client_secret: secret,
            token: token
          )

        assert json_response(conn, 200)
      end

      # No token param at all is still a success per RFC 7009.
      conn = post(conn, ~p"/oauth/revoke", client_id: app.slug, client_secret: secret)
      assert json_response(conn, 200)
    end

    test "a confidential client revokes its own refresh token", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      refresh_token = Accounts.create_refresh_token(user, ["email"], app.slug)

      conn
      |> post(~p"/oauth/revoke", client_id: app.slug, client_secret: secret, token: refresh_token)
      |> json_response(200)

      assert Accounts.rotate_refresh_token(refresh_token) == {:error, :invalid}
    end

    test "a confidential client revokes a refresh token with no app", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      unbound = Accounts.create_refresh_token(user, ["email"])

      conn
      |> post(~p"/oauth/revoke", client_id: app.slug, client_secret: secret, token: unbound)
      |> json_response(200)

      assert Accounts.rotate_refresh_token(unbound) == {:error, :invalid}
    end

    test "a client cannot revoke a JWT bound to another client", %{
      conn: conn,
      user: user,
      app: app,
      secret: secret
    } do
      %{"access_token" => other_token} = exchange_code(conn, user, ["email"])

      conn
      |> post(~p"/oauth/revoke", client_id: app.slug, client_secret: secret, token: other_token)
      |> json_response(200)

      assert {:ok, _claims} = JWT.verify(other_token)
    end

    test "returns 401 for invalid client credentials", %{conn: conn, app: app} do
      conn =
        post(conn, ~p"/oauth/revoke",
          client_id: app.slug,
          client_secret: "wrong-secret",
          token: "whatever"
        )

      assert %{"error" => "invalid_client"} = json_response(conn, 401)
    end
  end

  describe "POST /oauth/revoke (public client)" do
    setup do
      user = AccountsFixtures.user_fixture()

      {:ok, native, nil} =
        Admin.create_app(%{
          slug: "example-cli",
          name: "Example CLI",
          callback_url: "http://127.0.0.1/oauth/callback",
          application_type: "native"
        })

      {:ok, other, nil} =
        Admin.create_app(%{
          slug: "other-cli",
          name: "Other CLI",
          callback_url: "http://127.0.0.1/other/callback",
          application_type: "native"
        })

      %{user: user, native: native, other: other}
    end

    defp native_tokens(user, app) do
      {verifier, challenge} = pkce_pair()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)

      build_conn()
      |> post(~p"/oauth/token", code: code, code_verifier: verifier, client_id: app.slug)
      |> json_response(200)
    end

    test "revokes its own refresh token and access token with client_id alone", %{
      conn: conn,
      user: user,
      native: native
    } do
      %{"access_token" => access, "refresh_token" => refresh} = native_tokens(user, native)

      for token <- [refresh, access] do
        assert conn
               |> post(~p"/oauth/revoke", client_id: native.slug, token: token)
               |> json_response(200) == %{}
      end

      assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}
      assert {:error, :revoked} = JWT.verify(access)
    end

    test "an empty client_secret counts as absent (RFC 6749 section 2.3.1)", %{
      conn: conn,
      user: user,
      native: native
    } do
      %{"access_token" => access, "refresh_token" => refresh} = native_tokens(user, native)

      conn
      |> post(~p"/oauth/revoke", client_id: native.slug, client_secret: "", token: refresh)
      |> json_response(200)

      conn
      |> put_req_header("authorization", Plug.BasicAuth.encode_basic_auth(native.slug, ""))
      |> post(~p"/oauth/revoke", token: access)
      |> json_response(200)

      assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}
      assert {:error, :revoked} = JWT.verify(access)
    end

    test "a web app with an empty client_secret keeps a confidential token", %{
      conn: conn,
      user: user
    } do
      {app, _secret} = app_fixture()
      token = Accounts.create_refresh_token(user, ["email"], app.slug, :confidential)

      conn
      |> post(~p"/oauth/revoke", client_id: app.slug, client_secret: "", token: token)
      |> json_response(200)

      assert {:ok, _user, _scopes, _new, _app} = Accounts.rotate_refresh_token(token)
    end

    test "never revokes the tokens of another client", %{
      conn: conn,
      user: user,
      native: native,
      other: other
    } do
      %{"access_token" => access, "refresh_token" => refresh} = native_tokens(user, other)

      for token <- [refresh, access] do
        assert conn
               |> post(~p"/oauth/revoke", client_id: native.slug, token: token)
               |> json_response(200) == %{}
      end

      assert {:ok, _claims} = JWT.verify(access)

      assert {:ok, _user, _scopes, _new, "other-cli"} = Accounts.rotate_refresh_token(refresh)
    end

    test "never revokes a refresh token with no app", %{conn: conn, user: user, native: native} do
      unbound = Accounts.create_refresh_token(user, ["email"])

      conn
      |> post(~p"/oauth/revoke", client_id: native.slug, token: unbound)
      |> json_response(200)

      assert {:ok, _user, _scopes, _new, nil} = Accounts.rotate_refresh_token(unbound)
    end

    test "a public web client revokes its public refresh token, never a JWT", %{
      conn: conn,
      user: user
    } do
      {app, secret} = app_fixture()
      {verifier, challenge} = pkce_pair()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)

      %{"access_token" => access, "refresh_token" => refresh} =
        conn
        |> post(~p"/oauth/token", code: code, code_verifier: verifier, client_id: app.slug)
        |> json_response(200)

      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)

      %{"access_token" => confidential_access} =
        conn
        |> post(~p"/oauth/token", code: code, client_id: app.slug, client_secret: secret)
        |> json_response(200)

      for token <- [refresh, access, confidential_access] do
        conn
        |> post(~p"/oauth/revoke", client_id: app.slug, token: token)
        |> json_response(200)
      end

      assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}
      assert {:ok, _claims} = JWT.verify(access)
      assert {:ok, _claims} = JWT.verify(confidential_access)
    end

    test "a public revoke takes the public tokens of a web app that became native", %{
      conn: conn,
      user: user
    } do
      {app, _secret} = app_fixture()
      {verifier, challenge} = pkce_pair()
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)

      %{"refresh_token" => refresh} =
        conn
        |> post(~p"/oauth/token", code: code, code_verifier: verifier, client_id: app.slug)
        |> json_response(200)

      {:ok, _native} =
        Admin.update_app(app, %{
          application_type: "native",
          callback_url: "http://127.0.0.1/became"
        })

      conn
      |> post(~p"/oauth/revoke", client_id: app.slug, token: refresh)
      |> json_response(200)

      assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}
    end

    test "a web app with no secret never revokes a confidential refresh token", %{
      conn: conn,
      user: user
    } do
      {app, _secret} = app_fixture()
      token = Accounts.create_refresh_token(user, ["email"], app.slug, :confidential)

      conn
      |> post(~p"/oauth/revoke", client_id: app.slug, token: token)
      |> json_response(200)

      assert {:ok, _user, _scopes, _new, _app} = Accounts.rotate_refresh_token(token)
    end

    test "an unknown client_id with no secret gets the same 200 as a known one", %{
      conn: conn,
      native: native
    } do
      for client_id <- ["no-such-app", native.slug] do
        assert conn
               |> post(~p"/oauth/revoke", client_id: client_id, token: "whatever")
               |> json_response(200) == %{}
      end
    end

    test "an unknown client_id with a secret still gets invalid_client", %{conn: conn} do
      assert %{"error" => "invalid_client"} =
               conn
               |> post(~p"/oauth/revoke",
                 client_id: "no-such-app",
                 client_secret: "whatever",
                 token: "whatever"
               )
               |> json_response(401)
    end

    test "an empty client_id gets invalid_client, in the body and in Basic", %{conn: conn} do
      assert %{"error" => "invalid_client"} =
               conn
               |> post(~p"/oauth/revoke", client_id: "", token: "whatever")
               |> json_response(401)

      assert %{"error" => "invalid_client"} =
               conn
               |> put_req_header("authorization", "Basic " <> Base.encode64(":"))
               |> post(~p"/oauth/revoke", token: "whatever")
               |> json_response(401)
    end

    test "a request with no client_id gets invalid_client", %{conn: conn} do
      assert %{"error" => "invalid_client"} =
               conn
               |> post(~p"/oauth/revoke", token: "whatever")
               |> json_response(401)
    end
  end
end

defmodule You.IAMServerTest do
  use You.DataCase, async: false

  alias You.Accounts
  alias You.AccountsFixtures

  describe "verify_token" do
    test "returns user info for valid JWT" do
      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()
      {:ok, jwt} = You.JWT.sign(%{sub: user.id, email: user.email, app: "myapp", role: "admin"})

      assert {:ok, info} = GenServer.call(You.IAM.Server, {:verify_token, jwt})
      assert info.user_id == user.id
      assert info.email == user.email
      assert info.role == "admin"
    end

    test "returns error for expired JWT" do
      user = AccountsFixtures.user_fixture()

      {:ok, jwt} =
        You.JWT.sign(%{sub: user.id, email: user.email, app: "myapp", role: "admin"}, -3600)

      assert {:error, :expired} = GenServer.call(You.IAM.Server, {:verify_token, jwt})
    end

    test "returns error for revoked JWT" do
      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()
      {:ok, jwt} = You.JWT.sign(%{sub: user.id, email: user.email, app: "myapp", role: "admin"})

      You.JWT.revoke(jwt)

      assert {:error, :revoked} = GenServer.call(You.IAM.Server, {:verify_token, jwt})
    end

    test "returns error for invalid JWT" do
      assert {:error, :invalid_signature} =
               GenServer.call(You.IAM.Server, {:verify_token, "garbage.token.here"})
    end
  end

  describe "get_user" do
    test "returns user info for existing user" do
      user = AccountsFixtures.user_fixture()

      assert {:ok, info} = GenServer.call(You.IAM.Server, {:get_user, user.id})
      assert info.id == user.id
      assert info.email == user.email
    end

    test "returns error for non-existent user" do
      assert {:error, :not_found} = GenServer.call(You.IAM.Server, {:get_user, 999_999})
    end
  end

  describe "revoke_token" do
    test "revokes a JWT so subsequent verify returns revoked" do
      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()
      {:ok, jwt} = You.JWT.sign(%{sub: user.id, email: user.email, app: "myapp", role: "admin"})

      assert :ok = GenServer.call(You.IAM.Server, {:revoke_token, jwt})
      assert {:error, :revoked} = GenServer.call(You.IAM.Server, {:verify_token, jwt})
    end
  end

  describe "exchange_code" do
    test "returns JWT for valid auth code" do
      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()
      {:ok, code} = app_code(user)

      assert {:ok, info} = GenServer.call(You.IAM.Server, {:exchange_code, code})
      assert info.user_id == user.id
      assert info.email == user.email
      assert is_binary(info.jwt)
    end

    test "returns error for invalid auth code" do
      assert {:error, :not_found} = GenServer.call(You.IAM.Server, {:exchange_code, "invalid"})
    end

    test "issues a refresh token" do
      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()
      {:ok, code} = app_code(user, ["email"])
      assert {:ok, %{refresh_token: rt}} = GenServer.call(You.IAM.Server, {:exchange_code, code})
      assert is_binary(rt)
    end

    test "refuses a code with no app: it never mints a token with no app" do
      user = AccountsFixtures.user_fixture()
      {:ok, code} = You.Accounts.generate_auth_code(user, ["email"])

      assert GenServer.call(You.IAM.Server, {:exchange_code, code}) == {:error, :no_app}
      assert refresh_metas(user) == []
    end
  end

  describe "client_auth of the refresh tokens" do
    setup do
      {:ok, native, nil} =
        You.Admin.create_app(%{
          slug: "iam-cli",
          name: "IAM CLI",
          callback_url: "http://127.0.0.1/iam",
          application_type: "native"
        })

      {:ok, web, secret} =
        You.Admin.create_app(%{
          slug: "iam-web",
          name: "IAM Web",
          callback_url: "https://iam.example.com/cb",
          first_party: true
        })

      %{native: native, web: web, secret: secret, user: AccountsFixtures.user_fixture()}
    end

    test "an in-process exchange records client_auth from the app type, not the verifier", %{
      native: native,
      web: web
    } do
      verifier = "a-verifier-of-enough-length-for-pkce-#{System.unique_integer([:positive])}"
      challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

      exchange = fn app, challenge, verifier ->
        user = AccountsFixtures.user_fixture()
        {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, app.slug)
        {:ok, _} = GenServer.call(You.IAM.Server, {:exchange_code, code, verifier})
        [meta] = refresh_metas(user)
        meta["client_auth"]
      end

      assert exchange.(web, challenge, verifier) == "confidential"
      assert exchange.(web, nil, "a junk verifier") == "confidential"
      assert exchange.(native, nil, nil) == "public"
      assert exchange.(native, challenge, verifier) == "public"
    end

    test "the code of a native app gives a public refresh token", %{native: native, user: user} do
      verifier = "a-verifier-of-enough-length-for-pkce-#{System.unique_integer([:positive])}"
      challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], challenge, native.slug)

      {:ok, %{refresh_token: rt}} =
        GenServer.call(You.IAM.Server, {:exchange_code, code, verifier})

      assert {:ok, _user, _scopes, rt2, _app} =
               Accounts.rotate_refresh_token(rt, {:public, native.slug})

      :ok = Accounts.revoke_refresh_token(rt2, native.slug, :public)
      assert Accounts.rotate_refresh_token(rt2) == {:error, :invalid}
    end

    test "a headless login of a web app gives a confidential refresh token", %{
      web: web,
      secret: secret
    } do
      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()

      {:ok, %{refresh_token: rt}} =
        GenServer.call(
          You.IAM.Server,
          {:password_login, web.slug, secret,
           %{email: user.email, password: AccountsFixtures.valid_user_password()}}
        )

      :ok = Accounts.revoke_refresh_token(rt, web.slug, :public)

      assert {:ok, _user, _scopes, rt2, _app} =
               Accounts.rotate_refresh_token(rt, {:confidential, web.slug})

      :ok = Accounts.revoke_refresh_token(rt2, web.slug, :confidential)
      assert Accounts.rotate_refresh_token(rt2) == {:error, :invalid}
    end
  end

  describe "tokens with no client_auth" do
    setup do
      {:ok, native, nil} =
        You.Admin.create_app(%{
          slug: "old-cli",
          name: "Old CLI",
          callback_url: "http://127.0.0.1/old",
          application_type: "native"
        })

      {:ok, web, _secret} =
        You.Admin.create_app(%{
          slug: "old-web",
          name: "Old web",
          callback_url: "https://old.example.com/cb"
        })

      %{native: native, web: web, user: AccountsFixtures.user_fixture()}
    end

    test "are never public: no refresh and no revoke with client_id alone", %{
      native: native,
      user: user
    } do
      rt = Accounts.create_refresh_token(user, ["email"], native.slug)

      assert Accounts.rotate_refresh_token(rt, {:public, native.slug}) ==
               {:error, :client_mismatch}

      :ok = Accounts.revoke_refresh_token(rt, native.slug, :public)
      assert {:ok, _user, _scopes, _new, _app} = Accounts.rotate_refresh_token(rt)
    end

    test "a rotation records the client of the check that allowed it", %{web: web, user: user} do
      rt = Accounts.create_refresh_token(user, ["email"], web.slug)

      assert {:ok, _user, _scopes, _rt2, _app} =
               Accounts.rotate_refresh_token(rt, {:confidential, web.slug})

      assert [%{"client_auth" => "confidential"}] = refresh_metas(user)
    end
  end

  describe "client_credentials" do
    test "issues a service JWT for valid client_id and secret" do
      {:ok, app, secret} =
        You.Admin.create_app(%{
          slug: "my-service",
          name: "My Service",
          callback_url: "https://my-service.example.com/cb"
        })

      assert {:ok, %{jwt: jwt}} =
               GenServer.call(You.IAM.Server, {:client_credentials, app.slug, secret})

      assert is_binary(jwt)

      # JWT verifies and carries the expected service claims
      assert {:ok, claims} = You.JWT.verify(jwt)
      assert claims["sub"] == app.slug
      assert claims["app"] == "you"
      assert claims["type"] == "service"
    end

    test "rejects wrong secret" do
      {:ok, app, _secret} =
        You.Admin.create_app(%{
          slug: "my-service",
          name: "My Service",
          callback_url: "https://my-service.example.com/cb"
        })

      assert {:error, :invalid_client} =
               GenServer.call(You.IAM.Server, {:client_credentials, app.slug, "wrong-secret"})
    end

    test "rejects unknown client_id" do
      assert {:error, :invalid_client} =
               GenServer.call(You.IAM.Server, {:client_credentials, "ghost", "some-secret"})
    end

    test "rejects app with no secret configured" do
      # Bypass create_app — insert directly without a secret hash
      {:ok, app} =
        %You.Admin.App{}
        |> You.Admin.App.changeset(%{
          slug: "no-secret-app",
          name: "No Secret",
          callback_url: "https://no-secret.example.com/cb"
        })
        |> You.Repo.insert()

      assert {:error, :invalid_client} =
               GenServer.call(You.IAM.Server, {:client_credentials, app.slug, "any-secret"})
    end
  end

  describe "refresh" do
    test "rotates the refresh token and mints a new JWT for the same scopes" do
      admin = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()

      You.Repo.update_all(from(u in You.Accounts.User, where: u.id == ^admin.id),
        set: [is_admin: true]
      )

      {:ok, code} = app_code(admin, ["email", "roles"], admin: admin)

      {:ok, %{refresh_token: rt1}} = GenServer.call(You.IAM.Server, {:exchange_code, code})
      {:ok, %{refresh_token: rt2, jwt: jwt2}} = GenServer.call(You.IAM.Server, {:refresh, rt1})

      assert rt2 != rt1
      # scopes carried over → role still present
      assert {:ok, %{"role" => "admin"}} = You.JWT.verify(jwt2)
      # old refresh token is single-use — rotated away
      assert {:error, :invalid} = GenServer.call(You.IAM.Server, {:refresh, rt1})
    end

    test "rejects an invalid refresh token" do
      assert {:error, :invalid} = GenServer.call(You.IAM.Server, {:refresh, "nope"})
    end

    test "JWT role reflects the role in the app when the roles scope is requested" do
      admin = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()

      You.Repo.update_all(from(u in You.Accounts.User, where: u.id == ^admin.id),
        set: [is_admin: true]
      )

      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()

      {:ok, admin_code} = app_code(admin, ["email", "roles"], admin: admin)
      {:ok, user_code} = app_code(user, ["email", "roles"])

      {:ok, %{jwt: admin_jwt}} = GenServer.call(You.IAM.Server, {:exchange_code, admin_code})
      {:ok, %{jwt: user_jwt}} = GenServer.call(You.IAM.Server, {:exchange_code, user_code})

      assert {:ok, %{"role" => "admin"}} = You.JWT.verify(admin_jwt)
      assert {:ok, %{"role" => "user"}} = You.JWT.verify(user_jwt)
    end
  end

  defp refresh_metas(user) do
    import Ecto.Query

    from(t in You.Accounts.UserToken, where: t.user_id == ^user.id and t.context == "refresh")
    |> You.Repo.all()
    |> Enum.map(&Jason.decode!(&1.meta))
  end

  # The in-process exchange takes only a code of an app. With `admin:`, that
  # user gets the admin role in the app.
  defp app_code(user, scopes \\ ["email"], opts \\ []) do
    {:ok, app, _secret} =
      You.Admin.create_app(%{
        slug: "iam-#{System.unique_integer([:positive])}",
        name: "IAM",
        callback_url: "https://iam-#{System.unique_integer([:positive])}.example.com/cb"
      })

    if admin = opts[:admin], do: {:ok, _} = You.Roles.set_role(app, admin, "admin")

    You.Accounts.generate_auth_code(user, scopes, nil, app.slug)
  end
end

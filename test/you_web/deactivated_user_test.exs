defmodule YouWeb.DeactivatedUserTest do
  @moduledoc """
  After SCIM sets `active: false`, no log in route gives the user a session or
  a token, and what the user had before stops. `active: true` gives access back.
  The passkey and the social log in are in the tests of their controllers.
  """
  use YouWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import You.AccountsFixtures

  alias You.Accounts
  alias You.Accounts.{User, UserToken}
  alias You.DeviceAuthorizations
  alias You.IAM.Server
  alias You.Repo

  @callback_url "https://client.example.com/cb"
  @notice "This account is deactivated."

  setup do
    previous = Application.get_env(:you, :scim_bearer_token)
    Application.put_env(:you, :scim_bearer_token, "test-scim-token")
    on_exit(fn -> Application.put_env(:you, :scim_bearer_token, previous) end)

    {:ok, app, secret} =
      You.Admin.create_app(%{
        slug: "client",
        name: "Client",
        callback_url: @callback_url,
        first_party: true
      })

    test_pid = self()
    handler = "deactivated-user-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler,
      [[:you, :audit, :login, :attempt], [:you, :audit, :login, :totp]],
      fn event, _measurements, metadata, _config ->
        send(test_pid, {:audit, metadata})
        send(test_pid, {List.last(event), metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    %{user: user_fixture() |> set_password(), app: app, secret: secret}
  end

  defp scim(method, path, body) do
    build_conn()
    |> put_req_header("authorization", "Bearer test-scim-token")
    |> dispatch(@endpoint, method, "/scim/v2/Users" <> path, body)
  end

  defp set_active(user, active, method \\ :patch) do
    body = scim(method, "/#{user.id}", %{"active" => active}) |> json_response(200)
    assert body["active"] == active
    Repo.get!(User, user.id)
  end

  defp log_in(conn, user, password \\ valid_user_password()) do
    post(conn, ~p"/users/log-in", %{"user" => %{"email" => user.email, "password" => password}})
  end

  defp error(conn), do: Phoenix.Flash.get(conn.assigns.flash, :error)

  defp refute_email do
    refute_received {:email, _email}
  end

  defp flush_emails do
    receive do
      {:email, _email} -> flush_emails()
    after
      0 -> :ok
    end
  end

  describe "password" do
    test "refuses the user after PATCH and after PUT", %{conn: conn, user: user} do
      for method <- [:patch, :put] do
        set_active(user, true)
        set_active(user, false, method)

        conn = log_in(conn, user)
        assert redirected_to(conn) == ~p"/users/log-in"
        assert error(conn) =~ @notice
        refute get_session(conn, :user_token)

        assert_received {:audit,
                         %{method: "password", result: :failure, reason: :user_deactivated}}

        refute_received {:audit, %{method: "password", result: :success}}
      end
    end

    test "gives the usual answer to a wrong password", %{conn: conn, user: user} do
      set_active(user, false)
      conn = log_in(conn, user, "wrong password")
      assert html_response(conn, 200)
      assert error(conn) == "Invalid email or password"
    end

    test "sends no email code", %{conn: conn, user: user} do
      {:ok, _user} = Accounts.enable_email_2fa(user)
      set_active(user, false)
      flush_emails()

      assert conn |> log_in(user) |> error() =~ @notice
      refute_email()
    end
  end

  describe "a second factor step from before" do
    test "refuses the TOTP code and the recovery code", %{conn: conn, user: user} do
      {:ok, setup} = Accounts.generate_totp_setup(user)
      code = NimbleTOTP.verification_code(setup.secret)
      {:ok, %{recovery_codes: [recovery | _]}} = Accounts.enable_totp(setup.user, code)

      conn = log_in(conn, user)
      assert get_session(conn, :totp_user_id)
      set_active(user, false)

      for {event, method, path, params} <- [
            {:totp, "totp", ~p"/users/log-in/totp", %{"totp" => %{"code" => code}}},
            {:attempt, "recovery_code", ~p"/users/log-in/totp/recovery",
             %{"recovery" => %{"code" => recovery}}}
          ],
          request <- [&get(&1, path), &post(&1, path, params)] do
        conn = request.(conn)
        assert redirected_to(conn) == ~p"/users/log-in"
        assert error(conn) =~ "Session expired"
        refute get_session(conn, :user_token)
        refute get_session(conn, :totp_user_id)

        assert_received {^event,
                         %{method: ^method, result: :failure, reason: :user_deactivated} = audit}

        assert %{user_id: _, email: _, request_host_claimed: _} = audit
      end
    end

    test "refuses the email code and sends no new one", %{conn: conn, user: user} do
      {:ok, _user} = Accounts.enable_email_2fa(user)
      conn = log_in(conn, user)
      assert get_session(conn, :email_2fa_user_id)
      assert_received {:email, email}
      [code] = Regex.run(~r/\d{6}/, email.text_body)
      set_active(user, false)
      flush_emails()

      for request <- [
            &get(&1, ~p"/users/log-in/email-2fa"),
            &post(&1, ~p"/users/log-in/email-2fa/resend")
          ] do
        refused = request.(conn)
        assert redirected_to(refused) == ~p"/users/log-in"
        refute get_session(refused, :email_2fa_user_id)
      end

      refute_email()

      conn = post(conn, ~p"/users/log-in/email-2fa", %{"email_2fa" => %{"code" => code}})
      assert redirected_to(conn) == ~p"/users/log-in"
      refute get_session(conn, :user_token)
    end
  end

  describe "links in an email" do
    test "a magic link stops, and a request sends none", %{conn: conn, user: user} do
      {token, _hash} = generate_user_magic_link_token(user)
      set_active(user, false)
      # A link that a request in flight stores after the deactivation.
      {late, _hash} = generate_user_magic_link_token(user)
      flush_emails()

      for token <- [token, late] do
        conn = post(conn, ~p"/users/log-in", %{"user" => %{"token" => token}})
        assert error(conn) == "The link is invalid or it has expired."
        refute get_session(conn, :user_token)
      end

      known = post(conn, ~p"/users/log-in", %{"user" => %{"email" => user.email}})
      unknown = post(conn, ~p"/users/log-in", %{"user" => %{"email" => "no@example.com"}})
      assert known.assigns.flash == unknown.assigns.flash
      assert redirected_to(known) == redirected_to(unknown)
      refute_email()
    end

    test "a password reset stops, and a request sends none", %{conn: conn, user: user} do
      set_active(user, false)

      late =
        extract_user_token(&Accounts.deliver_user_reset_password_instructions(user, &1))

      flush_emails()

      conn =
        put(conn, ~p"/users/reset-password/#{late}", %{
          "user" => %{"password" => "a new long password"}
        })

      assert error(conn) =~ "invalid or it has expired"
      refute Accounts.get_user_by_email_and_password(user.email, "a new long password")

      post(build_conn(), ~p"/users/reset-password", %{"user" => %{"email" => user.email}})
      refute_email()
    end

    test "an invitation is refused and stays unused", %{conn: conn, user: user, app: app} do
      {:ok, _invitation, token} =
        You.Invitations.create(%{email: user.email, app_id: app.id, role: "admin"})

      set_active(user, false)
      conn = post(conn, ~p"/invitations/#{token}")
      assert redirected_to(conn) == ~p"/users/log-in"
      refute get_session(conn, :user_token)
      assert You.Invitations.get_by_token(token)
    end
  end

  describe "sessions" do
    test "an earlier session and a late session stop", %{conn: conn, user: user} do
      session = Accounts.generate_user_session_token(user)
      set_active(user, false)
      late = Accounts.generate_user_session_token(user)

      for token <- [session, late] do
        refute Accounts.get_user_by_session_token(token)

        conn =
          conn |> init_test_session(user_token: token) |> get(~p"/users/dashboard")

        assert redirected_to(conn) == ~p"/users/log-in"
      end
    end

    test "an open console closes and cannot mount again", %{conn: conn, user: user} do
      {:ok, _other} = user_fixture() |> You.Admin.promote_admin()
      {:ok, admin} = You.Admin.promote_admin(user)
      page = conn |> log_in_user(admin) |> get(~p"/console/features")
      assert {:ok, _view, _html} = live(page)

      # The endpoint closes the sockets with this id at a "disconnect".
      id = get_session(page, :live_socket_id)
      assert is_binary(id)
      :ok = YouWeb.Endpoint.subscribe(id)

      set_active(user, false)
      assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
      assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
    end
  end

  describe "tokens" do
    test "an authorization code stops over HTTP and in process", context do
      %{user: user, app: app, secret: secret} = context
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)
      set_active(user, false)
      {:ok, late} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)

      for code <- [code, late] do
        assert %{"error" => "invalid_grant"} =
                 build_conn()
                 |> post(~p"/oauth/token", %{
                   grant_type: "authorization_code",
                   code: code,
                   client_id: app.slug,
                   client_secret: secret
                 })
                 |> json_response(400)

        assert {:error, :not_found} = Server.exchange_code(code)
      end
    end

    test "a refresh token stops over HTTP and in process", context do
      %{user: user, app: app, secret: secret} = context
      token = Accounts.create_refresh_token(user, ["email"], app.slug, :confidential)
      set_active(user, false)
      late = Accounts.create_refresh_token(user, ["email"], app.slug, :confidential)

      for token <- [token, late] do
        assert %{"error" => "invalid_grant"} =
                 build_conn()
                 |> post(~p"/oauth/token", %{
                   grant_type: "refresh_token",
                   refresh_token: token,
                   client_id: app.slug,
                   client_secret: secret
                 })
                 |> json_response(400)

        assert {:error, :invalid} = Server.refresh(token)
      end
    end

    test "an approved device gets no tokens", %{user: user} do
      {:ok, _app, nil} =
        You.Admin.create_app(%{
          slug: "cli",
          name: "CLI",
          callback_url: "http://127.0.0.1/cb",
          application_type: "native"
        })

      approve = fn ->
        {:ok, started} = DeviceAuthorizations.start("cli", nil)
        {:ok, request} = DeviceAuthorizations.fetch_pending(started.user_code)
        {:ok, _request} = DeviceAuthorizations.approve(request, user)
        started.device_code
      end

      before = approve.()
      set_active(user, false)
      late = approve.()

      for device_code <- [before, late] do
        assert %{"error" => "invalid_grant"} =
                 build_conn()
                 |> post(~p"/oauth/token", %{
                   grant_type: "urn:ietf:params:oauth:grant-type:device_code",
                   device_code: device_code,
                   client_id: "cli"
                 })
                 |> json_response(400)
      end
    end

    test "an earlier access token stops at each place that checks it", context do
      %{user: user, app: app, secret: secret} = context
      creds = %{email: user.email, password: valid_user_password()}
      {:ok, %{jwt: jwt}} = You.SDK.password_login(app.slug, secret, creds)

      userinfo = fn ->
        build_conn()
        |> put_req_header("authorization", "Bearer #{jwt}")
        |> get(~p"/oauth/userinfo")
      end

      introspect = fn ->
        params = %{client_id: app.slug, client_secret: secret, token: jwt}
        build_conn() |> post(~p"/oauth/introspect", params) |> json_response(200)
      end

      assert {:ok, _claims} = You.SDK.verify_token(jwt)
      assert userinfo.() |> json_response(200)
      assert %{"active" => true} = introspect.()

      set_active(user, false)
      assert {:error, :not_found} = You.SDK.verify_token(jwt)
      assert userinfo.() |> json_response(401) == %{"error" => "invalid_token"}
      assert introspect.() == %{"active" => false}
    end

    test "a service token has no user to check", %{app: app, secret: secret} do
      {:ok, %{jwt: jwt}} = Server.client_credentials(app.slug, secret)
      assert {:ok, %{"sub" => "client"}} = You.OIDC.userinfo_claims(jwt)
      assert %{"active" => true, "type" => "service"} = You.OIDC.introspect(jwt)
      assert {:error, :not_found} = You.SDK.verify_token(jwt)
    end
  end

  describe "the headless API" do
    test "refuses a correct password with a clear reason", context do
      %{conn: conn, user: user, app: app, secret: secret} = context
      {:ok, _user} = Accounts.enable_email_2fa(user)
      set_active(user, false)

      params = %{
        client_id: app.slug,
        client_secret: secret,
        email: user.email,
        password: valid_user_password()
      }

      assert %{"error" => "user_deactivated"} =
               conn |> post(~p"/api/auth/login", params) |> json_response(403)

      assert_received {:audit, %{result: :failure, reason: :user_deactivated}}
      # You.IAM.Server sends this email in its own process, so look for the code.
      refute Repo.get_by(UserToken, user_id: user.id, context: "email_2fa")

      assert %{"error" => "invalid_credentials"} =
               conn
               |> post(~p"/api/auth/login", %{params | password: "wrong"})
               |> json_response(401)
    end

    test "refuses the upgrade of a guest", %{app: app, secret: secret} do
      You.Settings.set(:feature_guest_login, true)
      on_exit(fn -> You.Settings.set(:feature_guest_login, false) end)

      {:ok, %{user_id: id, jwt: jwt}} = Server.guest_login(app.slug, secret)
      set_active(%{id: id}, false)
      params = %{email: unique_user_email(), password: valid_user_password()}

      assert {:error, :invalid_token} = Server.upgrade_guest(app.slug, secret, jwt, params)
    end
  end

  describe "SCIM" do
    test "active: true gives access back with the same credentials", %{conn: conn, user: user} do
      {:ok, passkey} =
        Accounts.register_passkey(user, %{
          credential_id: "credential",
          public_key: %{1 => 2},
          sign_count: 0
        })

      set_active(user, false)
      set_active(user, true)

      assert conn |> log_in(user) |> get_session(:user_token)
      assert [%{id: id}] = Accounts.list_user_passkeys(user)
      assert id == passkey.id
    end

    test "create obeys active: false", %{conn: conn} do
      email = unique_user_email()
      flush_emails()

      assert %{"active" => false, "id" => id} =
               scim(:post, "", %{"userName" => email, "active" => false}) |> json_response(201)

      post(conn, ~p"/users/log-in", %{"user" => %{"email" => email}})
      refute_email()
      set_active(%{id: id}, true)
      post(conn, ~p"/users/log-in", %{"user" => %{"email" => email}})
      assert_received {:email, _email}
    end

    test "a user who never confirmed shows active: false and can log in", %{conn: conn} do
      user = unconfirmed_user_fixture()
      assert %{"active" => false} = scim(:get, "/#{user.id}", %{}) |> json_response(200)

      {token, _hash} = generate_user_magic_link_token(user)
      conn = post(conn, ~p"/users/log-in", %{"user" => %{"token" => token}})
      assert get_session(conn, :user_token)
      assert %{"active" => true} = scim(:get, "/#{user.id}", %{}) |> json_response(200)
    end

    test "active: false also refuses a user who never confirmed", %{conn: conn} do
      user = unconfirmed_user_fixture()
      set_active(user, false)
      {token, _hash} = generate_user_magic_link_token(user)

      conn = post(conn, ~p"/users/log-in", %{"user" => %{"token" => token}})
      refute get_session(conn, :user_token)
    end

    test "the list and the filter show the state", %{user: user} do
      other = user_fixture()
      set_active(user, false)

      %{"Resources" => resources} = scim(:get, "", %{}) |> json_response(200)
      active = Map.new(resources, &{&1["id"], &1["active"]})
      assert active[user.id] == false
      assert active[other.id] == true

      filter = %{"filter" => ~s(userName eq "#{user.email}")}

      assert %{"Resources" => [%{"active" => false}]} =
               scim(:get, "", filter) |> json_response(200)
    end

    test "PATCH accepts Operations with the SCIM media type", %{conn: conn, user: user} do
      body =
        Jason.encode!(%{
          "schemas" => ["urn:ietf:params:scim:api:messages:2.0:PatchOp"],
          "Operations" => [%{"op" => "Replace", "path" => "active", "value" => "False"}]
        })

      assert %{"active" => false} =
               build_conn()
               |> put_req_header("authorization", "Bearer test-scim-token")
               |> put_req_header("accept", "application/scim+json")
               |> put_req_header("content-type", "application/scim+json")
               |> patch("/scim/v2/Users/#{user.id}", body)
               |> json_response(200)

      assert conn |> log_in(user) |> error() =~ @notice
    end

    test "a bad request is a 400 with a scimType and changes nothing", %{user: user} do
      path = "/#{user.id}"

      operations = [
        %{"op" => "replace", "path" => "userName", "value" => "new@example.com"},
        %{"op" => "replace", "path" => "active", "value" => "no"}
      ]

      for {method, path, body} <- [
            {:patch, path, %{"Operations" => operations}},
            {:patch, path, %{"userName" => "new@example.com", "active" => "no"}},
            {:put, path, %{"userName" => "new@example.com", "active" => 1}},
            {:post, "", %{"userName" => "new@example.com", "active" => "no"}}
          ] do
        assert %{"status" => "400", "scimType" => "invalidValue", "detail" => _} =
                 scim(method, path, body) |> json_response(400)
      end

      assert Repo.get!(User, user.id).email == user.email
      refute Repo.get_by(User, email: "new@example.com")
    end

    test "does not deactivate the last admin who can log in", %{user: user} do
      Repo.update_all(User, set: [is_admin: false])
      {:ok, admin} = You.Admin.promote_admin(user)
      {:ok, other} = user_fixture() |> You.Admin.promote_admin()
      {:ok, erased} = user_fixture() |> You.Admin.promote_admin()
      {:ok, _erased} = Accounts.anonymize_user(erased)
      session = Accounts.generate_user_session_token(admin)
      page = build_conn() |> init_test_session(user_token: session) |> get(~p"/users/settings")
      :ok = page |> get_session(:live_socket_id) |> YouWeb.Endpoint.subscribe()

      set_active(other, false)

      assert %{"detail" => detail} =
               scim(:patch, "/#{admin.id}", %{
                 "active" => false,
                 "userName" => "new@example.com"
               })
               |> json_response(409)

      assert detail =~ "last admin"
      assert Accounts.get_user_by_session_token(session)
      assert Repo.get!(User, admin.id).email == admin.email
      refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}
    end
  end
end

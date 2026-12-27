defmodule YouWeb.WebAuthnControllerTest do
  use YouWeb.ConnCase, async: false

  # The flags of the authenticator data in an assertion.
  @user_present 0b00000001
  @user_verified 0b00000101

  # So long that no window ends in the middle of a rate limit test.
  @window :timer.hours(24 * 365)

  # Hiding the passkey button is not gating: the endpoints are reachable
  # directly, so they have to reject a disabled method themselves. These cover
  # the three states — no app in flight, an app that allows passkeys, and each
  # of the two switches that can turn them off.
  describe "passkey authentication gating" do
    setup do
      {:ok, app, _secret} =
        You.Admin.create_app(%{
          slug: "pk-gate",
          name: "Passkey Gate",
          callback_url: "https://pk-gate.example.com/cb"
        })

      %{app: app}
    end

    defp start_authentication(conn, callback_url \\ nil) do
      conn
      |> init_test_session(callback_url: callback_url)
      |> post(~p"/users/log-in/passkey/start", %{})
    end

    test "a plain sign-in with no app in flight is allowed", %{conn: conn} do
      assert %{"publicKey" => %{"challenge" => _}} =
               conn |> start_authentication() |> json_response(200)
    end

    test "an app that follows the instance is allowed", %{conn: conn, app: app} do
      assert app.enabled_methods == nil

      assert %{"publicKey" => %{"challenge" => _}} =
               conn |> start_authentication(app.callback_url) |> json_response(200)
    end

    test "an app that pins passkey among its methods is allowed", %{conn: conn, app: app} do
      {:ok, app} = You.Admin.update_app(app, %{"enabled_methods" => ["password", "passkey"]})

      assert %{"publicKey" => %{"challenge" => _}} =
               conn |> start_authentication(app.callback_url) |> json_response(200)
    end

    test "an app that omits passkey is refused", %{conn: conn, app: app} do
      {:ok, app} = You.Admin.update_app(app, %{"enabled_methods" => ["password"]})

      assert %{"error" => error} =
               conn |> start_authentication(app.callback_url) |> json_response(403)

      assert error =~ "not available"
    end

    test "a disabled instance feature refuses even an app that allows passkeys", %{
      conn: conn,
      app: app
    } do
      {:ok, app} = You.Admin.update_app(app, %{"enabled_methods" => ["password", "passkey"]})

      You.Settings.set(:feature_passkeys, false)
      on_exit(fn -> You.Settings.set(:feature_passkeys, true) end)

      assert %{"error" => _} =
               conn |> start_authentication(app.callback_url) |> json_response(403)
    end

    test "a disabled instance feature refuses a plain sign-in too", %{conn: conn} do
      You.Settings.set(:feature_passkeys, false)
      on_exit(fn -> You.Settings.set(:feature_passkeys, true) end)

      assert %{"error" => _} = conn |> start_authentication() |> json_response(403)
    end

    test "finish is gated as well as start", %{conn: conn, app: app} do
      {:ok, app} = You.Admin.update_app(app, %{"enabled_methods" => ["password"]})

      conn =
        conn
        |> init_test_session(callback_url: app.callback_url)
        |> post(~p"/users/log-in/passkey/finish", %{})

      assert %{"error" => error} = json_response(conn, 403)
      assert error =~ "not available"
    end
  end

  # config/test.exs pins the WebAuthn RP ID to "example.com". The default
  # ConnTest host ("www.example.com") is a subdomain of it, which is what the
  # rest of this file's requests exercise — the canonical, qualifying host.
  # These cover the boundary: a host outside the RP ID's zone is refused
  # rather than served a mismatched ceremony.
  describe "passkey availability by host" do
    test "a host under the configured RP ID is offered passkeys", %{conn: conn} do
      conn = %{conn | host: "demo.example.com"}

      assert %{"publicKey" => %{"challenge" => _}} =
               conn
               |> init_test_session(callback_url: nil)
               |> post(~p"/users/log-in/passkey/start", %{})
               |> json_response(200)
    end

    test "a host outside the configured RP ID's zone is refused", %{conn: conn} do
      conn = %{conn | host: "example.org"}

      assert %{"error" => error} =
               conn
               |> init_test_session(callback_url: nil)
               |> post(~p"/users/log-in/passkey/start", %{})
               |> json_response(403)

      assert error =~ "not available"
    end
  end

  # start_registration/2 and finish_registration/2 are behind
  # :require_authenticated_user, so these need a signed-in user rather than
  # the bare conn the authentication tests above use.
  describe "passkey registration gating" do
    setup :register_and_log_in_user

    test "start is refused on a host outside the configured RP ID's zone", %{conn: conn} do
      conn = %{conn | host: "example.org"}

      assert %{"error" => error} =
               conn
               |> post(~p"/users/settings/passkeys/register/start", %{})
               |> json_response(403)

      assert error =~ "not available"
    end

    test "finish is refused on a host outside the configured RP ID's zone", %{conn: conn} do
      conn = %{conn | host: "example.org"}

      assert %{"error" => error} =
               conn
               |> post(~p"/users/settings/passkeys/register/finish", %{})
               |> json_response(403)

      assert error =~ "not available"
    end

    test "start is offered on a host under the configured RP ID", %{conn: conn} do
      conn = %{conn | host: "demo.example.com"}

      assert %{"publicKey" => %{"challenge" => _}} =
               conn
               |> post(~p"/users/settings/passkeys/register/start", %{})
               |> json_response(200)
    end

    test "a disabled instance feature refuses start on the canonical host too", %{conn: conn} do
      You.Settings.set(:feature_passkeys, false)
      on_exit(fn -> You.Settings.set(:feature_passkeys, true) end)

      assert %{"error" => _} =
               conn
               |> post(~p"/users/settings/passkeys/register/start", %{})
               |> json_response(403)
    end

    # /users/settings/passkeys manages the account's own credentials, not a
    # login for any particular app — an app the user merely arrived through
    # (its callback_url left over in session) restricting itself to
    # ["password"] must not block adding a passkey to the account.
    test "an in-flight app restricted to password does not block enrollment", %{conn: conn} do
      {:ok, app, _secret} =
        You.Admin.create_app(%{
          slug: "pw-only-enrollment",
          name: "Password Only",
          callback_url: "https://pw-only.example.com/cb"
        })

      {:ok, app} = You.Admin.update_app(app, %{"enabled_methods" => ["password"]})
      refute "passkey" in YouWeb.AuthMethods.enabled_methods(app, conn.host)

      conn = init_test_session(conn, callback_url: app.callback_url)

      assert %{"publicKey" => %{"challenge" => _}} =
               conn
               |> post(~p"/users/settings/passkeys/register/start", %{})
               |> json_response(200)
    end
  end

  # The management page (view/remove) is not host-restricted — only adding a
  # new passkey is, since that's the part a non-qualifying host can't
  # actually complete.
  describe "passkey settings page" do
    setup :register_and_log_in_user

    test "offers Add passkey on a host under the configured RP ID", %{conn: conn} do
      conn = %{conn | host: "demo.example.com"}

      html = conn |> get(~p"/users/settings/passkeys") |> html_response(200)

      assert html =~ ~s(id="register-passkey")
    end

    test "omits Add passkey, with an explanation naming the hostname, on a non-qualifying host",
         %{conn: conn} do
      conn = %{conn | host: "example.org"}

      html = conn |> get(~p"/users/settings/passkeys") |> html_response(200)

      refute html =~ ~s(id="register-passkey")
      assert html =~ "isn't available on this hostname"
    end

    # The hostname copy is wrong advice when the real cause is the instance
    # switch — the user is already on a qualifying host, and re-visiting it
    # changes nothing. Each cause gets its own message.
    test "omits Add passkey, with a different explanation, when the feature is off", %{
      conn: conn
    } do
      You.Settings.set(:feature_passkeys, false)
      on_exit(fn -> You.Settings.set(:feature_passkeys, true) end)

      html = conn |> get(~p"/users/settings/passkeys") |> html_response(200)

      refute html =~ ~s(id="register-passkey")
      refute html =~ "isn't available on this hostname"
      assert html =~ "turned off for this instance"
    end

    test "still lists and allows managing existing passkeys on a non-qualifying host", %{
      conn: conn,
      user: user
    } do
      {:ok, passkey} =
        You.Accounts.register_passkey(user, %{
          credential_id: :crypto.strong_rand_bytes(16),
          public_key: %{1 => 2, 3 => -7, -1 => 1, -2 => <<0::256>>, -3 => <<0::256>>},
          sign_count: 0,
          label: "Existing key"
        })

      conn = %{conn | host: "example.org"}

      html = conn |> get(~p"/users/settings/passkeys") |> html_response(200)

      assert html =~ "Existing key"
      assert html =~ ~p"/users/settings/passkeys/#{passkey.id}"
    end
  end

  # assets/js/webauthn.js sends these headers. A test without them passes the
  # `accepts` plug for each format, so it cannot find a 406.
  describe "requests with the headers of the browser code" do
    setup :register_and_log_in_user

    setup %{conn: conn} do
      %{conn: from_browser(conn), anonymous: from_browser(build_conn())}
    end

    test "a user registers a passkey and logs in with it", %{conn: conn, anonymous: anonymous} do
      {public_key, private_key} = :crypto.generate_key(:ecdh, :secp256r1)
      credential_id = :crypto.strong_rand_bytes(16)

      conn = post(conn, ~p"/users/settings/passkeys/register/start")
      assert %{"publicKey" => %{"challenge" => challenge} = options} = json_response(conn, 200)
      assert options["authenticatorSelection"]["residentKey"] == "required"

      conn =
        post(
          recycle_browser(conn),
          ~p"/users/settings/passkeys/register/finish",
          Jason.encode!(attestation(credential_id, public_key, challenge))
        )

      assert %{"success" => true} = json_response(conn, 200)

      conn = log_in_with_passkey(anonymous, credential_id, private_key)

      assert json_response(conn, 200) == %{"redirect" => YouWeb.UserAuth.account_path()}
      assert get_session(conn, :user_token)
    end

    test "a log in for an app goes to the callback, as a password log in does", %{
      user: user,
      anonymous: anonymous
    } do
      app = create_app(%{callback_url: "https://pk-flow.example.com/cb"})
      session = [callback_url: app.callback_url, state: "st1", user_return_to: "/device"]
      conn = log_in_for(anonymous, user, session)

      assert %{"redirect" => callback} = json_response(conn, 200)
      assert callback =~ ~r{^https://pk-flow\.example\.com/cb\?code=.+&state=st1$}
      assert get_session(conn, :user_token)
      refute get_session(conn, :callback_url)
    end

    test "a log in for a native app goes to the consent page", %{user: user, anonymous: anonymous} do
      create_app(%{callback_url: "http://127.0.0.1/cb", application_type: "native"})

      conn =
        log_in_for(anonymous, user,
          callback_url: "http://127.0.0.1:53682/cb",
          code_challenge: "challenge"
        )

      assert %{"redirect" => "/users/log-in?" <> query} = json_response(conn, 200)

      assert URI.decode_query(query) == %{
               "callback_url" => "http://127.0.0.1:53682/cb",
               "code_challenge" => "challenge"
             }

      assert get_session(conn, :user_token)
    end

    test "a log in for a native app without PKCE gives the error to the app", %{
      user: user,
      anonymous: anonymous
    } do
      create_app(%{callback_url: "http://127.0.0.1/cb", application_type: "native"})
      session = [callback_url: "http://127.0.0.1:53682/cb", state: "st1"]
      conn = log_in_for(anonymous, user, session)

      assert %{"redirect" => location} = json_response(conn, 200)
      assert location =~ ~r{^http://127\.0\.0\.1:53682/cb\?error=invalid_request&.+&state=st1$}
      refute get_session(conn, :user_token)
    end

    test "a log in never leaves You for a callback that no app registered", %{
      user: user,
      anonymous: anonymous
    } do
      conn = log_in_for(anonymous, user, callback_url: "https://unknown.example.com/cb")
      assert json_response(conn, 200) == %{"redirect" => YouWeb.UserAuth.account_path()}
    end

    test "a log in goes back to the stored page, always on You", %{
      user: user,
      anonymous: anonymous
    } do
      for stored <- ["/users/settings?a=1", "//users/settings?a=1"] do
        conn = log_in_for(anonymous, user, user_return_to: stored)
        assert json_response(conn, 200) == %{"redirect" => "/users/settings?a=1"}
      end
    end

    @tag :capture_log
    test "a registration refuses malformed input", %{conn: conn} do
      {public_key, _private_key} = :crypto.generate_key(:ecdh, :secp256r1)
      valid = attestation("id", public_key, "challenge")

      malformed = [
        %{valid | response: "x"},
        %{valid | rawId: 1},
        put_in(valid.response.attestationObject, encode("x")),
        put_in(valid.response.clientDataJSON, encode("{}"))
      ]

      for body <- malformed do
        started = post(conn, ~p"/users/settings/passkeys/register/start")
        path = ~p"/users/settings/passkeys/register/finish"
        finished = post(recycle_browser(started), path, Jason.encode!(body))
        assert %{"error" => "Registration failed"} = json_response(finished, 400)
      end
    end

    test "each route refuses a request without a CSRF token", %{conn: conn} do
      conn = put_private(conn, :plug_skip_csrf_protection, false)

      for path <- [
            ~p"/users/settings/passkeys/register/start",
            ~p"/users/settings/passkeys/register/finish",
            ~p"/users/log-in/passkey/start",
            ~p"/users/log-in/passkey/finish"
          ] do
        assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn -> post(conn, path, "{}") end
      end
    end

    test "the log in routes share a rate limit of their own and answer in JSON", %{
      anonymous: anonymous
    } do
      limit(%{passkey_login: {2, @window}, login: {1, @window}})

      assert anonymous |> post(~p"/users/log-in/passkey/start", "{}") |> json_response(200)
      assert anonymous |> post(~p"/users/log-in/passkey/finish", "{}") |> json_response(400)

      for path <- [~p"/users/log-in/passkey/start", ~p"/users/log-in/passkey/finish"] do
        conn = post(anonymous, path, "{}")
        assert json_response(conn, 429) == %{"error" => "rate_limited"}
        assert [_] = get_resp_header(conn, "retry-after")
      end

      # The budget of the password log in is still full.
      params = %{"user" => %{"email" => "no-one@example.com", "password" => "wrong"}}
      assert build_conn() |> post(~p"/users/log-in", params) |> html_response(200)
    end

    test "the registration routes share a rate limit of their own", %{conn: conn} do
      limit(%{passkey_registration: {1, @window}})
      assert conn |> post(~p"/users/settings/passkeys/register/start") |> json_response(200)

      for path <- [
            ~p"/users/settings/passkeys/register/start",
            ~p"/users/settings/passkeys/register/finish"
          ] do
        assert conn |> post(path, "{}") |> json_response(429) == %{"error" => "rate_limited"}
      end

      assert conn |> post(~p"/users/log-in/passkey/start", "{}") |> json_response(200)
    end

    test "the responses keep the secure browser headers", %{anonymous: anonymous} do
      conn = post(anonymous, ~p"/users/log-in/passkey/start", "{}")

      assert json_response(conn, 200)
      assert [_] = get_resp_header(conn, "content-security-policy")
      assert ["nosniff"] = get_resp_header(conn, "x-content-type-options")
    end
  end

  describe "audit events" do
    setup :register_and_log_in_user

    setup %{conn: conn} do
      audit_events()
      %{conn: from_browser(conn), anonymous: from_browser(build_conn())}
    end

    test "a log in", %{user: user, anonymous: anonymous} do
      {credential_id, private_key} = add_passkey(user)
      assert_receive {[:account, :update], _added}

      assert anonymous |> log_in_with_passkey(credential_id, private_key) |> json_response(200)

      assert_receive {[:login, :attempt], event}

      assert event == %{
               user_id: user.id,
               email: user.email,
               method: "passkey",
               result: :success,
               request_host_claimed: "www.example.com"
             }

      refute_received {[:login, :attempt], _event}
    end

    test "a log in with a wrong signature", %{user: user, anonymous: anonymous} do
      {credential_id, _private_key} = add_passkey(user)
      {_public_key, other_key} = :crypto.generate_key(:ecdh, :secp256r1)

      conn = log_in_with_passkey(anonymous, credential_id, other_key)
      assert %{"error" => "Authentication failed"} = json_response(conn, 401)
      refute get_session(conn, :user_token)

      assert_receive {[:login, :attempt], event}

      assert event == %{
               user_id: user.id,
               email: user.email,
               method: "passkey",
               result: :failure,
               reason: :verification_failed,
               request_host_claimed: "www.example.com"
             }
    end

    test "a log in with an unknown passkey", %{anonymous: anonymous} do
      {_public_key, private_key} = :crypto.generate_key(:ecdh, :secp256r1)
      conn = log_in_with_passkey(anonymous, "unknown", private_key)
      assert %{"error" => "Authentication failed"} = json_response(conn, 401)

      assert_receive {[:login, :attempt], event}

      assert event == %{
               method: "passkey",
               result: :failure,
               reason: :unknown_credential,
               request_host_claimed: "www.example.com"
             }
    end

    test "a log in to an anonymized account", %{user: user, anonymous: anonymous} do
      # Before this version, anonymize_user/1 kept the passkeys.
      {:ok, user} = You.Accounts.anonymize_user(user)
      {credential_id, private_key} = add_passkey(user)

      conn = log_in_with_passkey(anonymous, credential_id, private_key)
      assert %{"error" => "Authentication failed"} = json_response(conn, 401)
      refute get_session(conn, :user_token)

      assert_receive {[:login, :attempt], %{result: :failure, reason: :user_anonymized}}
    end

    test "a log in to a deactivated account", %{user: user, anonymous: anonymous} do
      {credential_id, private_key} = add_passkey(user)
      {_public_key, other_key} = :crypto.generate_key(:ecdh, :secp256r1)
      {:ok, user} = You.Accounts.deactivate_user(user)

      # A wrong signature gets the usual answer, so it shows nothing.
      conn = log_in_with_passkey(anonymous, credential_id, other_key)
      assert %{"error" => "Authentication failed"} = json_response(conn, 401)
      assert_receive {[:login, :attempt], %{result: :failure, reason: :verification_failed}}

      conn = log_in_with_passkey(anonymous, credential_id, private_key)
      assert json_response(conn, 401) == %{"error" => "This account is deactivated."}
      refute get_session(conn, :user_token)
      assert_receive {[:login, :attempt], %{result: :failure, reason: :user_deactivated}}

      {:ok, _user} = You.Accounts.reactivate_user(user)
      conn = log_in_with_passkey(anonymous, credential_id, private_key, @user_verified, 2)
      assert json_response(conn, 200)
      assert get_session(conn, :user_token)
    end

    test "a log in without a challenge", %{anonymous: anonymous} do
      conn = post(anonymous, ~p"/users/log-in/passkey/finish", "{}")

      assert %{"error" => "This passkey request is no longer valid" <> _} =
               json_response(conn, 400)

      assert_receive {[:login, :attempt], %{result: :failure, reason: :no_challenge}}
    end

    @tag :capture_log
    test "a log in with malformed input", %{user: user, anonymous: anonymous} do
      {credential_id, private_key} = add_passkey(user)
      valid = assertion(credential_id, private_key, "challenge", @user_verified)
      challenge_json = Jason.encode!(%{type: "webauthn.get", challenge: 1})

      malformed = [
        %{valid | response: "x"},
        %{valid | response: ["x"]},
        %{valid | rawId: 1},
        %{valid | rawId: %{}},
        put_in(valid.response.signature, 1),
        put_in(valid.response.signature, encode("x")),
        put_in(valid.response.authenticatorData, encode("x")),
        put_in(valid.response.clientDataJSON, encode("{}")),
        put_in(valid.response.clientDataJSON, encode("[]")),
        put_in(valid.response.clientDataJSON, encode(challenge_json))
      ]

      for body <- malformed do
        conn = post(anonymous, ~p"/users/log-in/passkey/start", "{}")
        path = ~p"/users/log-in/passkey/finish"
        conn = post(recycle_browser(conn), path, Jason.encode!(body))

        assert %{"error" => "Authentication failed"} = json_response(conn, 401)
        assert_receive {[:login, :attempt], %{result: :failure, reason: reason}}
        assert is_atom(reason)
      end
    end

    test "a user adds and removes a passkey", %{conn: conn, user: user} do
      add_passkey(user)
      assert_receive {[:account, :update], added}
      assert added == %{user_id: user.id, action: "add_passkey"}

      [passkey] = You.Accounts.list_user_passkeys(user)
      path = ~p"/users/settings/passkeys/#{passkey.id}"
      html = put_req_header(conn, "accept", "text/html")

      assert html |> delete(path) |> redirected_to() == ~p"/users/settings/passkeys"
      assert_receive {[:account, :update], removed}
      assert removed == %{user_id: user.id, action: "remove_passkey"}

      delete(html, path)
      refute_received {[:account, :update], _event}
    end
  end

  # A passkey stands alone because the authenticator verifies the user. A
  # security key without a PIN proves possession only.
  describe "a log in without user verification" do
    setup do
      user = You.AccountsFixtures.user_fixture()
      {credential_id, private_key} = add_passkey(user)
      %{user: user, log_in: &log_in_with_passkey(&1, credential_id, private_key, &2)}
    end

    test "meets the TOTP of the account, then goes back to the app", %{
      conn: conn,
      user: user,
      log_in: log_in
    } do
      # A recovery code does not depend on the clock, as a TOTP code does.
      {:ok, setup} = You.Accounts.generate_totp_setup(user)
      {:ok, user} = setup.user |> Ecto.Changeset.change(totp_enabled: true) |> You.Repo.update()
      {:ok, [code | _]} = You.Accounts.regenerate_recovery_codes(user)

      {:ok, app, _secret} =
        You.Admin.create_app(%{
          slug: "pk-totp",
          name: "Passkey TOTP",
          callback_url: "https://pk-totp.example.com/cb"
        })

      conn =
        conn
        |> init_test_session(callback_url: app.callback_url)
        |> from_browser()
        |> log_in.(@user_present)

      assert json_response(conn, 200) == %{"redirect" => ~p"/users/log-in/totp"}
      refute get_session(conn, :user_token)

      conn = conn |> recycle() |> put_req_header("accept", "text/html")
      conn = post(conn, ~p"/users/log-in/totp/recovery", %{"recovery" => %{"code" => code}})
      assert redirected_to(conn) =~ "https://pk-totp.example.com/cb?code="
    end

    test "meets the emailed code of the account", %{conn: conn, user: user, log_in: log_in} do
      {:ok, _user} = You.Accounts.enable_email_2fa(user)
      conn = conn |> from_browser() |> log_in.(@user_present)

      assert json_response(conn, 200) == %{"redirect" => ~p"/users/log-in/email-2fa"}
      refute get_session(conn, :user_token)
    end

    test "is complete when the account has no second factor", %{conn: conn, log_in: log_in} do
      conn = conn |> from_browser() |> log_in.(@user_present)
      assert get_session(conn, :user_token)
    end

    test "is not the rule: a verified user meets no second factor", %{
      conn: conn,
      user: user,
      log_in: log_in
    } do
      {:ok, _user} = You.Accounts.enable_email_2fa(user)
      conn = conn |> from_browser() |> log_in.(@user_verified)
      assert get_session(conn, :user_token)
    end
  end

  describe "a challenge" do
    setup :register_and_log_in_user

    setup %{conn: conn} do
      %{conn: from_browser(conn), anonymous: from_browser(build_conn())}
    end

    test "of a log in is valid one time", %{user: user, anonymous: anonymous} do
      {credential_id, private_key} = add_passkey(user)
      {started, challenge} = start(anonymous, ~p"/users/log-in/passkey/start")
      # A synced passkey sends 0 each time, so its sign count refuses nothing.
      body = assertion(credential_id, private_key, challenge, @user_verified, 0)

      assert started |> finish_log_in(body) |> json_response(200)

      again = finish_log_in(started, body)
      assert %{"error" => _} = json_response(again, 400)
      refute get_session(again, :user_token)
    end

    test "of a log in is used up by an answer that fails", %{user: user, anonymous: anonymous} do
      {credential_id, private_key} = add_passkey(user)
      {started, challenge} = start(anonymous, ~p"/users/log-in/passkey/start")
      body = assertion(credential_id, private_key, challenge, @user_verified, 0)

      assert started |> finish_log_in(%{body | rawId: "eA"}) |> json_response(401)
      assert started |> finish_log_in(body) |> json_response(400)
    end

    test "of a registration is valid one time", %{conn: conn, user: user} do
      {started, challenge} = start(conn, ~p"/users/settings/passkeys/register/start")

      [first, second] =
        for id <- ["first", "second"] do
          {public_key, _private_key} = :crypto.generate_key(:ecdh, :secp256r1)

          started
          |> recycle_browser()
          |> post(
            ~p"/users/settings/passkeys/register/finish",
            Jason.encode!(attestation(id, public_key, challenge))
          )
        end

      assert json_response(first, 200)
      assert %{"error" => _} = json_response(second, 400)
      assert [%{credential_id: "first"}] = You.Accounts.list_user_passkeys(user)
    end
  end

  describe "the sign count" do
    setup do
      user = You.AccountsFixtures.user_fixture()
      {credential_id, private_key} = add_passkey(user)

      log_in = fn count ->
        build_conn()
        |> from_browser()
        |> log_in_with_passkey(credential_id, private_key, @user_verified, count)
      end

      %{log_in: log_in}
    end

    test "can stay 0", %{log_in: log_in} do
      assert json_response(log_in.(0), 200)
      assert json_response(log_in.(0), 200)
    end

    test "must go up when it is not 0", %{log_in: log_in} do
      assert json_response(log_in.(5), 200)

      conn = log_in.(5)
      assert %{"error" => "Authentication failed"} = json_response(conn, 401)
      refute get_session(conn, :user_token)
    end
  end

  describe "start of a log in" do
    test "gives the same answer for each email", %{conn: conn} do
      without = You.AccountsFixtures.user_fixture()
      with_passkey = You.AccountsFixtures.user_fixture()
      add_passkey(with_passkey)

      answers =
        for body <- [
              %{},
              %{email: "no-one@example.com"},
              %{email: without.email},
              %{email: with_passkey.email}
            ] do
          conn = conn |> from_browser() |> post(~p"/users/log-in/passkey/start", body)
          assert %{"publicKey" => options} = json_response(conn, 200)
          {challenge, options} = Map.pop!(options, "challenge")
          assert byte_size(challenge) == 43
          options
        end

      assert [%{"allowCredentials" => []}] = Enum.uniq(answers)
    end

    test "works for an account with many passkeys", %{conn: conn} do
      user = You.AccountsFixtures.user_fixture()
      [{credential_id, private_key} | _] = for _ <- 1..30, do: add_passkey(user)
      conn = from_browser(conn)

      started = post(conn, ~p"/users/log-in/passkey/start", Jason.encode!(%{email: user.email}))
      %{"publicKey" => %{"challenge" => challenge}} = json_response(started, 200)
      body = assertion(credential_id, private_key, challenge, @user_verified, 1)

      assert started |> finish_log_in(body) |> json_response(200)
    end
  end

  describe "a log in that is not recent" do
    setup :register_and_log_in_user

    @describetag token_authenticated_at: DateTime.add(DateTime.utc_now(:second), -11, :minute)

    test "goes to the log in page, then back to the passkeys page", %{conn: conn, user: user} do
      conn = get(conn, ~p"/users/settings/passkeys")
      assert redirected_to(conn) == ~p"/users/log-in"

      html = conn |> recycle() |> get(~p"/users/log-in") |> html_response(200)
      assert html =~ ~s(id="passkey-login")

      {credential_id, private_key} = add_passkey(user)
      conn = conn |> recycle_browser() |> log_in_with_passkey(credential_id, private_key)
      assert json_response(conn, 200) == %{"redirect" => ~p"/users/settings/passkeys"}

      conn = conn |> recycle() |> put_req_header("accept", "text/html")
      conn = get(conn, ~p"/users/settings/passkeys")
      assert html_response(conn, 200)
      refute get_session(conn, :user_return_to)
    end

    test "removes no passkey", %{conn: conn, user: user} do
      add_passkey(user)
      [passkey] = You.Accounts.list_user_passkeys(user)

      conn = delete(conn, ~p"/users/settings/passkeys/#{passkey.id}")
      assert redirected_to(conn) == ~p"/users/log-in"
      assert get_session(conn, :user_return_to) == ~p"/users/settings/passkeys"
      assert [_] = You.Accounts.list_user_passkeys(user)
    end

    test "starts no registration and tells the page", %{conn: conn} do
      conn = conn |> from_browser() |> post(~p"/users/settings/passkeys/register/start", "{}")
      assert %{"error" => _, "reauthenticate" => true} = json_response(conn, 403)
      refute get_session(conn, :webauthn_challenge)
    end
  end

  describe "a registration that started with a recent log in" do
    setup :register_and_log_in_user

    setup %{conn: conn} do
      {started, challenge} =
        start(from_browser(conn), ~p"/users/settings/passkeys/register/start")

      {public_key, _private_key} = :crypto.generate_key(:ecdh, :secp256r1)
      %{started: started, body: Jason.encode!(attestation("id", public_key, challenge))}
    end

    test "can finish when the log in is no longer recent", %{started: started, body: body} do
      You.AccountsFixtures.override_token_authenticated_at(
        get_session(started, :user_token),
        DateTime.add(DateTime.utc_now(:second), -11, :minute)
      )

      conn = recycle_browser(started)

      assert conn
             |> post(~p"/users/settings/passkeys/register/finish", body)
             |> json_response(200)
    end

    test "cannot finish after a log in as another user", %{started: started, body: body} do
      other = You.AccountsFixtures.set_password(You.AccountsFixtures.user_fixture())
      password = You.AccountsFixtures.valid_user_password()

      conn =
        started
        |> recycle()
        |> put_req_header("accept", "text/html")
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(~p"/users/log-in", %{"user" => %{"email" => other.email, "password" => password}})

      assert redirected_to(conn)
      conn = conn |> recycle_browser() |> post(~p"/users/settings/passkeys/register/finish", body)
      assert json_response(conn, 400)
      assert You.Accounts.list_user_passkeys(other) == []
    end
  end

  defp start(conn, path) do
    conn = post(conn, path, "{}")
    %{"publicKey" => %{"challenge" => challenge}} = json_response(conn, 200)
    {conn, challenge}
  end

  defp finish_log_in(started, body) do
    post(recycle_browser(started), ~p"/users/log-in/passkey/finish", Jason.encode!(body))
  end

  defp create_app(attrs) do
    {:ok, app, _secret} =
      You.Admin.create_app(Map.merge(%{slug: "pk-flow", name: "Passkey Flow"}, attrs))

    app
  end

  defp log_in_for(conn, user, session) do
    {credential_id, private_key} = add_passkey(user)
    conn |> init_test_session(session) |> log_in_with_passkey(credential_id, private_key)
  end

  defp audit_events do
    test_pid = self()
    handler_id = "passkey-audit-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler_id,
      [[:you, :audit, :login, :attempt], [:you, :audit, :account, :update]],
      fn [:you, :audit | event], _measurements, metadata, _config ->
        send(test_pid, {event, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp add_passkey(user) do
    {<<4, x::binary-32, y::binary-32>>, private_key} = :crypto.generate_key(:ecdh, :secp256r1)
    credential_id = :crypto.strong_rand_bytes(16)

    {:ok, _passkey} =
      You.Accounts.register_passkey(user, %{
        credential_id: credential_id,
        public_key: %{1 => 2, 3 => -7, -1 => 1, -2 => x, -3 => y},
        sign_count: 0
      })

    {credential_id, private_key}
  end

  defp limit(limits) do
    original = Application.get_env(:you, YouWeb.RateLimit)
    Application.put_env(:you, YouWeb.RateLimit, limits)
    :ets.delete_all_objects(YouWeb.RateLimit)

    on_exit(fn ->
      Application.put_env(:you, YouWeb.RateLimit, original)
      :ets.delete_all_objects(YouWeb.RateLimit)
    end)
  end

  defp from_browser(conn) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp log_in_with_passkey(conn, credential_id, private_key, flags \\ @user_verified, count \\ 1) do
    {conn, challenge} = start(conn, ~p"/users/log-in/passkey/start")
    finish_log_in(conn, assertion(credential_id, private_key, challenge, flags, count))
  end

  defp recycle_browser(conn), do: conn |> recycle() |> from_browser()

  defp attestation(credential_id, <<4, x::binary-32, y::binary-32>>, challenge) do
    cose_key = %{
      1 => 2,
      3 => -7,
      -1 => 1,
      -2 => %CBOR.Tag{tag: :bytes, value: x},
      -3 => %CBOR.Tag{tag: :bytes, value: y}
    }

    # Flags: user present, user verified, attested credential data included.
    auth_data =
      :crypto.hash(:sha256, "example.com") <>
        <<0b01000101, 0::32, 0::128, byte_size(credential_id)::16>> <>
        credential_id <> CBOR.encode(cose_key)

    attestation_object =
      CBOR.encode(%{
        "fmt" => "none",
        "attStmt" => %{},
        "authData" => %CBOR.Tag{tag: :bytes, value: auth_data}
      })

    credential(credential_id, %{
      attestationObject: encode(attestation_object),
      clientDataJSON: encode(client_data("webauthn.create", challenge))
    })
  end

  defp assertion(credential_id, private_key, challenge, flags, count \\ 1) do
    client_data = client_data("webauthn.get", challenge)
    auth_data = :crypto.hash(:sha256, "example.com") <> <<flags, count::32>>
    signed = auth_data <> :crypto.hash(:sha256, client_data)

    credential(credential_id, %{
      authenticatorData: encode(auth_data),
      clientDataJSON: encode(client_data),
      signature: encode(:crypto.sign(:ecdsa, :sha256, signed, [private_key, :secp256r1]))
    })
  end

  defp credential(credential_id, response) do
    id = encode(credential_id)
    %{id: id, rawId: id, type: "public-key", response: response}
  end

  defp client_data(type, challenge) do
    Jason.encode!(%{type: type, challenge: challenge, origin: "https://example.com"})
  end

  defp encode(binary), do: Base.url_encode64(binary, padding: false)
end

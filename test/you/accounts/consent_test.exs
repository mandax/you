defmodule You.Accounts.ConsentTest do
  use You.DataCase, async: false

  alias You.Accounts
  alias You.AccountsFixtures
  alias You.Admin
  alias You.DeviceAuthorizations

  describe "record_consent/3 and check_consent/2" do
    setup do
      user = AccountsFixtures.user_fixture()

      {:ok, app, _secret} =
        Admin.create_app(%{
          slug: "myapp",
          name: "Myapp",
          callback_url: "https://myapp.example.com/auth/callback"
        })

      %{user: user, app: app}
    end

    test "record_consent creates a consent record", %{user: user, app: app} do
      assert {:ok, consent} = Accounts.record_consent(user, app, ["email"])
      assert consent.user_id == user.id
      assert consent.app_id == app.id
      assert consent.scopes == ["email"]
    end

    test "check_consent returns true when consent exists and is valid", %{user: user, app: app} do
      {:ok, _} = Accounts.record_consent(user, app, ["email"])
      assert Accounts.check_consent(user, app) == {:ok, ["email"]}
    end

    test "check_consent returns error when no consent exists" do
      user = AccountsFixtures.user_fixture()

      {:ok, other_app, _secret} =
        Admin.create_app(%{
          slug: "other",
          name: "Other",
          callback_url: "https://other.example.com/callback"
        })

      assert Accounts.check_consent(user, other_app) == {:error, :no_consent}
    end
  end

  describe "list_consented_apps/1" do
    setup do
      user = AccountsFixtures.user_fixture()

      {:ok, app_a, _secret} =
        Admin.create_app(%{
          slug: "myapp",
          name: "Myapp",
          callback_url: "https://myapp.example.com/auth/callback"
        })

      {:ok, app_b, _secret} =
        Admin.create_app(%{
          slug: "other",
          name: "Other",
          callback_url: "https://other.example.com/callback"
        })

      %{user: user, app_a: app_a, app_b: app_b}
    end

    test "returns only apps the user has a consent for", %{
      user: user,
      app_a: app_a
    } do
      {:ok, _} = Accounts.record_consent(user, app_a, ["email"])

      apps = Accounts.list_consented_apps(user)
      assert length(apps) == 1
      assert hd(apps).id == app_a.id
    end

    test "returns empty when user has no consents", %{user: user, app_a: _app_a, app_b: _app_b} do
      assert Accounts.list_consented_apps(user) == []
    end

    test "keeps an app after the consent expires", %{user: user, app_a: app_a} do
      {:ok, consent} = Accounts.record_consent(user, app_a, ["email"])

      You.Repo.update_all(
        Ecto.Query.from(c in Accounts.Consent, where: c.id == ^consent.id),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -3600, :second)]
      )

      assert [%{id: id}] = Accounts.list_consented_apps(user)
      assert id == app_a.id
    end
  end

  describe "redeem_grant/2" do
    test "a failed token issue does not use up the code" do
      user = AccountsFixtures.user_fixture()

      {:ok, _app, _secret} =
        Admin.create_app(%{
          slug: "myapp",
          name: "Myapp",
          callback_url: "https://myapp.example.com/auth/callback"
        })

      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, "myapp")
      redeem = fn -> Accounts.consume_auth_code(code, nil, client_authenticated: true) end

      assert_raise RuntimeError, fn ->
        Accounts.redeem_grant(redeem, fn _user, _scopes, _app_slug -> raise "no token" end)
      end

      assert {:ok, _, ["email"], "myapp", :issued} =
               Accounts.redeem_grant(redeem, fn _user, _scopes, _app_slug -> :issued end)
    end
  end

  describe "revoke_app_access/2" do
    setup do
      user = AccountsFixtures.user_fixture()

      {:ok, app, _secret} =
        Admin.create_app(%{
          slug: "myapp",
          name: "Myapp",
          callback_url: "https://myapp.example.com/auth/callback"
        })

      %{user: user, app: app}
    end

    test "deletes the user's consent for the given app", %{user: user, app: app} do
      {:ok, _} = Accounts.record_consent(user, app, ["email"])
      assert length(Accounts.list_consented_apps(user)) == 1

      {count, _} = Accounts.revoke_app_access(user, app.id)
      assert count == 1
      assert Accounts.list_consented_apps(user) == []
    end

    test "stops the refresh tokens and the unused codes of the app, for this user only", %{
      user: user,
      app: app
    } do
      other_user = AccountsFixtures.user_fixture()
      {:ok, _} = Accounts.record_consent(user, app, ["email"])

      {:ok, _app, _secret} =
        Admin.create_app(%{
          slug: "other",
          name: "Other",
          callback_url: "https://other.example.com/auth/callback"
        })

      refresh = Accounts.create_refresh_token(user, ["email"], app.slug, :confidential)
      {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, app.slug)
      other_app = Accounts.create_refresh_token(user, ["email"], "other", :confidential)
      others = Accounts.create_refresh_token(other_user, ["email"], app.slug, :confidential)
      session = Accounts.generate_user_session_token(user)

      Accounts.revoke_app_access(user, app.id)

      client = {:confidential, app.slug}
      assert Accounts.rotate_refresh_token(refresh, client) == {:error, :invalid}

      assert Accounts.consume_auth_code(code, nil, client_authenticated: true) ==
               {:error, :not_found}

      assert {:ok, _, _, _, _} =
               Accounts.rotate_refresh_token(other_app, {:confidential, "other"})

      assert {:ok, _, _, _, _} = Accounts.rotate_refresh_token(others, client)
      assert Accounts.get_user_by_session_token(session)
    end

    test "stops an approved device request that the app did not redeem", %{user: user} do
      {:ok, cli, nil} =
        Admin.create_app(%{
          slug: "example-cli",
          name: "Example CLI",
          callback_url: "http://127.0.0.1/cb",
          application_type: "native"
        })

      {:ok, %{device_code: device_code, user_code: user_code}} =
        DeviceAuthorizations.start(cli.slug, nil)

      {:ok, request} = DeviceAuthorizations.fetch_pending(user_code)
      {:ok, _} = DeviceAuthorizations.approve(request, user)

      Accounts.revoke_app_access(user, cli.id)

      assert DeviceAuthorizations.poll(device_code, cli.slug) == {:error, :invalid_grant}
    end

    test "audits the grant and the revoke with the app slug", %{user: user, app: app} do
      handler = "consent-audit-#{System.unique_integer([:positive])}"
      test_pid = self()

      :telemetry.attach_many(
        handler,
        [[:you, :audit, :consent, :grant], [:you, :audit, :consent, :revoke]],
        fn [_, _, _, action], _measure, meta, _config ->
          if meta.user_id == user.id, do: send(test_pid, {:audit, action, meta})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, _} = Accounts.record_consent(user, app, ["email"])
      Accounts.revoke_app_access(user, app.id)
      Accounts.revoke_app_access(user, app.id)

      assert_received {:audit, :grant, %{app_slug: "myapp", scopes: ["email"]}}
      assert_received {:audit, :revoke, %{app_slug: "myapp", scopes: ["email"]}}
      refute_received {:audit, :revoke, _meta}
    end

    test "is scoped to the given user", %{user: user, app: app} do
      other_user = AccountsFixtures.user_fixture()
      {:ok, _} = Accounts.record_consent(user, app, ["email"])
      {:ok, _} = Accounts.record_consent(other_user, app, ["email"])

      {count, _} = Accounts.revoke_app_access(user, app.id)
      assert count == 1

      # other_user's consent is untouched
      assert length(Accounts.list_consented_apps(other_user)) == 1
    end

    test "returns 0 when no consent exists", %{user: user, app: app} do
      {count, _} = Accounts.revoke_app_access(user, app.id)
      assert count == 0
    end
  end
end

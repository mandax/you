defmodule You.AppSlugTokensTest do
  @moduledoc """
  A refresh token and an authorization code name their app by its slug, so
  they must end when the slug leaves the app.
  """
  use You.DataCase

  alias You.Accounts
  alias You.Accounts.UserToken
  alias You.AccountsFixtures
  alias You.Admin

  setup do
    user = AccountsFixtures.user_fixture()
    {:ok, app, _secret} = Admin.create_app(attrs("old-slug"))
    %{user: user, app: app}
  end

  test "a slug change stops the tokens and the codes of the app", %{user: user, app: app} do
    refresh = refresh_token(user, "old-slug")
    {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, "old-slug")
    other = refresh_token(user, "other-app")

    {:ok, _app} = Admin.update_app(app, %{slug: "new-slug"})

    assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}

    assert Accounts.consume_auth_code(code, nil, client_authenticated: true) ==
             {:error, :not_found}

    assert {:ok, _, _, _, "other-app"} = Accounts.rotate_refresh_token(other)
  end

  test "an update that keeps the slug keeps the tokens", %{user: user, app: app} do
    refresh = refresh_token(user, "old-slug")

    {:ok, _app} = Admin.update_app(app, %{slug: "old-slug", name: "Renamed"})
    {:error, _changeset} = Admin.update_app(app, %{slug: "new"})

    assert {:ok, _, _, _, "old-slug"} = Accounts.rotate_refresh_token(refresh)
  end

  test "an update from an older struct keeps the tokens of the current slug", %{
    user: user,
    app: app
  } do
    {:ok, _app} = Admin.update_app(app, %{slug: "new-slug"})
    refresh = refresh_token(user, "new-slug")

    {:ok, _app} = Admin.update_app(app, %{name: "Renamed"})

    assert {:ok, _, _, _, "new-slug"} = Accounts.rotate_refresh_token(refresh)
  end

  test "an app delete stops its tokens", %{user: user, app: app} do
    refresh = refresh_token(user, "old-slug")

    {:ok, _app} = Admin.delete_app(app)

    assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}
  end

  test "a new app does not get the tokens that an earlier app left on its slug", %{user: user} do
    refresh = refresh_token(user, "reused")

    {:ok, _app, _secret} = Admin.create_app(attrs("reused"))

    assert Accounts.rotate_refresh_token(refresh, {:confidential, "reused"}) ==
             {:error, :invalid}
  end

  test "a new app on a used slug does not get the earlier sessions", %{user: user, app: app} do
    session = Accounts.generate_user_session_token(user, "old-slug")

    {:ok, _app} = Admin.delete_app(app)
    {:ok, _app, _secret} = Admin.create_app(attrs("old-slug"))

    assert [%{app: nil}] = Accounts.list_user_sessions(user)
    assert Accounts.get_user_by_session_token(session)
  end

  test "a login gives no token when an admin deletes the app during the login" do
    You.Settings.set(:feature_guest_login, true)
    {:ok, app, secret} = Admin.create_app(Map.put(attrs("shop"), :first_party, true))

    :telemetry.attach(
      "delete-during-login",
      [:you, :audit, :user, :registered],
      fn _event, _measurements, _meta, _config -> Admin.delete_app(app) end,
      nil
    )

    on_exit(fn -> :telemetry.detach("delete-during-login") end)

    assert {:error, :invalid_client} =
             GenServer.call(You.IAM.Server, {:guest_login, "shop", secret, %{}})

    refute You.Repo.exists?(UserToken.app_tokens_query(["shop"]))
  end

  defp refresh_token(user, slug),
    do: Accounts.create_refresh_token(user, ["email"], slug, :confidential)

  defp attrs(slug),
    do: %{slug: slug, name: slug, callback_url: "https://#{slug}.example.com/cb"}
end

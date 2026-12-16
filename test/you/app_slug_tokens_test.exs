defmodule You.AppSlugTokensTest do
  @moduledoc """
  A refresh token and an authorization code belong to an app. They end when
  the slug of the app changes and when an admin deletes the app. They never
  become a token or a code with no app.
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
    {:ok, _app, _secret} = Admin.create_app(attrs("other-app"))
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

  test "an app delete stops its tokens and codes", %{user: user, app: app} do
    refresh = refresh_token(user, "old-slug")
    {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, "old-slug")

    {:ok, _app} = Admin.delete_app(app)

    assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}

    assert Accounts.consume_auth_code(code, nil, client_authenticated: true) ==
             {:error, :not_found}
  end

  test "the database deletes the tokens of an app that goes away with no cleanup", %{
    user: user,
    app: app
  } do
    refresh = refresh_token(user, "old-slug")
    {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, "old-slug")

    Repo.delete!(app)

    assert Accounts.rotate_refresh_token(refresh) == {:error, :invalid}

    assert Accounts.consume_auth_code(code, nil, client_authenticated: true) ==
             {:error, :not_found}
  end

  test "a token with no app stays after a slug change and an app delete", %{
    user: user,
    app: app
  } do
    refresh = refresh_token(user, nil)

    {:ok, app} = Admin.update_app(app, %{slug: "new-slug"})
    {:ok, _app} = Admin.delete_app(app)

    assert {:ok, _, _, rotated, nil} = Accounts.rotate_refresh_token(refresh)

    assert Accounts.rotate_refresh_token(rotated, {:confidential, "new-slug"}) ==
             {:error, :client_mismatch}
  end

  test "a slug that names no app makes no token and no code", %{user: user} do
    assert_raise Ecto.NoResultsError, fn -> refresh_token(user, "no-app") end

    assert_raise Ecto.NoResultsError, fn ->
      Accounts.generate_auth_code(user, ["email"], nil, "no-app")
    end

    refute Repo.exists?(from t in UserToken, where: t.context in ["refresh", "oauth_code"])
  end

  test "a client that names no app does not use up a code with no app", %{user: user} do
    {:ok, code} = Accounts.generate_auth_code(user, ["email"])
    consume = &Accounts.consume_auth_code(code, nil, client_authenticated: true, client_id: &1)

    assert consume.("no-app") == {:error, :client_mismatch}
    assert {:ok, _, ["email"], nil} = consume.("old-slug")
  end

  test "a new app does not get the tokens and the codes of an earlier app on its slug", %{
    user: user,
    app: app
  } do
    refresh = refresh_token(user, "old-slug")
    {:ok, code} = Accounts.generate_auth_code(user, ["email"], nil, "old-slug")

    {:ok, _app} = Admin.update_app(app, %{slug: "new-slug"})

    {:ok, _app, _secret} =
      Admin.create_app(%{attrs("old-slug") | callback_url: "https://b.example.com/cb"})

    assert Accounts.rotate_refresh_token(refresh, {:confidential, "old-slug"}) ==
             {:error, :invalid}

    assert Accounts.consume_auth_code(code, nil,
             client_authenticated: true,
             client_id: "old-slug"
           ) == {:error, :not_found}
  end

  test "a session keeps its app after a slug change", %{user: user, app: %{id: app_id} = app} do
    Accounts.generate_user_session_token(user, "old-slug")

    {:ok, _app} = Admin.update_app(app, %{slug: "new-slug"})

    {:ok, _app, _secret} =
      Admin.create_app(%{attrs("old-slug") | callback_url: "https://b.example.com/cb"})

    assert [%{app: %{id: ^app_id, slug: "new-slug"}}] = Accounts.list_user_sessions(user)
  end

  test "a session with a slug that names no app has no app", %{user: user} do
    session = Accounts.generate_user_session_token(user, "no-app")

    assert [%{app: nil}] = Accounts.list_user_sessions(user)
    assert Accounts.get_user_by_session_token(session)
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

    refute Repo.exists?(from t in UserToken, where: t.context == "refresh")
  end

  defp refresh_token(user, slug),
    do: Accounts.create_refresh_token(user, ["email"], slug, :confidential)

  defp attrs(slug),
    do: %{slug: slug, name: slug, callback_url: "https://#{slug}.example.com/cb"}
end

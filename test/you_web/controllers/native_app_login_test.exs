defmodule YouWeb.NativeAppLoginTest do
  @moduledoc """
  The login of a native app (RFC 8252): the code goes back to the loopback
  port that the app asked for, and only with a PKCE challenge.
  """
  use YouWeb.ConnCase, async: true

  alias You.AccountsFixtures

  @loopback "http://127.0.0.1:53682/oauth/callback"

  setup do
    user = AccountsFixtures.user_fixture()

    {:ok, {user, _}} =
      You.Accounts.update_user_password(user, %{password: AccountsFixtures.valid_user_password()})

    {:ok, _app, nil} =
      You.Admin.create_app(%{
        slug: "example-cli",
        name: "Example CLI",
        callback_url: "http://127.0.0.1/oauth/callback",
        application_type: "native"
      })

    %{user: user}
  end

  defp log_in(conn, user, params) do
    conn
    |> get(~p"/users/log-in", params)
    |> post(~p"/users/log-in", %{
      "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
    })
  end

  test "redirects the code to the requested loopback port", %{conn: conn, user: user} do
    conn = log_in(conn, user, callback_url: @loopback, code_challenge: "challenge", state: "s1")

    assert redirected_to(conn, 302) =~
             ~r"\Ahttp://127\.0\.0\.1:53682/oauth/callback\?code=.+&state=s1\z"
  end

  test "refuses a native app without a PKCE challenge at the start", %{conn: conn} do
    conn = get(conn, ~p"/users/log-in", callback_url: @loopback, state: "s1")

    location = redirected_to(conn, 302)
    assert location =~ ~r"\Ahttp://127\.0\.0\.1:53682/oauth/callback\?error=invalid_request&"
    assert location =~ "state=s1"
    refute location =~ "code="
  end

  test "a later login sends no code without a challenge", %{conn: conn, user: user} do
    conn =
      conn
      |> init_test_session(%{callback_url: @loopback})
      |> post(~p"/users/log-in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    refute redirected_to(conn, 302) =~ "127.0.0.1"
  end
end

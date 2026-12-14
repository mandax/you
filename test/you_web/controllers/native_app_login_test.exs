defmodule YouWeb.NativeAppLoginTest do
  @moduledoc """
  The login of a native app (RFC 8252): the code goes back to the loopback
  port that the app asked for, and only with a PKCE challenge.
  """
  use YouWeb.ConnCase, async: true

  import Swoosh.TestAssertions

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

  test "redirects the code to the requested loopback port after consent", %{
    conn: conn,
    user: user
  } do
    conn = log_in(conn, user, callback_url: @loopback, code_challenge: "challenge", state: "s1")
    consent = conn |> get(redirected_to(conn, 302))
    assert html_response(consent, 200) =~ ~s(id="authorize_form")

    assert consent |> post(~p"/users/log-in/authorize", %{}) |> redirected_to(302) =~
             ~r"\Ahttp://127\.0\.0\.1:53682/oauth/callback\?code=.+&state=s1\z"
  end

  test "refuses a native app without a PKCE challenge at the start", %{conn: conn} do
    conn = get(conn, ~p"/users/log-in", callback_url: @loopback, state: "s1")

    location = redirected_to(conn, 302)
    assert location =~ ~r"\Ahttp://127\.0\.0\.1:53682/oauth/callback\?error=invalid_request&"
    assert location =~ "state=s1"
    refute location =~ "code="
  end

  test "a login that ends without a challenge sends the error, not a code", %{
    conn: conn,
    user: user
  } do
    conn =
      conn
      |> init_test_session(%{callback_url: @loopback, state: "s2"})
      |> post(~p"/users/log-in", %{
        "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
      })

    assert_pkce_error(redirected_to(conn, 302), "s2")
  end

  test "each entry point that takes a callback refuses it without a challenge", %{conn: conn} do
    for path <- [
          ~p"/users/register",
          ~p"/users/reset-password",
          ~p"/users/reset-password/some-token",
          ~p"/users/log-in/some-token"
        ] do
      location =
        conn
        |> get(path, callback_url: @loopback, state: "s3")
        |> redirected_to(302)

      assert_pkce_error(location, "s3")
    end
  end

  test "a new flow never keeps the PKCE challenge or the state of an old flow", %{conn: conn} do
    old = %{callback_url: @loopback, code_challenge: "old", state: "old-state"}

    for path <- [~p"/users/register", ~p"/users/reset-password"] do
      location =
        conn
        |> init_test_session(old)
        |> get(path, callback_url: @loopback, state: "s5")
        |> redirected_to(302)

      assert_pkce_error(location, "s5")
    end

    {:ok, _web, _secret} =
      You.Admin.create_app(%{
        slug: "web-app",
        name: "Web",
        callback_url: "https://a.example.com/cb"
      })

    conn =
      conn
      |> init_test_session(old)
      |> get(~p"/users/register", callback_url: "https://a.example.com/cb")

    assert get_session(conn, :code_challenge) == nil
    assert get_session(conn, :state) == nil
  end

  test "a signed-in user always sees the consent page for a first-party native app (RFC 8252 section 8.6)",
       %{conn: conn, user: user} do
    {:ok, _app} =
      "example-cli" |> You.Admin.get_app_by_slug!() |> You.Admin.update_app(%{first_party: true})

    conn =
      conn
      |> log_in_user(user)
      |> get(~p"/users/log-in", callback_url: @loopback, code_challenge: "challenge", state: "s6")

    assert html_response(conn, 200) =~ ~s(id="authorize_form")
  end

  test "a request with the same callback_url continues the flow in the session", %{conn: conn} do
    session = %{callback_url: @loopback, code_challenge: "challenge", state: "s7"}

    for path <- [~p"/users/register", ~p"/users/reset-password"] do
      conn =
        conn
        |> init_test_session(session)
        |> get(path, callback_url: @loopback)

      assert html_response(conn, 200)
      assert get_session(conn, :code_challenge) == "challenge"
      assert get_session(conn, :state) == "s7"
    end
  end

  describe "an emailed link opened in another browser" do
    @flow %{callback_url: @loopback, code_challenge: "challenge", state: "s4"}

    test "the sign-up link keeps the PKCE challenge and the state", %{conn: conn} do
      flush_emails()

      conn
      |> get(~p"/users/register", @flow)
      |> post(~p"/users/register", %{"user" => %{"email" => "new@example.com"}})

      assert_link_keeps_flow()
    end

    test "the reset link keeps the PKCE challenge and the state", %{conn: conn, user: user} do
      flush_emails()

      conn
      |> get(~p"/users/reset-password", @flow)
      |> post(~p"/users/reset-password", %{"user" => %{"email" => user.email}})

      assert_link_keeps_flow()
    end
  end

  defp flush_emails do
    receive do
      {:email, _} -> flush_emails()
    after
      0 -> :ok
    end
  end

  defp assert_link_keeps_flow do
    assert_email_sent(fn email ->
      [url] = Regex.run(~r{https?://\S+}, email.text_body)
      send(self(), {:link, URI.parse(url)})
      true
    end)

    assert_receive {:link, uri}

    assert %{"code_challenge" => "challenge", "state" => "s4", "callback_url" => @loopback} =
             URI.decode_query(uri.query)

    assert build_conn() |> get(uri.path <> "?" <> uri.query) |> html_response(200)
  end

  defp assert_pkce_error(location, state) do
    assert %URI{host: "127.0.0.1", port: 53682, path: "/oauth/callback", query: query} =
             URI.parse(location)

    assert %{"error" => "invalid_request", "state" => ^state} = URI.decode_query(query)
  end
end

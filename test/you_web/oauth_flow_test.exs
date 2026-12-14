defmodule YouWeb.OAuthFlowTest do
  use YouWeb.ConnCase, async: false

  alias YouWeb.OAuthFlow
  alias You.Accounts

  @cb "https://app.example.com/cb"

  setup %{conn: conn} do
    {:ok, _app, _secret} =
      You.Admin.create_app(%{slug: "app1", name: "App One", callback_url: @cb})

    %{conn: conn, user: You.AccountsFixtures.user_fixture()}
  end

  defp code_param(url), do: URI.decode_query(URI.parse(url).query) |> Map.get("code")

  test "in an OAuth flow, mints a code and redirects to the consumer callback", %{
    conn: conn,
    user: user
  } do
    conn =
      conn
      |> init_test_session(callback_url: @cb, scopes: ["email"], state: "st-123")
      |> OAuthFlow.complete_login(user)

    loc = redirected_to(conn)
    assert String.starts_with?(loc, @cb <> "?")
    assert loc =~ "state=st-123"

    # the code resolves to this user (proves it was minted for them)
    assert {:ok, resolved, ["email"], _app} =
             Accounts.consume_auth_code(code_param(loc), nil, client_authenticated: true)

    assert resolved.id == user.id
  end

  test "binds the minted code to the PKCE challenge", %{conn: conn, user: user} do
    verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

    conn =
      conn
      |> init_test_session(callback_url: @cb, scopes: ["email"], code_challenge: challenge)
      |> OAuthFlow.complete_login(user)

    code = code_param(redirected_to(conn))
    # wrong verifier is rejected (and burns the code)
    assert {:error, :invalid_grant} = Accounts.consume_auth_code(code, "wrong-verifier")
  end

  test "refuses an unregistered callback_url (no open redirect)", %{conn: conn, user: user} do
    conn =
      conn
      |> init_test_session(callback_url: "https://evil.example.com/cb", scopes: ["email"])
      |> OAuthFlow.complete_login(user)

    # falls through to a plain You login, not a redirect to the attacker URL
    refute redirected_to(conn) =~ "evil.example.com"
    assert get_session(conn, :user_token)
  end

  test "for a native app, signs in and goes to the consent page, with no code", %{
    conn: conn,
    user: user
  } do
    {:ok, _app, nil} =
      You.Admin.create_app(%{
        slug: "flow-cli",
        name: "Flow CLI",
        callback_url: "http://127.0.0.1/cb",
        application_type: "native"
      })

    loopback = "http://127.0.0.1:4100/cb"

    conn =
      conn
      |> init_test_session(callback_url: loopback, code_challenge: "c", state: "s")
      |> OAuthFlow.complete_login(user)

    location = redirected_to(conn)
    assert %URI{path: "/users/log-in", query: query} = URI.parse(location)

    assert %{"callback_url" => ^loopback, "code_challenge" => "c", "state" => "s"} =
             URI.decode_query(query)

    assert get_session(conn, :user_token)
  end

  test "without a callback_url, logs into You", %{conn: conn, user: user} do
    conn = conn |> init_test_session(%{}) |> OAuthFlow.complete_login(user)

    assert redirected_to(conn) == ~p"/users/dashboard"
    assert get_session(conn, :user_token)
  end

  describe "a callback with a query" do
    @query_cb "https://app.example.com/cb?tenant=a"

    setup do
      {:ok, _app, _secret} =
        You.Admin.create_app(%{slug: "app2", name: "App Two", callback_url: @query_cb})

      :ok
    end

    test "a code keeps the query of the callback", %{conn: conn, user: user} do
      location =
        conn
        |> init_test_session(callback_url: @query_cb, scopes: ["email"], state: "s1")
        |> OAuthFlow.complete_login(user)
        |> redirected_to()

      assert_query(location, %{"tenant" => "a", "state" => "s1"}, ["code"])
    end

    test "an error keeps the query of the callback", %{conn: conn} do
      location =
        conn
        |> init_test_session(%{})
        |> OAuthFlow.redirect_with_error(@query_cb, "invalid_request", "No.", "s2")
        |> redirected_to()

      expected = %{"tenant" => "a", "error" => "invalid_request", "state" => "s2"}
      assert_query(location, expected, [])
    end
  end

  test "a redirect keeps the order and the repeated keys of the callback query", %{conn: conn} do
    callback = "https://app.example.com/multi?b=2&a=1&a=3&state=registered"

    location =
      conn
      |> init_test_session(%{})
      |> OAuthFlow.redirect_with_error(callback, "access_denied", nil, "s9")
      |> redirected_to()

    assert URI.parse(location).query == "b=2&a=1&a=3&error=access_denied&state=s9"
  end

  test "a redirect keeps a raw callback query as it is, also a bad percent-encoding", %{
    conn: conn
  } do
    callback = "https://app.example.com/raw?x=%zz&y=a+b&code=old"

    location =
      conn
      |> init_test_session(%{})
      |> OAuthFlow.redirect_with_error(callback, "access_denied", nil, nil)
      |> redirected_to()

    assert URI.parse(location).query == "x=%zz&y=a+b&error=access_denied"
  end

  defp assert_query(location, expected, present) do
    uri = URI.parse(location)
    assert "#{uri.scheme}://#{uri.host}#{uri.path}" == "https://app.example.com/cb"
    refute uri.query =~ "?"
    query = URI.decode_query(uri.query)
    assert Map.take(query, Map.keys(expected)) == expected
    for key <- present, do: assert(Map.has_key?(query, key))
  end
end

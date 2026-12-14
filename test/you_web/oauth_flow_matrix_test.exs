defmodule YouWeb.OAuthFlowMatrixTest do
  @moduledoc """
  Each entry point of an app login, for each kind of client, end to end
  through the real controllers.

  Each cell starts a flow at the login page of You, as a browser does, and
  follows the links and the emails that You gives. The cell then checks that
  the code reaches the right callback with the same `state`, that the code
  exchange works, and that the refresh works with the documented client
  credentials:

    * `native`: PKCE, then `client_id` only, for the exchange and the refresh.
    * `web_secret`: no PKCE, then the client secret.
    * `web_public`: PKCE and no secret, then `client_id` only.

  An email link opens in the same browser, or in a new one ("cross"), where
  only the link carries the flow.
  """
  use YouWeb.ConnCase, async: true

  import Swoosh.TestAssertions

  alias You.Accounts
  alias You.AccountsFixtures
  alias You.Admin

  @kinds %{
    native: %{
      slug: "matrix-cli",
      type: "native",
      registered: "http://127.0.0.1/cb",
      callback: "http://127.0.0.1:53682/cb",
      pkce?: true
    },
    web_secret: %{
      slug: "matrix-web",
      type: "web",
      registered: "https://web.example.com/cb",
      callback: "https://web.example.com/cb",
      pkce?: false
    },
    web_public: %{
      slug: "matrix-spa",
      type: "web",
      registered: "https://spa.example.com/cb",
      callback: "https://spa.example.com/cb",
      pkce?: true
    }
  }

  @entries [
    :login,
    :sign_up_same,
    :sign_up_cross,
    :reset_same,
    :reset_cross,
    :magic_same,
    :magic_cross,
    :signed_in,
    :signed_in_first_party
  ]

  setup do
    secrets =
      Map.new(@kinds, fn {kind, k} ->
        {:ok, _app, secret} =
          Admin.create_app(%{
            slug: k.slug,
            name: k.slug,
            callback_url: k.registered,
            application_type: k.type
          })

        {kind, secret}
      end)

    user = AccountsFixtures.user_fixture()

    {:ok, {user, _}} =
      Accounts.update_user_password(user, %{password: AccountsFixtures.valid_user_password()})

    flush_emails()
    %{secrets: secrets, user: user}
  end

  for kind <- [:native, :web_secret, :web_public], entry <- @entries do
    @tag kind: kind, entry: entry
    test "#{entry} for a #{kind} app", %{kind: kind, entry: entry} = context do
      flow = new_flow(kind)
      conn = run(context.conn, entry, flow, context)

      # A signed-in cell passes the consent page itself.
      location =
        if entry in [:signed_in, :signed_in_first_party],
          do: redirected_to(conn, 302),
          else: through_consent(conn, flow)

      assert_code_flow(location, flow, context)
    end
  end

  describe "a native app with no PKCE challenge" do
    for entry <- [:login, :sign_up_same, :reset_same, :signed_in] do
      @tag entry: entry
      test "gets invalid_request at its loopback from #{entry}", %{entry: entry} = context do
        flow = new_flow(:native)
        flow = %{flow | params: Map.delete(flow.params, "code_challenge")}

        conn = start_page(context.conn, entry, flow, context)
        uri = URI.parse(redirected_to(conn, 302))

        assert {uri.host, uri.port, uri.path} == {"127.0.0.1", 53682, "/cb"}

        assert %{"error" => "invalid_request", "state" => state} = URI.decode_query(uri.query)
        assert state == flow.state
      end
    end
  end

  defp new_flow(kind) do
    k = @kinds[kind]
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    challenge = :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)
    state = "st-#{System.unique_integer([:positive])}"

    params = %{"callback_url" => k.callback, "state" => state}
    params = if k.pkce?, do: Map.put(params, "code_challenge", challenge), else: params

    %{kind: kind, app: k, verifier: verifier, state: state, params: params}
  end

  # The first page of an entry point, for the PKCE checks.
  defp start_page(conn, :signed_in, flow, %{user: user}),
    do: conn |> log_in_user(user) |> get(~p"/users/log-in", flow.params)

  defp start_page(conn, :login, flow, _context), do: get(conn, ~p"/users/log-in", flow.params)

  defp start_page(conn, :sign_up_same, flow, _context),
    do: get(conn, ~p"/users/register", flow.params)

  defp start_page(conn, :reset_same, flow, _context),
    do: get(conn, ~p"/users/reset-password", flow.params)

  defp run(conn, :login, flow, %{user: user}) do
    conn
    |> get(~p"/users/log-in", flow.params)
    |> post(~p"/users/log-in", %{
      "user" => %{"email" => user.email, "password" => AccountsFixtures.valid_user_password()}
    })
  end

  defp run(conn, entry, flow, _context) when entry in [:sign_up_same, :sign_up_cross] do
    email = "matrix-#{System.unique_integer([:positive])}@example.com"
    page = get(conn, ~p"/users/log-in", flow.params)
    page = get(page, link_href(page, "/users/register"))
    post(page, ~p"/users/register", %{"user" => %{"email" => email}})

    {browser, path} = open_email_link(page, entry == :sign_up_cross, "/users/log-in/")
    confirm(browser, path)
  end

  defp run(conn, entry, flow, %{user: user}) when entry in [:reset_same, :reset_cross] do
    page = get(conn, ~p"/users/log-in", flow.params)
    page = get(page, link_href(page, "/users/reset-password"))
    post(page, ~p"/users/reset-password", %{"user" => %{"email" => user.email}})

    {browser, path} = open_email_link(page, entry == :reset_cross, "/users/reset-password/")
    edit = get(browser, path)
    assert html_response(edit, 200)

    password = "a new valid password #{System.unique_integer([:positive])}"

    done =
      put(edit, URI.parse(path).path, %{
        "user" => %{"password" => password, "password_confirmation" => password}
      })

    if flow.kind == :native do
      # No code without consent: the reset ends at the login page of the
      # flow, and the user signs in with the new password.
      login = redirected_to(done, 302)
      assert login_page_of_flow?(login, flow)

      done
      |> get(login)
      |> post(~p"/users/log-in", %{"user" => %{"email" => user.email, "password" => password}})
    else
      done
    end
  end

  defp run(conn, entry, flow, %{user: user}) when entry in [:magic_same, :magic_cross] do
    page = get(conn, ~p"/users/log-in", flow.params)
    post(page, ~p"/users/log-in", %{"user" => %{"email" => user.email}})

    {browser, path} = open_email_link(page, entry == :magic_cross, "/users/log-in/")
    confirm(browser, path)
  end

  defp run(conn, :signed_in, flow, %{user: user}) do
    page = conn |> log_in_user(user) |> get(~p"/users/log-in", flow.params)
    assert html_response(page, 200) =~ ~s(id="authorize_form")
    post(page, ~p"/users/log-in/authorize", %{})
  end

  defp run(conn, :signed_in_first_party, flow, %{user: user}) do
    {:ok, _app} =
      flow.app.slug |> Admin.get_app_by_slug!() |> Admin.update_app(%{first_party: true})

    page = conn |> log_in_user(user) |> get(~p"/users/log-in", flow.params)

    if flow.kind == :native do
      assert html_response(page, 200) =~ ~s(id="authorize_form")
      post(page, ~p"/users/log-in/authorize", %{})
    else
      page
    end
  end

  # A native app always gets the consent page before its code (RFC 8252
  # section 8.6): the sign-in ends at the login page of the flow, which shows
  # the consent page to the signed-in user. Other apps get the code at once.
  defp through_consent(conn, %{kind: :native} = flow) do
    location = redirected_to(conn, 302)

    if String.starts_with?(location, "http://127.0.0.1") do
      flunk("a native app got a code with no consent page: #{location}")
    end

    assert login_page_of_flow?(location, flow)

    page = get(conn, location)
    assert html_response(page, 200) =~ ~s(id="authorize_form")
    page |> post(~p"/users/log-in/authorize", %{}) |> redirected_to(302)
  end

  defp through_consent(conn, _flow), do: redirected_to(conn, 302)

  defp login_page_of_flow?(location, flow) do
    uri = URI.parse(location)
    query = URI.decode_query(uri.query || "")

    uri.path == "/users/log-in" and
      Map.take(query, Map.keys(flow.params)) == flow.params
  end

  # The confirm page of an email link, then its form.
  defp confirm(browser, path) do
    page = get(browser, path)
    assert html_response(page, 200)

    token =
      path |> URI.parse() |> Map.fetch!(:path) |> String.replace_prefix("/users/log-in/", "")

    post(page, ~p"/users/log-in", %{"user" => %{"token" => token}})
  end

  defp link_href(page, prefix) do
    html = html_response(page, 200)

    [href | _] =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("a[href^='#{prefix}']")
      |> LazyHTML.attribute("href")

    href
  end

  # The link of the last email, opened in the same browser or in a new one.
  defp open_email_link(page, cross?, prefix) do
    assert_email_sent(fn email ->
      [url] = Regex.run(~r{https?://\S+}, email.text_body)
      send(self(), {:email_link, URI.parse(url)})
      true
    end)

    assert_receive {:email_link, %URI{path: path, query: query}}
    assert String.starts_with?(path, prefix)

    browser = if cross?, do: build_conn(), else: page
    {browser, path <> if(query, do: "?" <> query, else: "")}
  end

  defp assert_code_flow(location, flow, %{secrets: secrets}) do
    callback = URI.parse(flow.app.callback)
    uri = URI.parse(location)

    assert {uri.scheme, uri.host, uri.port, uri.path} ==
             {callback.scheme, callback.host, callback.port, callback.path}

    assert %{"code" => code, "state" => state} = URI.decode_query(uri.query)
    assert state == flow.state

    client = client_params(flow, secrets)

    exchange =
      if flow.app.pkce?, do: Map.put(client, :code_verifier, flow.verifier), else: client

    assert %{"refresh_token" => refresh} =
             build_conn()
             |> post(~p"/oauth/token", Map.put(exchange, :code, code))
             |> json_response(200)

    assert %{"access_token" => _} =
             build_conn()
             |> post(
               ~p"/oauth/token",
               Map.merge(client, %{grant_type: "refresh_token", refresh_token: refresh})
             )
             |> json_response(200)
  end

  defp client_params(%{kind: :web_secret, app: app}, secrets),
    do: %{client_id: app.slug, client_secret: secrets.web_secret}

  defp client_params(%{app: app}, _secrets), do: %{client_id: app.slug}

  defp flush_emails do
    receive do
      {:email, _} -> flush_emails()
    after
      0 -> :ok
    end
  end
end

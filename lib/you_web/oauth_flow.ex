defmodule YouWeb.OAuthFlow do
  @moduledoc """
  Shared completion for every interactive login path (password, magic link,
  TOTP, and federated/social).

  If the browser session carries a registered consumer `callback_url` (stashed
  when the app redirected the user to `/users/log-in?callback_url=…`), the login
  is finished as an OAuth authorization-code redirect: record consent, mint a
  single-use code bound to the PKCE challenge, and 302 back to the consumer with
  the code + echoed `state`. Otherwise it's a plain first-party login into You.

  Centralizing this guarantees social login hands a code back to the requesting
  app exactly like the other methods, instead of stranding the user inside You.
  """
  use YouWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller, only: [redirect: 2]

  alias You.Accounts
  alias YouWeb.UserAuth

  @doc """
  Completes a login for `user`. Redirects to the consumer's callback with an
  auth code when in an OAuth flow, otherwise logs the user into You.

  A `native` app gets no code here: the user signs in to You, and goes to the
  login page of the flow, which shows the consent page (`consent_first?/1`).

  Set the flash before calling; this only handles the session + redirect.
  """
  def complete_login(conn, user, params \\ %{}) do
    {conn, destination} = finish_login(conn, user, params)
    redirect(conn, destination)
  end

  @doc """
  Does the work of `complete_login/3`, but leaves the response to the caller.
  For a caller that answers `fetch` with JSON (a passkey log in).

  Returns `{conn, destination}`. The destination has the form of the options of
  `Phoenix.Controller.redirect/2`: `[to: path]` for a page of You, or
  `[external: url]` for the registered callback of the app.
  """
  def finish_login(conn, user, params \\ %{}) do
    case flow_callback(conn) do
      {:refuse, callback_url} ->
        destination = missing_pkce_destination(callback_url, get_session(conn, :state))
        {clear_flow(conn), destination}

      nil ->
        # Before create_user_session renews the session.
        {path, conn} = UserAuth.take_return_path(conn)
        {UserAuth.create_user_session(conn, user, params), [to: path]}

      {:code, _callback_url} = code_flow ->
        if consent_first?(conn) do
          # Before create_user_session renews the session: the path carries
          # the flow.
          consent_page = YouWeb.AppBranding.login_path(conn)

          {UserAuth.create_user_session(conn, user, params), [to: consent_page]}
        else
          mint_code(conn, user, params, code_flow)
        end
    end
  end

  @doc """
  Whether the flow in the session must show the consent page before a code
  goes to its callback, also after a sign-in: the callback belongs to a
  `native` app. Any local program can start a flow for a native app on its
  own loopback port with its own PKCE challenge, so a sign-in alone is not
  consent (RFC 8252 section 8.6).
  """
  def consent_first?(conn) do
    with url when is_binary(url) <- get_session(conn, :callback_url),
         {:ok, app} <- You.Admin.lookup_app_by_callback(url) do
      You.Admin.App.native?(app)
    else
      _ -> false
    end
  end

  defp mint_code(conn, user, params, {:code, callback_url}) do
    record_consent_for_app(conn, user)
    # Capture the flow keys before create_user_session renews the session.
    scopes = get_session(conn, :scopes) || ["email"]
    state = get_session(conn, :state)
    code_challenge = get_session(conn, :code_challenge)

    {:ok, code} =
      Accounts.generate_auth_code(user, scopes, code_challenge, app_slug_for_callback(conn))

    conn = conn |> UserAuth.create_user_session(user, params) |> clear_flow()
    {conn, code_destination(callback_url, code, state)}
  end

  @doc """
  Whether a signed-in user can skip the consent page for `app`: only for a
  `first_party` app that is not `native`. Any local program can start a flow
  for a native app on its own loopback port with its own PKCE challenge, so
  You always asks the user (RFC 8252 section 8.6).
  """
  def skip_consent?(%You.Admin.App{application_type: :native}), do: false
  def skip_consent?(%You.Admin.App{first_party: first_party?}), do: first_party? == true
  def skip_consent?(_app), do: false

  @doc """
  Finishes an authorization for a user who is already signed in to You: record
  consent, mint a code, redirect back to the consumer.

  This is what the consent screen posts to, and what `UserSessionController.new/2`
  calls instead of rendering that screen when `skip_consent?/1` is true for
  the in-flight app — deployment mode plays no part in that decision. Consent is
  recorded either way, so an app that starts first-party and is later
  demoted (or an instance that changes mode) has no gap in its consent
  records.

  Returns `{:error, :no_callback}` when the session carries no registered
  callback URL, which is the caller's cue to send the user back to log in.
  """
  def authorize_signed_in(conn, user) do
    case flow_callback(conn) do
      {:refuse, callback_url} ->
        refuse_missing_pkce(conn, callback_url, get_session(conn, :state))

      nil ->
        {:error, :no_callback}

      {:code, callback_url} ->
        record_consent_for_app(conn, user)
        scopes = get_session(conn, :scopes) || ["email"]
        state = get_session(conn, :state)

        {:ok, code} =
          Accounts.generate_auth_code(
            user,
            scopes,
            get_session(conn, :code_challenge),
            app_slug_for_callback(conn)
          )

        redirect_with_code(conn, callback_url, code, state)
    end
  end

  @doc """
  The session `callback_url`, but only if it exactly matches a registered app
  (exact match blocks open-redirect via a lookalike callback).

  A `native` app (RFC 8252) is a public client, so its code needs a PKCE
  challenge: without one in the session there is no callback, and no code
  goes to the loopback port.
  """
  def safe_callback_url(conn) do
    with url when is_binary(url) <- get_session(conn, :callback_url),
         {:ok, app} <- You.Admin.lookup_app_by_callback(url),
         :ok <- pkce_satisfied(app, get_session(conn, :code_challenge)) do
      url
    else
      _ -> nil
    end
  end

  @doc """
  The OAuth params of the flow in the session, as a query map for a link in
  an email (magic link, sign-up, password reset). The user often opens the
  link in another browser, where the session is gone, so the link must carry
  the flow. The map omits blank values. No value is a secret: the
  code_verifier stays with the app.
  """
  def link_params(conn) do
    scope =
      case get_session(conn, :scopes) do
        list when is_list(list) -> Enum.join(list, " ")
        _ -> nil
      end

    %{
      "callback_url" => get_session(conn, :callback_url),
      "state" => get_session(conn, :state),
      "code_challenge" => get_session(conn, :code_challenge),
      "scope" => scope
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) or value == "" end)
    |> Map.new()
  end

  @doc """
  Stores the `code_challenge` and the `state` of the request in the session,
  for a page that continues the flow (sign-up, password reset).

  When the request starts a new flow (`new_flow?/2`), its own values replace
  the values in the session, and a value that it does not carry becomes nil.
  Thus a new flow never keeps the PKCE challenge or the state of an old one.
  Else the request continues the flow in the session, and only a value that
  it carries replaces the old one.
  """
  def put_link_params(conn, params) do
    new_flow? = new_flow?(conn, params)

    Enum.reduce([code_challenge: "code_challenge", state: "state"], conn, fn {key, param}, conn ->
      case params[param] do
        value when is_binary(value) -> put_session(conn, key, value)
        _ when new_flow? -> put_session(conn, key, nil)
        _ -> conn
      end
    end)
  end

  @doc """
  Whether a request starts a new OAuth flow, and not continues the flow in
  the session: its `callback_url` is not the one in the session, or it
  carries its own `code_challenge` or `state`. A request with no
  `callback_url` continues the flow.
  """
  def new_flow?(conn, params) do
    case params["callback_url"] do
      callback_url when is_binary(callback_url) ->
        callback_url != get_session(conn, :callback_url) or
          is_binary(params["code_challenge"]) or is_binary(params["state"])

      _ ->
        false
    end
  end

  # Where the flow in the session ends: `{:code, url}` for a registered
  # callback, `{:refuse, url}` for a native app without a PKCE challenge, or
  # nil for a first-party login.
  defp flow_callback(conn) do
    callback_url = get_session(conn, :callback_url)

    cond do
      not is_binary(callback_url) -> nil
      missing_pkce?(callback_url, get_session(conn, :code_challenge)) -> {:refuse, callback_url}
      url = safe_callback_url(conn) -> {:code, url}
      true -> nil
    end
  end

  @doc """
  Redirects to the callback of a `native` app with `invalid_request`, because
  the flow carries no PKCE challenge. Clears the one-shot flow keys.
  """
  def refuse_missing_pkce(conn, callback_url, state) do
    conn
    |> clear_flow()
    |> redirect(missing_pkce_destination(callback_url, state))
  end

  defp missing_pkce_destination(callback_url, state) do
    error_destination(
      callback_url,
      "invalid_request",
      "A native app must send a PKCE code_challenge (S256).",
      state
    )
  end

  @doc """
  Whether a login for `callback_url` must stop: the URL belongs to a
  `native` app and the flow carries no PKCE challenge.
  """
  def missing_pkce?(callback_url, code_challenge) do
    case You.Admin.lookup_app_by_callback(callback_url) do
      {:ok, app} -> pkce_satisfied(app, code_challenge) == :missing_pkce
      :error -> false
    end
  end

  @doc """
  Redirects to a registered consumer callback with an OAuth error
  (RFC 6749 section 4.1.2.1), echoing `state`. Call it only with a callback
  URL that `You.Admin.lookup_app_by_callback/1` accepts.
  """
  def redirect_with_error(conn, callback_url, error, description, state) do
    redirect(conn, error_destination(callback_url, error, description, state))
  end

  defp error_destination(callback_url, error, description, state) do
    params =
      Enum.reject([error: error, error_description: description, state: state], fn {_key, value} ->
        is_nil(value)
      end)

    [external: with_params(callback_url, params)]
  end

  # Adds `params` to the query of `callback_url` (RFC 6749 section 3.1.2:
  # the query of the client stays). You does not decode the registered query:
  # each pair stays as it is, in its order, and a bad percent-encoding cannot
  # crash the redirect. You removes only the pairs with a key that it sets
  # itself.
  @flow_keys ["code", "state", "error", "error_description"]

  defp with_params(callback_url, params) do
    uri = URI.parse(callback_url)

    registered =
      (uri.query || "")
      |> String.split("&", trim: true)
      |> Enum.reject(fn pair ->
        pair |> String.split("=", parts: 2) |> hd() |> Kernel.in(@flow_keys)
      end)

    query = Enum.join(registered ++ [URI.encode_query(params)], "&")
    URI.to_string(%{uri | query: query})
  end

  defp pkce_satisfied(%You.Admin.App{application_type: :native}, challenge)
       when challenge in [nil, ""],
       do: :missing_pkce

  defp pkce_satisfied(_app, _challenge), do: :ok

  @doc """
  The slug of the registered app the session `callback_url` belongs to, or
  nil for first-party logins. Bound into auth codes so issued JWTs can carry
  per-app roles.
  """
  def app_slug_for_callback(conn) do
    with url when is_binary(url) <- get_session(conn, :callback_url),
         {:ok, app} <- You.Admin.lookup_app_by_callback(url) do
      app.slug
    else
      _ -> nil
    end
  end

  @doc "Records the user's consent for the app the callback_url belongs to."
  def record_consent_for_app(conn, user) do
    scopes = get_session(conn, :scopes) || ["email"]

    with url when is_binary(url) <- get_session(conn, :callback_url),
         {:ok, app} <- You.Admin.lookup_app_by_callback(url) do
      Accounts.record_consent(user, app, scopes)
    end

    :ok
  end

  @doc """
  Redirects to the consumer callback with the code, echoing `state` for CSRF,
  and clears the one-shot flow session keys.

  `state` is passed in, not read from the session: login renews the session
  (anti-fixation) before this runs, which wipes it; callers capture it first.
  """
  def redirect_with_code(conn, callback_url, code, state) do
    conn
    |> clear_flow()
    |> redirect(code_destination(callback_url, code, state))
  end

  defp code_destination(callback_url, code, state) do
    params = if state, do: [code: code, state: state], else: [code: code]
    [external: with_params(callback_url, params)]
  end

  defp clear_flow(conn) do
    conn
    |> put_session(:callback_url, nil)
    |> put_session(:scopes, nil)
    |> put_session(:state, nil)
    |> put_session(:code_challenge, nil)
  end
end

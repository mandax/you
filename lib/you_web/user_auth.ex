defmodule YouWeb.UserAuth do
  use YouWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Phoenix.LiveView
  alias You.Accounts
  alias You.Accounts.Scope

  # Make the remember me cookie valid for 14 days. This should match
  # the session validity setting in UserToken.
  @max_cookie_age_in_days 14
  @remember_me_cookie "_you_web_user_remember_me"
  @remember_me_options [
    sign: true,
    max_age: @max_cookie_age_in_days * 24 * 60 * 60,
    same_site: "Lax"
  ]

  # How old the session token should be before a new one is issued. When a request is made
  # with a session token older than this value, then a new session token will be created
  # and the session and remember-me cookies (if set) will be updated with the new token.
  # Lowering this value will result in more tokens being created by active users. Increasing
  # it will result in less time before a session token expires for a user to get issued a new
  # token. This can be set to a value greater than `@max_cookie_age_in_days` to disable
  # the reissuing of tokens completely.
  @session_reissue_age_in_days 7

  @doc """
  Logs the user in.

  Redirects to the session's `:user_return_to` path
  or falls back to the `signed_in_path/1`.
  """
  def log_in_user(conn, user, params \\ %{}) do
    {path, conn} = take_return_path(conn)

    conn
    |> create_or_extend_session(user, params)
    |> redirect(to: path)
  end

  @doc """
  Where a log in to You ends: the session's `:user_return_to` path, or the
  account page. Call it before the log in renews the session.

  Returns `{path, conn}`. It removes the path from the session, because a log in
  as the same user keeps the session, and a later log in must not go there.
  """
  def take_return_path(conn) do
    path = get_session(conn, :user_return_to) || signed_in_path(conn)
    {path, delete_session(conn, :user_return_to)}
  end

  @doc """
  Creates a user session without redirecting. Useful when the caller
  needs to do additional processing (e.g., callback_url redirect with auth code).
  """
  def create_user_session(conn, user, params \\ %{}) do
    create_or_extend_session(conn, user, params)
  end

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn) do
    user_token = get_session(conn, :user_token)
    user_token && Accounts.delete_user_session_token(user_token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      YouWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session(nil)
    |> delete_resp_cookie(@remember_me_cookie, @remember_me_options)
    |> redirect(to: ~p"/")
  end

  @doc """
  Authenticates the user by looking into the session and remember me token.

  Will reissue the session token if it is older than the configured age.
  """
  def fetch_current_scope_for_user(conn, _opts) do
    with {token, conn} <- ensure_user_token(conn),
         {user, token_inserted_at} <- Accounts.get_user_by_session_token(token) do
      conn
      |> assign(:current_scope, Scope.for_user(user))
      |> maybe_reissue_user_session_token(user, token_inserted_at)
    else
      nil -> assign(conn, :current_scope, Scope.for_user(nil))
    end
  end

  defp ensure_user_token(conn) do
    if token = get_session(conn, :user_token) do
      {token, conn}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        {token, conn |> put_token_in_session(token) |> put_session(:user_remember_me, true)}
      else
        nil
      end
    end
  end

  # Reissue the session token if it is older than the configured reissue age.
  defp maybe_reissue_user_session_token(conn, user, token_inserted_at) do
    token_age = DateTime.diff(DateTime.utc_now(:second), token_inserted_at, :day)

    if token_age >= @session_reissue_age_in_days do
      create_or_extend_session(conn, user, %{})
    else
      conn
    end
  end

  # Creates the session token and stores it in the session and cookies.
  #
  # The in-flight app is recorded on the token so the account page can say
  # which sign-in a session came from. It does not scope the session — that is
  # still one You cookie across every app — it only names the door the user
  # came in through, which is what someone deciding whether to revoke it needs.
  defp create_or_extend_session(conn, user, params) do
    token =
      Accounts.generate_user_session_token(user, YouWeb.OAuthFlow.app_slug_for_callback(conn))

    remember_me = get_session(conn, :user_remember_me)

    conn
    |> renew_session(user)
    |> put_token_in_session(token)
    |> maybe_write_remember_me_cookie(token, params, remember_me)
  end

  # Do not renew session if the user is already logged in
  # to prevent CSRF errors or data being lost in tabs that are still open
  defp renew_session(conn, user) when conn.assigns.current_scope.user.id == user.id do
    conn
  end

  # Renews the session ID and erases the whole session to avoid fixation
  # attacks.
  defp renew_session(conn, _user) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}, _),
    do: write_remember_me_cookie(conn, token)

  defp maybe_write_remember_me_cookie(conn, token, _params, true),
    do: write_remember_me_cookie(conn, token)

  defp maybe_write_remember_me_cookie(conn, _token, _params, _), do: conn

  defp write_remember_me_cookie(conn, token) do
    conn
    |> put_session(:user_remember_me, true)
    |> put_resp_cookie(@remember_me_cookie, token, @remember_me_options)
  end

  defp put_token_in_session(conn, token) do
    put_session(conn, :user_token, token)
  end

  @doc """
  Plug for routes that require sudo mode.

  A page redirects to the log in page, and the user returns to it after the log
  in. A JSON route answers 403 with `reauthenticate: true`. The JavaScript of
  the page then loads the page again, and the page redirects.

  ## Options

    * `:return_to` - The page that the user returns to. The default is the page
      of a GET request, and the account page for the other methods.
  """
  def require_sudo_mode(conn, opts) do
    if Accounts.sudo_mode?(conn.assigns.current_scope.user, -10) do
      conn
    else
      conn |> refuse_sudo_mode(get_format(conn), opts[:return_to]) |> halt()
    end
  end

  defp refuse_sudo_mode(conn, "json", _return_to) do
    conn
    |> put_status(403)
    |> json(%{error: "You must re-authenticate to continue.", reauthenticate: true})
  end

  defp refuse_sudo_mode(conn, _format, return_to) do
    conn
    |> put_flash(:error, "You must re-authenticate to access this page.")
    |> store_return_to(return_to)
    |> redirect(to: ~p"/users/log-in")
  end

  @doc """
  Plug for routes that require the user to not be authenticated.
  """
  def redirect_if_user_is_authenticated(conn, _opts) do
    if conn.assigns.current_scope do
      conn
      |> redirect(to: signed_in_path(conn))
      |> halt()
    else
      conn
    end
  end

  defp signed_in_path(_conn), do: account_path()

  @doc """
  Where a signed-in user's account lives.

  In multi mode that is the hub at `/users/dashboard`, a grid of the apps the
  user has authorized. Single mode has one app and nothing to choose between,
  so the account *is* the settings page and every door leads straight there —
  a topbar button, the user dropdown, the public header, and the destination
  of every login. Pointing them at the hub instead would make each one a
  redirect the user pays for and never sees.
  """
  def account_path do
    if You.Mode.single?(), do: ~p"/users/settings", else: ~p"/users/dashboard"
  end

  @doc """
  What to call `account_path/0` in navigation. "Dashboard" implies a place to
  choose from; single mode has nothing to choose.
  """
  def account_label do
    if You.Mode.single?(), do: "Account", else: "Dashboard"
  end

  @doc """
  Plug for routes that require the user to be authenticated.
  """
  def require_authenticated_user(conn, _opts) do
    if conn.assigns.current_scope && conn.assigns.current_scope.user do
      conn
    else
      conn
      |> put_flash(:error, "You must log in to access this page.")
      |> maybe_store_return_to()
      |> redirect(to: ~p"/users/log-in")
      |> halt()
    end
  end

  defp store_return_to(conn, nil), do: maybe_store_return_to(conn)
  defp store_return_to(conn, path), do: put_session(conn, :user_return_to, path)

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  @doc """
  Requires the current user to be an admin. Returns 404 for non-admins.
  """
  def require_admin(conn, _opts) do
    if conn.assigns[:current_scope] && conn.assigns.current_scope.user &&
         conn.assigns.current_scope.user.is_admin do
      conn
    else
      conn
      |> put_status(404)
      |> put_view(html: YouWeb.ErrorHTML, json: YouWeb.ErrorJSON)
      |> render(:not_found)
      |> halt()
    end
  end

  @doc """
  Used as an on_mount hook for LiveViews to fetch the current scope from the session.

  A LiveView checks the session only when it mounts, so an open one goes to the
  log in page when You deactivates its user.
  """
  def on_mount(:default, _params, session, socket) do
    with token when is_binary(token) <- session["user_token"],
         {user, _inserted_at} <- Accounts.get_user_by_session_token(token) do
      {:cont,
       socket
       |> Phoenix.Component.assign(:current_scope, Scope.for_user(user))
       |> leave_on_deactivation(user)}
    else
      _ ->
        {:cont, Phoenix.Component.assign(socket, :current_scope, Scope.for_user(nil))}
    end
  end

  defp leave_on_deactivation(socket, user) do
    if LiveView.connected?(socket) do
      :ok = Phoenix.PubSub.subscribe(You.PubSub, Accounts.deactivation_topic(user))
    end

    LiveView.attach_hook(socket, :deactivation, :handle_info, fn
      :user_deactivated, socket -> {:halt, LiveView.redirect(socket, to: ~p"/users/log-in")}
      _message, socket -> {:cont, socket}
    end)
  end
end

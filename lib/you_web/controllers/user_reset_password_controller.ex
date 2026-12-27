defmodule YouWeb.UserResetPasswordController do
  use YouWeb, :controller

  plug YouWeb.Plugs.RequirePkce when action in [:new, :create, :edit, :update]

  alias You.Accounts
  alias YouWeb.RequestURL

  def new(conn, params) do
    # Before the callback_url changes: `put_link_params/2` compares the
    # callback of the request with the one in the session.
    conn = YouWeb.OAuthFlow.put_link_params(conn, params)

    conn =
      if callback_url = params["callback_url"] || get_session(conn, :callback_url) do
        put_session(conn, :callback_url, callback_url)
      else
        conn
      end

    conn =
      if param_scopes = params["scope"] do
        scopes = String.split(param_scopes, " ")
        put_session(conn, :scopes, scopes)
      else
        conn
      end

    conn = YouWeb.AppBranding.put_app_param(conn, params)

    render(
      conn,
      :new,
      [callback_url: get_session(conn, :callback_url)] ++ YouWeb.AppBranding.assigns(conn)
    )
  end

  def create(conn, %{"user" => %{"email" => email}}) do
    with %{} = user <- Accounts.get_user_by_email(email),
         {:ok, user} <- Accounts.allow_log_in(user) do
      app_slug = get_session(conn, :branding_app_slug)

      link_params =
        conn
        |> YouWeb.OAuthFlow.link_params()
        |> then(&if(app_slug, do: Map.put(&1, "app", app_slug), else: &1))

      url_fun = &RequestURL.url(conn, ~p"/users/reset-password/#{&1}?#{link_params}")

      Accounts.deliver_user_reset_password_instructions(user, url_fun)
    end

    conn
    |> put_flash(
      :info,
      "If your email is in our system, you will receive instructions to reset your password shortly."
    )
    |> redirect(to: YouWeb.AppBranding.login_path(conn))
  end

  def edit(conn, %{"token" => token} = params) do
    # Before the callback_url changes: `put_link_params/2` compares the
    # callback of the request with the one in the session.
    conn = YouWeb.OAuthFlow.put_link_params(conn, params)

    conn =
      if callback_url = params["callback_url"] || get_session(conn, :callback_url) do
        put_session(conn, :callback_url, callback_url)
      else
        conn
      end

    conn =
      if param_scopes = params["scope"] do
        scopes = String.split(param_scopes, " ")
        put_session(conn, :scopes, scopes)
      else
        conn
      end

    conn = YouWeb.AppBranding.put_app_param(conn, params)

    if user = Accounts.get_user_by_reset_password_token(token) do
      changeset = Accounts.change_user_password(user)

      render(
        conn,
        :edit,
        [changeset: changeset, token: token] ++ YouWeb.AppBranding.assigns(conn)
      )
    else
      conn
      |> put_flash(:error, "Reset password link is invalid or it has expired.")
      |> redirect(to: YouWeb.AppBranding.login_path(conn))
    end
  end

  def update(conn, %{"user" => user_params, "token" => token}) do
    if user = Accounts.get_user_by_reset_password_token(token) do
      case Accounts.update_user_password(user, user_params) do
        {:ok, {user, _expired_tokens}} ->
          conn
          |> put_flash(:info, "Password reset successfully.")
          |> finish_reset(user)

        {:error, changeset} ->
          render(
            conn,
            :edit,
            [changeset: changeset, token: token, callback_url: get_session(conn, :callback_url)] ++
              YouWeb.AppBranding.assigns(conn)
          )
      end
    else
      conn
      |> put_flash(:error, "Reset password link is invalid or it has expired.")
      |> redirect(to: YouWeb.AppBranding.login_path(conn))
    end
  end

  # Mints an auth code and returns to the consumer only when the session's
  # `callback_url` matches a registered app (`OAuthFlow.safe_callback_url/1`)
  # — the same check the login path applies at `complete_login/3`. An
  # unregistered or absent callback falls back to the ordinary post-reset
  # destination instead of redirecting to whatever the reset link carried;
  # that value came from a query param on the reset request, not from a
  # source we've validated.
  #
  # A `native` app gets no code here either (`OAuthFlow.consent_first?/1`):
  # the reset ends at the login page of the flow, and the consent page comes
  # after the sign-in with the new password.
  defp finish_reset(conn, user) do
    callback_url =
      if YouWeb.OAuthFlow.consent_first?(conn),
        do: nil,
        else: YouWeb.OAuthFlow.safe_callback_url(conn)

    case callback_url do
      nil ->
        # login_path/1 reads the session's callback_url to carry it forward
        # to the login form, so it must be computed before the flow keys are
        # cleared below.
        target = YouWeb.AppBranding.login_path(conn)

        conn
        |> clear_flow_session()
        |> redirect(to: target)

      callback_url ->
        YouWeb.OAuthFlow.record_consent_for_app(conn, user)

        {:ok, code} =
          Accounts.generate_auth_code(
            user,
            get_session(conn, :scopes),
            get_session(conn, :code_challenge),
            YouWeb.OAuthFlow.app_slug_for_callback(conn)
          )

        YouWeb.OAuthFlow.redirect_with_code(conn, callback_url, code, get_session(conn, :state))
    end
  end

  # Mirrors the flow-key cleanup `OAuthFlow.redirect_with_code/4` does on the
  # OAuth branch, so an unregistered or absent callback doesn't leave an
  # attacker-chosen callback_url sitting in the session for the rest of its
  # life.
  defp clear_flow_session(conn) do
    conn
    |> put_session(:callback_url, nil)
    |> put_session(:scopes, nil)
    |> put_session(:code_challenge, nil)
    |> put_session(:state, nil)
  end
end

defmodule YouWeb.UserRegistrationController do
  use YouWeb, :controller

  plug YouWeb.Plugs.RequirePkce when action in [:new, :create]

  alias You.Accounts
  alias You.Accounts.User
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
    changeset = Accounts.change_user_email(%User{})

    render(
      conn,
      :new,
      [changeset: changeset, callback_url: get_session(conn, :callback_url)] ++
        YouWeb.AppBranding.assigns(conn)
    )
  end

  def create(conn, %{"user" => user_params}) do
    case Accounts.register_user(user_params) do
      {:ok, user} ->
        link_params = YouWeb.OAuthFlow.link_params(conn)
        url_fun = &RequestURL.url(conn, ~p"/users/log-in/#{&1}?#{link_params}")

        {:ok, _} = Accounts.deliver_login_instructions(user, url_fun)

        conn
        |> put_flash(
          :info,
          "An email was sent to #{user.email}, please access it to confirm your account."
        )
        |> redirect(to: YouWeb.AppBranding.login_path(conn))

      {:error, %Ecto.Changeset{} = changeset} ->
        render(
          conn,
          :new,
          [changeset: changeset, callback_url: get_session(conn, :callback_url)] ++
            YouWeb.AppBranding.assigns(conn)
        )
    end
  end
end

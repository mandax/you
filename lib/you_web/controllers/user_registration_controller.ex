defmodule YouWeb.UserRegistrationController do
  use YouWeb, :controller

  plug YouWeb.Plugs.RequirePkce when action in [:new, :create]

  alias You.Accounts
  alias You.Accounts.User
  alias YouWeb.RequestURL

  def new(conn, params) do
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
    callback_url = get_session(conn, :callback_url)
    scopes = get_session(conn, :scopes)

    case Accounts.register_user(user_params) do
      {:ok, user} ->
        url_fun =
          if callback_url do
            fn token ->
              base = RequestURL.url(conn, ~p"/users/log-in/#{token}")
              extra = ["callback_url=#{URI.encode(callback_url)}"]
              extra = if scopes, do: ["scope=#{Enum.join(scopes, "+")}" | extra], else: extra
              base <> "?" <> Enum.join(extra, "&")
            end
          else
            &RequestURL.url(conn, ~p"/users/log-in/#{&1}")
          end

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

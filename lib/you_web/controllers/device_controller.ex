defmodule YouWeb.DeviceController do
  @moduledoc """
  The verification page of the device authorization grant (RFC 8628): a
  signed-in user types the code that a device shows, checks which app asks,
  and approves or denies the request.

  The GET only renders the form, also when the link carries the code
  (`verification_uri_complete`): a code is checked only on a POST, under the
  `device_verification` rate limit, and the user always confirms the request
  on a page that names the app (RFC 8628 section 5.4).
  """
  use YouWeb, :controller

  alias You.DeviceAuthorizations

  def new(conn, %{"user_code" => user_code}) when is_binary(user_code),
    do: render_form(conn, user_code, nil)

  def new(conn, _params), do: render_form(conn, "", nil)

  def confirm(conn, %{"device" => %{"user_code" => user_code}}) when is_binary(user_code) do
    case DeviceAuthorizations.fetch_pending(user_code) do
      {:ok, request} ->
        render(conn, :confirm,
          request: request,
          user_code: user_code,
          user_email: conn.assigns.current_scope.user.email
        )

      {:error, :not_found} ->
        render_form(conn, user_code, "This code is not valid, or it has expired.")
    end
  end

  def confirm(conn, _params), do: render_form(conn, "", nil)

  def decide(conn, %{"user_code" => user_code, "decision" => decision})
      when is_binary(user_code) and decision in ["approve", "deny"] do
    with {:ok, request} <- DeviceAuthorizations.fetch_pending(user_code),
         {:ok, request} <- apply_decision(request, decision, conn.assigns.current_scope.user) do
      render(conn, :done, approved: decision == "approve", app_name: request.app.name)
    else
      {:error, :not_found} ->
        render_form(conn, user_code, "This code is not valid, or it has expired.")
    end
  end

  def decide(conn, _params), do: render_form(conn, "", nil)

  defp apply_decision(request, "approve", user), do: DeviceAuthorizations.approve(request, user)
  defp apply_decision(request, "deny", _user), do: DeviceAuthorizations.deny(request)

  defp render_form(conn, user_code, error) do
    errors = if error, do: [user_code: {error, []}], else: []

    conn
    |> put_status(if error, do: :unprocessable_entity, else: :ok)
    |> render(:new,
      form: Phoenix.Component.to_form(%{"user_code" => user_code}, as: :device, errors: errors)
    )
  end
end

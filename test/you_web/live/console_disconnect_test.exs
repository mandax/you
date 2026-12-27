defmodule YouWeb.ConsoleDisconnectTest do
  @moduledoc """
  An open console closes when its user logs out, loses the sessions, is erased,
  or is no longer an admin. The deactivation is in `YouWeb.DeactivatedUserTest`.
  """
  use YouWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import You.AccountsFixtures

  alias You.Admin

  setup %{conn: conn} do
    You.Settings.set(:onboarding_completed, true)
    {:ok, admin} = user_fixture() |> Admin.promote_admin()
    {:ok, other} = user_fixture() |> Admin.promote_admin()

    page = conn |> log_in_user(admin) |> get(~p"/console/users")
    {:ok, _view, _html} = live(page)
    # The endpoint closes the sockets with this id at a "disconnect".
    id = get_session(page, :live_socket_id)
    :ok = YouWeb.Endpoint.subscribe(id)

    {:ok, console, _html} = build_conn() |> log_in_user(other) |> live(~p"/console/users")
    %{admin: admin, page: page, id: id, console: console}
  end

  test "at the log out", %{page: page, id: id} do
    page |> recycle() |> delete(~p"/users/log-out")

    assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
  end

  @tag :capture_log
  test "when the user is no longer an admin", %{page: page, id: id} = context do
    params = %{"user_id" => to_string(context.admin.id), "value" => "user"}
    render_click(context.console, "set_you_role", params)

    assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
    assert {%{status: 404}, _call} = catch_exit(live(page))
  end

  test "at the erasure from the console", %{page: page, id: id} = context do
    render_click(context.console, "anonymize_user", %{"id" => to_string(context.admin.id)})

    assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
  end

  test "at the erasure from SCIM and the management API", %{admin: admin, id: id} do
    previous = Application.get_env(:you, :scim_bearer_token)
    Application.put_env(:you, :scim_bearer_token, "test-token")
    on_exit(fn -> Application.put_env(:you, :scim_bearer_token, previous) end)
    You.Settings.set(:api_token, "test-token")

    for path <- ["/scim/v2/Users/#{admin.id}", "/api/v1/users/#{admin.id}"] do
      conn =
        build_conn() |> put_req_header("authorization", "Bearer test-token") |> delete(path)

      assert conn.status in [200, 204]
      assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
    end
  end

  test "when an admin revokes the sessions of a user", %{page: page, id: id} = context do
    render_click(context.console, "logout_user", %{"id" => to_string(context.admin.id)})

    assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
  end

  test "when an admin resets the second factor of a user", %{page: page, id: id} = context do
    render_click(context.console, "reset_2fa", %{"id" => to_string(context.admin.id)})

    assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
  end

  test "when the management API revokes the sessions", %{admin: admin, page: page, id: id} do
    You.Settings.set(:api_token, "test-token")

    assert build_conn()
           |> put_req_header("authorization", "Bearer test-token")
           |> post("/api/v1/users/#{admin.id}/logout")
           |> json_response(200)

    assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
  end

  test "when admins do it to their own user, with the audit event", context do
    %{conn: conn, admin: admin, id: id} = context
    test_pid = self()
    handler = "console-disconnect-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:you, :audit, :admin, :action],
      fn _event, _measurements, metadata, _config -> send(test_pid, {:audit, metadata}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    for action <- ["logout_user", "reset_2fa"] do
      page = conn |> log_in_user(admin) |> get(~p"/console/users")
      {:ok, view, _html} = live(page)

      assert render_click(view, action, %{"id" => to_string(admin.id)}) =~ admin.email

      %{id: admin_id, email: email} = admin
      assert_receive {:audit, %{admin_user_id: ^admin_id, action: ^action, target: ^email}}
      assert_receive %Phoenix.Socket.Broadcast{topic: ^id, event: "disconnect"}
      assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
    end
  end
end

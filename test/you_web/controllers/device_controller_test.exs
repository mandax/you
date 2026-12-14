defmodule YouWeb.DeviceControllerTest do
  @moduledoc "The verification page of the device authorization grant (RFC 8628)."
  use YouWeb.ConnCase, async: true

  alias You.DeviceAuthorizations

  setup do
    {:ok, _app, nil} =
      You.Admin.create_app(%{
        slug: "example-cli",
        name: "Example CLI",
        callback_url: "http://127.0.0.1/oauth/callback",
        application_type: "native"
      })

    {:ok, started} = DeviceAuthorizations.start("example-cli", "email")
    %{started: started}
  end

  defp poll(started), do: DeviceAuthorizations.poll(started.device_code, "example-cli")

  test "asks a signed-out user to log in first", %{conn: conn, started: started} do
    conn = get(conn, ~p"/device?user_code=#{started.user_code}")
    assert redirected_to(conn) == ~p"/users/log-in"
  end

  describe "a signed-in user" do
    setup :register_and_log_in_user

    test "the link prefills the code but checks nothing", %{conn: conn, started: started} do
      html = conn |> get(~p"/device?user_code=#{started.user_code}") |> html_response(200)

      assert html =~ ~s(id="device_form")
      assert html =~ started.user_code
      refute html =~ "Example CLI"
    end

    test "confirms the app, then approves the request", %{
      conn: conn,
      started: started,
      user: user
    } do
      html =
        conn
        |> post(~p"/device", device: %{user_code: started.user_code})
        |> html_response(200)

      assert html =~ "Example CLI"
      assert html =~ ~s(id="device_warning")

      conn = post(conn, ~p"/device/decision", user_code: started.user_code, decision: "approve")
      assert html_response(conn, 200) =~ ~s(id="device_done")

      assert {:ok, %{id: id}, ["email"], "example-cli"} = poll(started)
      assert id == user.id
    end

    test "denies the request", %{conn: conn, started: started} do
      post(conn, ~p"/device/decision", user_code: started.user_code, decision: "deny")
      assert poll(started) == {:error, :access_denied}
    end

    test "answers a code that is not a string with the form", %{conn: conn} do
      assert conn |> post(~p"/device", device: %{user_code: ["x"]}) |> html_response(200)

      assert conn
             |> post(~p"/device/decision", user_code: %{"a" => "b"}, decision: "approve")
             |> html_response(200)
    end

    test "refuses an unknown code", %{conn: conn} do
      conn = post(conn, ~p"/device", device: %{user_code: "BCDF-GHJK"})
      assert html_response(conn, 422) =~ "not valid"
    end
  end
end

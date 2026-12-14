defmodule YouWeb.DeviceGrantTest do
  @moduledoc """
  The HTTP side of the device authorization grant (RFC 8628): the device
  authorization endpoint and the device-code grant of the token endpoint.
  """
  use YouWeb.ConnCase, async: true

  alias You.AccountsFixtures
  alias You.DeviceAuthorizations
  alias You.JWT

  @grant "urn:ietf:params:oauth:grant-type:device_code"

  setup do
    {:ok, _app, nil} =
      You.Admin.create_app(%{
        slug: "example-cli",
        name: "Example CLI",
        callback_url: "http://127.0.0.1/oauth/callback",
        application_type: "native"
      })

    :ok
  end

  describe "POST /oauth/device_authorization" do
    test "takes the client_id from HTTP Basic with an empty password", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", Plug.BasicAuth.encode_basic_auth("example-cli", ""))
        |> post(~p"/oauth/device_authorization", scope: "email")

      assert %{"device_code" => _, "user_code" => _} = json_response(conn, 200)
    end

    test "answers invalid_request for a client_id that is not a string", %{conn: conn} do
      conn = post(conn, ~p"/oauth/device_authorization", client_id: %{"a" => "b"})
      assert %{"error" => "invalid_request"} = json_response(conn, 400)
    end

    test "returns the codes and the verification URIs", %{conn: conn} do
      conn = post(conn, ~p"/oauth/device_authorization", client_id: "example-cli", scope: "email")

      assert %{
               "device_code" => device_code,
               "user_code" => user_code,
               "verification_uri" => uri,
               "verification_uri_complete" => complete,
               "expires_in" => 600,
               "interval" => interval
             } = json_response(conn, 200)

      assert is_binary(device_code)
      assert interval == DeviceAuthorizations.interval()
      assert String.ends_with?(uri, "/device")
      assert complete == uri <> "?user_code=" <> user_code
    end

    test "refuses a web app, an unknown client and a missing client_id", %{conn: conn} do
      {:ok, _app, _secret} =
        You.Admin.create_app(%{slug: "web", name: "Web", callback_url: "https://example.com/cb"})

      assert %{"error" => "unauthorized_client"} =
               conn
               |> post(~p"/oauth/device_authorization", client_id: "web")
               |> json_response(400)

      assert %{"error" => "invalid_client"} =
               conn
               |> post(~p"/oauth/device_authorization", client_id: "nope")
               |> json_response(401)

      assert %{"error" => "invalid_request"} =
               conn |> post(~p"/oauth/device_authorization", %{}) |> json_response(400)
    end
  end

  describe "POST /oauth/token (device_code grant)" do
    setup do
      {:ok, started} = DeviceAuthorizations.start("example-cli", "email roles")
      %{started: started}
    end

    defp poll(conn, device_code, client_id \\ "example-cli") do
      post(conn, ~p"/oauth/token",
        grant_type: @grant,
        device_code: device_code,
        client_id: client_id
      )
    end

    test "answers authorization_pending before approval", %{conn: conn, started: started} do
      assert %{"error" => "authorization_pending"} =
               conn |> poll(started.device_code) |> json_response(400)
    end

    test "issues an app-bound token set after approval", %{conn: conn, started: started} do
      user = AccountsFixtures.user_fixture()
      {:ok, request} = DeviceAuthorizations.fetch_pending(started.user_code)
      {:ok, _} = DeviceAuthorizations.approve(request, user)

      assert %{"access_token" => access, "refresh_token" => refresh, "id_token" => id_token} =
               conn |> poll(started.device_code) |> json_response(200)

      assert {:ok, %{"sub" => sub}} = JWT.verify(access)
      assert sub == user.id
      assert {:ok, %{"aud" => "example-cli"}} = JWT.verify(id_token)

      assert %{"access_token" => _} =
               conn
               |> post(~p"/oauth/token",
                 grant_type: "refresh_token",
                 refresh_token: refresh,
                 client_id: "example-cli"
               )
               |> json_response(200)
    end

    test "answers access_denied after a denial", %{conn: conn, started: started} do
      {:ok, request} = DeviceAuthorizations.fetch_pending(started.user_code)
      {:ok, _} = DeviceAuthorizations.deny(request)

      assert %{"error" => "access_denied"} =
               conn |> poll(started.device_code) |> json_response(400)
    end

    test "refuses a missing device_code and another client", %{conn: conn, started: started} do
      assert %{"error" => "invalid_request"} =
               conn
               |> post(~p"/oauth/token", grant_type: @grant, client_id: "example-cli")
               |> json_response(400)

      assert %{"error" => "invalid_client"} =
               conn |> poll(started.device_code, "other-cli") |> json_response(401)
    end

    test "answers invalid_client for a web app and invalid_grant for another native app", %{
      conn: conn,
      started: started
    } do
      {:ok, _web, _secret} =
        You.Admin.create_app(%{
          slug: "web-app",
          name: "Web App",
          callback_url: "https://app.example.com/cb"
        })

      {:ok, _other, nil} =
        You.Admin.create_app(%{
          slug: "other-cli",
          name: "Other CLI",
          callback_url: "http://127.0.0.1/other",
          application_type: "native"
        })

      assert %{"error" => "invalid_client"} =
               conn |> poll(started.device_code, "web-app") |> json_response(401)

      assert %{"error" => "invalid_grant"} =
               conn |> poll(started.device_code, "other-cli") |> json_response(400)
    end

    test "takes the client_id from HTTP Basic with an empty password", %{
      conn: conn,
      started: started
    } do
      conn =
        conn
        |> put_req_header("authorization", Plug.BasicAuth.encode_basic_auth("example-cli", ""))
        |> post(~p"/oauth/token", grant_type: @grant, device_code: started.device_code)

      assert %{"error" => "authorization_pending"} = json_response(conn, 400)
    end
  end
end

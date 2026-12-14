defmodule YouWeb.API.V1.AppsControllerTest do
  use YouWeb.ConnCase, async: false

  setup do
    You.Settings.set(:api_token, "test-api-token")
    :ok
  end

  alias You.Admin

  setup %{conn: conn} do
    conn = put_req_header(conn, "authorization", "Bearer test-api-token")
    %{conn: conn}
  end

  defp app_fixture(attrs \\ %{}) do
    {:ok, app, secret} =
      Admin.create_app(
        Map.merge(
          %{
            slug: "app-#{System.unique_integer([:positive])}",
            name: "My App",
            callback_url: "https://app.example.com/cb"
          },
          attrs
        )
      )

    {app, secret}
  end

  describe "GET /api/v1/apps" do
    test "lists apps without the secret hash", %{conn: conn} do
      {app, _secret} = app_fixture()

      conn = get(conn, ~p"/api/v1/apps")
      assert %{"data" => apps} = json_response(conn, 200)

      assert %{
               "id" => id,
               "slug" => slug,
               "name" => name,
               "callback_url" => callback_url,
               "launch_url" => nil,
               "first_party" => false
             } = Enum.find(apps, &(&1["id"] == app.id))

      assert id == app.id
      assert slug == app.slug
      assert name == app.name
      assert callback_url == app.callback_url

      refute Enum.any?(apps, &Map.has_key?(&1, "client_secret_hash"))
      refute Enum.any?(apps, &Map.has_key?(&1, "client_secret"))
    end
  end

  describe "POST /api/v1/apps" do
    test "creates an app and returns the one-time client secret", %{conn: conn} do
      conn =
        post(conn, ~p"/api/v1/apps", %{
          "slug" => "new-app",
          "name" => "New App",
          "callback_url" => "https://new.example.com/cb",
          "first_party" => true
        })

      assert %{"data" => data} = json_response(conn, 201)
      assert data["slug"] == "new-app"
      assert data["first_party"] == true
      assert is_binary(data["client_secret"])
      refute Map.has_key?(data, "client_secret_hash")

      # The secret is only returned once — it never appears again.
      conn = get(conn, ~p"/api/v1/apps")
      assert %{"data" => [app | _]} = json_response(conn, 200)
      refute Map.has_key?(app, "client_secret")
      refute Map.has_key?(app, "client_secret_hash")
    end

    test "creates a native app with no client secret", %{conn: conn} do
      conn =
        post(conn, ~p"/api/v1/apps", %{
          "slug" => "example-cli",
          "name" => "Example CLI",
          "callback_url" => "http://127.0.0.1/cb",
          "application_type" => "native"
        })

      assert %{"data" => %{"application_type" => "native", "client_secret" => nil}} =
               json_response(conn, 201)
    end

    test "missing required fields is 422", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/apps", %{"slug" => "incomplete"})

      assert %{"error" => "validation_failed", "details" => details} =
               json_response(conn, 422)

      assert details["name"]
      assert details["callback_url"]
    end

    test "duplicate slug is 422", %{conn: conn} do
      {app, _secret} = app_fixture()

      conn =
        post(conn, ~p"/api/v1/apps", %{
          "slug" => app.slug,
          "name" => "Copycat",
          "callback_url" => "https://copy.example.com/cb"
        })

      assert %{"error" => "validation_failed", "details" => %{"slug" => [_ | _]}} =
               json_response(conn, 422)
    end

    # The reservation lives in `App.changeset/2`, so it applies here too, not
    # only behind the console form at `/console/apps/new`.
    test "slug new is reserved and rejected", %{conn: conn} do
      conn =
        post(conn, ~p"/api/v1/apps", %{
          "slug" => "new",
          "name" => "New",
          "callback_url" => "https://new.example.com/cb"
        })

      assert %{"error" => "validation_failed", "details" => %{"slug" => [reason | _]}} =
               json_response(conn, 422)

      assert reason =~ "reserved"
    end
  end

  describe "PATCH /api/v1/apps/:id" do
    test "updates allowed fields", %{conn: conn} do
      {app, _secret} = app_fixture()

      conn =
        patch(conn, ~p"/api/v1/apps/#{app.id}", %{
          "name" => "Renamed",
          "launch_url" => "https://app.example.com/home",
          "first_party" => true
        })

      assert %{"data" => data} = json_response(conn, 200)
      assert data["name"] == "Renamed"
      assert data["launch_url"] == "https://app.example.com/home"
      assert data["first_party"] == true
    end

    test "a native app that becomes web gets a client secret, returned one time", %{conn: conn} do
      {:ok, app, nil} =
        You.Admin.create_app(%{
          slug: "api-cli",
          name: "API CLI",
          callback_url: "http://127.0.0.1/api",
          application_type: "native"
        })

      conn = patch(conn, ~p"/api/v1/apps/#{app.id}", %{"application_type" => "web"})

      assert %{"data" => %{"application_type" => "web", "client_secret" => secret}} =
               json_response(conn, 200)

      assert {:ok, _app} = You.OIDC.authenticate_client(app.slug, secret)
    end

    test "unknown id is 404", %{conn: conn} do
      conn = patch(conn, ~p"/api/v1/apps/0", %{"name" => "Nope"})
      assert %{"error" => "not_found"} = json_response(conn, 404)
    end

    test "invalid update is 422", %{conn: conn} do
      {app, _secret} = app_fixture()

      conn = patch(conn, ~p"/api/v1/apps/#{app.id}", %{"name" => nil})

      assert %{"error" => "validation_failed", "details" => %{"name" => [_ | _]}} =
               json_response(conn, 422)
    end

    test "renaming the slug to new is rejected, not silently ignored", %{conn: conn} do
      {app, _secret} = app_fixture()

      conn = patch(conn, ~p"/api/v1/apps/#{app.id}", %{"slug" => "new"})

      assert %{"error" => "validation_failed", "details" => %{"slug" => [reason | _]}} =
               json_response(conn, 422)

      assert reason =~ "reserved"
      assert Admin.get_app!(app.id).slug == app.slug
    end
  end

  describe "DELETE /api/v1/apps/:id" do
    test "deletes the app", %{conn: conn} do
      {app, _secret} = app_fixture()

      conn = delete(conn, ~p"/api/v1/apps/#{app.id}")
      assert response(conn, 204)

      assert_raise Ecto.NoResultsError, fn -> Admin.get_app!(app.id) end
    end

    test "unknown id is 404", %{conn: conn} do
      conn = delete(conn, ~p"/api/v1/apps/0")
      assert %{"error" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "PUT /api/v1/apps/:id/roles/:user_id" do
    test "assigns a role", %{conn: conn} do
      {app, _secret} = app_fixture()
      user = You.AccountsFixtures.user_fixture()

      conn = put(conn, ~p"/api/v1/apps/#{app.id}/roles/#{user.id}", role: "admin")

      assert %{"data" => %{"user_id" => uid, "role" => "admin"}} = json_response(conn, 200)
      assert uid == user.id
      assert You.Roles.role_for(app.slug, user.id) == "admin"
    end

    test "rejects a role the app does not allow", %{conn: conn} do
      {app, _secret} = app_fixture(%{allowed_roles: ["user"]})
      user = You.AccountsFixtures.user_fixture()

      conn = put(conn, ~p"/api/v1/apps/#{app.id}/roles/#{user.id}", role: "admin")

      assert %{"error" => "invalid_role"} = json_response(conn, 422)
    end

    test "unknown app or user is 404", %{conn: conn} do
      {app, _secret} = app_fixture()

      conn = put(conn, ~p"/api/v1/apps/0/roles/0", role: "admin")
      assert %{"error" => "not_found"} = json_response(conn, 404)

      conn = put(conn, ~p"/api/v1/apps/#{app.id}/roles/0", role: "admin")
      assert %{"error" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "DELETE /api/v1/apps/:id/roles/:user_id" do
    test "removes the assignment", %{conn: conn} do
      {app, _secret} = app_fixture()
      user = You.AccountsFixtures.user_fixture()
      {:ok, _} = You.Roles.set_role(app, user, "admin")

      conn = delete(conn, ~p"/api/v1/apps/#{app.id}/roles/#{user.id}")

      assert response(conn, 204)
      assert You.Roles.role_for(app.slug, user.id) == "user"
    end
  end
end

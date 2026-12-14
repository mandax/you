defmodule You.NativeAppsTest do
  @moduledoc """
  Native public clients (RFC 8252): no client secret, and a loopback callback
  that matches on any port.
  """
  use You.DataCase, async: true

  alias You.Admin

  defp native_app(callback_url \\ "http://127.0.0.1/oauth/callback") do
    Admin.create_app(%{
      slug: "cli-#{System.unique_integer([:positive])}",
      name: "Example CLI",
      callback_url: callback_url,
      application_type: "native"
    })
  end

  describe "create_app/1 for a native app" do
    test "issues no client secret and stores the loopback form of the callback" do
      assert {:ok, app, nil} = native_app("http://[::1]:8400/oauth/callback")

      assert app.application_type == :native
      assert app.client_secret_hash == nil
      assert app.callback_url == "http://127.0.0.1/oauth/callback"
    end

    test "refuses a callback that is not a loopback IP literal" do
      for url <- [
            "https://127.0.0.1/oauth/callback",
            "http://localhost/oauth/callback",
            "http://example.com/oauth/callback",
            "http://127.0.0.1/oauth/callback#frag"
          ] do
        assert {:error, changeset} = native_app(url)
        assert %{callback_url: [_]} = errors_on(changeset), url
      end
    end

    test "refuses a second native app with the same loopback callback" do
      assert {:ok, _app, nil} = native_app("http://127.0.0.1:1000/oauth/callback")
      assert {:error, changeset} = native_app("http://[::1]:2000/oauth/callback")
      assert %{callback_url: ["is already registered to another app"]} = errors_on(changeset)
    end
  end

  test "loopback_form/1 writes an empty path as /" do
    assert Admin.App.loopback_form("http://127.0.0.1:8080") == {:ok, "http://127.0.0.1/"}
    assert Admin.App.loopback_form("http://[::1]:8080?x=1") == {:ok, "http://127.0.0.1/?x=1"}
    assert Admin.App.loopback_form("http://127.0.0.1/cb") == {:ok, "http://127.0.0.1/cb"}
  end

  test "a native app with no callback path matches a callback with no path" do
    {:ok, app, nil} =
      Admin.create_app(%{
        slug: "root-cli",
        name: "Root CLI",
        callback_url: "http://127.0.0.1",
        application_type: "native"
      })

    assert app.callback_url == "http://127.0.0.1/"
    id = app.id
    assert {:ok, %{id: ^id}} = Admin.lookup_app_by_callback("http://127.0.0.1:4100")
    assert {:ok, %{id: ^id}} = Admin.lookup_app_by_callback("http://[::1]:4100/")
  end

  describe "update_app/2" do
    test "a web app that becomes native loses its client secret" do
      {:ok, app, secret} =
        Admin.create_app(%{
          slug: "was-web",
          name: "Was web",
          callback_url: "http://127.0.0.1/cb"
        })

      assert is_binary(secret)

      assert {:ok, app} = Admin.update_app(app, %{application_type: "native"})
      assert app.client_secret_hash == nil
    end
  end

  test "rotate_app_secret/1 refuses a native app" do
    {:ok, app, nil} = native_app()
    assert {:error, changeset} = Admin.rotate_app_secret(app)
    assert %{client_secret_hash: [_]} = errors_on(changeset)
  end

  describe "lookup_app_by_callback/1" do
    setup do
      {:ok, app, nil} = native_app("http://127.0.0.1/oauth/callback?flow=cli")
      %{app: app}
    end

    test "matches a native app on any port and on both loopback literals", %{app: app} do
      for url <- [
            "http://127.0.0.1:53682/oauth/callback?flow=cli",
            "http://[::1]:8080/oauth/callback?flow=cli",
            "http://127.0.0.1/oauth/callback?flow=cli"
          ] do
        assert {:ok, %{id: id}} = Admin.lookup_app_by_callback(url), url
        assert id == app.id
      end
    end

    test "refuses another path, query, scheme or host" do
      for url <- [
            "http://127.0.0.1:53682/oauth/callback",
            "http://127.0.0.1:53682/oauth/callback?flow=other",
            "http://127.0.0.1:53682/oauth/callback/x?flow=cli",
            "https://127.0.0.1:53682/oauth/callback?flow=cli",
            "http://localhost:53682/oauth/callback?flow=cli",
            "http://127.0.0.2:53682/oauth/callback?flow=cli"
          ] do
        assert Admin.lookup_app_by_callback(url) == :error, url
      end
    end

    test "keeps the exact match for a web app with a loopback callback" do
      {:ok, _app, _secret} =
        Admin.create_app(%{
          slug: "web-loopback",
          name: "Web loopback",
          callback_url: "http://127.0.0.1:4000/web/callback"
        })

      assert {:ok, _} = Admin.lookup_app_by_callback("http://127.0.0.1:4000/web/callback")
      assert Admin.lookup_app_by_callback("http://127.0.0.1:4001/web/callback") == :error
    end
  end
end

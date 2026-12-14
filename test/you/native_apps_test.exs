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

  test "loopback_form/1 refuses an authority that is not exactly the host and a port" do
    for url <- [
          "http://127.0.0.1:abc.evil.com/cb",
          "http://127.0.0.1:/cb",
          "http://127.0.0.1:0/cb",
          "http://127.0.0.1:65536/cb",
          "http://127.0.0.1:08080/cb",
          "http://[::1]:x/cb",
          "http://[::1]x/cb",
          "http://[127.0.0.1]/cb"
        ] do
      assert Admin.App.loopback_form(url) == :error, url
    end

    assert Admin.App.loopback_form("http://127.0.0.1:65535/cb") == {:ok, "http://127.0.0.1/cb"}
    assert Admin.App.loopback_form("http://[::1]:1/cb") == {:ok, "http://127.0.0.1/cb"}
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

  describe "a loopback callback of a web app and of a native app" do
    test "a web app cannot take a callback with the loopback form of a native app" do
      {:ok, _native, nil} =
        Admin.create_app(%{
          slug: "loop-cli",
          name: "Loop CLI",
          callback_url: "http://127.0.0.1/loop",
          application_type: "native"
        })

      assert {:error, changeset} =
               Admin.create_app(%{
                 slug: "loop-web",
                 name: "Loop Web",
                 callback_url: "http://127.0.0.1:8080/loop"
               })

      assert %{callback_url: [_]} = errors_on(changeset)
    end

    test "a native app cannot take the loopback form of a web callback" do
      {:ok, web, _secret} =
        Admin.create_app(%{
          slug: "loop-web",
          name: "Loop Web",
          callback_url: "http://[::1]:8080/loop"
        })

      assert {:error, changeset} =
               Admin.create_app(%{
                 slug: "loop-cli",
                 name: "Loop CLI",
                 callback_url: "http://127.0.0.1/loop",
                 application_type: "native"
               })

      assert %{callback_url: [_]} = errors_on(changeset)

      {:ok, other, nil} =
        Admin.create_app(%{
          slug: "other-cli",
          name: "Other CLI",
          callback_url: "http://127.0.0.1/other",
          application_type: "native"
        })

      assert {:error, _changeset} =
               Admin.update_app(web, %{callback_url: "http://127.0.0.1:9/other"})

      assert {:error, _changeset} =
               Admin.update_app(other, %{
                 application_type: "native",
                 callback_url: "http://127.0.0.1/loop"
               })
    end
  end

  describe "a nil application_type" do
    test "is the default at create: a web app with a secret" do
      assert {:ok, app, secret} =
               Admin.create_app(%{
                 slug: "nil-type",
                 name: "Nil type",
                 callback_url: "https://n.example.com/cb",
                 application_type: nil
               })

      assert app.application_type == :web
      assert is_binary(secret)
    end

    test "an empty application_type is the same as nil" do
      assert {:ok, app, secret} =
               Admin.create_app(%{
                 slug: "empty-type",
                 name: "Empty type",
                 callback_url: "https://e.example.com/cb",
                 application_type: ""
               })

      assert app.application_type == :web and is_binary(secret)

      {:ok, native, nil} = native_app()
      assert {:ok, native} = Admin.update_app(native, %{application_type: ""})
      assert native.application_type == :native
    end

    test "is no change at update" do
      {:ok, app, nil} = native_app()
      assert {:ok, app} = Admin.update_app(app, %{application_type: nil, name: "Renamed"})
      assert app.application_type == :native
    end
  end

  describe "a native app that becomes web" do
    setup do
      {:ok, app, nil} =
        Admin.create_app(%{
          slug: "grow-cli",
          name: "Grow CLI",
          callback_url: "http://127.0.0.1/grow",
          application_type: "native"
        })

      %{app: app}
    end

    test "update_app/2 refuses it, because a web app needs a secret", %{app: app} do
      assert {:error, changeset} = Admin.update_app(app, %{application_type: "web"})
      assert %{application_type: [_]} = errors_on(changeset)
      assert Admin.get_app!(app.id).application_type == :native
    end

    test "convert_to_web_app/2 makes a secret and returns it one time", %{app: app} do
      assert {:ok, web, secret} = Admin.convert_to_web_app(app, %{name: "Grow Web"})
      assert web.application_type == :web
      assert web.name == "Grow Web"
      assert is_binary(secret)
      assert {:ok, %{id: id}} = You.OIDC.authenticate_client(app.slug, secret)
      assert id == app.id
    end

    test "convert_to_web_app/2 with a stale native struct keeps the live secret", %{app: app} do
      {:ok, _web, secret} = Admin.convert_to_web_app(app, %{})

      assert {:error, changeset} = Admin.convert_to_web_app(app, %{})
      assert %{application_type: [_]} = errors_on(changeset)
      assert {:ok, _app} = You.OIDC.authenticate_client(app.slug, secret)
    end

    test "convert_to_web_app/2 audits the type change, and an update for other fields", %{
      app: app
    } do
      handler = "convert-audit-#{System.unique_integer([:positive])}"
      test_pid = self()

      :telemetry.attach(
        handler,
        [:you, :audit, :admin, :action],
        fn _event, _measure, meta, _config ->
          if meta[:app_slug] == app.slug, do: send(test_pid, {:audit, meta.action})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, _web, _secret} = Admin.convert_to_web_app(app, %{name: "Grow Renamed"})
      assert_received {:audit, "convert_to_web_app"}
      assert_received {:audit, "update_app"}
    end

    test "convert_to_web_app/2 audits with the slug from before the save", %{app: app} do
      handler = "convert-slug-#{System.unique_integer([:positive])}"
      test_pid = self()

      :telemetry.attach(
        handler,
        [:you, :audit, :admin, :action],
        fn _event, _measure, meta, _config ->
          if meta[:app_slug] in [app.slug, "grow-renamed"],
            do: send(test_pid, {:audit, meta.action, meta.app_slug})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, _web, _secret} = Admin.convert_to_web_app(app, %{slug: "grow-renamed"})
      assert_received {:audit, "convert_to_web_app", slug} when slug == app.slug
      assert_received {:audit, "update_app", slug} when slug == app.slug
    end

    test "convert_to_web_app/2 on a deleted app says that it no longer exists", %{app: app} do
      {:ok, _app} = Admin.delete_app(app)
      assert {:error, changeset} = Admin.convert_to_web_app(app, %{})
      assert %{id: ["no longer exists"]} = errors_on(changeset)
    end

    test "convert_to_web_app/2 with no other field emits no update_app", %{app: app} do
      handler = "convert-audit-#{System.unique_integer([:positive])}"
      test_pid = self()

      :telemetry.attach(
        handler,
        [:you, :audit, :admin, :action],
        fn _event, _measure, meta, _config ->
          if meta[:app_slug] == app.slug, do: send(test_pid, {:audit, meta.action})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      {:ok, _web, _secret} = Admin.convert_to_web_app(app, %{})
      assert_received {:audit, "convert_to_web_app"}
      refute_received {:audit, "update_app"}
    end

    test "convert_to_web_app/2 refuses an app that is already web" do
      {:ok, web, _secret} =
        Admin.create_app(%{
          slug: "web-x",
          name: "Web X",
          callback_url: "https://x.example.com/cb"
        })

      assert {:error, changeset} = Admin.convert_to_web_app(web, %{})
      assert %{application_type: [_]} = errors_on(changeset)
    end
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

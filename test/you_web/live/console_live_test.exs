defmodule YouWeb.ConsoleLiveTest do
  use YouWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias You.{Admin, Accounts, Settings, IdentityProviders}

  setup %{conn: conn} do
    # The default state everywhere except the "feature toggles" describe
    # block below, which is what actually exercises onboarding incomplete
    # and resets this itself — everywhere else, `/console` redirecting to
    # `/console/features` on a fresh instance would just be noise.
    You.Settings.set(:onboarding_completed, true)
    user = You.AccountsFixtures.user_fixture()
    Admin.promote_admin!(user)
    %{conn: log_in_user(conn, user), admin: user}
  end

  test "every view mounts", %{conn: conn} do
    {:ok, _lv, html} = live(conn, ~p"/console")
    assert html =~ "you"

    for view <- ~w(users apps providers audit webhooks settings) do
      {:ok, _lv, html} = live(conn, "/console/#{view}")
      assert html =~ "you"
    end
  end

  describe "feature toggles" do
    setup do
      You.Settings.set(:onboarding_completed, false)
      :ok
    end

    test "first admin login lands on the features screen", %{conn: conn} do
      refute You.Settings.get(:onboarding_completed)

      {:ok, conn} = live(conn, ~p"/console") |> follow_redirect(conn)

      assert html_response(conn, 200) =~ "Choose what this instance offers"
      assert html_response(conn, 200) =~ ~s(phx-submit="save_features")
    end

    # Shown but locked, so an operator can see the feature exists rather than
    # wonder where it went.
    test "mandatory features are listed and disabled", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/console/features")

      assert html =~ "Always on"
      assert html =~ "Password sign-in"
      assert html =~ "disabled"
    end

    test "saving stores the toggles and completes onboarding", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/console/features")

      html =
        lv
        |> form("#features-form", %{
          "features" => %{"feature_passkeys" => "true", "feature_magic_link" => "false"}
        })
        |> render_submit()

      assert html =~ "Features updated"
      assert You.Settings.get(:feature_passkeys) == true
      assert You.Settings.get(:feature_magic_link) == false
      assert You.Settings.get(:onboarding_completed) == true
    end

    test "after onboarding the console opens on the overview", %{conn: conn} do
      You.Settings.set(:onboarding_completed, true)

      {:ok, _lv, html} = live(conn, ~p"/console")

      refute html =~ "Choose what this instance offers"
    end
  end

  describe "features: per-app hostnames panel (#127)" do
    setup do
      on_exit(fn ->
        Application.delete_env(:you, :app_hostname_template)
        Application.delete_env(:you, :hosting_preflight_dns_resolver)
        Application.delete_env(:you, :hosting_preflight_http_client)
      end)

      :ok
    end

    test "no template configured: says so, and never claims well-formed", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/console/features")

      assert html =~ "Hostname template"
      assert html =~ "not set"
      refute html =~ "well-formed"
    end

    test "a well-formed template is shown with its real value", %{conn: conn} do
      Application.put_env(:you, :app_hostname_template, "{label}.you.example.com")

      {:ok, _lv, html} = live(conn, ~p"/console/features")

      assert html =~ "{label}.you.example.com"
      assert html =~ "well-formed"
    end

    # Must-fix: with the template merely present but malformed, `enabled?/0`
    # keeps resolution off (per `You.Hosting`'s own moduledoc), which this
    # panel exists specifically to make visible instead of a silent no-op —
    # a test that only checked the well-formed case would pass even if this
    # branch printed nothing at all.
    test "a malformed template says so rather than silently showing nothing", %{conn: conn} do
      Application.put_env(:you, :app_hostname_template, "not-a-template.example.com")

      {:ok, _lv, html} = live(conn, ~p"/console/features")

      assert html =~ "not-a-template.example.com"
      assert html =~ "not well-formed"
    end

    test "an app whose label has become colliding with canonical is surfaced", %{conn: conn} do
      # `config/test.exs` pins the canonical host to `www.example.com`
      # (`Phoenix.ConnTest`'s own default) precisely so a test like this one
      # can build a real, ordinary template — `{label}.example.com` — and
      # reach a genuine collision with the label `www`, rather than reaching
      # for a degenerate bare `{label}` template that only collides because
      # it renders no domain at all (a shape `You.Hosting.template_valid?/0`
      # now refuses to call well-formed, see #127).
      Application.put_env(:you, :app_hostname_template, "{label}.example.com")

      You.AdminFixtures.insert_legacy_app!("legacy-collider")
      |> Ecto.Changeset.change(hostname_label: "www")
      |> You.Repo.update!()

      assert You.Hosting.canonical_host() == "www.example.com"

      {:ok, _lv, html} = live(conn, ~p"/console/features")

      assert html =~ "collide with the canonical host"
      assert html =~ "audit_hostname_labels"
    end

    test "no app has a hostname label: guidance instead of a Check button", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/console/features")

      assert html =~ "No app has a hostname label yet"
      refute html =~ ~s(phx-click="run_preflight")
    end

    test "running the preflight against a real app reports without blocking the page", %{
      conn: conn
    } do
      Application.put_env(:you, :app_hostname_template, "{label}.example.com")

      {:ok, app, _secret} =
        Admin.create_app(%{
          "name" => "Acme",
          "slug" => "acme",
          "callback_url" => "https://acme.example.com/cb",
          "hostname_label" => "acme"
        })

      Application.put_env(:you, :hosting_preflight_dns_resolver, fn _host ->
        {:error, :nxdomain}
      end)

      {:ok, lv, _html} = live(conn, ~p"/console/features")

      html =
        lv
        |> element(~s(button[phx-click="run_preflight"][phx-value-label="#{app.hostname_label}"]))
        |> render_click()

      # The click returns immediately — the network call has not resolved
      # yet — and the button reads as busy rather than the page hanging.
      # This is the same render_click/1 result, not a fresh render/1 call:
      # the DNS stub above resolves near-instantly, so a second round trip
      # to the LiveView here would race the async completion rather than
      # reliably observing the still-loading state (see the dedicated,
      # deliberately slow stub used below for the disabled-button click
      # assertion).
      assert html =~ "Checking…"
      assert html =~ ~s(phx-value-label="#{app.hostname_label}" disabled)

      html = render_async(lv)
      assert html =~ "no DNS record"
      refute html =~ "Checking…"

      # Once the check has finished, the button is interactive again. Not
      # `=~ "disabled"` alone — the button's own `class` includes the
      # Tailwind variant `disabled:opacity-50`, which contains that
      # substring regardless of the boolean `disabled` attribute's state;
      # matching the attribute's actual position (right after
      # `phx-value-label`, per the component's own attribute order) is what
      # distinguishes "attribute present" from "the word appears in a class
      # name".
      refute lv
             |> element(~s(button[phx-value-label="#{app.hostname_label}"]))
             |> render() =~ ~s(phx-value-label="#{app.hostname_label}" disabled)
    end

    # Every outcome `You.Hosting.Preflight.check/1` can actually produce
    # through this LiveView gets its own plain-English copy, exercised end
    # to end rather than merely asserted at the `Preflight` unit level —
    # this is what would catch `preflight_outcome_copy/1`'s catch-all
    # silently swallowing a real outcome into "unrecognised result" (a typo
    # in an atom name, say) that a `Preflight`-only test could never see,
    # since it never renders through `ConsoleLive` at all. `:invalid_label`
    # is deliberately not exercised here: must-fix #1 means no LiveView
    # interaction can reach it any more (the handler refuses an
    # unrecognised label before `Preflight.check/1` ever runs) — it stays
    # covered at the `Preflight` unit level in `preflight_test.exs`.
    for {name, dns, http, expect, refute_raw} <- [
          {"template_invalid", nil, nil, "template missing or malformed", "template_invalid"},
          {"no_dns_record", {:error, :nxdomain}, nil, "no DNS record", nil},
          {"certificate_mismatch", :ok,
           {:error, %{reason: {:tls_alert, {:certificate_expired, ~c"x"}}}},
           "certificate does not cover this name", "tls_alert"},
          {"unreachable", :ok, {:error, %{reason: :timeout}}, "no response", nil},
          {"wrong_traffic", :ok, {:ok, %{status: 404, body: "nope"}}, "reached something else",
           nil},
          {"ok", :ok, {:ok, %{status: 200, body: %{"issuer" => nil}}}, "reachable", nil}
        ] do
      test "outcome copy: #{name}", %{conn: conn} do
        label = "app-#{unquote(name) |> String.replace("_", "-")}"

        template =
          case unquote(name) do
            "template_invalid" -> nil
            _ -> "{label}.example.com"
          end

        if template, do: Application.put_env(:you, :app_hostname_template, template)

        {:ok, app, _secret} =
          Admin.create_app(%{
            "name" => "Test App",
            "slug" => label,
            "callback_url" => "https://#{label}.example.com/cb",
            "hostname_label" => label
          })

        if dns = unquote(Macro.escape(dns)) do
          Application.put_env(:you, :hosting_preflight_dns_resolver, fn _host -> dns end)
        end

        http =
          case unquote(name) do
            "ok" -> {:ok, %{status: 200, body: %{"issuer" => YouWeb.Endpoint.url()}}}
            _ -> unquote(Macro.escape(http))
          end

        if http,
          do: Application.put_env(:you, :hosting_preflight_http_client, fn _url -> http end)

        {:ok, lv, _html} = live(conn, ~p"/console/features")

        lv
        |> element(~s(button[phx-click="run_preflight"][phx-value-label="#{app.hostname_label}"]))
        |> render_click()

        html = render_async(lv)

        assert html =~ unquote(expect)

        if refute = unquote(refute_raw) do
          refute html =~ refute
        end
      end
    end

    # SSRF guard: `render_hostname/1` string-splices `label` into the
    # template, so a label carrying `/`, `@`, or `:` relocates the outbound
    # request's host, port, userinfo or path entirely — this is a real
    # instance of "an Admin's authority is a row in the database, not shell
    # access to the host network" being used to make the server reach
    # somewhere the Operator never pointed DNS at (a cloud metadata
    # endpoint, an internal admin port, ...). The event handler only ever
    # renders buttons for a real, stored app's label, so a label naming no
    # such app must be refused before any network call — not merely
    # produce a confusing result.
    test "a label naming no real app is refused before any DNS lookup (SSRF guard)", %{
      conn: conn
    } do
      Application.put_env(:you, :app_hostname_template, "{label}.example.com")

      test_pid = self()

      Application.put_env(:you, :hosting_preflight_dns_resolver, fn host ->
        send(test_pid, {:dns_called, host})
        :ok
      end)

      {:ok, lv, _html} = live(conn, ~p"/console/features")

      for crafted <- [
            "localhost:4000/admin/",
            "[::1]:22/",
            "169.254.169.254/latest/meta-data/",
            "user@attacker.example/"
          ] do
        html = render_click(lv, "run_preflight", %{"label" => crafted})
        refute html =~ "Checking…"
      end

      refute_receive {:dns_called, _}, 200
    end

    # Guards the outbound-request amplification concern directly: a stub
    # that blocks until released proves a second trigger while the first
    # check is in flight starts no second task, rather than merely
    # asserting the eventual result (which a debounced-but-leaky
    # implementation could still pass). The second trigger is a raw
    # `render_click(lv, event, params)` rather than a click on the rendered
    # button: the button is already `disabled` while loading (LiveViewTest
    # itself refuses to click a disabled element, which is the harness
    # confirming that half works), so this exercises the server-side guard
    # a forged or replayed socket push would still have to get past.
    test "a second push while one preflight is in flight is ignored, not queued", %{conn: conn} do
      Application.put_env(:you, :app_hostname_template, "{label}.example.com")

      {:ok, app_a, _} =
        Admin.create_app(%{
          "name" => "Acme",
          "slug" => "acme",
          "callback_url" => "https://acme.example.com/cb",
          "hostname_label" => "acme"
        })

      {:ok, app_b, _} =
        Admin.create_app(%{
          "name" => "Beta",
          "slug" => "beta",
          "callback_url" => "https://beta.example.com/cb",
          "hostname_label" => "beta"
        })

      test_pid = self()

      Application.put_env(:you, :hosting_preflight_dns_resolver, fn host ->
        send(test_pid, {:dns_called, host})
        Process.sleep(200)
        {:error, :nxdomain}
      end)

      {:ok, lv, _html} = live(conn, ~p"/console/features")

      lv
      |> element(~s(button[phx-click="run_preflight"][phx-value-label="#{app_a.hostname_label}"]))
      |> render_click()

      render_click(lv, "run_preflight", %{"label" => app_b.hostname_label})

      # Ignored, not queued: the acme button reads busy, the beta button
      # never changed from "Check" — a queued push would eventually flip
      # it to "Checking…" once acme's task finished, which the assertion
      # below (still "acme: no DNS record", never a beta result) also rules
      # out.
      assert lv
             |> element(~s(button[phx-value-label="acme"]))
             |> render() =~ "Checking…"

      refute lv
             |> element(~s(button[phx-value-label="beta"]))
             |> render() =~ "Checking…"

      # The HTML-level guard, exercised for real: a genuine click on either
      # button while acme's check is still in flight (the 200ms sleep in
      # the stub above holds this window open) is refused by LiveViewTest
      # itself, the same way a browser would refuse to click a disabled
      # element — proving `disabled={@preflight_loading}` does something,
      # not just that the substring "disabled" appears in the markup.
      assert_raise ArgumentError, fn ->
        lv
        |> element(~s(button[phx-click="run_preflight"][phx-value-label="beta"]))
        |> render_click()
      end

      assert_receive {:dns_called, "acme.example.com"}, 500
      refute_receive {:dns_called, "beta.example.com"}, 250

      html = render_async(lv)
      assert html =~ "acme: no DNS record"
    end
  end

  describe "apps" do
    # Creation lives at its own page now (`AppLive.New`, #130) — see
    # `test/you_web/live/app_live/new_test.exs`.
    test "a native app shows a public client, not an idle secret", %{conn: conn} do
      {:ok, _web, _secret} =
        You.Admin.create_app(%{
          slug: "list-web",
          name: "List Web",
          callback_url: "https://l.example.com/cb"
        })

      {:ok, _native, nil} =
        You.Admin.create_app(%{
          slug: "list-cli",
          name: "List CLI",
          callback_url: "http://127.0.0.1/list",
          application_type: "native"
        })

      {:ok, lv, _html} = live(conn, "/console/apps")

      assert lv |> element("#app-list-cli-secret") |> render() =~ "public"
      assert lv |> element("#app-list-web-secret") |> render() =~ "run"
    end

    test "the New app button navigates to the registration page", %{conn: conn} do
      {:ok, lv, _html} = live(conn, "/console/apps")

      html =
        lv
        |> element(~s(a[href="/console/apps/new"]))
        |> render()

      assert html =~ "New app"

      # `data-phx-link="redirect"` is what `navigate=` renders; `patch=`
      # would emit `"patch"` with an identical `href`, which would be wrong
      # here since the target is a different LiveView module.
      assert html =~ ~s(data-phx-link="redirect")
    end

    test "delete removes the app", %{conn: conn} do
      {:ok, app, _secret} =
        Admin.create_app(%{
          "name" => "Billing",
          "slug" => "billing",
          "callback_url" => "https://billing.example.com/cb"
        })

      {:ok, lv, _} = live(conn, "/console/apps")

      # Through the rendered button, not a hand-built push: the binding and its
      # confirmation are part of what makes the delete safe.
      html = render(lv)
      assert html =~ ~s(phx-click="delete_app")
      assert html =~ "data-confirm"

      lv
      |> element(~s(button[phx-click="delete_app"][phx-value-id="#{app.id}"]))
      |> render_click()

      assert Admin.list_apps() == []
    end

    test "delete confirm surfaces real consent and role assignment counts", %{conn: conn} do
      {:ok, app, _secret} =
        Admin.create_app(%{
          "name" => "Blast Radius",
          "slug" => "blast-radius",
          "callback_url" => "https://blast-radius.example.com/cb"
        })

      user1 = You.AccountsFixtures.user_fixture()
      user2 = You.AccountsFixtures.user_fixture()
      user3 = You.AccountsFixtures.user_fixture()

      {:ok, _} = Accounts.record_consent(user1, app, ["profile"])
      {:ok, _} = Accounts.record_consent(user2, app, ["profile"])
      {:ok, _} = Accounts.record_consent(user3, app, ["profile"])

      {:ok, _} = You.Roles.set_role(app, user1, "admin")
      {:ok, _} = You.Roles.set_role(app, user2, "admin")

      {:ok, _lv, html} = live(conn, "/console/apps")

      assert html =~
               "permanently deletes 3 consents and 2 role assignments. This cannot be undone."
    end

    test "delete confirm uses singular wording for a count of one", %{conn: conn} do
      {:ok, app, _secret} =
        Admin.create_app(%{
          "name" => "Solo Impact",
          "slug" => "solo-impact",
          "callback_url" => "https://solo-impact.example.com/cb"
        })

      user = You.AccountsFixtures.user_fixture()
      {:ok, _} = Accounts.record_consent(user, app, ["profile"])
      {:ok, _} = You.Roles.set_role(app, user, "admin")

      {:ok, _lv, html} = live(conn, "/console/apps")

      assert html =~ "permanently deletes 1 consent and 1 role assignment. This cannot be undone."
    end

    test "delete confirm uses plural wording for zero counts", %{conn: conn} do
      {:ok, _app, _secret} =
        Admin.create_app(%{
          "name" => "No Impact",
          "slug" => "no-impact",
          "callback_url" => "https://no-impact.example.com/cb"
        })

      {:ok, _lv, html} = live(conn, "/console/apps")

      assert html =~
               "permanently deletes 0 consents and 0 role assignments. This cannot be undone."
    end
  end

  describe "provider setup guidance" do
    test "the new-provider dialog shows steps and the callback URL", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/console/providers")

      html = render_click(lv, "select_new_provider_preset", %{"value" => "github"})

      assert html =~ "Where to get these credentials for Github"
      assert html =~ "Developer settings"
      # The exact field to paste into, and the URL to paste.
      assert html =~ "Authorization callback URL"
      assert html =~ "/auth/github/callback"
      assert html =~ "docs.github.com"
    end

    test "guidance changes with the selected preset", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/console/providers")

      html = render_click(lv, "select_new_provider_preset", %{"value" => "slack"})
      assert html =~ "OAuth &amp; Permissions"
      refute html =~ "Developer settings"
    end

    # The generic preset has no vendor console to describe.
    test "the generic preset shows no guidance", %{conn: conn} do
      {:ok, lv, _} = live(conn, ~p"/console/providers")

      html = render_click(lv, "select_new_provider_preset", %{"value" => "generic"})
      refute html =~ "Where to get these credentials"
    end
  end

  describe "list search" do
    test "apps list filters by name and client id", %{conn: conn} do
      {:ok, _, _} =
        Admin.create_app(%{
          slug: "alpha",
          name: "Alpha",
          callback_url: "https://a.example.com/cb"
        })

      {:ok, _, _} =
        Admin.create_app(%{slug: "beta", name: "Beta", callback_url: "https://b.example.com/cb"})

      {:ok, lv, html} = live(conn, ~p"/console/apps")
      assert html =~ ~s(phx-change="filter_apps")

      html = render_change(lv, "filter_apps", %{"query" => "alph"})
      assert html =~ "Alpha"
      refute html =~ "Beta"

      # Matching the client id, not only the display name.
      html = render_change(lv, "filter_apps", %{"query" => "beta"})
      assert html =~ "Beta"
      refute html =~ "Alpha"
    end

    test "webhooks list has a search box", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/console/webhooks")
      assert html =~ ~s(phx-change="filter_webhooks")
    end

    test "providers list has a search box", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/console/providers")
      assert html =~ ~s(phx-change="filter_providers")
    end
  end

  describe "users" do
    test "change You role via the role dropdown", %{conn: conn} do
      other = You.AccountsFixtures.user_fixture()
      {:ok, lv, _} = live(conn, "/console/users")

      render_click(lv, "edit_user", %{"id" => other.id})
      render_click(lv, "set_you_role", %{"user_id" => other.id, "role" => "admin"})
      assert Accounts.get_user!(other.id).is_admin

      render_click(lv, "set_you_role", %{"user_id" => other.id, "role" => "user"})
      refute Accounts.get_user!(other.id).is_admin
    end

    test "admin cannot revoke their own admin rights", %{conn: conn, admin: admin} do
      {:ok, lv, _} = live(conn, "/console/users")

      render_click(lv, "edit_user", %{"id" => admin.id})
      render_click(lv, "set_you_role", %{"user_id" => admin.id, "role" => "user"})
      assert Accounts.get_user!(admin.id).is_admin
    end

    test "logout revokes sessions and anonymize wipes the account", %{conn: conn} do
      other = You.AccountsFixtures.user_fixture()
      token = Accounts.generate_user_session_token(other)
      {:ok, lv, _} = live(conn, "/console/users")

      render_click(lv, "logout_user", %{"id" => other.id})
      assert Accounts.get_user_by_session_token(token) == nil

      render_click(lv, "anonymize_user", %{"id" => other.id})
      refute Accounts.get_user!(other.id).email == other.email
    end

    test "reset_2fa clears TOTP, wipes recovery codes, revokes sessions, and is audited", %{
      conn: conn
    } do
      other = You.AccountsFixtures.user_fixture()
      {:ok, %{secret: secret}} = Accounts.generate_totp_setup(other)
      other = Accounts.get_user!(other.id)

      {:ok, %{recovery_codes: old_codes}} =
        Accounts.enable_totp(other, NimbleTOTP.verification_code(secret))

      other = Accounts.get_user!(other.id)
      assert other.totp_enabled
      assert Accounts.count_unused_recovery_codes(other) == 8

      session_token = Accounts.generate_user_session_token(other)

      :telemetry.attach(
        "test-reset-2fa-audit",
        [:you, :audit, :admin, :action],
        fn _event, _measurements, metadata, test_pid ->
          send(test_pid, {:audit, metadata})
        end,
        self()
      )

      {:ok, lv, _} = live(conn, "/console/users")
      render_click(lv, "edit_user", %{"id" => other.id})
      html = render_click(lv, "reset_2fa", %{"id" => other.id})

      assert html =~ "Two-factor authentication reset"

      reset_user = Accounts.get_user!(other.id)
      refute reset_user.totp_enabled
      assert reset_user.totp_secret == nil
      assert Accounts.count_unused_recovery_codes(reset_user) == 0
      assert Accounts.get_user_by_session_token(session_token) == nil

      for code <- old_codes do
        assert {:error, :invalid_code} = Accounts.verify_recovery_code(reset_user, code)
      end

      assert_receive {:audit, %{action: "reset_2fa", target: email}}
      assert email == other.email

      :telemetry.detach("test-reset-2fa-audit")
    end

    test "a user can re-enroll TOTP after an admin reset", %{conn: conn} do
      other = You.AccountsFixtures.user_fixture()
      {:ok, %{secret: secret}} = Accounts.generate_totp_setup(other)
      other = Accounts.get_user!(other.id)
      {:ok, _} = Accounts.enable_totp(other, NimbleTOTP.verification_code(secret))
      other = Accounts.get_user!(other.id)

      {:ok, lv, _} = live(conn, "/console/users")
      render_click(lv, "edit_user", %{"id" => other.id})
      render_click(lv, "reset_2fa", %{"id" => other.id})

      reset_user = Accounts.get_user!(other.id)
      refute reset_user.totp_enabled

      {:ok, %{secret: new_secret}} = Accounts.generate_totp_setup(reset_user)
      reset_user = Accounts.get_user!(reset_user.id)

      assert {:ok, %{totp_enabled: true, recovery_codes: new_codes}} =
               Accounts.enable_totp(reset_user, NimbleTOTP.verification_code(new_secret))

      assert length(new_codes) == 8
      final_user = Accounts.get_user!(reset_user.id)
      assert final_user.totp_enabled
      assert Accounts.count_unused_recovery_codes(final_user) == 8
    end

    test "filters narrow the user list", %{conn: conn} do
      You.AccountsFixtures.user_fixture(%{email: "findme@example.com"})
      {:ok, lv, _} = live(conn, "/console/users")

      html = render_change(lv, "filter_users", %{"email" => "findme"})
      assert html =~ "findme@example.com"

      html = render_change(lv, "filter_users", %{"email" => "no-such-user"})
      refute html =~ "findme@example.com"

      render_change(lv, "filter_users", %{"email" => ""})

      html = render_click(lv, "filter_users", %{"filter_key" => "status", "value" => "confirmed"})
      assert html =~ "findme@example.com"

      html =
        render_click(lv, "filter_users", %{"filter_key" => "status", "value" => "unconfirmed"})

      refute html =~ "findme@example.com"

      You.Repo.get_by!(You.Accounts.User, email: "findme@example.com")
      |> You.AccountsFixtures.deactivate_user()

      html =
        render_click(lv, "filter_users", %{"filter_key" => "status", "value" => "deactivated"})

      assert html =~ "findme@example.com"
      assert html =~ ~r/>\s*off\s*</
    end

    test "app and role filters compose", %{conn: conn, admin: admin} do
      {:ok, app, _secret} =
        Admin.create_app(%{
          "name" => "Combo App",
          "slug" => "combo-app",
          "callback_url" => "https://combo.example.com/cb"
        })

      other = You.AccountsFixtures.user_fixture()
      {:ok, _} = You.Roles.set_role(app, admin, "admin")
      {:ok, lv, _} = live(conn, "/console/users")

      render_click(lv, "filter_users", %{"filter_key" => "app", "value" => to_string(app.id)})
      html = render_click(lv, "filter_users", %{"filter_key" => "role", "value" => "admin"})

      assert html =~ admin.email
      refute html =~ other.email
    end
  end

  describe "users pagination" do
    # 55 users sorting ahead of the target alphabetically, so the target
    # lands on page 2 of the unfiltered, 50-per-page list.
    defp seed_paginated_users(target_email) do
      for n <- 1..55 do
        n_str = n |> to_string() |> String.pad_leading(2, "0")
        You.AccountsFixtures.unconfirmed_user_fixture(%{email: "aaa-#{n_str}@example.com"})
      end

      You.AccountsFixtures.unconfirmed_user_fixture(%{email: target_email})
    end

    test "a filter finds a match that is not on page 1", %{conn: conn} do
      seed_paginated_users("zzz-findme@example.com")

      {:ok, lv, html} = live(conn, "/console/users")
      refute html =~ "zzz-findme@example.com"

      filtered = render_change(lv, "filter_users", %{"email" => "zzz-findme"})
      assert filtered =~ "zzz-findme@example.com"
    end

    # Filters live in the query string so a filtered view is shareable and
    # survives a refresh — and so the pager cannot widen it, which is what a
    # pager that builds its own `?page=` does.
    test "a filter is reflected in the URL", %{conn: conn} do
      seed_paginated_users("zzz-findme@example.com")
      {:ok, lv, _html} = live(conn, "/console/users")

      render_change(lv, "filter_users", %{"email" => "zzz-findme"})

      assert_patch(lv, "/console/users?email=zzz-findme")
    end

    test "a filtered URL restores that filter on a fresh mount", %{conn: conn} do
      seed_paginated_users("zzz-findme@example.com")

      {:ok, _lv, html} = live(conn, "/console/users?email=zzz-findme")

      assert html =~ "zzz-findme@example.com"
      # A user the seed really does create, and the filter really does exclude.
      refute html =~ "aaa-01@example.com"
    end

    test "paging preserves the filter instead of widening the list", %{conn: conn} do
      # Sixty matching users so the filtered list spans two pages, plus users
      # that do not match — without those there is nothing for a dropped
      # filter to widen *to*, and the test cannot detect the bug it names.
      for i <- 1..60 do
        You.AccountsFixtures.user_fixture(%{
          email: "keep-#{String.pad_leading(to_string(i), 2, "0")}@example.com"
        })
      end

      for i <- 1..20 do
        You.AccountsFixtures.user_fixture(%{
          email: "zother-#{String.pad_leading(to_string(i), 2, "0")}@example.com"
        })
      end

      {:ok, lv, _html} = live(conn, "/console/users?email=keep-")

      next = lv |> element("a", "Next") |> render_click()

      assert_patch(lv, "/console/users?email=keep-&page=2")
      assert next =~ "keep-60@example.com"
      refute next =~ "zother-01@example.com"
    end

    # The filter means "explicitly granted" while the Access column shows the
    # effective role, so an empty result needs to explain itself rather than
    # looking like a bug.
    test "an empty role filter explains that defaults are not grants", %{conn: conn} do
      {:ok, _app, _} =
        You.Admin.create_app(%{
          slug: "gr",
          name: "Gr",
          callback_url: "https://gr.example.com/cb",
          default_role: "admin",
          allowed_roles: ["user", "admin"]
        })

      You.AccountsFixtures.user_fixture()

      {:ok, _lv, html} = live(conn, "/console/users?role=admin")

      assert html =~ "No user has been explicitly granted"
      assert html =~ "are not grants"
    end

    test "an unfiltered first page emits no query string", %{conn: conn} do
      seed_paginated_users("zzz-findme@example.com")
      {:ok, lv, _html} = live(conn, "/console/users?email=zzz")

      render_change(lv, "filter_users", %{"email" => ""})

      assert_patch(lv, "/console/users")
    end

    test "the displayed total is the filtered count, not the page length", %{conn: conn} do
      seed_paginated_users("zzz-findme@example.com")

      {:ok, lv, html} = live(conn, "/console/users")

      # A page holds at most 50 rows; the total must come from a count query,
      # not `length/1` of that page — so it must read more than 50 even
      # though only 50 rows are on screen.
      assert [_, total] = Regex.run(~r{1–50 of\s*<span[^>]*>(\d+)</span>\s*users}, html)
      assert String.to_integer(total) > 50

      filtered = render_change(lv, "filter_users", %{"email" => "zzz-findme"})
      assert Regex.match?(~r{1–1 of\s*<span[^>]*>1</span>\s*users}, filtered)
    end

    test "changing a filter returns to page 1", %{conn: conn} do
      seed_paginated_users("zzz-findme@example.com")

      {:ok, lv, _html} = live(conn, "/console/users?page=2")
      assert render(lv) =~ "zzz-findme@example.com"

      render_change(lv, "filter_users", %{"email" => ""})
      assert_patch(lv, "/console/users")
      refute render(lv) =~ "zzz-findme@example.com"
    end

    test "a page beyond the last clamps to the last page instead of rendering empty", %{
      conn: conn
    } do
      seed_paginated_users("zzz-findme@example.com")

      {:ok, _lv, html} = live(conn, "/console/users?page=999")
      # Clamped to the last real page (2 of 57 users at 50/page) rather than
      # rendering an empty table for a page that doesn't exist.
      assert html =~ "zzz-findme@example.com"
    end

    test "passkey, identity and role-assignment lookups are scoped to the visible page", %{
      conn: conn
    } do
      seed_paginated_users("zzz-findme@example.com")
      off_page = Accounts.get_user_by_email("aaa-01@example.com")

      %You.Accounts.Passkey{}
      |> You.Accounts.Passkey.changeset(%{
        user_id: off_page.id,
        credential_id: :crypto.strong_rand_bytes(16),
        public_key: :crypto.strong_rand_bytes(16)
      })
      |> You.Repo.insert!()

      {:ok, app, _secret} =
        Admin.create_app(%{
          "name" => "Off Page App",
          "slug" => "off-page-app",
          "callback_url" => "https://off-page-app.example.com/cb"
        })

      {:ok, _} = You.Roles.set_role(app, off_page, "admin")

      # Page 2 holds only "aaa-51".."aaa-55" and the target — this just
      # asserts the page renders correctly with an off-page user carrying
      # stats; the scoping itself is covered at the context level in
      # AdminTest/RolesTest ("scoped to exactly the users returned").
      {:ok, _lv, html} = live(conn, "/console/users?page=2")
      assert html =~ "zzz-findme@example.com"
      refute html =~ "aaa-01@example.com"
    end
  end

  describe "app roles" do
    test "assign a per-app role from the users view", %{conn: conn} do
      {:ok, app, _secret} =
        Admin.create_app(%{
          "name" => "Role App",
          "slug" => "role-app",
          "callback_url" => "https://role-app.example.com/cb"
        })

      other = You.AccountsFixtures.user_fixture()
      {:ok, lv, _} = live(conn, "/console/users")

      render_click(lv, "edit_user", %{"id" => other.id})

      render_click(lv, "save_app_role", %{
        "app_id" => app.id,
        "user_id" => other.id,
        "role" => "admin"
      })

      assert You.Roles.role_for(app.slug, other.id) == "admin"
    end
  end

  describe "audit" do
    test "filter narrows events by name and details", %{conn: conn} do
      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "probe",
        target: "needle-xyz"
      })

      _ = :sys.get_state(You.Audit.Streamer)
      {:ok, lv, _} = live(conn, "/console/audit")
      assert render(lv) =~ "needle-xyz"

      assert render_change(lv, "filter_audit", %{"filter" => "needle"}) =~ "needle-xyz"
      refute render_change(lv, "filter_audit", %{"filter" => "no-such-event"}) =~ "needle-xyz"
    end

    test "app select is wired to filter_audit_app", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console/audit")

      assert html =~ ~s(id="filter-audit-app")
      assert html =~ ~s(data-on-change="filter_audit_app")
    end

    test "app filter narrows events to that app and resetting shows everything again", %{
      conn: conn
    } do
      {:ok, app_a, _secret} =
        Admin.create_app(%{
          "name" => "Audit App A",
          "slug" => "audit-app-a",
          "callback_url" => "https://audit-app-a.example.com/cb"
        })

      {:ok, _app_b, _secret} =
        Admin.create_app(%{
          "name" => "Audit App B",
          "slug" => "audit-app-b",
          "callback_url" => "https://audit-app-b.example.com/cb"
        })

      # app-scoped events, one per app
      {:ok, _} = Admin.update_app(app_a, %{"name" => "Audit App A Renamed"})

      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "update_app",
        app_slug: "audit-app-b"
      })

      # event with no app_slug at all in its metadata
      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "promote_admin",
        target_user_id: 999,
        target_email: "noone@example.com"
      })

      _ = :sys.get_state(You.Audit.Streamer)
      {:ok, lv, html} = live(conn, "/console/audit")

      # sanity: all three events show up unfiltered. Assertions below key on
      # `app_slug=&quot;...&quot;` (the metadata brief, HTML-escaped by HEEx)
      # rather than a bare slug, since the bare slug also appears as a
      # `data-value` on the (always fully populated) app select options —
      # matching on that would pass even if the filter did nothing.
      assert html =~ "action=&quot;update_app&quot;"
      assert html =~ "action=&quot;promote_admin&quot;"

      filtered_a =
        render_click(lv, "filter_audit_app", %{"value" => "audit-app-a"})

      assert filtered_a =~ "app_slug=&quot;audit-app-a&quot;"
      refute filtered_a =~ "app_slug=&quot;audit-app-b&quot;"
      refute filtered_a =~ "action=&quot;promote_admin&quot;"

      filtered_b =
        render_click(lv, "filter_audit_app", %{"value" => "audit-app-b"})

      assert filtered_b =~ "app_slug=&quot;audit-app-b&quot;"
      refute filtered_b =~ "app_slug=&quot;audit-app-a&quot;"
      refute filtered_b =~ "action=&quot;promote_admin&quot;"

      reset = render_click(lv, "filter_audit_app", %{"value" => ""})

      assert reset =~ "app_slug=&quot;audit-app-a&quot;"
      assert reset =~ "app_slug=&quot;audit-app-b&quot;"
      assert reset =~ "action=&quot;promote_admin&quot;"
    end

    # Role events predating the app_slug metadata carry the slug only in
    # `target`. The filter recovers it from there — but only for those actions,
    # so an unrelated event whose target happens to equal a slug stays out.
    test "the app filter catches legacy role events and nothing else", %{conn: conn} do
      {:ok, _app, _secret} =
        Admin.create_app(%{
          "name" => "Legacy",
          "slug" => "legacy-app",
          "callback_url" => "https://legacy-app.example.com/cb"
        })

      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "set_role",
        target: "legacy-app:someone@example.com",
        role: "admin"
      })

      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "set_roles",
        target: "legacy-app",
        role: "user"
      })

      # Same target string, unrelated action: must not be swept in.
      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "delete_webhook",
        target: "legacy-app"
      })

      _ = :sys.get_state(You.Audit.Streamer)
      {:ok, lv, _html} = live(conn, "/console/audit")

      filtered = render_click(lv, "filter_audit_app", %{"value" => "legacy-app"})

      assert filtered =~ "action=&quot;set_role&quot;"
      assert filtered =~ "action=&quot;set_roles&quot;"
      refute filtered =~ "action=&quot;delete_webhook&quot;"
    end
  end

  describe "audit pagination" do
    # `Streamer` is a single process shared across the whole test run, so
    # each call gets its own run id woven into every target — otherwise a
    # fixed "evt-01".."evt-60" from an earlier test in this describe block
    # would still be sitting in the ring and collide with this call's own
    # events. 60 events, newest first out of the ring — "…-60" lands on
    # page 1, "…-01" (the oldest of this batch) lands on page 2.
    defp seed_audit_events do
      run = System.unique_integer([:positive])

      for n <- 1..60 do
        :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
          action: "probe",
          target: "evt-#{run}-#{n |> to_string() |> String.pad_leading(2, "0")}"
        })
      end

      _ = :sys.get_state(You.Audit.Streamer)
      "evt-#{run}-"
    end

    test "pages the ring 50 at a time, newest first", %{conn: conn} do
      prefix = seed_audit_events()

      {:ok, lv, html} = live(conn, "/console/audit")
      assert html =~ prefix <> "60"
      refute html =~ prefix <> "01"

      page2 = render_click(element(lv, "a", "Next"))
      assert page2 =~ prefix <> "01"
      refute page2 =~ prefix <> "60"
    end

    test "a page beyond the last clamps instead of rendering empty", %{conn: conn} do
      prefix = seed_audit_events()

      {:ok, _lv, html} = live(conn, "/console/audit?page=999")
      assert html =~ prefix <> "01"
    end

    test "filtering the ring resets to page 1", %{conn: conn} do
      prefix = seed_audit_events()

      {:ok, lv, _html} = live(conn, "/console/audit?page=2")
      assert render(lv) =~ prefix <> "01"

      render_change(lv, "filter_audit", %{"filter" => prefix <> "6"})

      # The filter travels in the URL and `page` is dropped, so the patch
      # target proves both halves at once: back to page 1, filter preserved.
      assert_patch(lv, "/console/audit?filter=#{prefix}6")
      assert render(lv) =~ prefix <> "60"
    end

    test "a 5s tick re-slices the refreshed ring without moving the page", %{conn: conn} do
      prefix = seed_audit_events()

      {:ok, lv, _html} = live(conn, "/console/audit?page=2")
      assert render(lv) =~ prefix <> "01"

      send(lv.pid, :refresh)
      assert render(lv) =~ prefix <> "01"
      refute render(lv) =~ prefix <> "60"
    end
  end

  describe "settings" do
    test "renders as tabs, defaulting to the first", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console/settings")

      assert html =~ ~s(role="tablist")
      assert html =~ "Session &amp; tokens"
      assert html =~ ~s(href="/console/settings/mail")
      # Asserted as independent attributes rather than one contiguous string:
      # attribute order is not part of the contract, and pinning it makes an
      # unrelated addition look like a regression.
      assert html =~ ~s(id="tabpanel-session")
      assert html =~ ~s(role="tabpanel")
      assert html =~ ~s(aria-labelledby="tab-session")
      refute html =~ "SMTP host"
    end

    test "the tab path segment selects the matching tab", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console/settings/mail")

      assert html =~ "SMTP host"
      refute html =~ "Session expiry"
    end

    test "an unknown tab falls back to the first tab rather than blanking", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console/settings/bogus")

      assert html =~ "Session expiry"
      assert html =~ ~r/id="tab-session"[^>]*aria-selected="true"/
    end

    # Federation is the one tab whose contract is "renders no form". That is
    # exactly what a refactor of the hoisted wrapper would break, and what a
    # reviewer misread as already broken.
    test "the Federation tab renders reference material and no form", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console/settings/federation")

      refute html =~ "Save settings"
      refute html =~ "save_settings"
      assert html =~ "openid-configuration"
    end

    # Five fields changed tab in this consolidation. Naming each one here is
    # what stops one being dropped from the UI unnoticed, which would leave it
    # configurable only through the database.
    test "the Integrations tab carries every field that moved into it", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console/settings/integrations")

      for name <- ~w(scim_bearer_token audit_webhook_url api_token analytics_src analytics_domain) do
        assert html =~ ~s(name="#{name}"), "#{name} is missing from the Integrations tab"
      end
    end

    test "saving persists SCIM token and audit webhook", %{conn: conn} do
      on_exit(fn -> Application.put_env(:you, :audit_webhook_url, "") end)
      {:ok, lv, _} = live(conn, "/console/settings/integrations")

      render_submit(form(lv, "form[phx-submit=save_settings]"), %{
        "scim_bearer_token" => "sekret",
        "audit_webhook_url" => "https://hooks.example.com/audit"
      })

      assert Settings.get(:scim_bearer_token) == "sekret"
      assert Settings.get(:audit_webhook_url) == "https://hooks.example.com/audit"
    end

    test "flipping deployment mode reshapes the console for this session", %{conn: conn} do
      {:ok, _app, _secret} =
        Admin.create_app(%{
          slug: "solo",
          name: "Solo",
          callback_url: "https://solo.example.com/cb"
        })

      {:ok, lv, html} = live(conn, "/console/settings/deployment")
      refute html =~ ~s(href="/console/apps/solo")

      render_submit(form(lv, "form[phx-submit=save_settings]"), %{"you_mode" => "single"})

      assert You.Mode.single?()
      assert render(lv) =~ ~s(href="/console/apps/solo")
    end

    test "secrets are write-only: never rendered, blank keeps current, clear removes", %{
      conn: conn
    } do
      Settings.set(:erlang_cookie, "super-secret-cookie")
      on_exit(fn -> Settings.set(:erlang_cookie, "") end)

      {:ok, lv, _html} = live(conn, "/console/settings/distribution")

      refute render(lv) =~ "super-secret-cookie"

      render_submit(form(lv, "form[phx-submit=save_settings]"), %{"erlang_cookie" => ""})

      assert Settings.get(:erlang_cookie) == "super-secret-cookie"

      render_submit(form(lv, "form[phx-submit=save_settings]"), %{
        "erlang_cookie" => "new-cookie"
      })

      assert Settings.get(:erlang_cookie) == "new-cookie"

      render_click(lv, "clear_setting", %{"key" => "erlang_cookie"})
      assert Settings.get(:erlang_cookie) == ""
    end

    test "saving one tab leaves another tab's settings untouched", %{conn: conn} do
      Settings.set(:mail_from, "noreply@example.com")
      on_exit(fn -> Settings.set(:mail_from, "") end)

      {:ok, lv, _html} = live(conn, "/console/settings/session")

      render_submit(form(lv, "form[phx-submit=save_settings]"), %{
        "jwt_expiry_hours" => "48"
      })

      assert Settings.get(:jwt_expiry_hours) == 48
      assert Settings.get(:mail_from) == "noreply@example.com"
    end
  end

  describe "providers" do
    test "the nav links to the providers view", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console")
      assert html =~ ~s(href="/console/providers")
      assert html =~ "Providers"
    end

    test "create from a preset expands the preset's endpoints", %{conn: conn} do
      {:ok, lv, _} = live(conn, "/console/providers")

      # Selecting the preset through the real select event first, matching how
      # a browser would: `form/3` refuses to override a hidden input to a
      # value the DOM doesn't already carry.
      render_click(lv, "select_new_provider_preset", %{"value" => "google"})

      html =
        lv
        |> form("#new-provider-form", %{
          "slug" => "google",
          "client_id" => "gid",
          "client_secret" => "gsecret"
        })
        |> render_submit()

      assert [provider] = IdentityProviders.list_providers()
      assert provider.slug == "google"
      assert provider.kind == "google"
      assert provider.display_name == "Google"
      assert provider.issuer == "https://accounts.google.com"
      assert provider.client_id == "gid"
      assert html =~ "google"
    end

    test "create a generic provider with hand-entered endpoints", %{conn: conn} do
      {:ok, lv, _} = live(conn, "/console/providers")

      lv
      |> form("#new-provider-form", %{
        "preset" => "generic",
        "slug" => "okta",
        "display_name" => "Okta",
        "client_id" => "cid",
        "client_secret" => "csecret",
        "issuer" => "https://example.okta.com",
        "authorize_url" => "https://example.okta.com/authorize",
        "token_url" => "https://example.okta.com/token",
        "userinfo_url" => "https://example.okta.com/userinfo",
        "scopes" => "openid email profile"
      })
      |> render_submit()

      assert [provider] = IdentityProviders.list_providers()
      assert provider.slug == "okta"
      assert provider.kind == "generic"
      assert provider.issuer == "https://example.okta.com"
    end

    test "the preset select is wired to select_new_provider_preset", %{conn: conn} do
      {:ok, _lv, html} = live(conn, "/console/providers")

      assert html =~ ~s(id="new-provider-preset")
      assert html =~ ~s(data-on-change="select_new_provider_preset")
    end

    test "picking a named preset hides the endpoint fields the generic preset shows",
         %{conn: conn} do
      {:ok, lv, html} = live(conn, "/console/providers")
      # "generic" is the default preset, so the endpoint fields start visible.
      assert html =~ ~s(name="authorize_url")

      html = render_click(lv, "select_new_provider_preset", %{"value" => "google"})
      refute html =~ ~s(name="authorize_url")

      html = render_click(lv, "select_new_provider_preset", %{"value" => "generic"})
      assert html =~ ~s(name="authorize_url")
    end

    test "edit updates display name and endpoints", %{conn: conn} do
      {:ok, provider} =
        IdentityProviders.create_provider(%{
          "slug" => "okta",
          "display_name" => "Okta",
          "kind" => "generic",
          "client_id" => "cid",
          "client_secret" => "csecret"
        })

      {:ok, lv, _} = live(conn, "/console/providers")

      render_click(lv, "edit_provider", %{"id" => provider.id})

      lv
      |> form("#edit-provider-form", %{
        "display_name" => "Okta (renamed)",
        "client_id" => "new-cid",
        "issuer" => "https://renamed.okta.com"
      })
      |> render_submit()

      updated = IdentityProviders.get_provider!(provider.id)
      assert updated.display_name == "Okta (renamed)"
      assert updated.client_id == "new-cid"
      assert updated.issuer == "https://renamed.okta.com"
    end

    test "the edit sheet is wired to open on edit_provider and close on cancel_edit_provider", %{
      conn: conn
    } do
      {:ok, provider} =
        IdentityProviders.create_provider(%{
          "slug" => "okta",
          "display_name" => "Okta",
          "kind" => "generic"
        })

      {:ok, lv, html} = live(conn, "/console/providers")
      refute html =~ ~s(id="edit-provider-form")

      html = render_click(lv, "edit_provider", %{"id" => provider.id})
      assert html =~ ~s(id="edit-provider-form")
      assert html =~ ~s(phx-submit="update_provider")

      html = render_click(lv, "cancel_edit_provider", %{})
      refute html =~ ~s(id="edit-provider-form")
    end

    test "the client secret never appears in rendered HTML, and a blank secret on save preserves the stored one",
         %{conn: conn} do
      {:ok, provider} =
        IdentityProviders.create_provider(%{
          "slug" => "okta",
          "display_name" => "Okta",
          "kind" => "generic",
          "client_id" => "cid",
          "client_secret" => "super-secret-value"
        })

      {:ok, lv, html} = live(conn, "/console/providers")
      refute html =~ "super-secret-value"

      html = render_click(lv, "edit_provider", %{"id" => provider.id})
      refute html =~ "super-secret-value"

      lv
      |> form("#edit-provider-form", %{
        "display_name" => "Okta",
        "client_secret" => ""
      })
      |> render_submit()

      updated = IdentityProviders.get_provider!(provider.id)
      assert IdentityProviders.decrypt_secret(updated) == "super-secret-value"

      # Saving closes the edit sheet, so it has to be reopened before the form
      # can be found again for the second submission.
      render_click(lv, "edit_provider", %{"id" => provider.id})

      lv
      |> form("#edit-provider-form", %{
        "display_name" => "Okta",
        "client_secret" => "rotated-secret"
      })
      |> render_submit()

      rotated = IdentityProviders.get_provider!(provider.id)
      assert IdentityProviders.decrypt_secret(rotated) == "rotated-secret"
    end

    test "toggling enabled is wired to a real switch control", %{conn: conn} do
      {:ok, provider} =
        IdentityProviders.create_provider(%{
          "slug" => "okta",
          "display_name" => "Okta",
          "kind" => "generic"
        })

      {:ok, lv, html} = live(conn, "/console/providers")
      assert html =~ ~s(phx-click="toggle_provider")
      assert html =~ ~s(phx-value-id="#{provider.id}")

      render_click(lv, "toggle_provider", %{"id" => provider.id})
      refute IdentityProviders.get_provider!(provider.id).enabled

      render_click(lv, "toggle_provider", %{"id" => provider.id})
      assert IdentityProviders.get_provider!(provider.id).enabled
    end

    test "delete is confirmed before it fires", %{conn: conn} do
      {:ok, provider} =
        IdentityProviders.create_provider(%{
          "slug" => "okta",
          "display_name" => "Okta",
          "kind" => "generic"
        })

      {:ok, lv, html} = live(conn, "/console/providers")

      # Confirm the same `<button>` carries `phx-click="delete_provider"`,
      # `phx-value-id`, and `data-confirm` together — not merely that each
      # string appears somewhere in the page.
      [_, button_markup] =
        Regex.run(~r/(<button[^>]*phx-click="delete_provider"[^>]*>)/, html)

      assert button_markup =~ ~s(phx-value-id="#{provider.id}")
      assert button_markup =~ "data-confirm="

      render_click(lv, "delete_provider", %{"id" => provider.id})
      assert IdentityProviders.list_providers() == []
    end

    test "discover autofills the generic form from the issuer", %{conn: conn} do
      plug = fn conn, _opts ->
        body =
          Jason.encode!(%{
            "issuer" => "https://idp.example.com",
            "authorization_endpoint" => "https://idp.example.com/authorize",
            "token_endpoint" => "https://idp.example.com/token",
            "userinfo_endpoint" => "https://idp.example.com/userinfo",
            "scopes_supported" => ["openid", "email"]
          })

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, body)
      end

      issuer = You.StubServer.start!(plug)

      {:ok, lv, _html} = live(conn, "/console/providers")
      render_click(lv, "select_new_provider_preset", %{"value" => "generic"})

      html =
        lv
        |> form("form[phx-submit=discover_provider]", %{"issuer" => issuer})
        |> render_submit()

      assert html =~ "https://idp.example.com/authorize"
      assert html =~ "https://idp.example.com/token"
    end
  end

  describe "per-section data loading" do
    test "overview renders live counts rather than cached rows", %{conn: conn} do
      You.Settings.set(:onboarding_completed, true)
      You.AccountsFixtures.user_fixture()
      extra_admin = You.AccountsFixtures.user_fixture()
      Admin.promote_admin!(extra_admin)

      {:ok, _lv, html} = live(conn, "/console")

      assert metric_value(html, "Users") == Admin.count_users()
      assert metric_value(html, "Admins") == Admin.count_admins()
    end

    test "patching to another view loads that view's data", %{conn: conn} do
      {:ok, lv, _html} = live(conn, "/console/audit")

      html = lv |> element("a", "add a webhook for durable retention") |> render_click()

      assert html =~ "Add endpoint"
    end

    test "logout_user reloads only the user list, not the app list also shown on that view", %{
      conn: conn
    } do
      other = You.AccountsFixtures.user_fixture()
      token = Accounts.generate_user_session_token(other)
      {:ok, lv, _html} = live(conn, "/console/users")

      {:ok, _app, _secret} =
        Admin.create_app(%{
          "name" => "Side App",
          "slug" => "side-app",
          "callback_url" => "https://side.example.com/cb"
        })

      html = render_click(lv, "logout_user", %{"id" => other.id})

      assert Accounts.get_user_by_session_token(token) == nil
      refute html =~ "Side App"
    end

    test "the 5s tick reloads the audit feed only on the overview and audit views", %{
      conn: conn
    } do
      You.Settings.set(:onboarding_completed, true)
      {:ok, lv, _html} = live(conn, "/console")

      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "probe",
        target: "tick-event"
      })

      _ = :sys.get_state(You.Audit.Streamer)
      refute render(lv) =~ "tick-event"

      send(lv.pid, :refresh)
      assert render(lv) =~ "tick-event"
    end

    test "the 5s tick does not re-query users, apps, or providers on other views", %{
      conn: conn
    } do
      {:ok, lv, html} = live(conn, "/console/apps")
      refute html =~ "Ghost App"

      {:ok, _app, _secret} =
        Admin.create_app(%{
          "name" => "Ghost App",
          "slug" => "ghost-app",
          "callback_url" => "https://ghost.example.com/cb"
        })

      send(lv.pid, :refresh)
      refute render(lv) =~ "Ghost App"
    end
  end

  describe "path-based sections (#136)" do
    # `render_patch/2` alone doesn't prove this: it succeeds against *any*
    # route the router can resolve, including one belonging to a different
    # LiveView, so it cannot tell a same-process patch from a silent
    # remount. Clicking the real sidebar link is the only way to exercise
    # what the browser actually does — `data-phx-link="patch"` is what
    # keeps the client from doing a full navigation, and the unchanged pid
    # is the proof the server side didn't remount either.
    test "clicking a sidebar section link patches rather than remounts", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/console/users")
      pid = lv.pid

      link = element(lv, "nav a[href='/console/settings']")
      assert render(link) =~ ~s(data-phx-link="patch")

      html = render_click(link)

      assert lv.pid == pid
      assert html =~ "Session &amp; tokens"
    end

    # The single-app nav entry (`YouWeb.Components.ConsoleChrome.apps_entry/1`)
    # points at `AppLive.Show`, a different module — patch cannot cross
    # modules, so this one link keeps `navigate=`.
    test "the single-app nav entry navigates rather than patches", %{conn: conn} do
      {:ok, _app, _secret} =
        Admin.create_app(%{
          slug: "solo",
          name: "Solo",
          callback_url: "https://solo.example.com/cb"
        })

      You.Settings.set(:you_mode, "single")

      Application.put_env(:you, :single_app,
        slug: "solo",
        callback_url: "https://solo.example.com/cb"
      )

      on_exit(fn -> Application.delete_env(:you, :single_app) end)

      {:ok, _lv, html} = live(conn, ~p"/console")

      assert html =~ ~s(href="/console/apps/solo" data-phx-link="redirect")
    end

    test "the old ?view=x&tab=y query form redirects to the path equivalent", %{conn: conn} do
      conn = get(conn, "/console?view=settings&tab=mail")

      assert redirected_to(conn) == "/console/settings/mail"
    end

    test "the old ?view=x query form redirects to the view's path", %{conn: conn} do
      conn = get(conn, "/console?view=users")

      assert redirected_to(conn) == "/console/users"
    end

    test "a trailing slash on the old query form still redirects", %{conn: conn} do
      conn = get(conn, "/console/?view=settings")

      assert redirected_to(conn) == "/console/settings"
    end

    test "the old /console/apps/:slug?tab=x form redirects to the path equivalent", %{
      conn: conn
    } do
      {:ok, app, _secret} =
        Admin.create_app(%{
          slug: "edit-me",
          name: "Edit Me",
          callback_url: "https://e.example.com/cb"
        })

      conn = get(conn, "/console/apps/#{app.slug}?tab=members")

      assert redirected_to(conn) == "/console/apps/#{app.slug}/members"
    end

    # A crawler or a hand-edited bookmark can produce this shape
    # (`?view[a]=b` decodes to a map, not a string) — it must be ignored by
    # the redirect and 404 on its own terms, never crash the request.
    test "a bracketed query param does not crash the legacy redirect", %{conn: conn} do
      assert_raise YouWeb.NotFoundError, fn -> live(conn, "/console?view[a]=b") end
    end

    test "an unknown section 404s instead of rendering the overview", %{conn: conn} do
      assert_raise YouWeb.NotFoundError, fn -> live(conn, ~p"/console/not-a-section") end
    end

    test "an unknown tab within a real section still falls back rather than 404ing", %{
      conn: conn
    } do
      {:ok, _lv, html} = live(conn, ~p"/console/settings/not-a-tab")

      assert html =~ "Session &amp; tokens"
    end

    # Overview is a section like any other — reachable at its own path
    # regardless of onboarding state. Only the bare `/console` (no explicit
    # view) substitutes a different default while onboarding is incomplete.
    test "overview is reachable at its own path during onboarding", %{conn: conn} do
      You.Settings.set(:onboarding_completed, false)

      {:ok, _lv, html} = live(conn, ~p"/console/overview")

      assert html =~ "Instance at a glance"
    end

    test "the bare /console redirects to features while onboarding is incomplete", %{
      conn: conn
    } do
      You.Settings.set(:onboarding_completed, false)

      conn = get(conn, "/console")

      assert redirected_to(conn) == "/console/features"
    end

    test "the bare /console renders overview once onboarding is complete", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/console")

      assert html =~ "Instance at a glance"
    end
  end

  describe "state hygiene across a patch (review round 2)" do
    # On `main`, every section switch was a `navigate` and so remounted —
    # `nav` and every "shown once" assign came back from `mount/3` for free.
    # Patch keeps the process alive, so anything that used to reset itself
    # by virtue of remounting now needs to say so explicitly.

    test "switching a feature off refreshes the sidebar in the same process", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/console/features")
      assert html =~ ~s(href="/console/webhooks")

      html =
        lv
        |> form("#features-form", %{"features" => %{"feature_webhooks" => "false"}})
        |> render_submit()

      refute html =~ ~s(href="/console/webhooks")
    end

    test "a one-time secret dialog closes on a section change but survives a tab change", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/console/webhooks")

      html =
        render_submit(lv, "create_webhook", %{
          "url" => "https://hook.example.com/notify",
          "events" => %{"login:attempt" => "true"}
        })

      assert html =~ ~s(id="copy-webhook-secret")

      # Same section, different tab param (webhooks has no tabs of its own,
      # but the route still carries one) — must not clear it.
      html = render_patch(lv, ~p"/console/webhooks/anything")
      assert html =~ ~s(id="copy-webhook-secret")

      # A real section change does.
      html = lv |> element("nav a[href='/console/apps']") |> render_click()
      refute html =~ ~s(id="copy-webhook-secret")
    end

    test "Settings' Federation tab shows a provider created after connecting", %{conn: conn} do
      {:ok, lv, html} = live(conn, ~p"/console/settings/federation")
      refute html =~ "fresh-provider"

      {:ok, _provider} =
        IdentityProviders.create_provider(%{
          "slug" => "fresh-provider",
          "display_name" => "Fresh",
          "kind" => "generic",
          "client_id" => "cid",
          "client_secret" => "csecret"
        })

      html = render_patch(lv, ~p"/console/settings/federation")

      assert html =~ "fresh-provider"
    end
  end

  defp metric_value(html, label) do
    [_, value] =
      Regex.run(
        ~r/#{Regex.escape(label)}<\/div>\s*<div[^>]*>\s*<span[^>]*>\s*(\d+)\s*</,
        html
      )

    String.to_integer(value)
  end
end

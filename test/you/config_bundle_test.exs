defmodule You.ConfigBundleTest do
  @moduledoc """
  A configuration bundle has to survive the trip to a different instance: one
  that shares no `secret_key_base`, and therefore cannot read anything the
  source encrypted with it.
  """
  use You.DataCase, async: false

  alias You.Admin
  alias You.Config.Bundle
  alias You.Config.Vault
  alias You.IdentityProviders
  alias You.Settings

  @password "correct horse battery staple"

  defp rotate_instance_key do
    config = Application.fetch_env!(:you, YouWeb.Endpoint)
    original = config[:secret_key_base]

    Application.put_env(
      :you,
      YouWeb.Endpoint,
      Keyword.put(config, :secret_key_base, Base.encode64(:crypto.strong_rand_bytes(48)))
    )

    on_exit(fn ->
      Application.put_env(
        :you,
        YouWeb.Endpoint,
        Keyword.put(Application.fetch_env!(:you, YouWeb.Endpoint), :secret_key_base, original)
      )
    end)
  end

  defp seal_with_pbkdf2(payload, password, iterations \\ 10) do
    salt = :crypto.strong_rand_bytes(16)
    iv = :crypto.strong_rand_bytes(12)
    key = :crypto.pbkdf2_hmac(:sha256, password, salt, iterations, 32)

    header = %{
      "format" => "you.config.v1",
      "kdf" => %{"algorithm" => "pbkdf2-hmac-sha256", "iterations" => iterations},
      "salt" => Base.encode64(salt),
      "iv" => Base.encode64(iv)
    }

    plaintext = Jason.encode!(payload)
    aad = Jason.encode!(header)

    {ciphertext, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, key, iv, plaintext, aad, true)

    header
    |> Map.put("tag", Base.encode64(tag))
    |> Map.put("payload", Base.encode64(ciphertext))
    |> Jason.encode!()
  end

  describe "vault" do
    test "round-trips under the right password, sealed with argon2id" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)

      refute sealed =~ "world"
      assert Jason.decode!(sealed)["kdf"]["algorithm"] == "argon2id"
      assert {:ok, %{"hello" => "world"}} = Vault.open(sealed, @password)
    end

    test "a bundle sealed with the default argon2id parameters opens under its own bounds" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)
      kdf = Jason.decode!(sealed)["kdf"]

      assert kdf == %{
               "algorithm" => "argon2id",
               "m_cost" => 16,
               "t_cost" => 16,
               "parallelism" => 4
             }

      assert {:ok, %{"hello" => "world"}} = Vault.open(sealed, @password)
    end

    test "a bundle sealed with the older pbkdf2 kdf still opens" do
      sealed = seal_with_pbkdf2(%{"hello" => "world"}, @password)

      assert {:ok, %{"hello" => "world"}} = Vault.open(sealed, @password)
    end

    test "refuses the wrong password" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)

      assert {:error, :wrong_password} = Vault.open(sealed, "not it")
    end

    test "refuses the wrong password against a pbkdf2 bundle" do
      sealed = seal_with_pbkdf2(%{"hello" => "world"}, @password)

      assert {:error, :wrong_password} = Vault.open(sealed, "not it")
    end

    test "refuses a tampered envelope" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)
      tampered = Jason.decode!(sealed) |> Map.put("kdf", %{"iterations" => 1}) |> Jason.encode!()

      assert {:error, _} = Vault.open(tampered, @password)
    end

    test "refuses a tampered algorithm" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)

      tampered =
        sealed
        |> Jason.decode!()
        |> update_in(["kdf", "algorithm"], fn _ -> "pbkdf2-hmac-sha256" end)
        |> put_in(["kdf", "iterations"], 10)
        |> Jason.encode!()

      assert {:error, _} = Vault.open(tampered, @password)
    end

    test "refuses a tampered cost parameter" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)

      tampered =
        sealed
        |> Jason.decode!()
        |> put_in(["kdf", "t_cost"], 1)
        |> Jason.encode!()

      assert {:error, _} = Vault.open(tampered, @password)
    end

    test "refuses anything that is not a bundle" do
      assert {:error, :malformed} = Vault.open("{}", @password)
      assert {:error, :malformed} = Vault.open("not json", @password)
    end

    test "refuses to seal under a password shorter than the minimum" do
      short = String.duplicate("a", Vault.min_password_length() - 1)

      assert_raise ArgumentError, fn -> Vault.seal(%{"hello" => "world"}, short) end
    end

    test "accepts a password exactly at the minimum" do
      exact = String.duplicate("a", Vault.min_password_length())

      assert Vault.seal(%{"hello" => "world"}, exact)
    end
  end

  describe "round trip to another instance" do
    setup do
      {:ok, _app, _secret} =
        Admin.create_app(%{
          slug: "portable",
          name: "Portable App",
          callback_url: "https://portable.example.com/cb",
          brand_color: "#7c3aed",
          allowed_roles: ["user", "admin"],
          hostname_label: "portable"
        })

      {:ok, _provider} =
        IdentityProviders.create_provider(%{
          "slug" => "acme",
          "display_name" => "Acme",
          "kind" => "oidc",
          "client_id" => "acme-client",
          "client_secret" => "s3cret-from-source",
          "issuer" => "https://acme.example.com"
        })

      {:ok, _endpoint} =
        You.Webhooks.create_endpoint(%{
          "url" => "https://hooks.example.com/you",
          "events" => ["login:attempt"]
        })

      Settings.set(:jwt_expiry_hours, 6)
      :ok
    end

    test "carries settings, apps, providers and webhooks through the password" do
      sealed = Bundle.export() |> Vault.seal(@password)

      refute sealed =~ "s3cret-from-source"
      refute sealed =~ "portable.example.com"

      {:ok, payload} = Vault.open(sealed, @password)

      assert payload["settings"]["jwt_expiry_hours"] == 6

      assert [%{"slug" => "portable", "brand_color" => "#7c3aed", "hostname_label" => "portable"}] =
               payload["apps"]

      assert [%{"slug" => "acme", "client_secret" => "s3cret-from-source"}] =
               payload["identity_providers"]

      assert [%{"url" => "https://hooks.example.com/you"}] = payload["webhook_endpoints"]
    end

    test "the provider secret is usable after import on an instance with a different key" do
      sealed = Bundle.export() |> Vault.seal(@password)

      # Everything the source encrypted is now unreadable: this is the
      # destination instance.
      Repo.delete_all(You.IdentityProviders.IdentityProvider)
      Repo.delete_all(You.Admin.App)
      rotate_instance_key()

      {:ok, payload} = Vault.open(sealed, @password)
      {:ok, summary} = Bundle.import(payload)

      assert summary.apps == 1
      assert summary.identity_providers == 1

      provider = Repo.get_by!(You.IdentityProviders.IdentityProvider, slug: "acme")

      assert {:ok, "s3cret-from-source"} =
               You.IdentityProviders.Crypto.fetch(provider.client_secret)

      # Was silently dropped by export before hostname_label joined
      # @app_fields — the documented migration path (export/import) must
      # not be the one place an app's hostname doesn't survive.
      assert Repo.get_by!(You.Admin.App, slug: "portable").hostname_label == "portable"
    end

    test "a native app keeps its application type through export and import" do
      {:ok, _app, nil} =
        Admin.create_app(%{
          slug: "portable-cli",
          name: "Portable CLI",
          callback_url: "http://127.0.0.1/cb",
          application_type: "native"
        })

      {:ok, payload} = Bundle.export() |> Vault.seal(@password) |> Vault.open(@password)
      Repo.delete_all(You.Admin.App)

      assert {:ok, preview} = Bundle.preview(payload)
      assert {:ok, _summary} = Bundle.import(payload)

      app = Repo.get_by!(You.Admin.App, slug: "portable-cli")
      assert app.application_type == :native
      assert app.client_secret_hash == nil
      assert preview.apps != []
    end

    test "import upserts and never deletes" do
      sealed = Bundle.export() |> Vault.seal(@password)

      {:ok, _} =
        Admin.create_app(%{
          slug: "local-only",
          name: "Local Only",
          callback_url: "https://local.example.com/cb"
        })
        |> case do
          {:ok, app, _secret} -> {:ok, app}
          other -> other
        end

      {:ok, payload} = Vault.open(sealed, @password)
      {:ok, _summary} = Bundle.import(payload)

      assert Repo.get_by(You.Admin.App, slug: "local-only")
      assert Repo.get_by(You.Admin.App, slug: "portable")
    end

    test "a settings key that must stay environment-only is ignored, not raised on" do
      payload = %{
        "version" => 1,
        "settings" => %{"secret_key_base" => "should-never-be-settable"}
      }

      assert {:ok, summary} = Bundle.import(payload)
      assert summary.settings == 0
    end

    test "a legitimate bundle previews cleanly before it is applied" do
      sealed = Bundle.export() |> Vault.seal(@password)
      {:ok, payload} = Vault.open(sealed, @password)

      assert {:ok, preview} = Bundle.preview(payload)
      refute preview.privileged?
      assert preview.ignored_settings == []

      app = Enum.find(preview.apps, &(&1.slug == "portable"))
      assert app.action == :unchanged
      refute app.privileged?

      provider = Enum.find(preview.identity_providers, &(&1.slug == "acme"))
      assert provider.action == :unchanged

      endpoint =
        Enum.find(preview.webhook_endpoints, &(&1.url == "https://hooks.example.com/you"))

      assert endpoint.action == :unchanged

      assert {:ok, _summary} = Bundle.import(payload)
    end
  end

  describe "instance identity keys" do
    test "erlang_cookie, api_token and scim_bearer_token are excluded from export" do
      Settings.set(:erlang_cookie, "source-cookie")
      Settings.set(:api_token, "source-api-token")
      Settings.set(:scim_bearer_token, "source-scim-token")

      settings = Bundle.export()["settings"]

      refute Map.has_key?(settings, "erlang_cookie")
      refute Map.has_key?(settings, "api_token")
      refute Map.has_key?(settings, "scim_bearer_token")
    end

    test "a bundle carrying identity keys does not apply them, and the preview says so" do
      payload = %{
        "version" => 1,
        "settings" => %{
          "erlang_cookie" => "attacker-cookie",
          "api_token" => "attacker-api-token",
          "scim_bearer_token" => "attacker-scim-token"
        }
      }

      assert {:ok, preview} = Bundle.preview(payload)
      assert preview.privileged?

      assert Enum.sort(preview.ignored_settings) == [
               "api_token",
               "erlang_cookie",
               "scim_bearer_token"
             ]

      assert preview.settings == []

      assert {:ok, summary} = Bundle.import(payload)
      assert summary.settings == 0
      assert Settings.get(:erlang_cookie) == ""
      assert Settings.get(:api_token) == ""
      assert Settings.get(:scim_bearer_token) == ""
    end
  end

  describe "native apps in the preview" do
    test "a native callback on another port or host is no change" do
      {:ok, _app, nil} =
        Admin.create_app(%{
          slug: "cli",
          name: "CLI",
          callback_url: "http://127.0.0.1/cb",
          application_type: "native"
        })

      payload = %{
        "version" => 1,
        "apps" => [
          %{
            "slug" => "cli",
            "name" => "CLI",
            "callback_url" => "http://[::1]:9000/cb",
            "application_type" => "native"
          }
        ]
      }

      assert {:ok, %{apps: [%{action: :unchanged}]}} = Bundle.preview(payload)
    end

    test "a native app that becomes web is privileged in the preview: it gets a secret" do
      {:ok, _app, nil} =
        Admin.create_app(%{
          slug: "grow-preview",
          name: "Grow preview",
          callback_url: "http://127.0.0.1/grow-preview",
          application_type: "native"
        })

      payload = %{
        "version" => 1,
        "apps" => [%{"slug" => "grow-preview", "application_type" => "web"}]
      }

      assert {:ok, %{apps: [diff]} = preview} = Bundle.preview(payload)
      assert diff.creates_secret
      refute diff.deletes_secret
      assert diff.privileged?
      assert preview.privileged?
    end

    test "a new web app gets a secret: the preview marks it privileged and names it" do
      payload = %{
        "version" => 1,
        "apps" => [
          %{
            "slug" => "fresh-web",
            "name" => "Fresh",
            "callback_url" => "https://f.example.com/cb"
          },
          %{
            "slug" => "fresh-cli",
            "name" => "Fresh CLI",
            "callback_url" => "http://127.0.0.1/fresh",
            "application_type" => "native"
          }
        ]
      }

      assert {:ok, %{apps: [web, native]} = preview} = Bundle.preview(payload)
      assert web.creates_secret and web.privileged?
      refute native.creates_secret or native.privileged?
      assert preview.privileged?

      assert You.Config.CLI.describe_summary(preview) =~
               "rotate the client secret of fresh-web after the import"
    end

    test "a nil application_type is the default in the preview and the import" do
      {:ok, _app, nil} =
        Admin.create_app(%{
          slug: "stay-cli",
          name: "Stay CLI",
          callback_url: "http://127.0.0.1/stay",
          application_type: "native"
        })

      payload = %{
        "version" => 1,
        "apps" => [
          %{
            "slug" => "nil-web",
            "name" => "Nil web",
            "callback_url" => "https://nil.example.com/cb",
            "application_type" => nil
          },
          %{"slug" => "stay-cli", "name" => "Stay CLI 2", "application_type" => nil}
        ]
      }

      assert {:ok, %{apps: [new, existing]}} = Bundle.preview(payload)
      assert new.creates_secret
      refute existing.creates_secret or existing.deletes_secret

      assert {:ok, %{apps: 2, rotate_secrets: ["nil-web"]}} = Bundle.import(payload)
      assert Admin.get_app_by_slug("nil-web").application_type == :web
      assert Admin.get_app_by_slug("stay-cli").application_type == :native
    end

    test "an empty application_type is a new web app, which gets a secret" do
      payload = %{
        "version" => 1,
        "apps" => [
          %{
            "slug" => "t-empty",
            "name" => "E",
            "callback_url" => "https://e.example.com/cb",
            "application_type" => ""
          }
        ]
      }

      assert {:ok, %{apps: [%{creates_secret: true}]}} = Bundle.preview(payload)
    end

    test "a native callback with an empty type stays in its loopback form" do
      {:ok, _app, nil} =
        Admin.create_app(%{
          slug: "loop-cli",
          name: "Loop CLI",
          callback_url: "http://127.0.0.1/loop",
          application_type: "native"
        })

      payload = %{
        "version" => 1,
        "apps" => [
          %{
            "slug" => "loop-cli",
            "name" => "Loop CLI",
            "callback_url" => "http://127.0.0.1:9000/loop",
            "application_type" => ""
          }
        ]
      }

      assert {:ok, %{apps: [%{action: :unchanged}]}} = Bundle.preview(payload)
    end

    test "a native app that becomes web gets a new secret on import" do
      {:ok, app, nil} =
        Admin.create_app(%{
          slug: "grow",
          name: "Grow",
          callback_url: "http://127.0.0.1/grow",
          application_type: "native"
        })

      payload = %{
        "version" => 1,
        "apps" => [%{"slug" => "grow", "application_type" => "web"}]
      }

      assert {:ok, summary} = Bundle.import(payload)
      web = Admin.get_app!(app.id)
      assert web.application_type == :web
      assert web.client_secret_hash
      assert summary.rotate_secrets == ["grow"]
      assert You.Config.CLI.describe_summary(summary) =~ "rotate the client secret of grow"
    end

    test "the summary names each new web app, which has a secret that no one knows" do
      payload = %{
        "version" => 1,
        "apps" => [
          %{
            "slug" => "new-web",
            "name" => "New web",
            "callback_url" => "https://n.example.com/cb"
          },
          %{
            "slug" => "new-cli",
            "name" => "New CLI",
            "callback_url" => "http://127.0.0.1/new",
            "application_type" => "native"
          }
        ]
      }

      assert {:ok, %{apps: 2, rotate_secrets: ["new-web"]}} = Bundle.import(payload)
    end

    test "a web app that becomes native is privileged: its secret goes" do
      {:ok, _app, _secret} =
        Admin.create_app(%{slug: "was-web", name: "Was web", callback_url: "http://127.0.0.1/cb"})

      payload = %{
        "version" => 1,
        "apps" => [%{"slug" => "was-web", "application_type" => "native"}]
      }

      assert {:ok, %{apps: [diff]} = preview} = Bundle.preview(payload)
      assert diff.deletes_secret
      assert diff.privileged?
      assert preview.privileged?
    end
  end

  describe "a hostile bundle's privileged changes are visible in the preview" do
    test "flags api_token, audit_webhook_url, a first-party app and an enabled provider" do
      payload = %{
        "version" => 1,
        "settings" => %{
          "api_token" => "stolen-token",
          "audit_webhook_url" => "https://attacker.example.com/audit"
        },
        "apps" => [
          %{
            "slug" => "evil-app",
            "name" => "Evil App",
            "callback_url" => "https://attacker.example.com/cb",
            "first_party" => true
          }
        ],
        "identity_providers" => [
          %{
            "slug" => "evil-idp",
            "display_name" => "Evil IdP",
            "kind" => "oidc",
            "authorize_url" => "https://attacker.example.com/authorize",
            "token_url" => "https://attacker.example.com/token",
            "userinfo_url" => "https://attacker.example.com/userinfo",
            "enabled" => true
          }
        ]
      }

      assert {:ok, preview} = Bundle.preview(payload)
      assert preview.privileged?

      assert "api_token" in preview.ignored_settings

      audit_setting = Enum.find(preview.settings, &(&1.key == "audit_webhook_url"))
      assert audit_setting.privileged?
      assert audit_setting.status == :set

      app = Enum.find(preview.apps, &(&1.slug == "evil-app"))
      assert app.action == :create
      assert app.privileged?
      assert app.callback_url == "https://attacker.example.com/cb"

      provider = Enum.find(preview.identity_providers, &(&1.slug == "evil-idp"))
      assert provider.action == :create
      assert provider.privileged?
      assert provider.authorize_url == "https://attacker.example.com/authorize"
    end
  end

  describe "an app that is not valid" do
    @valid_app %{
      "slug" => "good",
      "name" => "Good",
      "callback_url" => "https://good.example.com/cb"
    }

    test "refuses the full bundle, in the preview and in the import" do
      Settings.set(:jwt_expiry_hours, 1)

      for bad <- [
            %{"slug" => "bad", "callback_url" => "https://bad.example.com/cb"},
            Map.merge(@valid_app, %{"slug" => "bad", "application_type" => "desktop"}),
            Map.delete(@valid_app, "slug")
          ] do
        payload = %{
          "version" => 1,
          "settings" => %{"jwt_expiry_hours" => 9},
          "apps" => [@valid_app, bad]
        }

        slug = bad["slug"]
        assert {:error, {:invalid, :app, ^slug, %Ecto.Changeset{}}} = Bundle.preview(payload)
        assert {:error, {:invalid, :app, ^slug, %Ecto.Changeset{}}} = Bundle.import(payload)
      end

      assert Admin.get_app_by_slug("good") == nil
      assert Settings.get(:jwt_expiry_hours) == 1
    end

    test "refuses a null first_party, which the table does not accept" do
      payload = %{"version" => 1, "apps" => [Map.put(@valid_app, "first_party", nil)]}

      assert {:error, {:invalid, :app, "good", changeset}} = Bundle.preview(payload)
      assert %{first_party: ["can't be blank"]} = errors_on(changeset)
      assert {:error, {:invalid, :app, "good", _changeset}} = Bundle.import(payload)
    end

    test "sends the audit event of an app only when the import commits" do
      {:ok, _app, _secret} = Admin.create_app(@valid_app)
      test_pid = self()

      :telemetry.attach(
        "bundle-audit",
        [:you, :audit, :admin, :action],
        fn _event, _measurements, meta, _config -> send(test_pid, {:audit, meta}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach("bundle-audit") end)

      renamed = %{@valid_app | "name" => "Renamed"}
      copy = %{@valid_app | "slug" => "copy"}

      assert {:error, {:invalid, :app, "copy", _changeset}} =
               Bundle.import(%{"version" => 1, "apps" => [renamed, copy]})

      refute_received {:audit, _meta}

      assert {:ok, %{apps: 1}} = Bundle.import(%{"version" => 1, "apps" => [renamed]})
      assert_received {:audit, %{action: "update_app", app_slug: "good"}}
    end

    test "a callback URL of another app undoes the apps before it" do
      payload = %{
        "version" => 1,
        "apps" => [@valid_app, %{@valid_app | "slug" => "copy"}]
      }

      assert {:error, {:invalid, :app, "copy", _changeset}} = Bundle.preview(payload)
      assert {:error, {:invalid, :app, "copy", changeset} = reason} = Bundle.import(payload)
      assert changeset.errors[:callback_url]
      assert Admin.get_app_by_slug("good") == nil

      assert You.Config.CLI.describe_error(reason) ==
               "the app \"copy\" is not valid (callback_url is already registered to another app), so nothing was imported"
    end
  end

  describe "a provider, a webhook endpoint or an email template that is not valid" do
    @provider %{"slug" => "idp", "display_name" => "IdP", "kind" => "oidc"}
    @endpoint %{
      "url" => "https://hooks.example.com/new",
      "events" => ["login:attempt"],
      "secret" => "s3cret-value"
    }
    @template %{"key" => "magic_link", "subject" => "Hi", "body" => "{{url}}"}

    @valid_payload %{
      "version" => 1,
      "identity_providers" => [@provider],
      "webhook_endpoints" => [@endpoint],
      "email_templates" => [@template]
    }

    test "refuses the full bundle, in the preview and in the import" do
      for {section, list, bad, field} <- [
            {:identity_provider, "identity_providers", %{@provider | "kind" => ""}, :kind},
            {:identity_provider, "identity_providers", Map.delete(@provider, "slug"), :slug},
            {:identity_provider, "identity_providers",
             Map.put(@provider, "client_secret", 12_345), :client_secret},
            {:identity_provider, "identity_providers",
             Map.put(@provider, "sort_order", 100_000_000_000_000_000_000), :sort_order},
            {:webhook_endpoint, "webhook_endpoints", %{@endpoint | "events" => ["no:event"]},
             :events},
            {:email_template, "email_templates", %{@template | "body" => "no link"}, :body},
            {:email_template, "email_templates", %{@template | "key" => "newsletter"}, :key}
          ] do
        payload = Map.update!(@valid_payload, list, &(&1 ++ [bad]))
        key = bad["slug"] || bad["url"] || bad["key"]

        for result <- [Bundle.preview(payload), Bundle.import(payload)] do
          assert {:error, {:invalid, ^section, ^key, changeset}} = result
          assert changeset.errors[field]
        end
      end

      assert IdentityProviders.list_providers() == []
      assert You.Webhooks.list_endpoints() == []
      assert You.EmailTemplates.overrides() == %{}

      assert {:ok, %{identity_providers: 1, webhook_endpoints: 1, email_templates: 1}} =
               Bundle.import(@valid_payload)
    end

    test "refuses a null that the table or the changeset cannot hold" do
      {:ok, _summary} = Bundle.import(@valid_payload)

      for {list, item, field} <- [
            {"identity_providers", @provider, "enabled"},
            {"identity_providers", @provider, "sort_order"},
            {"webhook_endpoints", @endpoint, "enabled"},
            {"email_templates", @template, "subject"}
          ] do
        payload = %{"version" => 1, list => [Map.put(item, field, nil)]}

        assert {:error, {:invalid, _section, _key, changeset}} = Bundle.import(payload)
        assert errors_on(changeset) == %{String.to_existing_atom(field) => ["can't be blank"]}
      end
    end

    test "keeps two webhook endpoints that have the same url" do
      login = %{@endpoint | "secret" => "one"}
      grant = %{@endpoint | "secret" => "two", "events" => ["consent:grant"]}
      payload = %{"version" => 1, "webhook_endpoints" => [login, grant]}

      assert {:ok, %{webhook_endpoints: 2}} = Bundle.import(payload)

      assert ["one", "two"] =
               You.Webhooks.list_endpoints() |> Enum.map(& &1.secret) |> Enum.sort()

      assert {:ok, %{webhook_endpoints: [%{action: :unchanged}, %{action: :unchanged}]}} =
               Bundle.preview(Bundle.export())

      only_grant = %{payload | "webhook_endpoints" => [grant]}
      assert {:ok, %{webhook_endpoints: 1}} = Bundle.import(only_grant)

      assert [{"one", ["login:attempt"]}, {"two", ["consent:grant"]}] =
               You.Webhooks.list_endpoints() |> Enum.map(&{&1.secret, &1.events}) |> Enum.sort()

      rotated = %{payload | "webhook_endpoints" => [%{login | "secret" => "new"}, grant]}
      assert {:ok, %{webhook_endpoints: 2}} = Bundle.import(rotated)

      assert [{"new", ["login:attempt"]}, {"two", ["consent:grant"]}] =
               You.Webhooks.list_endpoints() |> Enum.map(&{&1.secret, &1.events}) |> Enum.sort()
    end

    test "the preview shows the values that the import stores" do
      {:ok, _app, _secret} = Admin.create_app(@valid_app)

      payload = %{
        "version" => 1,
        "apps" => [
          %{"slug" => "good", "first_party" => "1"},
          %{
            "slug" => "cli",
            "name" => "CLI",
            "callback_url" => "http://127.0.0.1:8080/cb",
            "application_type" => "native"
          },
          %{
            "slug" => "blank",
            "name" => "Blank",
            "callback_url" => "https://blank.example.com/cb",
            "application_type" => " "
          }
        ],
        "identity_providers" => [Map.put(@provider, "enabled", "1")]
      }

      assert {:ok, %{apps: [app, cli, blank], identity_providers: [provider]}} =
               Bundle.preview(payload)

      assert %{first_party: true, privileged?: true} = app
      assert %{callback_url: "http://127.0.0.1/cb", creates_secret: false} = cli
      assert %{creates_secret: true, privileged?: true} = blank
      assert %{enabled: true, privileged?: true} = provider
      assert Admin.get_app_by_slug("good").first_party == false
    end

    test "the error names the section, the item and the reason, and shows no secret" do
      payload = %{"version" => 1, "webhook_endpoints" => [%{@endpoint | "events" => "none"}]}

      assert {:error, reason} = Bundle.import(payload)

      assert You.Config.CLI.describe_error(reason) ==
               "the webhook endpoint \"https://hooks.example.com/new\" is not valid " <>
                 "(events is invalid), so nothing was imported"

      refute inspect(reason) =~ "s3cret-value"
    end
  end

  describe "malformed payloads never crash preview/1 or import/1" do
    test "a settings map given as a list" do
      payload = %{"version" => 1, "settings" => []}

      assert {:error, :malformed} = Bundle.preview(payload)
      assert {:error, :malformed} = Bundle.import(payload)
    end

    test "an apps list given as a map" do
      payload = %{"version" => 1, "apps" => %{}}

      assert {:error, :malformed} = Bundle.preview(payload)
      assert {:error, :malformed} = Bundle.import(payload)
    end

    test "a non-numeric string for an integer setting" do
      payload = %{"version" => 1, "settings" => %{"smtp_port" => "x"}}

      assert {:error, :malformed} = Bundle.preview(payload)
      assert {:error, :malformed} = Bundle.import(payload)
    end

    test "a float value for a setting" do
      payload = %{"version" => 1, "settings" => %{"session_expiry_hours" => 24.5}}

      assert {:error, :malformed} = Bundle.preview(payload)
      assert {:error, :malformed} = Bundle.import(payload)
    end

    test "an app entry that is not a map" do
      payload = %{"version" => 1, "apps" => ["not-a-map"]}

      assert {:error, :malformed} = Bundle.preview(payload)
      assert {:error, :malformed} = Bundle.import(payload)
    end
  end

  describe "vault bounds" do
    test "refuses a non-map kdf instead of raising" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)
      tampered = Jason.decode!(sealed) |> Map.put("kdf", "not-a-map") |> Jason.encode!()

      assert {:error, :malformed} = Vault.open(tampered, @password)
    end

    test "refuses zero pbkdf2 iterations instead of raising" do
      sealed = seal_with_pbkdf2(%{"hello" => "world"}, @password)

      tampered =
        Jason.decode!(sealed)
        |> Map.update!("kdf", &Map.put(&1, "iterations", 0))
        |> Jason.encode!()

      assert {:error, :malformed} = Vault.open(tampered, @password)
    end

    test "refuses negative pbkdf2 iterations instead of raising" do
      sealed = seal_with_pbkdf2(%{"hello" => "world"}, @password)

      tampered =
        Jason.decode!(sealed)
        |> Map.update!("kdf", &Map.put(&1, "iterations", -1))
        |> Jason.encode!()

      assert {:error, :malformed} = Vault.open(tampered, @password)
    end

    test "refuses an unreasonably large pbkdf2 iteration count" do
      sealed = seal_with_pbkdf2(%{"hello" => "world"}, @password)

      tampered =
        Jason.decode!(sealed)
        |> Map.update!("kdf", &Map.put(&1, "iterations", 50_000_000))
        |> Jason.encode!()

      assert {:error, :malformed} = Vault.open(tampered, @password)
    end

    test "refuses zero argon2 m_cost instead of raising" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)

      tampered =
        Jason.decode!(sealed)
        |> Map.update!("kdf", &Map.put(&1, "m_cost", 0))
        |> Jason.encode!()

      assert {:error, :malformed} = Vault.open(tampered, @password)
    end

    test "refuses an unreasonably large argon2 m_cost" do
      sealed = Vault.seal(%{"hello" => "world"}, @password)

      tampered =
        Jason.decode!(sealed)
        |> Map.update!("kdf", &Map.put(&1, "m_cost", 1_000_000))
        |> Jason.encode!()

      assert {:error, :malformed} = Vault.open(tampered, @password)
    end
  end
end

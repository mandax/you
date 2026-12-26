defmodule You.MixProject do
  use Mix.Project

  @source_url "https://github.com/mandax/you"

  # The same number as the CI matrix (`.github/workflows/ci.yml`).
  @test_partitions 4

  def project do
    [
      app: :you,
      version: "0.7.0",
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      description:
        "Self-hosted identity and access management for BEAM apps: " <>
          "login UI, 2FA, magic links, JWTs over Erlang distribution",
      source_url: @source_url,
      package: package()
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      maintainers: ["Anderson F. Pinto"],
      links: %{"GitHub" => @source_url}
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {You.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test, "test.partitions": :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:phoenix, "~> 1.8.7"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:ecto_sqlite3, "~> 0.12"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.1.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:phoenix_live_dashboard, "~> 0.8.3"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5.2", runtime: Mix.env() == :dev},
      {:lucide,
       github: "lucide-icons/lucide",
       tag: "1.25.0",
       sparse: "icons",
       app: false,
       compile: false,
       depth: 1},
      {:jose, "~> 1.11"},
      {:absinthe, "~> 1.7"},
      {:absinthe_plug, "~> 1.5"},
      {:bcrypt_elixir, "~> 3.0"},
      {:argon2_elixir, "~> 4.0"},
      {:nimble_totp, "~> 1.0"},
      {:eqrcode, "~> 0.2"},
      {:swoosh, "~> 1.16"},
      {:gen_smtp, "~> 1.2"},
      {:req, "~> 0.5"},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:gettext, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:makeup, "~> 1.1"},
      {:makeup_elixir, "~> 1.0"},
      {:dns_cluster, "~> 0.2.0"},
      {:bandit, "~> 1.5"},
      {:wax_, "~> 0.7.0"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "test.partitions": ["compile", &test_partitions/1],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": [
        "compile",
        "tailwind you",
        "esbuild you"
      ],
      "assets.deploy": [
        # `compile` must come first: colocated hooks are only extracted when the
        # components defining them are compiled, and esbuild reads them from there.
        "compile",
        "tailwind you --minify",
        "esbuild you --minify",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "test.partitions"
      ]
    ]
  end

  # Runs the suite as CI does: one `mix test` process and one database file
  # (`config/test.exs`) for each partition, all at the same time. It takes no
  # arguments: with a filter, a partition that gets no test fails.
  defp test_partitions([]) do
    failed =
      1..@test_partitions
      |> Task.async_stream(&{&1, test_partition(&1)},
        max_concurrency: @test_partitions,
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, {partition, {output, status}}} ->
        Mix.shell().info("==> Partition #{partition}\n#{output}")
        if status == 0, do: [], else: [partition]
      end)

    if failed != [], do: Mix.raise("Tests failed in partitions: #{Enum.join(failed, ", ")}")
  end

  defp test_partitions(_args) do
    Mix.raise("mix test.partitions runs the full suite. Use mix test to select tests or options.")
  end

  defp test_partition(partition) do
    System.cmd("mix", ["test", "--partitions", "#{@test_partitions}"],
      env: [{"MIX_ENV", "test"}, {"MIX_TEST_PARTITION", "#{partition}"}],
      stderr_to_stdout: true
    )
  end
end

defmodule You.Audit.Handler do
  @moduledoc """
  Telemetry handler that writes audit events to JSONL files.

  Attaches to `[:you, :audit, category, action]` events and writes
  one JSON line per event to `log_dir/{category}.jsonl`.

  The log directory is configured via:

      config :you, :audit,
        log_dir: "/var/log/you",
        fallback_log_dir: "/data/you/audit"

  `log_dir` defaults to `priv/log` in dev/test.

  Each boot opens every file for a write. When `log_dir` does not permit it,
  the handler logs an error and uses `fallback_log_dir`, so a wrong owner on a
  mounted folder stops neither the audit nor the log in. With no usable folder
  the boot stops.

  Telemetry detaches a handler that raises, which would stop the audit until
  the next boot. So a write that fails becomes an error in the log, and the
  handler stays attached.
  """

  use GenServer
  require Logger

  @category_map %{
    login: "login",
    admin: "admin",
    token: "token",
    account: "account",
    consent: "consent",
    user: "user"
  }

  @other "other"

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    config = Keyword.merge(Application.get_env(:you, :audit, []), opts)
    log_dir = usable_log_dir!(config[:log_dir] || "priv/log", config[:fallback_log_dir])
    :persistent_term.put({__MODULE__, :log_dir}, log_dir)

    :telemetry.attach_many(
      "you-audit-handler",
      You.Webhooks.telemetry_events(),
      &handle_event/4,
      :no_config
    )

    {:ok, %{log_dir: log_dir}}
  end

  def handle_event(
        [:you, :audit, category, _action] = event_name,
        _measurements,
        metadata,
        _config
      ) do
    ts = DateTime.utc_now() |> DateTime.to_iso8601()

    event =
      metadata
      |> Map.put(:ts, ts)
      |> Map.put(:event, You.Webhooks.event_type(event_name))

    line = Jason.encode!(event) <> "\n"

    {__MODULE__, :log_dir}
    |> :persistent_term.get()
    |> file_path(Map.get(@category_map, category, @other))
    |> File.write!(line, [:append])
  rescue
    error -> log_lost_event(event_name, error)
  end

  # Only a file error is safe to print: an encode error quotes the event, which
  # holds personal data.
  defp log_lost_event(event_name, error) do
    reason =
      if is_struct(error, File.Error),
        do: Exception.message(error),
        else: inspect(error.__struct__)

    Logger.error("[Audit.Handler] lost #{You.Webhooks.event_type(event_name)}: #{reason}")
  end

  defp usable_log_dir!(log_dir, fallback) do
    case check_writable(log_dir) do
      :ok -> log_dir
      {:error, message} -> fall_back!(message, fallback)
    end
  end

  defp fall_back!(message, nil) do
    raise "You cannot write its audit files: #{message}. " <>
            "Make the folder writable for the user that runs You."
  end

  defp fall_back!(message, fallback) do
    Logger.error(
      "[Audit.Handler] #{message}. The audit files go to #{fallback} until the user " <>
        "that runs You (10001 in the Docker image) can write to the folder. " <>
        "Correct the owner, then restart."
    )

    usable_log_dir!(fallback, nil)
  end

  defp check_writable(dir) do
    case File.mkdir_p(dir) do
      :ok -> Enum.find_value([@other | Map.values(@category_map)], :ok, &write_error(dir, &1))
      {:error, reason} -> {:error, "could not make #{dir}: #{:file.format_error(reason)}"}
    end
  end

  defp write_error(dir, name) do
    path = file_path(dir, name)

    case File.write(path, "", [:append]) do
      :ok -> nil
      {:error, reason} -> {:error, "could not write #{path}: #{:file.format_error(reason)}"}
    end
  end

  defp file_path(dir, name), do: Path.join(dir, "#{name}.jsonl")
end

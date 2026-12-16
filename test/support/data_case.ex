defmodule You.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. Do not set `async: true`:
  SQLite has one writer, so database tests run one at a time.
  `mix test.partitions` runs them in parallel on many databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias You.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import You.DataCase
    end
  end

  setup tags do
    You.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.

  Raises for an `async: true` test. Two such tests compete for the one write
  lock of SQLite, and the test that waits can block the test that has the lock
  until both fail with "Database busy" (#161).

  **The first statement is a write that matches no rows.** `stop_owner/1`
  returns before the sandbox rolls back the previous test, so the write lock can
  still be held for a moment. SQLite waits for the lock only when the first
  statement of a transaction is a write. A test that reads first gets
  "Database busy" at once.

  **In-flight webhook deliveries are stopped.** `You.Accounts.register_user/1`
  emits telemetry that fans out into `You.Webhooks.Dispatcher`, so any test
  creating a user starts delivery tasks. Those tasks outlive the test: they
  sleep between attempts and post to a server that no longer exists, logging
  against whichever test is running by then (#159). Terminating them and
  clearing the endpoint cache — whose rows the sandbox has just rolled back —
  confines a delivery to the test that caused it.

  One limit: ExUnit stops `start_supervised!` children before it runs
  `on_exit`, so a delivery that sleeps between attempts can still post to a dead
  server in that window. The test backoff is 10 ms, so the window is small.
  """
  def setup_sandbox(%{async: true, module: module}) do
    raise ArgumentError,
          "#{inspect(module)} uses the database, so it cannot set `async: true` (#161)"
  end

  def setup_sandbox(_tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(You.Repo, shared: true)
    You.Repo.query!("DELETE FROM schema_migrations WHERE 0")

    on_exit(fn ->
      stop_webhook_deliveries()
      Ecto.Adapters.SQL.Sandbox.stop_owner(pid)
    end)
  end

  defp stop_webhook_deliveries do
    You.Webhooks.Dispatcher.clear_cache()
    terminate_deliveries()
  end

  # Repeats until no children are left: the outer fan-out task starts one child
  # per endpoint, so a child can appear between the listing and the termination.
  # A terminated fan-out task cannot start further children, so this settles.
  defp terminate_deliveries do
    case Task.Supervisor.children(You.Webhooks.TaskSupervisor) do
      [] ->
        :ok

      pids ->
        Enum.each(pids, &Task.Supervisor.terminate_child(You.Webhooks.TaskSupervisor, &1))
        terminate_deliveries()
    end
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end

ExUnit.start()

# These processes use the database after the application starts. Wait for them:
# the sandbox mode below takes the connection away from them.
for {id, pid, _type, _modules} <- Supervisor.which_children(You.Supervisor),
    id in [You.Settings.EnvSeed, You.Mode.Provisioner, You.IdentityProviders.Seeder] and
      is_pid(pid) do
  ref = Process.monitor(pid)

  receive do
    {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
  end
end

Enum.each([You.Audit.Streamer, You.Webhooks.Dispatcher], &:sys.get_state/1)
Ecto.Adapters.SQL.Sandbox.mode(You.Repo, :manual)

# Delete the test database file of this run (and of this partition) after the
# suite, so that old test databases do not stay on the machine. The `test`
# alias creates and migrates a new file at the start of the next run.
ExUnit.after_suite(fn _result ->
  database = You.Repo.config()[:database]
  Application.stop(:you)
  Enum.each(["", "-shm", "-wal"], &File.rm(database <> &1))
end)

ExUnit.start()

# The dispatcher reads its endpoints after the application starts. Wait for that
# query: the sandbox mode below takes the connection away from it.
_ = :sys.get_state(You.Webhooks.Dispatcher)
Ecto.Adapters.SQL.Sandbox.mode(You.Repo, :manual)

# Delete the test database file of this run (and of this partition) after the
# suite, so that old test databases do not stay on the machine. The `test`
# alias creates and migrates a new file at the start of the next run.
ExUnit.after_suite(fn _result ->
  database = You.Repo.config()[:database]
  Application.stop(:you)
  Enum.each(["", "-shm", "-wal"], &File.rm(database <> &1))
end)

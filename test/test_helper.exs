# Load every module before the first test. Async tests start while ExUnit
# still compiles the other test files, and the type checker of that compiler
# keeps the code server busy. A module that loads for the first time inside a
# test then waits on the code server, while the test holds the SQLite write
# lock that `You.DataCase.setup_sandbox/1` takes. The other tests wait for
# that lock until `busy_timeout` and fail with "Database busy".
for {app, _description, _version} <- Application.loaded_applications(),
    modules = Application.spec(app, :modules),
    do: :code.ensure_modules_loaded(modules)

ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(You.Repo, :manual)

# Delete the test database file of this run (and of this partition) after the
# suite, so that old test databases do not stay on the machine. The `test`
# alias creates and migrates a new file at the start of the next run.
ExUnit.after_suite(fn _result ->
  database = You.Repo.config()[:database]
  Application.stop(:you)
  Enum.each(["", "-shm", "-wal"], &File.rm(database <> &1))
end)

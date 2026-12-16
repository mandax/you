defmodule You.SandboxWriteLockTest do
  @moduledoc """
  Guards the first write of `You.DataCase.setup_sandbox/1` (#161).

  Exqlite opens each connection with a busy timeout of 2 seconds. The test
  sets it to 0, so SQLite refuses the raw connection at once while this test
  holds the write lock.
  """
  use You.DataCase

  alias Exqlite.Sqlite3

  test "setup_sandbox/1 leaves this test with the write lock" do
    {:ok, conn} = Sqlite3.open(Repo.config()[:database])
    on_exit(fn -> Sqlite3.close(conn) end)
    :ok = Sqlite3.execute(conn, "PRAGMA busy_timeout = 0")

    assert {:error, "database is locked"} = Sqlite3.execute(conn, "BEGIN IMMEDIATE")
  end
end

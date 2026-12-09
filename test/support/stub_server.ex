defmodule You.StubServer do
  @moduledoc """
  Starts a local Bandit server that stands in for an external HTTP API.

  The server binds port 0, so the OS gives it a free port. A fixed port can
  collide with a client socket that the OS took from the ephemeral range,
  and then the test fails with `:eaddrinuse`.

  The URL uses `127.0.0.1`, not `localhost`: the server listens on IPv4
  loopback only, and `localhost` can resolve to `::1` first.

  Call `start!/1` from the test process. ExUnit stops the server when the
  test ends.
  """

  @doc """
  Starts `plug` on a free loopback port and returns its base URL, for
  example `"http://127.0.0.1:41234"`.
  """
  def start!(plug) do
    server =
      ExUnit.Callbacks.start_supervised!(
        {Bandit, plug: plug, port: 0, ip: :loopback},
        id: make_ref()
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end
end

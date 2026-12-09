defmodule You.StubServer do
  @moduledoc """
  Starts a local Bandit server that stands in for an external HTTP API.

  The server binds port 0, so the OS gives it a free port. A fixed port can
  collide with a client socket that the OS took from the ephemeral range,
  and then the test fails with `:eaddrinuse`.

  Call `start!/1` from the test process. ExUnit stops the server when the
  test ends.
  """

  @doc """
  Starts `plug` on a free loopback port and returns its base URL, for
  example `"http://localhost:41234"`.
  """
  def start!(plug) do
    server =
      ExUnit.Callbacks.start_supervised!(
        {Bandit, plug: plug, port: 0, ip: :loopback},
        id: make_ref()
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    "http://localhost:#{port}"
  end
end

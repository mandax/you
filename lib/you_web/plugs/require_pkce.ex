defmodule YouWeb.Plugs.RequirePkce do
  @moduledoc """
  Refuses an OAuth flow for a `native` app (RFC 8252) that carries no PKCE
  challenge, at the start of the flow: the plug redirects to the loopback
  callback of the app with `invalid_request` (RFC 6749 section 4.1.2.1) and
  halts. The user then sees no login page and no consent page for a flow that
  cannot end with a code.

  Each controller action that takes a `callback_url` uses this plug:

      plug YouWeb.Plugs.RequirePkce when action in [:new]
      plug YouWeb.Plugs.RequirePkce, [session: false] when action in [:new]

  With `session: true` (the default), a value that the request does not carry
  comes from the session, because the action keeps the flow of an earlier
  page. A request with its own `callback_url` starts a new flow, so then only
  the request counts. With `session: false`, only the request counts always,
  because the action replaces the flow in the session.

  `YouWeb.OAuthFlow.complete_login/3` makes the same check at the end of a
  login, so a flow that no action checked still gets no code.
  """

  import Plug.Conn

  alias YouWeb.OAuthFlow

  @behaviour Plug

  @impl true
  def init(opts), do: Keyword.get(opts, :session, true)

  @impl true
  def call(conn, use_session?) do
    use_session? = use_session? and not is_binary(conn.params["callback_url"])
    callback_url = flow_value(conn, "callback_url", :callback_url, use_session?)
    challenge = flow_value(conn, "code_challenge", :code_challenge, use_session?)

    if is_binary(callback_url) and OAuthFlow.missing_pkce?(callback_url, challenge) do
      state = flow_value(conn, "state", :state, use_session?)

      conn
      |> OAuthFlow.refuse_missing_pkce(callback_url, state)
      |> halt()
    else
      conn
    end
  end

  defp flow_value(conn, param, key, true), do: conn.params[param] || get_session(conn, key)
  defp flow_value(conn, param, _key, false), do: conn.params[param]
end

defmodule You.Accounts.UserToken do
  use Ecto.Schema
  import Ecto.Query
  alias You.Accounts.UserToken

  @hash_algorithm :sha256
  @rand_size 32

  # It is very important to keep the magic link token expiry short,
  # since someone with access to the email may take over the account.
  @magic_link_validity_in_minutes 15
  @change_email_validity_in_days 7
  @session_validity_in_days 14
  @auth_code_validity_in_minutes 5

  # JWT revocation blocklist also lives here.
  # Insert a row with context: "jti_revoked" and the SHA-256 of the JTI
  # in the token field. JWT.verify/1 checks this before returning claims.
  #
  # Other context values (session, login, change:*) serve as standard
  # auth tokens from phx.gen.auth.
  schema "users_tokens" do
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    field :authenticated_at, :utc_datetime
    field :meta, :string
    belongs_to :user, You.Accounts.User
    # The app that a refresh token or a code belongs to, or the app whose login
    # flow created a session. See `legacy_app_meta/2` for the slug in `meta`.
    belongs_to :app, You.Admin.App

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Generates a token that will be stored in a signed place,
  such as session or cookie. As they are signed, those
  tokens do not need to be hashed.

  The reason why we store session tokens in the database, even
  though Phoenix already provides a session cookie, is because
  Phoenix's default session cookies are not persisted, they are
  simply signed and potentially encrypted. This means they are
  valid indefinitely, unless you change the signing/encryption
  salt.

  Therefore, storing them allows individual user
  sessions to be expired. The token system can also be extended
  to store additional data, such as the device used for logging in.
  You could then use this information to display all valid sessions
  and devices in the UI and allow users to explicitly expire any
  session they deem invalid.
  """
  def build_session_token(user, app \\ nil) do
    token = :crypto.strong_rand_bytes(@rand_size)
    dt = user.authenticated_at || DateTime.utc_now(:second)

    {token,
     %UserToken{
       token: token,
       context: "session",
       user_id: user.id,
       authenticated_at: dt,
       meta: session_meta(app),
       app_id: app && app.id
     }}
  end

  @doc """
  The `meta` of a session of `app`: only the slug. See `legacy_app_meta/2`.
  """
  def session_meta(nil), do: nil
  def session_meta(app), do: %{} |> legacy_app_meta(app) |> Jason.encode!()

  # `app_id` names the app. The slug stays in `meta` only for the version from
  # before `app_id`, which can run on the same database during a deploy or after
  # a return to it. With no slug, it reads the token as one with no app. This
  # version never takes the app from `meta`. A later release removes the slug.
  defp legacy_app_meta(meta, nil), do: meta
  defp legacy_app_meta(meta, app), do: Map.put(meta, "app", app.slug)

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any, along with the token's creation time.

  The token is valid if it matches the value in the database and it has
  not expired (after @session_validity_in_days).
  """
  def verify_session_token_query(token, expiry_hours \\ nil) do
    expiry_hours = expiry_hours || @session_validity_in_days * 24
    threshold = DateTime.add(DateTime.utc_now(), -expiry_hours * 60 * 60, :second)

    query =
      from [token, user] in with_active_user(token, "session"),
        where: token.inserted_at > ^threshold,
        select: {%{user | authenticated_at: token.authenticated_at}, token.inserted_at}

    {:ok, query}
  end

  @doc """
  Builds a token and its hash to be delivered to the user's email.

  The non-hashed token is sent to the user email while the
  hashed part is stored in the database. The original token cannot be reconstructed,
  which means anyone with read-only access to the database cannot directly use
  the token in the application to gain access. Furthermore, if the user changes
  their email in the system, the tokens sent to the previous email are no longer
  valid.

  Users can easily adapt the existing code to provide other types of delivery methods,
  for example, by phone numbers.
  """
  def build_email_token(user, context) do
    build_hashed_token(user, context, user.email)
  end

  defp build_hashed_token(user, context, sent_to) do
    token = :crypto.strong_rand_bytes(@rand_size)
    hashed_token = :crypto.hash(@hash_algorithm, token)

    {Base.url_encode64(token, padding: false),
     %UserToken{
       token: hashed_token,
       context: context,
       sent_to: sent_to,
       user_id: user.id
     }}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  If found, the query returns a tuple of the form `{user, token}`.

  The given token is valid if it matches its hashed counterpart in the
  database. This function also checks whether the token has expired. The context
  of a magic link token is always "login".
  """
  def verify_magic_link_token_query(token, expiry_minutes \\ nil) do
    expiry_minutes = expiry_minutes || @magic_link_validity_in_minutes
    verify_email_token_query(token, "login", expiry_minutes * 60)
  end

  @doc """
  Checks if the email token is valid for the given context and returns its
  underlying lookup query. Returns `{:ok, query}` or `:error`.
  """
  def verify_email_token_query(
        token,
        context,
        validity_in_seconds \\ @magic_link_validity_in_minutes * 60
      ) do
    threshold = DateTime.add(DateTime.utc_now(), -validity_in_seconds, :second)

    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from [token, user] in with_active_user(hashed_token, context),
            where: token.inserted_at > ^threshold,
            where: token.sent_to == user.email,
            select: {user, token}

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user_token found by the token, if any.

  This is used to validate requests to change the user
  email.
  The given token is valid if it matches its hashed counterpart in the
  database and if it has not expired (after @change_email_validity_in_days).
  The context must always start with "change:".
  """
  def verify_change_email_token_query(token, "change:" <> _ = context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from token in by_token_and_context_query(hashed_token, context),
            where: token.inserted_at > ago(@change_email_validity_in_days, "day")

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc false
  def build_auth_token(user, scopes \\ nil, code_challenge \\ nil, app \\ nil) do
    case build_hashed_token(user, "oauth_code", user.email) do
      {token, user_token} ->
        meta = encode_meta(scopes, code_challenge, app)
        {token, %{user_token | meta: meta, app_id: app && app.id}}

      other ->
        other
    end
  end

  # Auth-code metadata is a JSON blob carrying the granted scopes and, for
  # PKCE, the code_challenge to verify against at exchange time.
  defp encode_meta(nil, nil, nil), do: nil

  defp encode_meta(scopes, code_challenge, app) do
    %{}
    |> maybe_put("scopes", scopes)
    |> maybe_put("code_challenge", code_challenge)
    |> legacy_app_meta(app)
    |> Jason.encode!()
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  @refresh_validity_in_days 30

  @doc """
  Builds a refresh token (hashed at rest) carrying the granted scopes, so a new
  JWT can be minted for the same scopes without re-running the login flow.
  """
  def build_refresh_token(user, scopes, app \\ nil, client_auth \\ nil, app_type \\ nil) do
    {token, user_token} = build_hashed_token(user, "refresh", user.email)

    meta =
      %{}
      |> maybe_put("scopes", scopes)
      |> legacy_app_meta(app)
      |> maybe_put("client_auth", client_auth && Atom.to_string(client_auth))
      |> maybe_put("app_type", app_type)
      |> case do
        empty when empty == %{} -> nil
        map -> Jason.encode!(map)
      end

    {token, %{user_token | meta: meta, app_id: app && app.id}}
  end

  @doc "Lookup query for a valid (non-expired) refresh token. `{:ok, query}` or `:error`."
  def verify_refresh_token_query(token, expiry_days \\ @refresh_validity_in_days) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)
        threshold = DateTime.add(DateTime.utc_now(), -expiry_days * 86_400, :second)

        query =
          from [token, user] in with_active_user(hashed_token, "refresh"),
            left_join: app in assoc(token, :app),
            where: token.inserted_at > ^threshold,
            preload: [app: app],
            select: {user, token}

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  The refresh tokens and unused authorization codes of all users for the app.

  It also finds the rows that a version from before `app_id` made: they name
  the app only by `slug`, in `meta`. This version refuses them, but the earlier
  version accepts them, so they must end with the other tokens of the app.
  """
  def app_tokens_query(app_id, slug) do
    from t in UserToken,
      where: t.context in ["refresh", "oauth_code"],
      where:
        t.app_id == ^app_id or
          (is_nil(t.app_id) and fragment("json_extract(?, '$.app')", t.meta) == ^slug)
  end

  @doc """
  Verifies an auth code and returns the underlying lookup query.

  The query returns the token with its associated user, valid only within
  the `@auth_code_validity_in_minutes` window.
  """
  def verify_auth_code_query(token, expiry_minutes \\ nil) do
    expiry_minutes = expiry_minutes || @auth_code_validity_in_minutes
    threshold = DateTime.add(DateTime.utc_now(), -expiry_minutes * 60, :second)

    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from [token, user] in with_active_user(hashed_token, "oauth_code"),
            left_join: app in assoc(token, :app),
            where: token.inserted_at > ^threshold,
            preload: [app: app],
            select: {user, token}

        {:ok, query}

      :error ->
        :error
    end
  end

  # Each lookup that gives a user for a token passes here. Thus a token of a
  # deactivated user is not valid, also one that a request in flight stored
  # after `You.Accounts.deactivate_user/1` deleted the others.
  defp with_active_user(token, context) do
    from token in by_token_and_context_query(token, context),
      join: user in assoc(token, :user),
      where: is_nil(user.deactivated_at)
  end

  defp by_token_and_context_query(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end
end

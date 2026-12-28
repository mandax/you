defmodule You.DeviceAuthorizations do
  @moduledoc """
  The OAuth 2.0 device authorization grant (RFC 8628), for native apps.

      app                               You                      user
       | start/2 ─────────────────────▶  |                          |
       | ◀── device_code, user_code      |                          |
       |                                 | ◀── fetch_pending/1 ──── | types the user_code
       |                                 | ◀── approve/2, deny/1 ── |
       | poll/2 every `interval` s ────▶ |                          |
       | ◀── pending, slow_down, ...     |                          |
       | ◀── {:ok, user, scopes, app}    |                          |

  Only a `native` app (`You.Admin.App.native?/1`) can start a request.

  ## Codes

    * `device_code`: 32 random bytes, base64url. Only the app sees it.
    * `user_code`: 8 letters from an alphabet with no vowels and no
      look-alike letters, shown as `XXXX-XXXX` (RFC 8628 section 6.1). That
      is about 2^34 values for a code that lives 10 minutes, and
      the verification page has its own rate limit.

  You stores both only as SHA-256 hashes.
  """

  import Ecto.Query, warn: false

  alias You.Accounts.User
  alias You.Admin.App
  alias You.DeviceAuthorizations.DeviceAuthorization
  alias You.Repo

  @expires_in 600
  # RFC 8628 gives 5 s as the default. The token endpoint shares its per-IP
  # rate limit (`oauth_token`, 10 a minute) with every other grant, so a
  # client that polls each 5 s would get a 429 before its first minute ends.
  @interval 10
  # RFC 8628 section 3.5: each `slow_down` adds 5 s to the interval.
  @slow_down_step 5
  @user_code_alphabet ~c"BCDFGHJKLMNPQRSTVWXZ"
  @user_code_length 8
  @device_code_bytes 32
  @default_scopes ["email"]
  @cleanup_grace 3_600
  @insert_attempts 3
  @poll_tolerance 1

  @doc "How long a request lives, in seconds."
  def expires_in, do: @expires_in

  @doc "The polling interval that a new request starts with, in seconds."
  def interval, do: @interval

  @doc """
  Starts a request for the app with the `client_id`.

  `scope` is the space-separated scope parameter, or `nil` for the default
  (`email`), the same as the authorization-code flow.

  A new user code can be equal to the code of a live request. Then the unique
  index refuses the row, and `start/3` tries a new code, at most
  #{@insert_attempts} times. The option `:user_code` replaces the code generator (a 0-arity
  function). Only tests use it.

  Returns `{:ok, %{device_code:, user_code:, expires_in:, interval:, app:}}`,
  `{:error, :invalid_client}` for an unknown client,
  `{:error, :unauthorized_client}` for an app that is not `native`, or
  `{:error, :user_code_unavailable}` when each try gives a code in use, or
  `{:error, changeset}` when the insert fails for another reason.
  """
  def start(client_id, scope, opts \\ [])

  def start(client_id, scope, opts) when is_binary(client_id) do
    case Repo.get_by(App, slug: client_id) do
      %App{application_type: :native} = app ->
        user_code = Keyword.get(opts, :user_code, &random_user_code/0)
        insert_request(app, parse_scopes(scope), user_code, @insert_attempts)

      %App{} ->
        {:error, :unauthorized_client}

      nil ->
        {:error, :invalid_client}
    end
  end

  def start(_client_id, _scope, _opts), do: {:error, :invalid_client}

  defp insert_request(_app, _scopes, _user_code, 0), do: {:error, :user_code_unavailable}

  defp insert_request(app, scopes, user_code, attempts) do
    device_code = random_device_code()
    code = user_code.()

    %{
      device_code_hash: hash(device_code),
      user_code_hash: hash(code),
      app_id: app.id,
      scopes: scopes,
      interval: @interval,
      expires_at: DateTime.add(now(), @expires_in, :second)
    }
    |> DeviceAuthorization.create_changeset()
    |> Repo.insert()
    |> case do
      {:ok, _request} ->
        {:ok,
         %{
           device_code: device_code,
           user_code: format_user_code(code),
           expires_in: @expires_in,
           interval: @interval,
           app: app
         }}

      {:error, changeset} ->
        if code_in_use?(changeset),
          do: insert_request(app, scopes, user_code, attempts - 1),
          else: {:error, changeset}
    end
  end

  @doc false
  # A new random code is the fix only when another request uses the same
  # code. Any other error does not go away with a retry.
  def code_in_use?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn {field, {_message, opts}} ->
      field in [:device_code_hash, :user_code_hash] and opts[:constraint] == :unique
    end)
  end

  @doc """
  Finds the pending, unexpired request for a user code, with its app.

  The match ignores case, spaces and hyphens, so `bcdf ghjk` finds
  `BCDF-GHJK`. Returns `{:ok, request}` or `{:error, :not_found}`.
  """
  def fetch_pending(user_code) when is_binary(user_code) do
    with {:ok, normalized} <- normalize_user_code(user_code),
         %DeviceAuthorization{} = request <-
           Repo.one(
             from r in DeviceAuthorization,
               join: a in assoc(r, :app),
               where:
                 r.user_code_hash == ^hash(normalized) and r.status == :pending and
                   r.expires_at > ^now() and a.application_type == :native,
               preload: [app: a]
           ) do
      {:ok, request}
    else
      _ -> {:error, :not_found}
    end
  end

  def fetch_pending(_user_code), do: {:error, :not_found}

  @doc """
  Approves a pending request for `user` and records the consent of the user
  for the app. The next poll gets the tokens.

  Returns `{:ok, request}` or `{:error, :not_found}` when the request is no
  longer pending.
  """
  def approve(%DeviceAuthorization{} = request, %User{} = user) do
    case decide(request, status: :approved, user_id: user.id) do
      :ok ->
        You.Accounts.record_consent(user, request.app, request.scopes)
        {:ok, request}

      error ->
        error
    end
  end

  @doc """
  Denies a pending request. The next poll gets `access_denied`.

  Returns `{:ok, request}` or `{:error, :not_found}`.
  """
  def deny(%DeviceAuthorization{} = request) do
    with :ok <- decide(request, status: :denied), do: {:ok, request}
  end

  # The `pending` condition makes the decision one-shot: a second approval
  # or a late denial changes no row. The app condition stops an approval
  # after an admin changes the app to `web`.
  defp decide(request, changes) do
    native_apps = from(a in App, where: a.application_type == :native, select: a.id)

    {count, _} =
      Repo.update_all(
        from(r in DeviceAuthorization,
          where:
            r.id == ^request.id and r.status == :pending and r.expires_at > ^now() and
              r.app_id in subquery(native_apps)
        ),
        set: Keyword.put(changes, :updated_at, now())
      )

    if count == 1, do: :ok, else: {:error, :not_found}
  end

  @doc """
  One poll of the token endpoint (RFC 8628 section 3.4).

  Returns `{:ok, user, scopes, app_slug}` one time for an approved request,
  then deletes it. Else returns `{:error, reason}`, where `reason` is the
  OAuth error code: `:authorization_pending`, `:slow_down`, `:access_denied`,
  `:expired_token`, `:invalid_grant` (an unknown code, or a code of
  another client), or `:unauthorized_client` (the app is no longer
  `native`).
  """
  def poll(device_code, client_id) when is_binary(device_code) and is_binary(client_id) do
    request =
      Repo.one(
        from r in DeviceAuthorization,
          where: r.device_code_hash == ^hash(device_code),
          preload: [:app, :user]
      )

    cond do
      is_nil(request) or request.app.slug != client_id -> {:error, :invalid_grant}
      not App.native?(request.app) -> {:error, :unauthorized_client}
      DateTime.compare(request.expires_at, now()) != :gt -> finish(request, :expired_token)
      request.status == :denied -> finish(request, :access_denied)
      request.status == :approved -> redeem(request)
      too_soon?(request) -> slow_down(request)
      true -> pending(request)
    end
  end

  def poll(_device_code, _client_id), do: {:error, :invalid_grant}

  # The poll times are in whole seconds, and the timer of a client has
  # jitter. Thus a poll can seem one second early. One second of tolerance
  # stops a `slow_down` for a client that obeys the interval.
  defp too_soon?(%DeviceAuthorization{last_polled_at: nil}), do: false

  defp too_soon?(%DeviceAuthorization{last_polled_at: last, interval: interval}),
    do: DateTime.diff(now(), last, :second) < interval - @poll_tolerance

  defp slow_down(request) do
    record_poll(request, :slow_down, interval: request.interval + @slow_down_step)
  end

  defp pending(request), do: record_poll(request, :authorization_pending, [])

  # `update_all` and not `Repo.update!/1`: a concurrent redeem or a cleanup
  # can delete the row after the read above. Then no row changes, and the
  # poll gets `invalid_grant` instead of a crash.
  defp record_poll(request, answer, changes) do
    case Repo.update_all(
           from(r in DeviceAuthorization, where: r.id == ^request.id),
           set: Keyword.put(changes, :last_polled_at, now())
         ) do
      {1, _} -> {:error, answer}
      {0, _} -> {:error, :invalid_grant}
    end
  end

  defp finish(request, reason) do
    Repo.delete_all(from r in DeviceAuthorization, where: r.id == ^request.id)
    {:error, reason}
  end

  # Single use: only the poll that deletes the row gets the tokens.
  defp redeem(request) do
    case Repo.delete_all(
           from r in DeviceAuthorization, where: r.id == ^request.id and r.status == :approved
         ) do
      {1, _} -> {:ok, request.user, request.scopes, request.app.slug}
      _ -> {:error, :invalid_grant}
    end
  end

  @doc """
  Deletes the requests that `user` approved for `app` and that the app did not
  redeem yet. Called when the user revokes the access of the app.
  """
  def delete_approved(%User{id: user_id}, %App{id: app_id}) do
    Repo.delete_all(
      from r in DeviceAuthorization, where: r.user_id == ^user_id and r.app_id == ^app_id
    )
  end

  @doc """
  Deletes the requests that `user` approved for any app. Called when You
  anonymizes or deactivates the user.
  """
  def delete_approved(%User{id: user_id}) do
    Repo.delete_all(from r in DeviceAuthorization, where: r.user_id == ^user_id)
  end

  @doc """
  Deletes the requests that expired more than one hour ago. Called from
  `You.Accounts.JtiCleanup`.

  The grace period keeps a recently expired row, so that a late poll gets
  `expired_token` and not `invalid_grant`, and the app knows that it must
  start a new request.
  """
  def cleanup_expired do
    cutoff = DateTime.add(now(), -@cleanup_grace, :second)
    Repo.delete_all(from r in DeviceAuthorization, where: r.expires_at <= ^cutoff)
  end

  defp parse_scopes(scope) when is_binary(scope) do
    case String.split(scope, " ", trim: true) do
      [] -> @default_scopes
      scopes -> scopes
    end
  end

  defp parse_scopes(_scope), do: @default_scopes

  defp random_device_code,
    do: @device_code_bytes |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  # Each letter comes from one strong random byte. A byte below 240 (12 times
  # the alphabet size) gives a letter with no bias. The function discards a
  # byte of 240 or more and takes a new byte.
  defp random_user_code, do: random_user_code("")

  defp random_user_code(acc) when byte_size(acc) == @user_code_length, do: acc

  defp random_user_code(acc) do
    <<byte>> = :crypto.strong_rand_bytes(1)
    alphabet_size = length(@user_code_alphabet)

    if byte < 256 - rem(256, alphabet_size),
      do: random_user_code(acc <> <<Enum.at(@user_code_alphabet, rem(byte, alphabet_size))>>),
      else: random_user_code(acc)
  end

  defp format_user_code(<<first::binary-4, second::binary-4>>), do: first <> "-" <> second

  defp normalize_user_code(input) do
    normalized = input |> String.upcase() |> String.replace(~r/[\s-]/, "")

    if String.length(normalized) == @user_code_length and
         normalized |> String.to_charlist() |> Enum.all?(&(&1 in @user_code_alphabet)),
       do: {:ok, normalized},
       else: :error
  end

  defp hash(value), do: :crypto.hash(:sha256, value)

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end

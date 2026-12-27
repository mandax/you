defmodule You.Admin do
  @moduledoc """
  Admin operations: user management, app registration, settings.
  """

  import Ecto.Query, warn: false
  alias You.Repo
  alias You.Accounts.{User, Passkey, FederatedIdentity, Consent}
  alias You.Admin.App
  alias You.Roles.Assignment

  require Bcrypt

  @doc """
  Promotes a user to admin. Returns `{:ok, user}`.
  """
  def promote_admin(%User{} = user) do
    result =
      user
      |> Ecto.Changeset.change(is_admin: true)
      |> Repo.update()

    :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
      action: "promote_admin",
      target_user_id: user.id,
      target_email: user.email
    })

    result
  end

  @doc """
  Promotes a user to admin, raising on error.
  """
  def promote_admin!(%User{} = user) do
    {:ok, user} = promote_admin(user)
    user
  end

  @doc """
  Demotes an admin. Returns `{:ok, user}`.
  """
  def demote_admin(%User{} = user) do
    user
    |> Ecto.Changeset.change(is_admin: false)
    |> Repo.update()
  end

  @hash_algorithm :sha256
  @rand_size 32

  @doc """
  Registers a new app. For a `web` app, generates a client secret, stores its
  SHA-256 hash, and returns the plaintext secret once. A `native` app is a
  public client and gets no secret: the third element is `nil`.

  Returns `{:ok, app, client_secret | nil}` or `{:error, changeset}`.
  """
  def create_app(attrs) do
    with {:ok, app, secret, change} <- write_app(%App{}, attrs) do
      announce_app_change(change)
      {:ok, app, secret}
    end
  end

  @doc """
  Writes an app for a caller that has its own transaction, for example a bundle
  import. A new app has no `id`. A `native` app that `attrs` change to `web`
  gets a client secret, the same as in `convert_to_web_app/2`.

  Returns `{:ok, app, client_secret | nil, change}` or `{:error, changeset}`.
  It sends no audit event, because the caller can still roll back. Give each
  `change` to `announce_app_change/1` after the commit.
  """
  def write_app(%App{id: nil}, attrs), do: write_new_app(attrs)

  def write_app(%App{application_type: :native} = app, %{"application_type" => type} = attrs)
      when type in ["web", :web],
      do: write_conversion(app, attrs)

  def write_app(%App{} = app, attrs), do: write_update(app, attrs)

  @doc """
  Sends the audit events of a `change` from `write_app/2`, and clears the app
  cache. Call it after the commit.
  """
  def announce_app_change({slug, actions}) do
    You.Mode.invalidate_app_cache()

    for action <- actions do
      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{action: action, app_slug: slug})
    end

    :ok
  end

  defp write_new_app(attrs) do
    changeset = App.changeset(%App{}, attrs)
    secret = unless App.native?(Ecto.Changeset.apply_changes(changeset)), do: new_secret()

    with {:ok, app} <- changeset |> put_secret_hash(secret) |> save_app(&Repo.insert/1),
         do: {:ok, app, secret, {app.slug, []}}
  end

  defp new_secret,
    do: :crypto.strong_rand_bytes(@rand_size) |> Base.url_encode64(padding: false)

  defp put_secret_hash(changeset, nil), do: changeset

  defp put_secret_hash(changeset, secret),
    do: Ecto.Changeset.put_change(changeset, :client_secret_hash, hash_secret(secret))

  defp hash_secret(secret), do: :crypto.hash(@hash_algorithm, secret)

  @doc """
  Rotates the client secret for an existing app. Stores the new hash and
  returns the plaintext secret once.

  A `native` app is a public client and has no secret, so the function
  refuses the rotation with an error on `client_secret_hash`.

  Returns `{:ok, app, new_secret}` or `{:error, changeset}`.
  """
  def rotate_app_secret(%App{application_type: :native} = app) do
    {:error,
     app
     |> Ecto.Changeset.change()
     |> Ecto.Changeset.add_error(:client_secret_hash, "a native app has no client secret")}
  end

  def rotate_app_secret(%App{} = app) do
    secret = new_secret()

    app
    |> Ecto.Changeset.change(client_secret_hash: hash_secret(secret))
    |> Repo.update()
    |> case do
      {:ok, app} ->
        You.Mode.invalidate_app_cache()

        # Rotation invalidates the live secret immediately, so it needs a trail
        # of its own rather than inheriting `update_app`'s.
        :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
          action: "rotate_app_secret",
          app_slug: app.slug
        })

        {:ok, app, secret}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Fetches a single user by id, raising if not found.
  """
  def get_user!(id), do: Repo.get!(User, id)

  @doc """
  Lists users, ordered by email.

  `:limit` and `:offset` page the result; unpaged callers get everything, which
  is fine for the console but not for an API answering an unbounded request.
  """
  def list_users(opts \\ []) do
    from(u in User, order_by: [asc: u.email]) |> paginate(opts) |> Repo.all()
  end

  defp paginate(query, opts) do
    case opts[:limit] do
      nil -> query
      limit -> from(q in query, limit: ^limit, offset: ^(opts[:offset] || 0))
    end
  end

  @doc "How many users exist."
  def count_users, do: Repo.aggregate(User, :count)

  @doc "How many users are You admins."
  def count_admins, do: Repo.aggregate(from(u in User, where: u.is_admin), :count)

  @doc "Whether at least one admin can log in."
  def active_admin? do
    from(u in User, where: u.is_admin and is_nil(u.deactivated_at))
    |> Repo.all()
    |> Enum.any?(&is_nil(User.block_reason(&1)))
  end

  @doc """
  Lists users matching `filters`, with their passkey and federated-identity
  counts, ordered by email. `:limit`/`:offset` in `opts` page the result
  exactly like `list_users/1`; unpaged, this is the whole-instance shape
  `list_users_with_stats/0` used to be.

  Passkey and identity counts are scoped to exactly the users this call
  returns (two grouped queries, no N+1) — a caller paging through the console
  filters and pages first, so the count queries never touch a passkey or
  identity belonging to a user outside the current page.

  `filters` (a map, all keys optional):
    * `:email` — literal substring match, with no pattern language: `%` and
      `_` match themselves. Case-insensitive for ASCII only, so `JOSÉ` will
      not find `josé`.
    * `:status` — `"confirmed"`, `"unconfirmed"` or `"deactivated"`
    * `:app_id` — the user has an explicit role assignment in this app
    * `:role` — the user has an **explicit assignment** of this role, in some
      app or (with `:app_id`) in that one. Deliberately not the *effective*
      role: `Roles.role_for/2` falls back to the app's `default_role`, so
      every unassigned user effectively holds it, and matching that would
      make the app's default role select the entire instance. Filtering by a
      role nobody has been explicitly given returns nothing, which is the
      honest answer to "who did we grant this to".
  """
  def list_users_with_stats(filters \\ %{}, opts \\ []) do
    users = filters |> filtered_users_query() |> paginate(opts) |> Repo.all()
    ids = Enum.map(users, & &1.id)

    passkey_counts = counts_by_user(Passkey, ids)
    identity_counts = counts_by_user(FederatedIdentity, ids)

    Enum.map(users, fn u ->
      %{
        user: u,
        passkeys: Map.get(passkey_counts, u.id, 0),
        identities: Map.get(identity_counts, u.id, 0)
      }
    end)
  end

  @doc "Counts the users matching `filters` (see `list_users_with_stats/2`)."
  def count_users_matching(filters \\ %{}) do
    filters |> filtered_users_query() |> exclude(:order_by) |> Repo.aggregate(:count)
  end

  defp filtered_users_query(filters) do
    from(u in User, order_by: [asc: u.email])
    |> filter_by_email(Map.get(filters, :email))
    |> filter_by_status(Map.get(filters, :status))
    |> filter_by_app_role(Map.get(filters, :app_id), Map.get(filters, :role))
  end

  defp filter_by_email(query, nil), do: query

  # Not `LIKE`: it would make `%` and `_` typed into the filter box into
  # wildcards, and escaping them needs an ESCAPE clause SQLite will not accept
  # as a bound parameter. `instr` has nothing to escape.
  defp filter_by_email(query, email) do
    from(u in query, where: fragment("instr(lower(?), lower(?)) > 0", u.email, ^email))
  end

  defp filter_by_status(query, "confirmed"),
    do: from(u in query, where: not is_nil(u.confirmed_at))

  defp filter_by_status(query, "unconfirmed"),
    do: from(u in query, where: is_nil(u.confirmed_at) and is_nil(u.deactivated_at))

  defp filter_by_status(query, "deactivated"),
    do: from(u in query, where: not is_nil(u.deactivated_at))

  defp filter_by_status(query, _), do: query

  defp filter_by_app_role(query, nil, nil), do: query

  defp filter_by_app_role(query, app_id, role) do
    condition = assignment_condition(app_id, role)

    from(u in query,
      where: u.id in subquery(from(a in Assignment, where: ^condition, select: a.user_id))
    )
  end

  defp assignment_condition(nil, role), do: dynamic([a], a.role == ^role)
  defp assignment_condition(app_id, nil), do: dynamic([a], a.app_id == ^app_id)

  defp assignment_condition(app_id, role),
    do: dynamic([a], a.app_id == ^app_id and a.role == ^role)

  defp counts_by_user(_schema, []), do: %{}

  defp counts_by_user(schema, ids) do
    Map.new(
      Repo.all(
        from r in schema,
          where: r.user_id in ^ids,
          group_by: r.user_id,
          select: {r.user_id, count(r.id)}
      )
    )
  end

  @doc """
  Bootstraps the first admin user. Creates the user if needed, sets is_admin.
  Idempotent: returns `{:ok, user}` if already an admin.
  """
  def bootstrap_admin(email, password) do
    user =
      case Repo.get_by(User, email: email) do
        nil ->
          {:ok, user} = You.Accounts.register_user(%{email: email})

          # Bypasses changeset min-length for dev convenience.
          hashed = Bcrypt.hash_pwd_salt(password)

          {:ok, user} =
            user
            |> Ecto.Changeset.change(
              hashed_password: hashed,
              confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
            )
            |> You.Repo.update()

          user

        existing ->
          existing
      end

    if user.is_admin do
      {:ok, user}
    else
      promote_admin(user)
    end
  end

  @doc """
  Lists all registered apps.
  """
  def list_apps do
    Repo.all(App)
  end

  @doc "How many apps are registered."
  def count_apps, do: Repo.aggregate(App, :count)

  @doc """
  Apps whose slug does not satisfy every rule `App.changeset/2` now enforces
  on `:slug` — the format, the length bound, and reservation (`new`, #130).

  A legacy row keeps a slug that violates any of these until something
  touches the slug itself — an unrelated field update still succeeds, since
  changesets only validate a field that is actually changing. That covers a
  row written before the format rule existed as much as one written before
  `new` was reserved: both fail this the same way, via `App.invalid_slug?/1`
  running the whole `validate_slug/1` pipeline unconditionally rather than
  only the piece that shipped when the row was created.

  What breaks on such a row: renaming it fails validation, an import of a
  configuration bundle that carries it refuses the full bundle when the
  destination does not have the app, and the non-conforming value
  is already live everywhere a slug is used — the `client_id` a consumer
  configures, authorize URLs, and the role-resolution key. A reserved slug
  adds one more: `/console/apps/<that slug>` resolves to whatever page now
  claims the reserved name instead of the app's own, so it becomes
  unreachable from the console specifically. `mix you.audit_slugs` and
  `You.Release.audit_slugs/0` report these before whoever runs this
  instance hits one of those.
  """
  def apps_with_invalid_slug do
    Enum.filter(list_apps(), &App.invalid_slug?(&1.slug))
  end

  @doc """
  Apps whose `hostname_label` would render, under the *currently configured*
  `APP_HOSTNAME_TEMPLATE`, to this instance's own canonical host — a
  takeover of the front door, not a naming collision.

  `App.changeset/2` refuses this at write time (`You.Hosting.
  label_collides_with_canonical?/1`), but only against the template and
  `PHX_HOST` in force at that moment. A label accepted before a template
  was configured, or before `PHX_HOST` was renamed to what the label now
  matches, is never re-checked — this is the same gap `mix you.audit_slugs`
  closes for `slug` (#119), for the same reason: the write-time guard
  cannot see a collision that didn't exist yet when it ran.
  """
  def apps_with_colliding_hostname_label do
    list_apps()
    |> Enum.filter(& &1.hostname_label)
    |> Enum.filter(&You.Hosting.label_collides_with_canonical?(&1.hostname_label))
  end

  @doc """
  Fetches a single app by id, raising if it does not exist.
  """
  def get_app!(id), do: Repo.get!(App, id)

  @doc "Fetches a single app by id, or nil when it does not exist."
  def get_app(id), do: Repo.get(App, id)

  @doc """
  Fetches a single app by slug (its client_id), raising if it does not exist.
  """
  def get_app_by_slug!(slug) when is_binary(slug), do: Repo.get_by!(App, slug: slug)

  @doc """
  Fetches a single app by slug, or nil. For callers where an unknown slug is
  an ordinary outcome rather than a bug — a preview link someone edited, say.
  """
  def get_app_by_slug(slug) when is_binary(slug), do: Repo.get_by(App, slug: slug)

  @doc """
  Fetches a single app by its `hostname_label`, or nil.

  Used by `You.Hosting.resolve/1` to turn a request host into an app. The
  label a request host resolves to is always the lowercase form
  `App.changeset/2` enforces, so this is a plain equality lookup — no
  case-folding needed on either side.
  """
  def get_app_by_hostname_label(label) when is_binary(label),
    do: Repo.get_by(App, hostname_label: label)

  @doc """
  How long the JWTs issued for `app` live, in seconds.

  Accepts an `App`, a slug, or nil — the token-issuing paths variously hold
  one of the three, and an unknown slug falls back to the instance setting
  rather than raising: refusing to issue a token because an app row was
  deleted mid-flow would be a worse failure than a default lifetime.
  """
  def jwt_expiry_seconds(app_or_slug),
    do: resolve_app(app_or_slug) |> App.resolved_jwt_expiry_hours() |> Kernel.*(3600)

  @doc "How long the authorization codes issued for `app` live, in minutes."
  def code_expiry_minutes(app_or_slug),
    do: resolve_app(app_or_slug) |> App.resolved_code_expiry_minutes()

  defp resolve_app(%App{} = app), do: app
  defp resolve_app(slug) when is_binary(slug), do: get_app_by_slug(slug)
  defp resolve_app(_), do: nil

  @doc """
  The longest JWT lifetime any app on this instance can produce, in hours.

  What instance-wide retention has to be measured against: the JTI blocklist
  is pruned on a single clock, and pruning on the instance default alone would
  drop revocations while an app with a longer lifetime still has live tokens
  carrying those JTIs — a revoked token would start working again.
  """
  def max_jwt_expiry_hours do
    max_expiry(:jwt_expiry_hours)
  end

  @doc """
  The longest authorization-code lifetime any app can produce, in minutes.
  Used to bound the lookup before an individual code is checked against its
  own app's expiry.
  """
  def max_code_expiry_minutes do
    max_expiry(:code_expiry_minutes)
  end

  defp max_expiry(key) do
    instance = You.Settings.get(key)

    case Repo.one(from a in App, select: max(field(a, ^key))) do
      nil -> instance
      configured -> max(instance, configured)
    end
  end

  @doc """
  Updates an existing app's attributes.

  A new slug stops the refresh tokens and the unused authorization codes of
  the app: they name the app by its old slug. Its users sign in again.

  Returns `{:ok, app}` or `{:error, changeset}`.
  """
  def update_app(%App{} = app, attrs) do
    with {:ok, app, nil, change} <- write_update(app, attrs) do
      announce_app_change(change)
      {:ok, app}
    end
  end

  # The audit names the app by its slug from before the save, also when this
  # update changes the slug.
  defp write_update(app, attrs) do
    changeset = app |> App.changeset(attrs) |> refuse_web_without_secret(app)

    with {:ok, saved} <- save_app(changeset, &Repo.update/1),
         do: {:ok, saved, nil, {app.slug, ["update_app"]}}
  end

  # A web app is a confidential client and needs a secret. A native app has
  # none, so it becomes web only through `convert_to_web_app/2`, which makes
  # a secret and returns it one time.
  defp refuse_web_without_secret(changeset, %App{application_type: :native}) do
    if Ecto.Changeset.get_field(changeset, :application_type) == :web do
      Ecto.Changeset.add_error(
        changeset,
        :application_type,
        "a native app becomes web only with a new client secret"
      )
    else
      changeset
    end
  end

  defp refuse_web_without_secret(changeset, _app), do: changeset

  @doc """
  Changes a `native` app to a `web` app with `attrs`, in one update, and
  gives it a client secret. Stores the hash of the secret and returns the
  plaintext secret one time, the same as `rotate_app_secret/1`.

  Returns `{:ok, app, secret}`, or `{:error, changeset}` when the app is not
  native or `attrs` are not valid.
  """
  def convert_to_web_app(%App{application_type: :native} = app, attrs) do
    with {:ok, app, secret, change} <- write_conversion(app, attrs) do
      announce_app_change(change)
      {:ok, app, secret}
    end
  end

  def convert_to_web_app(%App{} = app, _attrs) do
    {:error,
     app
     |> Ecto.Changeset.change()
     |> Ecto.Changeset.add_error(:application_type, "only a native app becomes web")}
  end

  # The same update can change other fields (an API PATCH with a new name, a
  # bundle import). They get the update_app event that an ordinary update gets,
  # so a filter on update_app still sees each change of an app.
  defp write_conversion(app, attrs) do
    attrs = attrs |> Map.new(fn {key, value} -> {to_string(key), value} end)
    secret = new_secret()
    changeset = App.changeset(app, Map.put(attrs, "application_type", "web"))
    other_fields? = Map.drop(changeset.changes, [:application_type]) != %{}
    actions = ["convert_to_web_app" | if(other_fields?, do: ["update_app"], else: [])]

    with {:ok, saved} <-
           changeset |> put_secret_hash(secret) |> save_app(&update_if_native(&1, app.id)),
         do: {:ok, saved, secret, {app.slug, actions}}
  end

  @doc """
  Replaces the app's `allowed_roles`.

  Refuses to drop a role that users are still assigned, since those users would
  keep a role the app no longer recognises. Returns `{:ok, app}`,
  `{:error, {:roles_in_use, roles}}`, or `{:error, changeset}`.
  """
  def update_allowed_roles(%App{} = app, roles) when is_list(roles) do
    roles = roles |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()
    in_use = Map.keys(You.Roles.count_by_role(app))
    current = app.allowed_roles || []

    with [] <- Enum.reject(in_use, &(&1 in roles)),
         {:ok, updated} <- update_app(app, %{"allowed_roles" => roles}) do
      # Which roles moved, not just that the app changed: the generic
      # `update_app` event cannot say what was granted or taken away.
      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "update_allowed_roles",
        app_slug: app.slug,
        added: roles -- current,
        removed: current -- roles
      })

      {:ok, updated}
    else
      {:error, changeset} -> {:error, changeset}
      stranded -> {:error, {:roles_in_use, Enum.sort(stranded)}}
    end
  end

  @doc """
  Sets the role unassigned users resolve to in this app.

  Emitted as its own audit action rather than a generic `update_app`: changing
  it re-roles every user without an explicit assignment on their next token,
  with no per-user record of the change anywhere.
  """
  def set_default_role(%App{} = app, role) when is_binary(role) do
    result = update_app(app, %{"default_role" => role})

    with {:ok, updated} <- result do
      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "set_default_role",
        app_slug: app.slug,
        from: app.default_role,
        to: updated.default_role
      })
    end

    result
  end

  @doc """
  Counts the consents and the role assignments that go away with the app, for
  the delete confirmation.

  It does not count the other rows that go away with the app: the refresh
  tokens, the unused authorization codes, the device authorizations and the
  invitations.
  """
  def deletion_impact(%App{} = app) do
    %{
      consents: Repo.aggregate(from(c in Consent, where: c.app_id == ^app.id), :count),
      role_assignments: Repo.aggregate(from(a in Assignment, where: a.app_id == ^app.id), :count)
    }
  end

  @doc """
  Deletes a registered app, with the refresh tokens and the unused
  authorization codes of its users. Returns `{:ok, app}` or
  `{:error, changeset}`.
  """
  def delete_app(%App{} = app) do
    {:ok, result} =
      Repo.transaction(fn ->
        You.Accounts.delete_app_tokens(app.id, stored_slug(app))
        You.Accounts.detach_app_sessions(app)
        Repo.delete(app)
      end)

    # Only on success, matching every other mutator here. A failed delete that
    # still emitted would put an app removal into the trail that never happened.
    with {:ok, _} <- result do
      You.Mode.invalidate_app_cache()

      :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
        action: "delete_app",
        app_slug: app.slug
      })
    end

    result
  end

  @doc """
  Finds the registered app whose callback URL is an exact match for the given URL.
  Returns `{:ok, app}` or `:error`.

  One exception: a `native` app (RFC 8252) also matches its loopback callback
  on any port, with the host `127.0.0.1` or `[::1]`. The scheme, the path and
  the query must still match exactly. See `You.Admin.App.loopback_form/1`.

  Exact match, not prefix: a prefix match lets a registered `https://app.com/cb`
  approve a redirect to `https://app.com/cb.attacker.com/…`, i.e. an open
  redirect that leaks the auth code. Consumers must register their exact
  callback URL.
  """
  def lookup_app_by_callback(callback_url) when is_binary(callback_url) do
    case Repo.get_by(App, callback_url: callback_url) do
      nil -> lookup_native_app_by_loopback(callback_url)
      app -> {:ok, app}
    end
  end

  # Runs the check of validate_loopback_owner/1 and the write of the app in
  # one transaction. The Repo uses `default_transaction_mode: :immediate`, so
  # BEGIN takes the SQLite write lock: no other write can add a callback on
  # the same loopback address between the check and the write. There is no
  # rollback: a refused changeset writes nothing, and an inner rollback in
  # the transaction of a bundle import would abort the whole import.
  #
  # A save that changes the slug also deletes the tokens of the app: a new slug
  # is a new `client_id`.
  defp save_app(changeset, write) do
    {:ok, result} =
      Repo.transaction(fn ->
        old_slug = stored_slug(changeset.data)

        with {:ok, app} <- changeset |> validate_loopback_owner() |> write.() do
          if Map.has_key?(changeset.changes, :slug) and old_slug not in [nil, app.slug] do
            You.Accounts.delete_app_tokens(app.id, old_slug)
            You.Accounts.relabel_app_sessions(app)
          end

          {:ok, app}
        end
      end)

    result
  end

  # From the row and not from the struct, which can be older than the last
  # slug change.
  defp stored_slug(%App{id: nil}), do: nil
  defp stored_slug(%App{id: id}), do: Repo.one(from a in App, where: a.id == ^id, select: a.slug)

  # `app` can be stale: another admin can change it to web, with a new
  # secret, after the caller read it. The update then replaces that secret,
  # so it applies only while the row is still native. save_app/2 runs this
  # check and the write in one transaction with the write lock.
  defp update_if_native(changeset, id) do
    case Repo.one(from(a in App, where: a.id == ^id, select: a.application_type)) do
      :native ->
        Repo.update(changeset)

      nil ->
        {:error, Ecto.Changeset.add_error(changeset, :id, "no longer exists")}

      _web ->
        {:error,
         Ecto.Changeset.add_error(changeset, :application_type, "only a native app becomes web")}
    end
  end

  # A web callback on a loopback IP and a native callback with the same
  # loopback form would match the same redirects: the exact web match would
  # take the flows of the native app on one port. One loopback form belongs
  # to one app, so the second app gets an error on `callback_url`.
  defp validate_loopback_owner(%Ecto.Changeset{valid?: true} = changeset) do
    app = Ecto.Changeset.apply_changes(changeset)

    if loopback_owner(app) do
      Ecto.Changeset.add_error(
        changeset,
        :callback_url,
        "has the same loopback address as the callback of another app"
      )
    else
      changeset
    end
  end

  defp validate_loopback_owner(changeset), do: changeset

  defp loopback_owner(%App{callback_url: url} = app) when is_binary(url) do
    with {:ok, form} <- App.loopback_form(url) do
      others =
        if app.id, do: from(a in App, where: a.id != ^app.id), else: from(a in App)

      if App.native?(app) do
        from(a in others,
          where:
            a.application_type == :web and
              (like(a.callback_url, "http://127.0.0.1%") or like(a.callback_url, "http://[::1]%"))
        )
        |> Repo.all()
        |> Enum.any?(&(App.loopback_form(&1.callback_url) == {:ok, form}))
      else
        Repo.exists?(
          from(a in others, where: a.application_type == :native and a.callback_url == ^form)
        )
      end
    else
      :error -> false
    end
  end

  defp loopback_owner(_app), do: false

  # RFC 8252 section 7.3: only a `native` app matches a loopback redirect on
  # any port. A `web` app keeps the exact match above.
  defp lookup_native_app_by_loopback(callback_url) do
    with {:ok, form} <- App.loopback_form(callback_url),
         %App{} = app <- Repo.get_by(App, callback_url: form, application_type: :native) do
      {:ok, app}
    else
      _ -> :error
    end
  end
end

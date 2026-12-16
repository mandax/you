defmodule You.Admin.App do
  @moduledoc """
  An app: a service that integrates with You for authentication.

  `slug` carries more weight than a label. It is the OAuth `client_id`
  (`app_live/show.ex`), a segment of every authorize URL, and half of the
  `(app_slug, user_id) → role_name` key role resolution is keyed by. That
  triple use is why `changeset/2` constrains its format: a dot would make
  `client_id` ambiguous against hostname-shaped values, and a slash would
  break path construction. See `validate_slug/1`.

  `hostname_label` (#121) is kept apart from `slug` precisely so hostname
  concerns do not reach into the `client_id` namespace: it is nullable,
  empty by default, and never auto-filled from `slug` — an app with no
  label has no hostname and shares the canonical host exactly as it does
  today. It uses `You.Hostname`'s DNS-label format, not `slug`'s looser
  rules, and is additionally refused when it would render (via
  `You.Hosting`'s configured template) to the instance's own canonical
  host — that would be a takeover of the front door, not a naming
  collision. The one name `slug` itself reserves, `new`, is reserved for a
  routing reason of its own: see `@reserved_slugs`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @timestamps_opts [type: :utc_datetime]

  schema "apps" do
    field :slug, :string
    field :name, :string
    field :callback_url, :string
    field :launch_url, :string
    # Nullable, empty by default, never auto-filled from `slug` — see
    # `validate_hostname_label/1` and `You.Hosting`.
    field :hostname_label, :string
    # nil means "follow the instance setting", so an app keeps tracking the
    # instance default until someone deliberately gives it its own.
    field :jwt_expiry_hours, :integer
    field :code_expiry_minutes, :integer
    # Static extra claims merged into this app's JWTs. See `custom_claims/1`.
    field :custom_claims, :map
    field :logo_url, :string
    field :brand_color, :string
    field :headline, :string
    field :subtitle, :string
    field :tos_url, :string
    field :privacy_url, :string
    field :accent_color, :string
    field :brand_color_dark, :string
    field :accent_color_dark, :string
    field :theme_mode, :string, default: "system"
    field :email_from_name, :string
    # nil means "everything the instance offers", so a provider or method added
    # later reaches existing apps instead of being silently skipped.
    field :enabled_providers, {:array, :string}
    field :enabled_methods, {:array, :string}
    field :allowed_roles, {:array, :string}, default: ["user", "admin"]
    field :default_role, :string, default: "user"
    field :first_party, :boolean, default: false
    field :application_type, Ecto.Enum, values: [:web, :native], default: :web
    field :client_secret_hash, :binary
    timestamps()
  end

  @auth_methods ~w(password magic_link passkey social)
  @application_types ~w(web native)a

  # RFC 8252 section 8.3: a native app listens on a loopback IP literal, not
  # on `localhost`, which a resolver can send off the machine.
  @loopback_hosts ["127.0.0.1", "::1"]
  @theme_modes ~w(system light dark)

  @max_jwt_expiry_hours 720
  @max_code_expiry_minutes 60

  # `^`/`$` in Erlang's (PCRE) `re` match line boundaries, not string
  # boundaries — `$` accepts a trailing newline, which would let
  # "myapp\n" through as a slug containing exactly the whitespace this
  # rule exists to reject. `\A`/`\z` anchor to the whole subject.
  @slug_format ~r/\A[a-z0-9_-]+\z/
  # No spec bounds client_id length. 64 is comfortably above any real one
  # and well under the column's default 255-character bound.
  @max_slug_length 64

  # Not a DNS reservation — #119 deliberately keeps those off the slug and
  # onto `hostname_label` instead. This is narrower: `new` is where
  # `/console/apps/new` (#130) resolves, ahead of `/console/apps/:slug` in
  # the router, so a slug of `new` would have no address of its own.
  @reserved_slugs ~w(new)

  # Claims You itself issues, plus the registered JWT claims. An app that could
  # set these could rewrite its own token: `sub` is the identity the consumer
  # trusts, `role` is what it authorizes on, `exp` is the only thing making a
  # token expire.
  @reserved_claims ~w(sub app email name role guest iss aud exp nbf iat jti typ scope scopes
                      client_id)

  # A JWT travels in an Authorization header. Proxies and app servers cap
  # header size — 4 KB is the common default, and the token has a signature
  # and the standard claims to fit in too. Bounding the app-controlled part
  # keeps a configuration mistake from turning into 431s at the edge.
  @max_custom_claims_bytes 1024
  @max_custom_claims 32

  @doc "Claim names an app may not set, because You sets them."
  def reserved_claims, do: @reserved_claims

  @doc "The most bytes of JSON an app's custom claims may serialize to."
  def max_custom_claims_bytes, do: @max_custom_claims_bytes

  @doc """
  The static extra claims to merge into JWTs issued for this app.

  Always a map with string keys, empty when the app has declared none. The
  reserved set is filtered here as well as rejected at write time: a row that
  predates a name joining the reserved set must not be able to shadow it.
  """
  def custom_claims(%__MODULE__{custom_claims: claims}) when is_map(claims),
    do: Map.drop(claims, @reserved_claims)

  def custom_claims(_app), do: %{}

  @doc "The longest lifetime an app may pin for its JWTs, in hours."
  def max_jwt_expiry_hours, do: @max_jwt_expiry_hours

  @doc "The longest lifetime an app may pin for its authorization codes."
  def max_code_expiry_minutes, do: @max_code_expiry_minutes

  @doc """
  How long this app's JWTs live, in hours.

  A token lifetime is an app's decision, not an instance's: an internal admin
  tool and a public mobile client should not share one expiry. `nil` on the
  column follows the instance setting, so an app that never sets one keeps
  tracking the default.
  """
  def resolved_jwt_expiry_hours(%__MODULE__{jwt_expiry_hours: hours}) when is_integer(hours),
    do: hours

  def resolved_jwt_expiry_hours(_app), do: You.Settings.get(:jwt_expiry_hours)

  @doc """
  How long this app's authorization codes live, in minutes.

  Same convention as `resolved_jwt_expiry_hours/1`.
  """
  def resolved_code_expiry_minutes(%__MODULE__{code_expiry_minutes: minutes})
      when is_integer(minutes),
      do: minutes

  def resolved_code_expiry_minutes(_app), do: You.Settings.get(:code_expiry_minutes)

  @doc """
  The client types an app can have (OpenID Connect Dynamic Client
  Registration, `application_type`).

    * `web`: a confidential client. It has a client secret, and its callback
      URL must match exactly.
    * `native`: a public client on the user's device, for example a CLI or a
      desktop app (RFC 8252). It has no client secret, it must use PKCE, and
      its callback is a loopback URL on any port. It can also use the device
      authorization grant (RFC 8628).
  """
  def application_types, do: @application_types

  @doc "Whether the app is a native public client."
  def native?(%__MODULE__{application_type: :native}), do: true
  def native?(_app), do: false

  @doc """
  The loopback form of a redirect URL, or `:error` when the URL is not a
  loopback redirect.

  RFC 8252 section 7.3: a native app opens a port at the time of the request,
  so the port is not part of the match. The form drops the port and writes
  the host as `127.0.0.1`, so that `http://[::1]:<port>/cb` and
  `http://127.0.0.1:<port>/cb` give the same form. The scheme must be `http`,
  the host an IP loopback literal, and the URL must carry no user info or
  fragment. The query stays as it is. An empty path becomes `/`, so that
  `http://127.0.0.1:<port>` and `http://127.0.0.1:<port>/` give the same form.
  """
  def loopback_form(url) when is_binary(url) do
    uri = URI.parse(url)

    case uri do
      %URI{scheme: "http", host: host, userinfo: nil, fragment: nil}
      when host in @loopback_hosts ->
        if loopback_authority?(uri.authority), do: {:ok, loopback_url(uri)}, else: :error

      _ ->
        :error
    end
  end

  # `URI.parse/1` reads `127.0.0.1:abc.evil.com` as the host `127.0.0.1` on
  # port 80. Thus the authority must be exactly a host of @loopback_hosts (an
  # IPv6 host in brackets), with an optional port from 1 to 65535 and no
  # leading zero.
  defp loopback_authority?(authority) when is_binary(authority) do
    case split_authority(authority) do
      {host, port} -> host in @loopback_hosts and loopback_port?(port)
      :error -> false
    end
  end

  defp loopback_authority?(_authority), do: false

  defp split_authority("[" <> rest) do
    case String.split(rest, "]", parts: 2) do
      [host, port] -> if String.contains?(host, ":"), do: {host, port}, else: :error
      [_host] -> :error
    end
  end

  defp split_authority(authority) do
    case String.split(authority, ":", parts: 2) do
      [host] -> {host, ""}
      [host, port] -> {host, ":" <> port}
    end
  end

  defp loopback_port?(""), do: true

  defp loopback_port?(":" <> port),
    do: port =~ ~r/\A[1-9][0-9]{0,4}\z/ and String.to_integer(port) <= 65_535

  defp loopback_port?(_port), do: false

  defp loopback_url(uri) do
    URI.to_string(%URI{
      scheme: "http",
      host: "127.0.0.1",
      path: if(uri.path in [nil, ""], do: "/", else: uri.path),
      query: uri.query
    })
  end

  @doc "How an app's login page picks a theme. `system` follows the visitor."
  def theme_modes, do: @theme_modes

  @doc """
  The sign-in methods this app offers, given what the instance supports.

  A `nil` column means the app follows the instance rather than pinning a list,
  so a method added to You later reaches it. This is the one place that
  convention is interpreted — callers ask, they do not match on nil.
  """
  def resolved_methods(%__MODULE__{enabled_methods: nil}, available), do: available

  def resolved_methods(%__MODULE__{enabled_methods: methods}, available),
    do: Enum.filter(available, &(&1 in methods))

  def resolved_methods(nil, available), do: available

  @doc """
  Where "open the app" sends a user.

  Prefers the configured `launch_url`; otherwise falls back to the origin of
  the callback URL, since an app that can receive a callback can serve its own
  front door. `"#"` only when there is neither.

  A `native` app with no `launch_url` has no front door: its callback is a
  loopback port on the device of the user, so the answer is `nil`.

  A stored `launch_url` that is not an http(s) URL counts as not set: the
  answer becomes a link, and a row can be older than the validation.
  """
  def launch_target(%{launch_url: url} = app) when is_binary(url) do
    if http_url?(url), do: url, else: launch_target(%{app | launch_url: nil})
  end

  def launch_target(%__MODULE__{application_type: :native}), do: nil
  def launch_target(%{callback_url: cb}) when is_binary(cb), do: origin(cb)
  def launch_target(_app), do: "#"

  defp origin(url) do
    uri = URI.parse(url)
    port = if uri.port && uri.port not in [80, 443], do: ":#{uri.port}", else: ""
    "#{uri.scheme}://#{uri.host}#{port}/"
  end

  @doc """
  The identity providers this app offers, given what the instance has enabled.

  Same convention as `resolved_methods/2`: `nil` follows the instance.
  """
  def resolved_providers(%__MODULE__{enabled_providers: nil}, available), do: available

  def resolved_providers(%__MODULE__{enabled_providers: slugs}, available),
    do: Enum.filter(available, &(&1 in slugs))

  def resolved_providers(nil, available), do: available

  @doc "Whether the app pins its own list rather than following the instance."
  def restricts_methods?(%__MODULE__{enabled_methods: nil}), do: false
  def restricts_methods?(_), do: true

  @doc "Whether the app pins its own provider list rather than following the instance."
  def restricts_providers?(%__MODULE__{enabled_providers: nil}), do: false
  def restricts_providers?(_), do: true

  @doc """
  Black or white, whichever stays legible on `hex`.

  An admin picking a brand colour is choosing a background; the text on top
  of it has to be readable either way, so it is derived rather than configured.
  Uses WCAG relative luminance with the standard 0.179 crossover.
  """
  def contrast_on("#" <> <<r::binary-2, g::binary-2, b::binary-2>>) do
    if luminance(r) * 0.2126 + luminance(g) * 0.7152 + luminance(b) * 0.0722 > 0.179 do
      "#000000"
    else
      "#ffffff"
    end
  end

  def contrast_on(_), do: "#ffffff"

  defp luminance(component) do
    channel = String.to_integer(component, 16) / 255

    if channel <= 0.03928,
      do: channel / 12.92,
      else: :math.pow((channel + 0.055) / 1.055, 2.4)
  end

  @doc "The auth methods an app may enable. `nil` on the column means all of them."
  def auth_methods, do: @auth_methods

  @doc """
  Whether `slug` violates the rule `validate_slug/1` enforces.

  Used by `mix you.audit_slugs` and `You.Release.audit_slugs/0` to find rows
  written before the validation existed. It runs the same validation the
  changeset does, but unconditionally: `changeset/2` only checks a field
  that is actually changing, while this always checks the value handed to
  it, which is the point — an audit has to see a legacy row that nobody has
  touched yet.
  """
  def invalid_slug?(slug) when is_binary(slug) do
    %__MODULE__{}
    |> change(slug: slug)
    |> validate_slug()
    |> Map.fetch!(:errors)
    |> Keyword.has_key?(:slug)
  end

  def changeset(app, attrs) do
    app
    |> cast(drop_nil_application_type(attrs), [
      :slug,
      :name,
      :callback_url,
      :launch_url,
      :hostname_label,
      :logo_url,
      :brand_color,
      :headline,
      :subtitle,
      :tos_url,
      :privacy_url,
      :accent_color,
      :brand_color_dark,
      :accent_color_dark,
      :theme_mode,
      :email_from_name,
      :enabled_providers,
      :enabled_methods,
      :allowed_roles,
      :default_role,
      :first_party,
      :application_type,
      :jwt_expiry_hours,
      :code_expiry_minutes,
      :custom_claims
    ])
    |> validate_required([:slug, :name, :callback_url, :first_party])
    |> validate_native_callback()
    |> clear_native_secret()
    |> validate_slug()
    |> validate_hostname_label()
    # An app with no allowed roles can never have a role assigned, so every
    # assignment attempt would fail. Keep at least one.
    |> validate_length(:allowed_roles, min: 1)
    |> validate_default_role()
    |> validate_format(:brand_color, ~r/^#[0-9a-fA-F]{6}$/)
    |> validate_format(:accent_color, ~r/^#[0-9a-fA-F]{6}$/)
    |> validate_format(:brand_color_dark, ~r/^#[0-9a-fA-F]{6}$/)
    |> validate_format(:accent_color_dark, ~r/^#[0-9a-fA-F]{6}$/)
    |> validate_inclusion(:theme_mode, @theme_modes)
    |> validate_length(:headline, max: 200)
    |> validate_length(:subtitle, max: 200)
    |> validate_change(:launch_url, &validate_http_url/2)
    |> validate_change(:logo_url, &validate_http_url/2)
    |> validate_change(:tos_url, &validate_http_url/2)
    |> validate_change(:privacy_url, &validate_http_url/2)
    |> validate_length(:email_from_name, max: 100)
    # An empty list would lock every user out of the app with no way back in
    # through the login page. `nil` is the way to say "follow the instance".
    |> validate_length(:enabled_methods,
      min: 1,
      message: "must offer at least one sign-in method"
    )
    |> validate_subset(:enabled_methods, @auth_methods)
    # Upper bounds, not just positivity: a lifetime is a security control, and
    # the failure mode of a fat-fingered 8760 is a token that outlives the
    # employment it was issued during. A year of JWT is not a configuration
    # choice anyone makes on purpose.
    |> validate_number(:jwt_expiry_hours,
      greater_than: 0,
      less_than_or_equal_to: @max_jwt_expiry_hours
    )
    |> validate_number(:code_expiry_minutes,
      greater_than: 0,
      less_than_or_equal_to: @max_code_expiry_minutes
    )
    |> validate_change(:custom_claims, &validate_custom_claims/2)
    |> unique_constraint(:slug)
    |> unique_constraint(:hostname_label)
    |> unique_constraint(:callback_url,
      message: "is already registered to another app"
    )
  end

  # A nil or empty `application_type` (a JSON null or "" in the API or a
  # bundle) is the default at create and no change at update, the same as a
  # missing key. Cast as nil, it would fail the NOT NULL column of the table.
  defp drop_nil_application_type(attrs) when is_map(attrs) do
    Map.reject(attrs, fn {key, value} ->
      to_string(key) == "application_type" and value in [nil, ""]
    end)
  end

  defp drop_nil_application_type(attrs), do: attrs

  # Rejected at write time as well as filtered at read time, so an admin who
  # typos `sub` is told, rather than having it silently dropped from a token
  # they then debug.
  defp validate_custom_claims(field, claims) when is_map(claims) do
    reserved = claims |> Map.keys() |> Enum.filter(&(to_string(&1) in @reserved_claims))

    cond do
      reserved != [] ->
        [{field, "cannot set claims You issues: #{Enum.join(Enum.sort(reserved), ", ")}"}]

      map_size(claims) > @max_custom_claims ->
        [{field, "cannot declare more than #{@max_custom_claims} claims"}]

      Enum.any?(claims, fn {key, _value} -> not valid_claim_name?(key) end) ->
        [{field, "claim names must be 1-64 characters of letters, digits, _, - or ."}]

      Enum.any?(claims, fn {_key, value} -> not valid_claim_value?(value) end) ->
        [{field, "claim values must be strings, numbers, booleans, or lists of those"}]

      byte_size(Jason.encode!(claims)) > @max_custom_claims_bytes ->
        [{field, "must serialize to at most #{@max_custom_claims_bytes} bytes"}]

      true ->
        []
    end
  end

  defp validate_custom_claims(field, _claims),
    do: [{field, "must be an object of claim names to values"}]

  defp valid_claim_name?(name) do
    name = to_string(name)
    String.length(name) in 1..64 and String.match?(name, ~r/^[A-Za-z0-9_.\-]+$/)
  end

  # Scalars and flat lists of scalars only. Nesting is not refused out of
  # caution about JSON — it is refused because a token is a place for facts a
  # consumer gates on, and anything that wants a shape belongs behind userinfo.
  defp valid_claim_value?(value) when is_binary(value) or is_number(value) or is_boolean(value),
    do: true

  defp valid_claim_value?(value) when is_list(value),
    do: Enum.all?(value, &(is_binary(&1) or is_number(&1) or is_boolean(&1)))

  defp valid_claim_value?(_value), do: false

  defp validate_slug(changeset) do
    changeset
    |> validate_format(:slug, @slug_format,
      message: "must contain only lowercase letters, digits, hyphens, or underscores"
    )
    |> validate_length(:slug, max: @max_slug_length)
    |> validate_exclusion(:slug, @reserved_slugs,
      message: "is reserved for a console page (/console/apps/new) and cannot be used as a slug"
    )
  end

  # A native app registers a loopback callback. You stores the loopback form
  # of the URL, with no port. Thus the unique index on `callback_url` also
  # stops two native apps that have the same host and path.
  defp validate_native_callback(changeset) do
    with :native <- get_field(changeset, :application_type),
         url when is_binary(url) <- get_field(changeset, :callback_url),
         {:ok, form} <- loopback_form(url) do
      put_change(changeset, :callback_url, form)
    else
      :error ->
        add_error(
          changeset,
          :callback_url,
          "must be a loopback URL (http://127.0.0.1/path or http://[::1]/path) for a native app"
        )

      _ ->
        changeset
    end
  end

  # A native app runs on the user's device and cannot keep a secret, so it
  # has none. A web app that becomes native loses its secret here.
  defp clear_native_secret(changeset) do
    if get_field(changeset, :application_type) == :native,
      do: put_change(changeset, :client_secret_hash, nil),
      else: changeset
  end

  # `cast/3` already normalises a blank `hostname_label` param to `nil` and
  # leaves it out of `changeset.changes` entirely (`:empty_values` defaults
  # to `[""]`), so `get_change/2` never actually returns `""` here — only a
  # real, non-blank label reaches `validate_hostname_label_format/2`, and
  # `nil` (no label at all, blank or omitted alike) is simply left alone.
  defp validate_hostname_label(changeset) do
    case get_change(changeset, :hostname_label) do
      label when is_binary(label) -> validate_hostname_label_format(changeset, label)
      _ -> changeset
    end
  end

  defp validate_hostname_label_format(changeset, label) do
    cond do
      not You.Hostname.valid?(label) ->
        add_error(
          changeset,
          :hostname_label,
          "must be a single DNS label: lowercase letters, digits, or interior hyphens, " <>
            "up to #{You.Hostname.max_length()} characters"
        )

      You.Hosting.label_collides_with_canonical?(label) ->
        add_error(
          changeset,
          :hostname_label,
          "would resolve to this instance's own canonical host"
        )

      true ->
        changeset
    end
  end

  defp validate_http_url(field, url) do
    if http_url?(url), do: [], else: [{field, "must be an http(s) URL"}]
  end

  defp http_url?(url) do
    uri = URI.parse(url)
    uri.scheme in ["http", "https"] and uri.host not in [nil, ""]
  end

  # Unassigned users resolve to `default_role`, so a default outside
  # `allowed_roles` would hand out a role the app rejects on assignment.
  #
  # Checked against the resolved fields rather than the changes, so that
  # dropping the default out of `allowed_roles` fails too, not only editing
  # `default_role` itself.
  defp validate_default_role(changeset) do
    allowed = get_field(changeset, :allowed_roles) || []
    default = get_field(changeset, :default_role)

    if is_nil(default) or default in allowed do
      changeset
    else
      add_error(changeset, :default_role, "must be one of the allowed roles")
    end
  end
end

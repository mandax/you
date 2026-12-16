defmodule You.IdentityProviders.IdentityProvider do
  @moduledoc """
  A configured OIDC identity provider used to federate login to You.

  `client_secret` is stored encrypted (see `You.IdentityProviders.Crypto`).
  The changeset accepts a plaintext secret under `"client_secret"` (or
  `:client_secret`) and encrypts it into this binary field directly — it is
  never cast as-is, so the plaintext never lands on the struct. Omit it to
  leave a previously stored secret untouched.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias You.IdentityProviders.Crypto

  @timestamps_opts [type: :utc_datetime]

  schema "identity_providers" do
    field :slug, :string
    field :display_name, :string
    field :kind, :string
    field :client_id, :string
    field :client_secret, :binary, redact: true
    field :issuer, :string
    field :authorize_url, :string
    field :token_url, :string
    field :userinfo_url, :string
    field :scopes, :string
    field :icon, :string
    field :enabled, :boolean, default: true
    field :sort_order, :integer, default: 0

    timestamps()
  end

  # An integer of 64 bits, which is the limit of SQLite.
  @max_sort_order 9_223_372_036_854_775_807

  @doc """
  Builds a changeset for creating or updating a provider.
  """
  def changeset(provider, attrs) do
    provider
    |> cast(attrs, [
      :slug,
      :display_name,
      :kind,
      :client_id,
      :issuer,
      :authorize_url,
      :token_url,
      :userinfo_url,
      :scopes,
      :icon,
      :enabled,
      :sort_order
    ])
    |> validate_required([:slug, :display_name, :kind, :enabled, :sort_order])
    |> validate_number(:sort_order,
      greater_than_or_equal_to: -@max_sort_order,
      less_than_or_equal_to: @max_sort_order
    )
    |> unique_constraint(:slug)
    |> put_encrypted_secret(attrs)
  end

  defp put_encrypted_secret(changeset, attrs) do
    case fetch_secret(attrs) do
      {:ok, secret} when is_binary(secret) and secret != "" ->
        put_change(changeset, :client_secret, Crypto.encrypt(secret))

      {:ok, secret} when secret not in [nil, ""] ->
        add_error(changeset, :client_secret, "is invalid")

      _ ->
        changeset
    end
  end

  defp fetch_secret(attrs) do
    case Map.fetch(attrs, "client_secret") do
      {:ok, secret} -> {:ok, secret}
      :error -> Map.fetch(attrs, :client_secret)
    end
  end
end

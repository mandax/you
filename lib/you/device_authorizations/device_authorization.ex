defmodule You.DeviceAuthorizations.DeviceAuthorization do
  @moduledoc """
  One device authorization request (RFC 8628): a native app on a device with
  no browser asks for tokens, and a user approves the request on another
  device.

  The app keeps the `device_code` and polls the token endpoint with it. The
  user types the `user_code` on the verification page. You stores both codes
  only as SHA-256 hashes, the same as the authorization code.

  `status` moves `pending` → `approved` or `denied`. The token endpoint
  deletes the row when it issues the tokens (single use), and when it reports
  `access_denied` or `expired_token`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @timestamps_opts [type: :utc_datetime]

  schema "device_authorizations" do
    field :device_code_hash, :binary
    field :user_code_hash, :binary
    field :scopes, {:array, :string}
    field :status, Ecto.Enum, values: [:pending, :approved, :denied], default: :pending
    field :interval, :integer
    field :expires_at, :utc_datetime
    field :last_polled_at, :utc_datetime

    belongs_to :app, You.Admin.App
    belongs_to :user, You.Accounts.User

    timestamps()
  end

  @doc "A changeset for a new pending request. All fields come from the server."
  def create_changeset(attrs) do
    %__MODULE__{}
    |> change(attrs)
    |> validate_required([
      :device_code_hash,
      :user_code_hash,
      :app_id,
      :scopes,
      :interval,
      :expires_at
    ])
    |> unique_constraint(:device_code_hash)
    |> unique_constraint(:user_code_hash)
  end
end

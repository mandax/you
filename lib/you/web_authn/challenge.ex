defmodule You.WebAuthn.Challenge do
  @moduledoc """
  A passkey challenge that waits for its answer. See
  `You.WebAuthn.take_challenge/2`.
  """

  use Ecto.Schema

  schema "webauthn_challenges" do
    field :bytes, :binary
    field :type, Ecto.Enum, values: [:registration, :authentication]

    timestamps(type: :utc_datetime, updated_at: false)
  end
end

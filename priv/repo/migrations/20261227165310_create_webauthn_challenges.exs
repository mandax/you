defmodule You.Repo.Migrations.CreateWebauthnChallenges do
  use Ecto.Migration

  # The passkey challenges that wait for an answer. The answer deletes its row,
  # and the hourly cleanup deletes the rows that got no answer.
  def change do
    create table(:webauthn_challenges) do
      add :bytes, :binary, null: false
      add :type, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:webauthn_challenges, [:bytes])
    create index(:webauthn_challenges, [:inserted_at])
  end
end

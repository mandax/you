defmodule You.Repo.Migrations.CreateDeviceAuthorizations do
  use Ecto.Migration

  # RFC 8628 device authorization requests. Both codes are stored only as
  # SHA-256 hashes. A row lives at most until its expiry: the token endpoint
  # deletes it when it issues tokens, and the hourly cleanup deletes the rest.
  def change do
    create table(:device_authorizations) do
      add :device_code_hash, :binary, null: false
      add :user_code_hash, :binary, null: false
      add :app_id, references(:apps, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all)
      add :scopes, {:array, :string}, null: false
      add :status, :string, null: false, default: "pending"
      add :interval, :integer, null: false
      add :expires_at, :utc_datetime, null: false
      add :last_polled_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:device_authorizations, [:device_code_hash])
    create unique_index(:device_authorizations, [:user_code_hash])
    create index(:device_authorizations, [:app_id])
    create index(:device_authorizations, [:user_id])
  end
end

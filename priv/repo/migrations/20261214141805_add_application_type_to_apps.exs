defmodule You.Repo.Migrations.AddApplicationTypeToApps do
  use Ecto.Migration

  # `web` for each existing app: it keeps its client secret and its exact
  # callback match. `native` is a public client (RFC 8252): no secret, PKCE,
  # and a loopback callback on any port. See `You.Admin.App`.
  def change do
    alter table(:apps) do
      add :application_type, :string, null: false, default: "web"
    end
  end
end

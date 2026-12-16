defmodule You.Repo.Migrations.AddAppIdToUsersTokens do
  @moduledoc """
  Names the app of a token by `app_id`, and not by the slug in `meta`.

  This is the expand step of expand and contract. The slug stays in `meta`,
  because the earlier version can run on this schema during a deploy or after a
  return to it, and it finds the app only there. A later release removes the
  slug from `meta`.

  `up` deletes a refresh token or a code whose slug names no app. A session
  stays, because its app is only a label.

  The foreign key is `:delete_all`, so an app delete never leaves a refresh
  token or a code with no app.
  """
  use Ecto.Migration

  # `json_valid` guards the rows with a `meta` that is not JSON.
  @slug "CASE WHEN json_valid(meta) THEN json_extract(meta, '$.app') END"

  def up do
    alter table(:users_tokens) do
      add :app_id, references(:apps, on_delete: :delete_all)
    end

    # The foreign key action of an app delete finds the tokens by the app.
    create index(:users_tokens, [:app_id])

    execute """
    UPDATE users_tokens SET app_id = (SELECT id FROM apps WHERE slug = #{@slug})
    WHERE #{@slug} IS NOT NULL
    """

    execute """
    DELETE FROM users_tokens
    WHERE context IN ('refresh', 'oauth_code') AND app_id IS NULL AND #{@slug} IS NOT NULL
    """
  end

  def down do
    drop index(:users_tokens, [:app_id])

    alter table(:users_tokens) do
      remove :app_id
    end
  end
end

defmodule You.Repo.Migrations.AddAppIdToUsersTokens do
  use Ecto.Migration

  # A token named its app by the slug, in `meta`. Now `app_id` names the app,
  # and `meta` does not.
  #
  # A refresh token or a code whose slug names no app goes away: with a null
  # `app_id` it would become a token with no app, which the in-process refresh
  # accepts. A session stays, because its app is only a label.
  #
  # `:delete_all` for the same reason: an app delete must never leave a token
  # with no app. `You.Admin.delete_app/1` takes the app off the sessions first.
  #
  # `json_valid` guards the rows with a `meta` that is not JSON.
  @slug "CASE WHEN json_valid(meta) THEN json_extract(meta, '$.app') END"

  def up do
    alter table(:users_tokens) do
      add :app_id, references(:apps, on_delete: :delete_all)
    end

    # The app delete, the slug change and the revoke find the tokens by the app.
    create index(:users_tokens, [:app_id])

    execute """
    UPDATE users_tokens SET app_id = (SELECT id FROM apps WHERE slug = #{@slug})
    WHERE #{@slug} IS NOT NULL
    """

    execute """
    DELETE FROM users_tokens
    WHERE context IN ('refresh', 'oauth_code') AND app_id IS NULL AND #{@slug} IS NOT NULL
    """

    execute """
    UPDATE users_tokens SET meta = NULLIF(json_remove(meta, '$.app'), '{}')
    WHERE #{@slug} IS NOT NULL
    """
  end

  def down do
    execute """
    UPDATE users_tokens
    SET meta = json_set(COALESCE(meta, '{}'), '$.app', (SELECT slug FROM apps WHERE id = app_id))
    WHERE app_id IS NOT NULL
    """

    drop index(:users_tokens, [:app_id])

    alter table(:users_tokens) do
      remove :app_id
    end
  end
end

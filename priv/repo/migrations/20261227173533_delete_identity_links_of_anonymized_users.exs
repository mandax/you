defmodule You.Repo.Migrations.DeleteIdentityLinksOfAnonymizedUsers do
  use Ecto.Migration

  # Anonymization deletes the identity provider links. This deletes the links of
  # the accounts that were anonymized earlier. The pattern is the form of
  # `You.Accounts.User.anonymized_email/0`.
  def up do
    execute """
    DELETE FROM federated_identities
    WHERE user_id IN (
      SELECT id FROM users
      WHERE email GLOB 'redacted-????????-????-????-????-????????????@anonymized.you'
    )
    """
  end

  # The links were personal data of erased accounts, so nothing brings them back.
  # The schema did not change.
  def down, do: :ok
end

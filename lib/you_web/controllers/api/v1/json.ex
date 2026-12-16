defmodule YouWeb.API.V1.JSON do
  @moduledoc """
  Shared serializers and error formatting for the management API.

  These are the only places where structs become wire format: hashes and
  secrets (`hashed_password`, `client_secret_hash`, tokens) never leave the
  app through this module.
  """

  alias You.Accounts.User
  alias You.Admin.App

  def user_json(%User{} = user) do
    %{
      id: user.id,
      email: user.email,
      is_admin: user.is_admin,
      confirmed: not is_nil(user.confirmed_at),
      inserted_at: user.inserted_at
    }
  end

  def app_json(%App{} = app) do
    %{
      id: app.id,
      slug: app.slug,
      name: app.name,
      callback_url: app.callback_url,
      launch_url: app.launch_url,
      first_party: app.first_party,
      application_type: app.application_type,
      # nil means "follow the instance setting"
      jwt_expiry_hours: app.jwt_expiry_hours,
      code_expiry_minutes: app.code_expiry_minutes,
      custom_claims: app.custom_claims || %{},
      inserted_at: app.inserted_at,
      updated_at: app.updated_at
    }
  end

  @doc """
  Formats changeset errors as `%{field => [message, ...]}`.
  """
  defdelegate changeset_errors(changeset), to: You.ChangesetErrors, as: :to_map
end

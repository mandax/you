defmodule You.Accounts.User do
  use Ecto.Schema
  import Ecto.Changeset

  schema "users" do
    field :email, :string
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :confirmed_at, :utc_datetime
    # Set by `You.Accounts.update_provisioned_user/2`. Not the same as an
    # account that never confirmed its email: that account can log in, this one
    # cannot.
    field :deactivated_at, :utc_datetime
    field :authenticated_at, :utc_datetime, virtual: true
    field :totp_secret, :string
    field :totp_enabled, :boolean, default: false
    field :email_2fa_enabled, :boolean, default: false
    field :is_admin, :boolean, default: false
    # An account created without credentials so an app can hold state before
    # signup. Cleared by `You.Accounts.upgrade_guest/2`. See `You.Guests`.
    field :is_guest, :boolean, default: false

    timestamps(type: :utc_datetime)
  end

  @doc """
  A user changeset for registering or changing the email.

  It requires the email to change otherwise an error is added.

  ## Options

    * `:validate_unique` - Set to false if you don't want to validate the
      uniqueness of the email, useful when displaying live validations.
      Defaults to `true`.
  """
  def email_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:email])
    |> validate_email(opts)
  end

  @doc """
  The format of an email that any input accepts: no `@`, `,`, `;` or
  whitespace outside the one `@`, and a domain with no empty label (no
  leading dot, trailing dot or two dots in a row).

  The mailer punycode-encodes the domain with `:idna`, which exits on an
  empty label, so an address that passes here must not have one.
  """
  def email_format, do: ~r/^[^@,;\s]+@[^@,;\s.]+(\.[^@,;\s.]+)*$/

  defp validate_email(changeset, opts) do
    changeset =
      changeset
      |> validate_required([:email])
      |> validate_format(:email, email_format(), message: "must have the @ sign and no spaces")
      |> validate_length(:email, max: 160)
      |> validate_change(:email, fn :email, email ->
        if anonymized_email?(email), do: [email: "is reserved"], else: []
      end)

    if Keyword.get(opts, :validate_unique, true) do
      changeset
      |> unsafe_validate_unique(:email, You.Repo)
      |> unique_constraint(:email)
      |> validate_email_changed()
    else
      changeset
    end
  end

  defp validate_email_changed(changeset) do
    if get_field(changeset, :email) && get_change(changeset, :email) == nil do
      add_error(changeset, :email, "did not change")
    else
      changeset
    end
  end

  @doc """
  A user changeset for changing the password.

  It is important to validate the length of the password, as long passwords may
  be very expensive to hash for certain algorithms.

  ## Options

    * `:hash_password` - Hashes the password so it can be stored securely
      in the database and ensures the password field is cleared to prevent
      leaks in the logs. If password hashing is not needed and clearing the
      password field is not desired (like when using this changeset for
      validations on a LiveView form), this option can be set to `false`.
      Defaults to `true`.
  """
  def password_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:password])
    |> validate_confirmation(:password, message: "does not match password")
    |> validate_password(opts)
  end

  defp validate_password(changeset, opts) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 12, max: 72)
    |> validate_not_pwned(opts)
    |> maybe_hash_password(opts)
  end

  # Rejects passwords found in known breaches (Have I Been Pwned). Only runs on
  # a real submit (`hash_password: true`), not on every LiveView keystroke,
  # and fails open if HIBP is unreachable.
  defp validate_not_pwned(changeset, opts) do
    check? = Keyword.get(opts, :hash_password, true) and pwned_check_enabled?()
    password = get_change(changeset, :password)

    if (check? and password) && changeset.valid? do
      case You.Accounts.PwnedPasswords.breach_count(password) do
        {:ok, count} when count > 0 ->
          add_error(
            changeset,
            :password,
            "has appeared in a known data breach. Please choose a different one"
          )

        _ ->
          changeset
      end
    else
      changeset
    end
  end

  defp pwned_check_enabled?, do: Application.get_env(:you, :check_pwned_passwords, true)

  defp maybe_hash_password(changeset, opts) do
    hash_password? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash_password? && password && changeset.valid? do
      changeset
      # If using Bcrypt, then further validate it is at most 72 bytes long
      |> validate_length(:password, max: 72, count: :bytes)
      # Hashing could be done with `Ecto.Changeset.prepare_changes/2`, but that
      # would keep the database transaction open longer and hurt performance.
      |> put_change(:hashed_password, Bcrypt.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  @anonymized_email ~r/\Aredacted-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}@anonymized\.you\z/

  @doc """
  A new email for an account that `You.Accounts.anonymize_user/1` erases. No
  person can choose an email of this form (`email_changeset/3`).
  """
  def anonymized_email, do: "redacted-#{Ecto.UUID.generate()}@anonymized.you"

  @doc """
  Whether `You.Accounts.anonymize_user/1` erased this account. The row stays,
  but nobody can use the account.
  """
  def anonymized?(%__MODULE__{email: email}), do: anonymized_email?(email)

  defp anonymized_email?(email), do: is_binary(email) and email =~ @anonymized_email

  @doc """
  Why this account can get no session and no token: `:user_anonymized`,
  `:user_deactivated`, or nil when it can.
  """
  def block_reason(%__MODULE__{} = user) do
    cond do
      anonymized?(user) -> :user_anonymized
      user.deactivated_at -> :user_deactivated
      true -> nil
    end
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def confirm_changeset(user) do
    now = DateTime.utc_now(:second)
    change(user, confirmed_at: now)
  end

  @doc """
  Verifies the password.

  If there is no user or the user doesn't have a password, we call
  `Bcrypt.no_user_verify/0` to avoid timing attacks.
  """
  def valid_password?(%You.Accounts.User{hashed_password: hashed_password}, password)
      when is_binary(hashed_password) and byte_size(password) > 0 do
    Bcrypt.verify_pass(password, hashed_password)
  end

  def valid_password?(_, _) do
    Bcrypt.no_user_verify()
    false
  end
end

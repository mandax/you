defmodule You.AccountsTest do
  use You.DataCase, async: false

  alias You.Accounts
  alias You.AccountsFixtures

  describe "users" do
    test "registers a user" do
      assert {:ok, user} = Accounts.register_user(%{email: "new@example.com"})
      assert user.email == "new@example.com"
      refute user.confirmed_at
    end

    # The mailer punycode-encodes the domain with :idna, which exits on an
    # empty label. An address that passes here must not crash the mailer.
    test "refuses an email whose domain has an empty label" do
      for email <- ["a@b..c", "a@.b", "a@b."] do
        assert {:error, changeset} = Accounts.register_user(%{email: email})
        assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
      end

      assert {:ok, _} = Accounts.register_user(%{email: "a@localhost"})
    end

    test "get_user_by_email_and_password" do
      user = AccountsFixtures.user_fixture() |> AccountsFixtures.set_password()

      assert Accounts.get_user_by_email_and_password(
               user.email,
               AccountsFixtures.valid_user_password()
             )

      refute Accounts.get_user_by_email_and_password(user.email, "wrong")
    end
  end

  describe "2FA" do
    test "generate_totp_setup returns secret and uri" do
      user = AccountsFixtures.user_fixture()
      assert {:ok, setup} = Accounts.generate_totp_setup(user)
      assert setup.secret
      assert setup.uri
      assert String.starts_with?(setup.uri, "otpauth://totp/")
    end

    test "enable_totp with valid code marks 2fa enabled" do
      user = AccountsFixtures.user_fixture()
      {:ok, setup} = Accounts.generate_totp_setup(user)
      valid_code = NimbleTOTP.verification_code(setup.secret)

      assert {:ok, result} = Accounts.enable_totp(setup.user, valid_code)
      assert result.totp_enabled
      assert result.recovery_codes
      assert length(result.recovery_codes) == 8
    end

    test "enable_totp with invalid code returns error" do
      user = AccountsFixtures.user_fixture()
      {:ok, _setup} = Accounts.generate_totp_setup(user)

      assert {:error, :invalid_code} = Accounts.enable_totp(user, "000000")
    end

    test "verify_totp with valid code returns true" do
      user = AccountsFixtures.user_fixture()
      {:ok, setup} = Accounts.generate_totp_setup(user)
      valid_code = NimbleTOTP.verification_code(setup.secret)
      {:ok, _} = Accounts.enable_totp(setup.user, valid_code)

      assert Accounts.verify_totp(setup.user, valid_code)
    end

    test "verify_totp with invalid code returns false" do
      user = AccountsFixtures.user_fixture()
      {:ok, setup} = Accounts.generate_totp_setup(user)
      valid_code = NimbleTOTP.verification_code(setup.secret)
      {:ok, _} = Accounts.enable_totp(setup.user, valid_code)

      refute Accounts.verify_totp(setup.user, "000000")
    end
  end

  describe "recovery codes" do
    setup do
      user = AccountsFixtures.user_fixture()
      {:ok, setup} = Accounts.generate_totp_setup(user)
      valid_code = NimbleTOTP.verification_code(setup.secret)
      {:ok, result} = Accounts.enable_totp(setup.user, valid_code)

      %{user: result.user, recovery_codes: result.recovery_codes}
    end

    test "a valid recovery code succeeds", %{user: user, recovery_codes: [code | _]} do
      assert {:ok, verified_user} = Accounts.verify_recovery_code(user, code)
      assert verified_user.id == user.id
    end

    test "the same recovery code cannot be used twice", %{
      user: user,
      recovery_codes: [code | _]
    } do
      assert {:ok, _} = Accounts.verify_recovery_code(user, code)
      assert {:error, :invalid_code} = Accounts.verify_recovery_code(user, code)
    end

    test "an invalid recovery code fails", %{user: user} do
      assert {:error, :invalid_code} = Accounts.verify_recovery_code(user, "not-a-real-code")
    end

    test "a used code does not block a different valid one", %{
      user: user,
      recovery_codes: [first, second | _]
    } do
      assert {:ok, _} = Accounts.verify_recovery_code(user, first)
      assert {:ok, _} = Accounts.verify_recovery_code(user, second)
    end

    test "count_unused_recovery_codes decrements as codes are used", %{
      user: user,
      recovery_codes: [code | _]
    } do
      assert Accounts.count_unused_recovery_codes(user) == 8
      {:ok, _} = Accounts.verify_recovery_code(user, code)
      assert Accounts.count_unused_recovery_codes(user) == 7
    end
  end

  describe "anonymize_user/1" do
    test "anonymizes personal data" do
      user = AccountsFixtures.user_fixture()
      {:ok, anonymized} = Accounts.anonymize_user(user)
      assert anonymized.email =~ "redacted-"
      assert String.ends_with?(anonymized.email, "@anonymized.you")
      assert anonymized.hashed_password == nil
      assert anonymized.totp_secret == nil
      refute anonymized.totp_enabled
      assert anonymized.confirmed_at == nil
    end

    test "deletes the passkeys, so that nobody logs in to the account" do
      user = AccountsFixtures.user_fixture()

      {:ok, passkey} =
        Accounts.register_passkey(user, %{credential_id: "id", public_key: %{1 => 2}})

      {:ok, _anonymized} = Accounts.anonymize_user(user)

      refute Accounts.get_passkey_by_credential_id(passkey.credential_id)
    end
  end

  describe "auth_code" do
    setup do
      {:ok, _app, _secret} =
        You.Admin.create_app(%{
          slug: "shop",
          name: "Shop",
          callback_url: "https://shop.example.com/cb"
        })

      :ok
    end

    test "generate_auth_code returns a code string" do
      user = AccountsFixtures.user_fixture()
      assert {:ok, code} = Accounts.generate_auth_code(user, nil, nil, "shop")
      assert is_binary(code)
      assert byte_size(code) > 0
    end

    test "consume_auth_code returns user and scopes for valid code" do
      user = AccountsFixtures.user_fixture()
      {:ok, code} = Accounts.generate_auth_code(user, nil, nil, "shop")

      assert {:ok, consumed, scopes, "shop"} =
               Accounts.consume_auth_code(code, nil, client_authenticated: true)

      assert consumed.id == user.id
      assert scopes == ["email"]
    end

    test "consume_auth_code returns error for invalid code" do
      assert {:error, :not_found} = Accounts.consume_auth_code("invalid-code")
    end

    test "consume_auth_code consumes the code so it cannot be reused" do
      user = AccountsFixtures.user_fixture()
      {:ok, code} = Accounts.generate_auth_code(user, nil, nil, "shop")
      {:ok, _, _, _} = Accounts.consume_auth_code(code, nil, client_authenticated: true)

      assert {:error, :not_found} =
               Accounts.consume_auth_code(code, nil, client_authenticated: true)
    end
  end
end

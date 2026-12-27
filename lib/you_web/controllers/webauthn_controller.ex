defmodule YouWeb.WebAuthnController do
  use YouWeb, :controller

  import YouWeb.AuthMethods, only: [enabled?: 2]
  import YouWeb.UserAuth, only: [require_sudo_mode: 2]

  require Logger

  alias You.Accounts
  alias You.Accounts.Passkey
  alias YouWeb.OAuthFlow
  alias YouWeb.SecondFactor

  @doc """
  Whether the signed-in user may add a passkey to their own account.

  Deliberately *not* `YouWeb.AuthMethods.enabled?/2`: that resolves the
  in-flight app's `enabled_methods`, which is right for a login endpoint
  (an app restricted to `["password"]` shouldn't offer passkey sign-in for
  *that app*) but wrong here — `/users/settings/passkeys` manages the
  account's own credentials, not a login for any particular app, so a
  password-only app merely being in session (a `callback_url` left over
  from how the user arrived) must not block enrollment. Only the instance
  switch and the host's RP ID qualification are account-level facts.
  """
  def registration_available?(conn),
    do: You.Settings.enabled?(:feature_passkeys) and You.WebAuthn.available_for_host?(conn.host)

  plug :require_sudo_mode,
       [return_to: "/users/settings/passkeys"]
       when action in [:index, :delete_passkey, :start_registration]

  plug :require_passkey_login when action in [:start_authentication, :finish_authentication]
  plug :require_passkey_registration when action in [:start_registration, :finish_registration]

  defp require_passkey_login(conn, _opts) do
    if enabled?(conn, "passkey"), do: conn, else: refuse_passkey(conn)
  end

  defp require_passkey_registration(conn, _opts) do
    if registration_available?(conn), do: conn, else: refuse_passkey(conn)
  end

  defp refuse_passkey(conn) do
    conn
    |> put_status(403)
    |> json(%{error: "Passkey authentication is not available for this application."})
    |> halt()
  end

  @doc """
  Returns PublicKeyCredentialCreationOptions for the registration ceremony.

  The session keeps the bytes of the challenge, so that
  `finish_registration/2` can verify the attestation response
  (`You.WebAuthn.new_challenge/1`). Gated by `require_passkey_registration/2`:
  a host that does not qualify for the configured RP ID cannot complete a
  ceremony (`Wax.register/3` would fail origin verification), so it must
  not be offered a challenge either — the settings page hides the control,
  but this is what actually stops it.

  ## The `user.id` handle

  WebAuthn's `user.id` is an opaque byte handle for the authenticator and
  platform to key on — it is never read back by this controller, a stored
  credential is looked up by `credential_id` alone. `users.id` is an
  integer primary key, not a binary; encoding it directly crashed
  `Base.url_encode64/2` on every real registration attempt (fixed here as
  part of #148, predating the RP ID work — it just had no test that
  reached this line until one did).

  `to_string(user.id)` is the fix, not a random handle: a random value
  would need a new column and a lookup on top of a field nothing consumes,
  buying nothing today. The trade-off it accepts is that the handle
  reveals `users.id`, a sequential row id, to the authenticator and
  platform — enumerable, so it leaks signup ordering to whatever has
  access to that layer. Accepted because that access already implies a
  compromised client or a curious platform vendor, neither of which needs
  the handle to learn ordering some other way; revisit if `user.id`
  itself ever stops being a bare sequential integer.

  ## The resident key

  The log in never names the credentials of an account
  (`start_authentication/2`), so the browser finds only a discoverable
  credential. Thus `residentKey` is `"required"`: a security key without space
  for one cannot register, because no log in could use it.
  `requireResidentKey` says the same to a browser that knows only WebAuthn
  Level 1.
  """
  def start_registration(conn, _params) do
    user = conn.assigns.current_scope.user
    existing_passkeys = Accounts.list_user_passkeys(user)

    challenge = You.WebAuthn.new_challenge(:registration)

    options = %{
      publicKey: %{
        rp: %{name: "You", id: challenge.rp_id},
        user: %{
          id: Base.url_encode64(to_string(user.id), padding: false),
          name: user.email,
          displayName: user.email
        },
        challenge: Base.url_encode64(challenge.bytes, padding: false),
        pubKeyCredParams: [
          %{type: "public-key", alg: -7},
          %{type: "public-key", alg: -257}
        ],
        timeout: :timer.seconds(challenge.timeout),
        attestation: "none",
        authenticatorSelection: %{
          residentKey: "required",
          requireResidentKey: true,
          userVerification: "preferred"
        },
        excludeCredentials:
          Enum.map(existing_passkeys, fn pk ->
            %{id: Base.url_encode64(pk.credential_id, padding: false), type: "public-key"}
          end)
      }
    }

    conn
    |> put_session(:webauthn_challenge, challenge.bytes)
    |> json(options)
  end

  @doc """
  Verifies the attestation response from the browser and stores the new credential.

  It does not ask for a recent log in. Only `start_registration/2` gives the
  challenge, and it does ask. If the log in became too old between the two, a
  refusal here would leave a passkey on the device that You does not know.
  """
  def finish_registration(conn, params) do
    user = conn.assigns.current_scope.user

    with {:ok, challenge} <- take_challenge(conn, :registration),
         {:ok, raw_id} <- decode_param(params["rawId"] || params["id"]),
         {:ok, att_obj} <- decode_response(params, "attestationObject"),
         {:ok, cdj} <- decode_response(params, "clientDataJSON"),
         :ok <- reject_duplicate(raw_id),
         {:ok, {auth_data, _attestation}} <-
           guard_wax(fn -> Wax.register(att_obj, cdj, challenge) end) do
      cose_key = auth_data.attested_credential_data.credential_public_key
      aaguid = auth_data.attested_credential_data.aaguid

      case Accounts.register_passkey(user, %{
             credential_id: raw_id,
             public_key: cose_key,
             sign_count: auth_data.sign_count || 0,
             aaguid: aaguid,
             label: params["label"]
           }) do
        {:ok, passkey} ->
          json(conn, %{success: true, id: passkey.id})

        {:error, changeset} ->
          conn
          |> put_status(422)
          |> json(%{error: "Failed to save credential", details: inspect(changeset.errors)})
      end
    else
      {:error, :no_challenge} ->
        no_challenge(conn)

      {:error, reason} ->
        conn
        |> put_status(400)
        |> json(%{error: "Registration failed", reason: inspect(reason)})
    end
  end

  @doc """
  Returns PublicKeyCredentialRequestOptions for the authentication ceremony.

  The answer is the same for each request. `allowCredentials` is always empty,
  so the browser offers each discoverable credential that it has for You. An
  `email` param has no effect.
  """
  def start_authentication(conn, _params) do
    challenge = You.WebAuthn.new_challenge(:authentication)

    options = %{
      publicKey: %{
        challenge: Base.url_encode64(challenge.bytes, padding: false),
        timeout: :timer.seconds(challenge.timeout),
        rpId: challenge.rp_id,
        allowCredentials: [],
        userVerification: "preferred"
      }
    }

    conn
    |> put_session(:webauthn_challenge, challenge.bytes)
    |> json(options)
  end

  @doc """
  Verifies the assertion response and logs the user in.

  Looks up the credential by ID, finds the owning user, verifies the
  signature via `Wax.authenticate/6`, and checks and stores the sign count.
  The log in then ends as each other log in does (`YouWeb.OAuthFlow.finish_login/3`).

  It makes no session in two cases: the account still has to meet its second
  factor (`complete_login/3` below), or the flow belongs to a native app that
  sent no PKCE challenge.

  The answer is JSON with the address of the next page, not a redirect: `fetch`
  follows a redirect itself, with its own `Accept` header, and the page never
  sees the address.
  """
  def finish_authentication(conn, params) do
    with {:ok, challenge} <- take_challenge(conn, :authentication),
         {:ok, raw_id} <- decode_param(params["rawId"] || params["id"]),
         {:ok, passkey} <- fetch_passkey(raw_id),
         {:ok, user} <- load_user(passkey) do
      verify_assertion(conn, params, challenge, passkey, user)
    else
      {:error, reason} -> refuse_login(conn, %{}, reason)
    end
  end

  defp verify_assertion(conn, params, challenge, passkey, user) do
    raw_id = passkey.credential_id
    who = %{user_id: user.id, email: user.email}

    with {:ok, cdj} <- decode_response(params, "clientDataJSON"),
         {:ok, auth_data_bin} <- decode_response(params, "authenticatorData"),
         {:ok, sig} <- decode_response(params, "signature"),
         cose_key = Passkey.decode_cose_key(passkey.public_key),
         {:ok, auth_data} <-
           guard_wax(fn ->
             Wax.authenticate(raw_id, auth_data_bin, sig, cdj, challenge, [{raw_id, cose_key}])
           end),
         :ok <- Accounts.update_passkey_sign_count(passkey, auth_data.sign_count),
         {:ok, user} <- Accounts.allow_log_in(user) do
      audit_login(conn, Map.put(who, :result, :success))
      complete_login(conn, user, auth_data)
    else
      {:error, reason} -> refuse_login(conn, who, reason)
    end
  end

  defp refuse_login(conn, who, reason) do
    audit_login(conn, Map.merge(who, %{result: :failure, reason: audit_reason(reason)}))
    login_error(conn, reason)
  end

  defp login_error(conn, :no_challenge), do: no_challenge(conn)

  defp login_error(conn, :user_deactivated) do
    conn |> put_status(401) |> json(%{error: "This account is deactivated."})
  end

  defp login_error(conn, reason) do
    conn
    |> put_status(401)
    |> json(%{error: "Authentication failed", reason: inspect(reason)})
  end

  # An error of Wax is an exception that can hold data of the ceremony, so the
  # event gets a fixed reason.
  defp audit_reason(reason) when is_atom(reason), do: reason
  defp audit_reason(_exception), do: :verification_failed

  defp audit_login(conn, metadata) do
    :telemetry.execute(
      [:you, :audit, :login, :attempt],
      %{},
      Map.merge(metadata, %{method: "passkey", request_host_claimed: conn.host})
    )
  end

  # A passkey stands alone only when the authenticator verified the user.
  # Without that, it proves possession only, and the account's second factor
  # applies.
  defp complete_login(conn, user, %{flag_user_verified: true}), do: finish_login(conn, user)

  defp complete_login(conn, user, _auth_data) do
    case SecondFactor.start_challenge(conn, user) do
      {:challenge, conn, path} -> json(conn, %{redirect: path})
      :none -> finish_login(conn, user)
    end
  end

  defp finish_login(conn, user) do
    {conn, destination} = OAuthFlow.finish_login(conn, user)
    json(conn, %{redirect: address(destination)})
  end

  # `redirect/2` refuses a path that starts with "//", because a browser reads
  # it as another host. JSON has no such check.
  defp address(to: path), do: "/" <> String.trim_leading(path, "/")
  defp address(external: url), do: url

  ## Passkey management (settings)

  @doc """
  Lists the user's registered passkeys.

  Viewing and removing an existing passkey is not host-restricted — a
  credential registered elsewhere is still this user's to manage. Adding a
  new one is: the template renders "Add passkey" only when both
  `passkeys_feature_enabled?` and `host_qualifies?` hold, so a host outside
  the configured RP ID's zone doesn't offer a control that
  `start_registration/2` would just 403 anyway. Passed separately, rather
  than the single `registration_available?/1` the plug uses, so the
  template can say *which* of the two is why — folding them into one
  boolean would leave the copy naming a cause that might not be the actual
  one.
  """
  def index(conn, _params) do
    user = conn.assigns.current_scope.user
    passkeys = Accounts.list_user_passkeys(user)

    render(conn, :index,
      passkeys: passkeys,
      passkeys_feature_enabled?: You.Settings.enabled?(:feature_passkeys),
      host_qualifies?: You.WebAuthn.available_for_host?(conn.host)
    )
  end

  @doc "Deletes a passkey, scoped to the owning user."
  def delete_passkey(conn, %{"id" => id}) do
    user = conn.assigns.current_scope.user

    case Accounts.delete_user_passkey(user, id) do
      {1, _} ->
        conn
        |> put_flash(:info, "Passkey removed.")
        |> redirect(to: ~p"/users/settings/passkeys")

      _ ->
        conn
        |> put_flash(:error, "Passkey not found.")
        |> redirect(to: ~p"/users/settings/passkeys")
    end
  end

  ## Helpers

  defp decode_param(nil), do: {:error, :missing}
  defp decode_param(""), do: {:error, :missing}

  defp decode_param(value) when is_binary(value) do
    case Base.url_decode64(value, padding: false) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, :invalid_base64}
    end
  end

  defp decode_param(_value), do: {:error, :malformed}

  defp decode_response(%{"response" => %{} = response}, key), do: decode_param(response[key])
  defp decode_response(_params, _key), do: {:error, :malformed}

  # Wax raises on some malformed input, for example client data without a type.
  # The log gets only the name of the exception: its text can quote the input.
  defp guard_wax(ceremony) do
    ceremony.()
  rescue
    error ->
      Logger.warning("Wax refused a ceremony with #{inspect(error.__struct__)}")
      {:error, :malformed}
  end

  defp take_challenge(conn, type),
    do: You.WebAuthn.take_challenge(type, get_session(conn, :webauthn_challenge))

  defp no_challenge(conn) do
    conn
    |> put_status(400)
    |> json(%{error: "This passkey request is no longer valid. Please start again."})
  end

  defp fetch_passkey(credential_id) do
    case Accounts.get_passkey_by_credential_id(credential_id) do
      nil -> {:error, :unknown_credential}
      passkey -> {:ok, passkey}
    end
  end

  defp reject_duplicate(credential_id) do
    case Accounts.get_passkey_by_credential_id(credential_id) do
      nil -> :ok
      _ -> {:error, :duplicate_credential}
    end
  end

  defp load_user(%Passkey{user_id: user_id}) do
    case You.Repo.get(Accounts.User, user_id) do
      nil ->
        {:error, :user_not_found}

      user ->
        if Accounts.User.anonymized?(user), do: {:error, :user_anonymized}, else: {:ok, user}
    end
  end
end

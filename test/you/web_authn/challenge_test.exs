defmodule You.WebAuthn.ChallengeTest do
  use You.DataCase, async: false

  alias You.WebAuthn
  alias You.WebAuthn.Challenge

  # Without its own origin check, Wax refuses each subdomain of the RP ID.
  test "a taken challenge is the challenge that You made, with the origin check of You" do
    for type <- [:registration, :authentication] do
      made = WebAuthn.new_challenge(type)
      assert made.origin_verify_fun == {WebAuthn, :origin_matches?, []}

      assert {:ok, taken} = WebAuthn.take_challenge(type, made.bytes)
      assert %{taken | issued_at: made.issued_at} == made
    end
  end

  test "a challenge is valid one time" do
    %{bytes: bytes} = WebAuthn.new_challenge(:authentication)
    assert {:ok, _challenge} = WebAuthn.take_challenge(:authentication, bytes)
    assert {:error, :no_challenge} = WebAuthn.take_challenge(:authentication, bytes)
  end

  test "a challenge is valid only for its type" do
    %{bytes: bytes} = WebAuthn.new_challenge(:registration)
    assert {:error, :no_challenge} = WebAuthn.take_challenge(:authentication, bytes)
    assert {:ok, _challenge} = WebAuthn.take_challenge(:registration, bytes)
  end

  test "a challenge expires, and the cleanup deletes only the expired ones" do
    old = WebAuthn.new_challenge(:authentication)
    Repo.update_all(Challenge, set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -121)])
    new = WebAuthn.new_challenge(:authentication)

    assert {:error, :no_challenge} = WebAuthn.take_challenge(:authentication, old.bytes)

    WebAuthn.cleanup_expired_challenges()
    assert [%{bytes: bytes}] = Repo.all(Challenge)
    assert bytes == new.bytes
  end

  # A session from before this table holds the full `Wax.Challenge`.
  test "a session value that is not the bytes of a challenge is refused" do
    challenge = Wax.new_authentication_challenge([])

    for value <- [nil, challenge] do
      assert {:error, :no_challenge} = WebAuthn.take_challenge(:authentication, value)
    end
  end
end

defmodule You.DeviceAuthorizationsTest do
  use You.DataCase, async: true

  import Ecto.Query

  alias You.AccountsFixtures
  alias You.Admin
  alias You.DeviceAuthorizations
  alias You.DeviceAuthorizations.DeviceAuthorization
  alias You.Repo

  setup do
    {:ok, app, nil} =
      Admin.create_app(%{
        slug: "example-cli",
        name: "Example CLI",
        callback_url: "http://127.0.0.1/oauth/callback",
        application_type: "native"
      })

    %{app: app, user: AccountsFixtures.user_fixture()}
  end

  defp started(scope \\ "email roles") do
    {:ok, started} = DeviceAuthorizations.start("example-cli", scope)
    {:ok, request} = DeviceAuthorizations.fetch_pending(started.user_code)
    {started, request}
  end

  defp age_last_poll(seconds) do
    at = DateTime.add(DateTime.utc_now(), -seconds, :second) |> DateTime.truncate(:second)
    Repo.update_all(DeviceAuthorization, set: [last_polled_at: at])
  end

  describe "start/2" do
    test "returns the codes and stores only their hashes" do
      assert {:ok, %{device_code: device_code, user_code: user_code} = started} =
               DeviceAuthorizations.start("example-cli", nil)

      assert user_code =~ ~r/\A[BCDFGHJKLMNPQRSTVWXZ]{4}-[BCDFGHJKLMNPQRSTVWXZ]{4}\z/
      assert started.interval == DeviceAuthorizations.interval()

      [row] = Repo.all(DeviceAuthorization)
      assert row.scopes == ["email"]
      assert row.device_code_hash == :crypto.hash(:sha256, device_code)
    end

    test "takes a new user code when the first one is in use" do
      codes = fn list ->
        agent = start_supervised!({Agent, fn -> list end}, id: make_ref())
        fn -> Agent.get_and_update(agent, fn [code | rest] -> {code, rest} end) end
      end

      {:ok, _} = DeviceAuthorizations.start("example-cli", nil, user_code: codes.(["BCDFGHJK"]))

      assert {:ok, %{user_code: "CDFG-HJKL"}} =
               DeviceAuthorizations.start("example-cli", nil,
                 user_code: codes.(["BCDFGHJK", "CDFGHJKL"])
               )

      assert DeviceAuthorizations.start("example-cli", nil, user_code: fn -> "BCDFGHJK" end) ==
               {:error, :user_code_unavailable}
    end

    test "retries only on a used device code or user code" do
      {:ok, _} = DeviceAuthorizations.start("example-cli", nil, user_code: fn -> "BCDFGHJK" end)
      [row] = Repo.all(DeviceAuthorization)

      attrs = %{
        device_code_hash: :crypto.hash(:sha256, "another device code"),
        user_code_hash: row.user_code_hash,
        app_id: row.app_id,
        scopes: ["email"],
        interval: 10,
        expires_at: row.expires_at
      }

      {:error, used} = attrs |> DeviceAuthorization.create_changeset() |> Repo.insert()
      assert DeviceAuthorizations.code_in_use?(used)

      not_valid = attrs |> Map.delete(:scopes) |> DeviceAuthorization.create_changeset()
      refute DeviceAuthorizations.code_in_use?(not_valid)
    end

    test "refuses a web app and an unknown client" do
      {:ok, _app, _secret} =
        Admin.create_app(%{slug: "web", name: "Web", callback_url: "https://example.com/cb"})

      assert DeviceAuthorizations.start("web", nil) == {:error, :unauthorized_client}
      assert DeviceAuthorizations.start("nope", nil) == {:error, :invalid_client}
    end
  end

  test "fetch_pending/1 ignores case, spaces and hyphens" do
    {started, request} = started()
    typed = started.user_code |> String.downcase() |> String.replace("-", " ")

    assert {:ok, %{id: id}} = DeviceAuthorizations.fetch_pending(typed)
    assert id == request.id
    assert DeviceAuthorizations.fetch_pending("BCDF-GHJK") == {:error, :not_found}
  end

  describe "poll/2" do
    test "is pending, then slow_down when too fast, then pending again" do
      {started, _request} = started()

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :authorization_pending}

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :slow_down}

      assert Repo.one!(DeviceAuthorization).interval == DeviceAuthorizations.interval() + 5

      age_last_poll(60)

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :authorization_pending}
    end

    test "a poll one second early because of jitter is not too fast" do
      {started, _request} = started()

      {:error, :authorization_pending} =
        DeviceAuthorizations.poll(started.device_code, "example-cli")

      age_last_poll(DeviceAuthorizations.interval() - 1)

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :authorization_pending}
    end

    test "gives the tokens one time after approval", %{user: user} do
      {started, request} = started()
      assert {:ok, _} = DeviceAuthorizations.approve(request, user)

      assert {:ok, %{id: user_id}, ["email", "roles"], "example-cli"} =
               DeviceAuthorizations.poll(started.device_code, "example-cli")

      assert user_id == user.id

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :invalid_grant}
    end

    test "approval records the consent of the user", %{user: user, app: app} do
      {_started, request} = started()
      {:ok, _} = DeviceAuthorizations.approve(request, user)

      assert You.Accounts.check_consent(user, app)
    end

    test "reports access_denied after a denial" do
      {started, request} = started()
      assert {:ok, _} = DeviceAuthorizations.deny(request)

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :access_denied}
    end

    test "a decision is one-shot", %{user: user} do
      {_started, request} = started()
      assert {:ok, _} = DeviceAuthorizations.deny(request)
      assert DeviceAuthorizations.approve(request, user) == {:error, :not_found}
    end

    test "reports expired_token after the expiry", %{user: user} do
      {started, request} = started()
      {:ok, _} = DeviceAuthorizations.approve(request, user)
      past = DateTime.add(DateTime.utc_now(), -1, :second) |> DateTime.truncate(:second)
      Repo.update_all(DeviceAuthorization, set: [expires_at: past])

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :expired_token}
    end

    test "refuses the device code of another client" do
      {started, _request} = started()

      assert DeviceAuthorizations.poll(started.device_code, "other-cli") ==
               {:error, :invalid_grant}
    end
  end

  describe "an app that is no longer native" do
    setup %{app: app} do
      {started, request} = started()

      web = fn ->
        Repo.update_all(where(Admin.App, id: ^app.id), set: [application_type: :web])
      end

      %{started: started, request: request, web: web}
    end

    test "has no pending request", %{started: started, web: web} do
      web.()
      assert DeviceAuthorizations.fetch_pending(started.user_code) == {:error, :not_found}
    end

    test "cannot get an approval", %{request: request, user: user, web: web} do
      web.()
      assert DeviceAuthorizations.approve(request, user) == {:error, :not_found}
    end

    test "gets no tokens", %{started: started, request: request, user: user, web: web} do
      {:ok, _} = DeviceAuthorizations.approve(request, user)
      web.()

      assert DeviceAuthorizations.poll(started.device_code, "example-cli") ==
               {:error, :unauthorized_client}
    end
  end

  test "cleanup_expired/0 keeps a request for one hour after its expiry" do
    {late, _request} = started()
    started()

    expire = fn id, seconds_ago ->
      at = DateTime.add(DateTime.utc_now(), -seconds_ago, :second) |> DateTime.truncate(:second)
      Repo.update_all(from(r in DeviceAuthorization, where: r.id == ^id), set: [expires_at: at])
    end

    [first, second] = Repo.all(from r in DeviceAuthorization, order_by: r.id, select: r.id)
    expire.(first, 60)
    expire.(second, 3_601)

    assert {1, _} = DeviceAuthorizations.cleanup_expired()

    assert DeviceAuthorizations.poll(late.device_code, "example-cli") ==
             {:error, :expired_token}
  end
end

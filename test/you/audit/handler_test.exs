defmodule You.Audit.HandlerTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias You.Audit.Handler

  setup do
    tmp_dir = Path.join(System.tmp_dir!(), "you_audit_test_#{System.unique_integer()}")
    File.mkdir_p!(tmp_dir)
    {:ok, handler} = Handler.start_link(log_dir: tmp_dir)
    %{tmp_dir: tmp_dir, handler: handler}
  end

  test "writes a JSONL line for a login attempt event", %{tmp_dir: tmp_dir} do
    :telemetry.execute(
      [:you, :audit, :login, :attempt],
      %{},
      %{user_id: 1, email: "test@example.com", result: :success}
    )

    :timer.sleep(50)
    # The handler attaches to :telemetry globally, so concurrent tests may also
    # emit login:attempt events into this file — assert on our specific event
    # (user_id: 1) rather than the exact line count.
    events =
      Path.join(tmp_dir, "login.jsonl")
      |> File.read!()
      |> String.trim()
      |> String.split("\n")
      |> Enum.map(&Jason.decode!/1)

    event = Enum.find(events, &(&1["user_id"] == 1))
    assert event
    assert event["result"] == "success"
    assert event["event"] == "login:attempt"
  end

  test "persists user lifecycle events the streamer also listens for", %{tmp_dir: tmp_dir} do
    user_id = System.unique_integer([:positive])

    :telemetry.execute([:you, :audit, :user, :registered], %{}, %{user_id: user_id})

    :timer.sleep(50)

    events =
      Path.join(tmp_dir, "user.jsonl")
      |> File.read!()
      |> String.trim()
      |> String.split("\n")
      |> Enum.map(&Jason.decode!/1)

    event = Enum.find(events, &(&1["user_id"] == user_id))
    assert event
    assert event["event"] == "user.registered"
  end

  test "persists an invitation to the admin log, where the role grant is", %{tmp_dir: tmp_dir} do
    target = "invitee-#{System.unique_integer([:positive])}@example.com"

    :telemetry.execute([:you, :audit, :admin, :action], %{}, %{
      action: "invite_user",
      target: target,
      app_slug: "billing",
      role: "admin"
    })

    :timer.sleep(50)

    events =
      Path.join(tmp_dir, "admin.jsonl")
      |> File.read!()
      |> String.trim()
      |> String.split("\n")
      |> Enum.map(&Jason.decode!/1)

    event = Enum.find(events, &(&1["target"] == target))
    assert event
    assert event["action"] == "invite_user"
    assert event["role"] == "admin"
  end

  test "writes every event the webhook surface advertises", %{tmp_dir: tmp_dir} do
    for event_name <- You.Webhooks.telemetry_events() do
      :telemetry.execute(event_name, %{}, %{probe: You.Webhooks.event_type(event_name)})
    end

    :timer.sleep(50)

    written =
      tmp_dir
      |> File.ls!()
      |> Enum.flat_map(fn file ->
        tmp_dir |> Path.join(file) |> File.read!() |> String.split("\n", trim: true)
      end)
      |> Enum.map(&Jason.decode!/1)
      |> Enum.map(& &1["probe"])
      |> MapSet.new()

    for event_name <- You.Webhooks.telemetry_events() do
      assert You.Webhooks.event_type(event_name) in written
    end
  end

  test "keeps the audit on when one write fails", %{tmp_dir: tmp_dir} do
    login = Path.join(tmp_dir, "login.jsonl")
    File.rm!(login)
    File.mkdir!(login)
    email = "lost@example.com"

    log =
      capture_log(fn ->
        :telemetry.execute([:you, :audit, :login, :attempt], %{}, %{email: email})
        # Not through telemetry: You.Audit.Streamer keeps each event, and
        # GET /api/v1/audit cannot encode this one in a later test.
        Handler.handle_event([:you, :audit, :login, :attempt], %{}, %{email: {email}}, nil)
      end)

    assert log =~ "lost login:attempt"
    assert log =~ login
    refute log =~ email

    :telemetry.execute([:you, :audit, :user, :registered], %{}, %{user_id: "after"})
    assert File.read!(Path.join(tmp_dir, "user.jsonl")) =~ ~s("user_id":"after")
  end

  describe "a folder that refuses a write" do
    setup %{tmp_dir: tmp_dir, handler: handler} do
      GenServer.stop(handler)
      :telemetry.detach("you-audit-handler")
      refused = Path.join(tmp_dir, "refused")
      File.mkdir_p!(Path.join(refused, "login.jsonl"))
      %{refused: refused, fallback: Path.join(tmp_dir, "fallback")}
    end

    test "sends the events to the fallback folder, with an error in the log", %{
      refused: refused,
      fallback: fallback
    } do
      log =
        capture_log(fn ->
          start_supervised!({Handler, log_dir: refused, fallback_log_dir: fallback})
        end)

      assert log =~ "could not write #{refused}/login.jsonl"
      assert log =~ fallback

      :telemetry.execute([:you, :audit, :user, :registered], %{}, %{user_id: "fallback"})
      assert File.read!(Path.join(fallback, "user.jsonl")) =~ ~s("user_id":"fallback")
    end

    test "stops the boot when there is no fallback", %{refused: refused} do
      assert {:error, {{%RuntimeError{message: message}, _}, _}} =
               start_supervised({Handler, log_dir: refused})

      assert message =~ "could not write #{refused}/login.jsonl"
    end
  end
end

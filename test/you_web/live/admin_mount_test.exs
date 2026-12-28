defmodule YouWeb.AdminMountTest do
  @moduledoc """
  Each mount of a console page checks the session, the user and the role.
  """
  use YouWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import You.AccountsFixtures

  alias You.{Accounts, Admin}

  setup %{conn: conn} do
    You.Settings.set(:onboarding_completed, true)
    {:ok, admin} = user_fixture() |> Admin.promote_admin()

    {:ok, app, _secret} =
      Admin.create_app(%{slug: "a", name: "A", callback_url: "https://a.example.com/cb"})

    conn = log_in_user(conn, admin)
    paths = [~p"/console", ~p"/console/apps/new", ~p"/console/apps/#{app.slug}"]
    %{admin: admin, pages: Enum.map(paths, &get(conn, &1))}
  end

  test "an admin connects, and connects again", %{pages: pages} do
    for page <- pages do
      assert {:ok, _view, _html} = live(page)
      assert {:ok, _view, _html} = live(page)
    end
  end

  test "a session with no token goes to the log in page", %{pages: pages, admin: admin} do
    Accounts.delete_all_user_tokens(admin)
    assert_log_in(pages)
  end

  test "an anonymized user goes to the log in page", %{pages: pages, admin: admin} do
    {:ok, _user} = Accounts.anonymize_user(admin)
    assert_log_in(pages)
  end

  # The client loads the page again at this answer, and `require_admin/2` gives
  # the 404 page.
  @tag :capture_log
  test "a user who is not an admin gets a 404", %{pages: pages, admin: admin} do
    {:ok, _user} = Admin.demote_admin(admin)

    for page <- pages do
      assert {%{reason: "reload", status: 404}, _call} = catch_exit(live(page))
      assert page |> recycle() |> get(page.request_path) |> html_response(404)
    end
  end

  defp assert_log_in(pages) do
    for page <- pages do
      assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(page)
    end
  end
end

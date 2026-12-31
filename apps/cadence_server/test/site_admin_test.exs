defmodule Cadence.Server.SiteAdminTest do
  use ExUnit.Case, async: false

  alias Cadence.Server.Accounts
  alias Cadence.Server.Accounts.LocalAuth
  alias Cadence.Server.Authorization

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Cadence.Server.Repo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  @password "correct horse battery staple"

  test "the first local account is site admin and later accounts are not" do
    {:ok, first} =
      LocalAuth.create_user(%{
        email: "first-admin@example.com",
        name: "First",
        password: @password
      })

    assert first.site_admin == true
    assert Authorization.site_admin?(first)
    assert Accounts.site_admin_user?(first.id)

    {:ok, second} =
      LocalAuth.create_user(%{
        email: "second@example.com",
        name: "Second",
        password: @password
      })

    assert second.site_admin == false
    refute Authorization.site_admin?(second)
    refute Accounts.site_admin_user?(second.id)
    refute Accounts.site_admin_user?("not-a-uuid")
    refute Accounts.site_admin_user?(nil)
  end

  test "explicit site_admin and set_site_admin update the fresh DB check" do
    {:ok, admin} =
      LocalAuth.create_user(%{
        email: "explicit-admin@example.com",
        password: @password,
        site_admin: true
      })

    assert admin.site_admin == true

    {:ok, demoted} = Accounts.set_site_admin(admin, false)
    refute demoted.site_admin
    refute Accounts.site_admin_user?(admin.id)

    {:ok, promoted} = Accounts.set_site_admin(demoted, true)
    assert promoted.site_admin
    assert Accounts.site_admin_user?(admin.id)
  end
end

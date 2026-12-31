defmodule Cadence.ServerWeb.PortfolioStudioLiveTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cadence.Server.{Accounts, PortfolioSettings, Repo}
  alias Cadence.Server.Accounts.LocalAuth
  alias Cadence.Server.PortfolioSetting
  alias Cadence.ServerWeb.PasskeyTestHelpers, as: H

  @password "correct horse battery staple"

  setup do
    suffix = System.unique_integer([:positive])

    {:ok, admin} =
      LocalAuth.create_user(%{
        email: "studio-admin-#{suffix}@example.com",
        name: "Studio Admin",
        password: @password
      })

    admin =
      if admin.site_admin do
        admin
      else
        {:ok, promoted} = Accounts.set_site_admin(admin, true)
        promoted
      end

    {:ok, non_admin} =
      LocalAuth.create_user(%{
        email: "studio-user-#{suffix}@example.com",
        name: "Studio User",
        password: @password,
        site_admin: false
      })

    project(admin.id, %{name: "Studio Project", slug: "studio-project"})

    {:ok, admin: admin, non_admin: non_admin}
  end

  test "requires sign-in", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(conn, "/account/portfolio")
  end

  test "non-admin accounts are redirected to /account and never see the Studio", %{
    conn: conn,
    non_admin: non_admin
  } do
    conn = H.signed_conn(conn, non_admin)

    assert {:error, {:redirect, %{to: "/account"}}} = live(conn, "/account/portfolio")

    account_html = conn |> get("/account") |> html_response(200)
    refute account_html =~ ~s(href="/account/portfolio")
  end

  test "a site admin sees the Studio form, live preview, palette picker, and block controls", %{
    conn: conn,
    admin: admin
  } do
    {:ok, _view, html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")

    assert html =~ "Portfolio Studio"
    assert html =~ ~s(id="portfolio-studio-form")
    assert html =~ ~s(phx-hook="PortfolioStudioBlocks")
    assert html =~ ~s(data-studio-preview)
    assert html =~ "Studio Project"
    assert html =~ ~s(name="settings[site_title]")
    assert html =~ ~s(name="settings[banner_title]")
    assert html =~ ~s(name="settings[banner_subtitle]")
    assert html =~ ~s(value="cobalt")
    assert html =~ ~s(value="evergreen")
    assert html =~ ~s(value="terracotta")
    assert html =~ ~s(value="plum")
    assert html =~ ~s(value="custom")
    assert html =~ ~s(type="color")
    assert html =~ ~s(data-rgb-channel="r")
    assert html =~ ~s(data-rgb-channel="g")
    assert html =~ ~s(data-rgb-channel="b")
    assert html =~ "Save changes"
    assert html =~ "Reset to defaults"
    assert length(Regex.scan(~r/Save changes/, html)) >= 2

    {first_save, _} = :binary.match(html, "Save changes")
    {first_field, _} = :binary.match(html, ~s(id="settings-site-title"))
    {last_field, _} = :binary.match(html, ~s(id="studio-block-layout"))
    {last_save, _} = html |> :binary.matches("Save changes") |> List.last()
    assert first_save < first_field
    assert last_save > last_field
    assert html =~ ~s(phx-click="link_row")
    assert html =~ "Link with row above"

    assert html =~ ~s(href="/account/portfolio")
    assert html =~ "Portfolio Studio"
    refute html =~ ~r/<script(?![^>]*\bsrc=)[^>]*>/
  end

  test "live preview updates branding and palette without saving, and validation rejects bad colors",
       %{conn: conn, admin: admin} do
    {:ok, view, _html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")

    html =
      render_change(view, "settings_changed", %{
        "settings" => %{
          "site_title" => "Ada Lovelace",
          "banner_title" => "Selected Work",
          "banner_subtitle" => "A small portfolio.",
          "palette" => "custom",
          "custom_accent" => "#336699"
        }
      })

    assert html =~ "Ada Lovelace"
    assert html =~ "Selected Work"
    assert html =~ "A small portfolio."
    assert html =~ ~s(data-studio-preview)
    assert html =~ "[data-studio-preview]"
    assert html =~ "--color-primary:#336699"
    assert html =~ "#336699"
    assert PortfolioSettings.current().site_title == "Cadence"
    assert Repo.aggregate(PortfolioSetting, :count) == 0

    invalid =
      render_change(view, "settings_changed", %{
        "settings" => %{
          "site_title" => "Ada Lovelace",
          "banner_title" => "Selected Work",
          "banner_subtitle" => "A small portfolio.",
          "palette" => "custom",
          "custom_accent" => "not-a-color"
        }
      })

    assert invalid =~ "Enter a valid #RRGGBB color."
    refute invalid =~ "--color-primary:not-a-color"
  end

  test "save persists settings and reset restores defaults", %{conn: conn, admin: admin} do
    {:ok, view, _html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")

    html =
      render_submit(view, "save", %{
        "settings" => %{
          "site_title" => "Ada Lovelace",
          "banner_title" => "Selected Work",
          "banner_subtitle" => "A small portfolio.",
          "palette" => "plum",
          "custom_accent" => "#336699",
          "layout" => "ignored"
        }
      })

    assert html =~ "Portfolio settings saved."
    saved = PortfolioSettings.current()
    assert saved.site_title == "Ada Lovelace"
    assert saved.banner_title == "Selected Work"
    assert saved.palette == "plum"
    assert PortfolioSettings.current().layout == [["spotlight"], ["projects"]]

    reset_html = render_click(view, "reset")
    assert reset_html =~ "Portfolio settings reset to defaults."
    assert PortfolioSettings.current() == PortfolioSettings.defaults()
  end

  test "invalid save shows errors and changes nothing", %{conn: conn, admin: admin} do
    {:ok, view, _html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")

    html =
      render_submit(view, "save", %{
        "settings" => %{
          "site_title" => String.duplicate("x", 81),
          "banner_title" => "Projects",
          "banner_subtitle" =>
            "Browse project histories, recent session webs, and read-only snapshots.",
          "palette" => "custom",
          "custom_accent" => "nope"
        }
      })

    assert html =~ "Check the highlighted fields."
    assert html =~ "Use at most 80 characters."
    assert html =~ "Enter a valid #RRGGBB color."
    assert PortfolioSettings.current() == PortfolioSettings.defaults()
  end

  test "blocks can be linked, reordered, unlinked, and saved into the public layout", %{
    conn: conn,
    admin: admin
  } do
    {:ok, view, _html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")

    linked = render_click(view, "link_row", %{"index" => "1"})
    assert linked =~ "Row 1 · 2 linked blocks"
    assert linked =~ ~s(phx-click="unlink_block")
    assert PortfolioSettings.current().layout == [["spotlight"], ["projects"]]

    reordered =
      render_click(view, "reorder_blocks", %{
        "rows" => [["spotlight", "projects"]]
      })

    assert reordered =~ ~s(data-studio-block="spotlight")
    assert reordered =~ ~s(data-studio-block="projects")

    render_submit(view, "save", %{
      "settings" => %{
        "site_title" => "Cadence",
        "banner_title" => "Projects",
        "banner_subtitle" =>
          "Browse project histories, recent session webs, and read-only snapshots.",
        "palette" => "cobalt",
        "custom_accent" => "#225693"
      }
    })

    assert PortfolioSettings.current().layout == [["spotlight", "projects"]]

    public_html = build_conn() |> get("/") |> html_response(200)
    assert public_html =~ ~s(data-block-count="2")
    assert public_html =~ ~s(data-portfolio-block="spotlight")
    assert public_html =~ ~s(data-portfolio-block="projects")

    # Unlink puts the block back in its own row and move_block reorders rows.
    unlinked = render_click(view, "unlink_block", %{"id" => "projects"})
    assert unlinked =~ "Row 2 · 1 block"

    render_click(view, "move_block", %{"id" => "projects", "direction" => "up"})

    render_submit(view, "save", %{
      "settings" => %{
        "site_title" => "Cadence",
        "banner_title" => "Projects",
        "banner_subtitle" =>
          "Browse project histories, recent session webs, and read-only snapshots.",
        "palette" => "cobalt",
        "custom_accent" => "#225693"
      }
    })

    assert PortfolioSettings.current().layout == [["projects"], ["spotlight"]]
  end

  test "every Studio event re-checks site-admin access and fails closed after demotion", %{
    conn: conn,
    admin: admin
  } do
    events = [
      {"settings_changed", %{"settings" => %{"site_title" => "Intruder"}}},
      {"save", %{"settings" => %{"site_title" => "Intruder"}}},
      {"reset", %{}},
      {"reorder_blocks", %{"rows" => [["projects", "spotlight"]]}},
      {"move_block", %{"id" => "projects", "direction" => "up"}},
      {"link_row", %{"index" => "1"}},
      {"unlink_block", %{"id" => "projects"}}
    ]

    {:ok, saved} = PortfolioSettings.save(%{"site_title" => "Saved title"})

    for {event, payload} <- events do
      {:ok, promoted} = Accounts.set_site_admin(admin, true)
      {:ok, view, _html} = conn |> H.signed_conn(promoted) |> live("/account/portfolio")

      {:ok, _demoted} = Accounts.set_site_admin(promoted, false)

      case event do
        "settings_changed" -> render_change(view, event, payload)
        "save" -> render_submit(view, event, payload)
        _ -> render_click(view, event, payload)
      end

      assert_redirect(view, "/account")
      assert PortfolioSettings.current() == saved
    end
  end

  test "the Studio page stays CSP-safe and token pages remain script-free", %{
    conn: conn,
    admin: admin
  } do
    conn = H.signed_conn(conn, admin)
    studio = get(conn, "/account/portfolio")
    assert html_response(studio, 200) =~ "Portfolio Studio"

    token = get(conn, "/auth/tokens/new")
    token_html = html_response(token, 200)
    refute token_html =~ "<script"
    refute token_html =~ "data-theme-option"
  end

  defp project(owner_id, attrs) do
    defaults = %{
      name: "Project",
      slug: "project-#{System.unique_integer([:positive])}",
      owner_id: owner_id
    }

    %Cadence.Shared.Project{}
    |> Cadence.Shared.Project.changeset(Map.merge(defaults, attrs))
    |> Repo.insert!()
  end
end

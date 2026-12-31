defmodule Cadence.ServerWeb.PortfolioStudioLiveTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Cadence.Server.{Accounts, PortfolioSettings, ProfilePhotos, Repo}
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

    assert html =~ "Profile picture"
    assert html =~ ~s(action="/account/profile/photo")
    assert html =~ ~s(action="/account/profile/photo/crop")
    assert html =~ "data-photo-crop-dialog"
    assert html =~ ~s(value="/account/portfolio")
    assert html =~ "Dashboard Config"
    assert html =~ "Add Portrait card"
    assert html =~ "Add Compact row"
    assert html =~ "Add Text only"
    assert html =~ "Add Stat cards"
    assert html =~ "Add Timeline list"
    assert html =~ "Add Bordered card"
    assert html =~ "studio-variant-popover"

    for preview <-
          ~w(bio-portrait bio-compact bio-text stats-cards stats-inline activity-list activity-cards note-card note-plain) do
      assert html =~ ~s(data-mini-preview="#{preview}")
    end

    assert html =~ ~s(data-studio-row-drop="top")
    refute html =~ ~s(phx-click="link_row")
    refute html =~ ~s(phx-click="unlink_block")
    refute html =~ ~s(phx-click="move_block")
    refute html =~ "studio-drag-handle"
    refute html =~ "Link with row above"
    refute html =~ "↑ Up"
    refute html =~ "↓ Down"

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

  test "blocks can be reordered and linked via drag rows, validated, and saved", %{
    conn: conn,
    admin: admin
  } do
    {:ok, view, _html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")

    linked =
      render_click(view, "reorder_blocks", %{
        "rows" => [["spotlight", "projects"]]
      })

    assert linked =~ "Row 1 · 2 linked blocks"
    assert linked =~ ~s(data-block-count="2")
    assert PortfolioSettings.current().layout == [["spotlight"], ["projects"]]

    invalid = render_click(view, "reorder_blocks", %{"rows" => [["bogus"]]})
    assert invalid =~ "Unknown dashboard block."

    save_defaults(view)
    assert PortfolioSettings.current().layout == [["spotlight", "projects"]]

    public_html = build_conn() |> get("/") |> html_response(200)
    assert public_html =~ ~s(data-block-count="2")
    assert public_html =~ ~s(data-portfolio-block="spotlight")
    assert public_html =~ ~s(data-portfolio-block="projects")

    unlinked =
      render_click(view, "reorder_blocks", %{
        "rows" => [["projects"], ["spotlight"]]
      })

    assert unlinked =~ "Row 1 · 1 block"
    assert unlinked =~ "Row 2 · 1 block"

    save_defaults(view)
    assert PortfolioSettings.current().layout == [["projects"], ["spotlight"]]
  end

  test "the block library adds, configures, previews, saves, and removes Bio and other blocks",
       %{conn: conn, admin: admin} do
    {:ok, view, _html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")

    added = render_click(view, "add_block", %{"type" => "bio", "variant" => "portrait"})
    assert added =~ "Added Bio block"
    [_, bio_id] = Regex.run(~r/data-studio-block="(bio-[a-z0-9]+)"/, added)
    assert added =~ "data-portfolio-bio"
    assert added =~ "Studio Admin"
    assert added =~ ~s(name="blocks[#{bio_id}][title]")
    assert added =~ ~s(name="blocks[#{bio_id}][photo_source]")

    changed =
      render_change(view, "settings_changed", %{
        "settings" => default_settings(),
        "blocks" => %{
          bio_id => %{
            "variant" => "compact",
            "title" => "Ada Lovelace",
            "subtitle" => "Engineer",
            "body" => "Builds useful things.",
            "photo_source" => "url",
            "photo_url" => "https://example.com/ada.jpg"
          }
        }
      })

    assert changed =~ "Ada Lovelace"
    assert changed =~ "Engineer"
    assert changed =~ "Builds useful things."
    assert changed =~ ~s(src="https://example.com/ada.jpg")
    assert changed =~ ~s(data-bio-variant="compact")

    invalid =
      render_change(view, "settings_changed", %{
        "settings" => default_settings(),
        "blocks" => %{
          bio_id => %{
            "variant" => "compact",
            "title" => "Ada Lovelace",
            "subtitle" => "Engineer",
            "body" => "Builds useful things.",
            "photo_source" => "url",
            "photo_url" => "javascript:alert(1)"
          }
        }
      })

    assert invalid =~ "https://"

    save_defaults(view, %{
      bio_id => %{
        "variant" => "compact",
        "title" => "Ada Lovelace",
        "subtitle" => "Engineer",
        "body" => "Builds useful things.",
        "photo_source" => "url",
        "photo_url" => "https://example.com/ada.jpg"
      }
    })

    saved = PortfolioSettings.current()
    assert saved.profile_user_id == admin.id
    assert Enum.any?(saved.blocks, &(&1.type == "bio" and &1.variant == "compact"))
    assert Enum.any?(saved.layout, fn row -> bio_id in row end)

    public_html = build_conn() |> get("/") |> html_response(200)
    assert public_html =~ "data-portfolio-bio"
    assert public_html =~ "Ada Lovelace"
    assert public_html =~ "Engineer"
    assert public_html =~ "Builds useful things."
    assert public_html =~ ~s(src="https://example.com/ada.jpg")
    refute public_html =~ "javascript:alert"

    # Add note, stats, and activity blocks with their variants.
    note_html = render_click(view, "add_block", %{"type" => "note", "variant" => "plain"})
    [_, note_id] = Regex.run(~r/data-studio-block="(note-[a-z0-9]+)"/, note_html)
    stats_html = render_click(view, "add_block", %{"type" => "stats", "variant" => "inline"})
    [_, stats_id] = Regex.run(~r/data-studio-block="(stats-[a-z0-9]+)"/, stats_html)
    activity_html = render_click(view, "add_block", %{"type" => "activity", "variant" => "cards"})
    [_, activity_id] = Regex.run(~r/data-studio-block="(activity-[a-z0-9]+)"/, activity_html)
    assert activity_html =~ "data-portfolio-note"
    assert activity_html =~ "data-portfolio-stats"
    assert activity_html =~ "data-portfolio-activity"

    render_change(view, "settings_changed", %{
      "settings" => default_settings(),
      "blocks" => %{
        note_id => %{"variant" => "plain", "title" => "About", "body" => "Hello there."}
      }
    })

    save_defaults(view)
    public_html = build_conn() |> get("/") |> html_response(200)
    assert public_html =~ "data-portfolio-note"
    assert public_html =~ "Hello there."
    assert public_html =~ "data-portfolio-stats"
    assert public_html =~ "data-portfolio-activity"
    assert public_html =~ ~s(data-block-variant="inline")
    assert public_html =~ ~s(data-block-variant="cards")
    assert Enum.any?(PortfolioSettings.current().blocks, &(&1.id == note_id))
    assert Enum.any?(PortfolioSettings.current().blocks, &(&1.id == stats_id))
    assert Enum.any?(PortfolioSettings.current().blocks, &(&1.id == activity_id))

    removed = render_click(view, "remove_block", %{"id" => bio_id})
    assert removed =~ "Removed Bio block"
    refute removed =~ "data-portfolio-bio"
    core = render_click(view, "remove_block", %{"id" => "spotlight"})
    assert core =~ "Core blocks cannot be removed."

    save_defaults(view)
    refute Enum.any?(PortfolioSettings.current().blocks, &(&1.id == bio_id))
  end

  test "the Bio block uses the account profile picture when photo source is account", %{
    conn: conn,
    admin: admin
  } do
    png = <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, "png">>
    assert {:ok, _summary} = ProfilePhotos.set_upload(admin.id, png)

    {:ok, view, _html} = conn |> H.signed_conn(admin) |> live("/account/portfolio")
    html = render_click(view, "add_block", %{"type" => "bio", "variant" => "portrait"})
    assert html =~ "/avatars/#{admin.id}"

    save_defaults(view)
    public_html = build_conn() |> get("/") |> html_response(200)
    assert public_html =~ ~s(src="/avatars/#{admin.id}?v=)
    assert public_html =~ "data-portfolio-bio"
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
      {"add_block", %{"type" => "note", "variant" => "card"}},
      {"remove_block", %{"id" => "spotlight"}}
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

  defp default_settings do
    %{
      "site_title" => "Cadence",
      "banner_title" => "Projects",
      "banner_subtitle" =>
        "Browse project histories, recent session webs, and read-only snapshots.",
      "palette" => "cobalt",
      "custom_accent" => "#225693"
    }
  end

  defp save_defaults(view, blocks \\ %{}) do
    render_submit(view, "save", %{"settings" => default_settings(), "blocks" => blocks})
  end

  defp project(owner_id, attrs) do
    defaults = %{
      name: "Project",
      slug: "project-#{System.unique_integer([:positive])}",
      owner_id: owner_id,
      starred: true
    }

    %Cadence.Shared.Project{}
    |> Cadence.Shared.Project.changeset(Map.merge(defaults, attrs))
    |> Repo.insert!()
  end
end

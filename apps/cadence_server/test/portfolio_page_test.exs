defmodule Cadence.ServerWeb.PortfolioPageTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Phoenix.ConnTest

  alias Cadence.Server.{PortfolioSettings, ProfilePhotos, Repo}
  alias Cadence.Server.Accounts.User
  alias Cadence.Shared.{Node, Project}

  test "renders the project portfolio with a spotlight and recent-node charts", %{conn: conn} do
    older = insert_project("older", "Older project", ~U[2026-10-20 00:00:00Z])
    newer = insert_project("newer", "Newer project", ~U[2026-10-24 00:00:00Z])

    insert_node(older, %{created_at: ~U[2026-10-25 00:00:00Z]})
    insert_node(newer, %{created_at: ~U[2026-10-26 00:00:00Z]})
    insert_node(newer, %{created_at: ~U[2026-10-27 00:00:00Z]})

    conn = get(conn, "/")
    html = html_response(conn, 200)

    assert html =~ "Newer project"
    assert html =~ "Older project"
    assert html =~ "/newer"
    assert html =~ "/older"
    assert html =~ "Public portfolio"
    assert html =~ "Spotlight"
    assert html =~ "All projects"
    assert html =~ "Recent node web"
    assert html =~ "project-card-latest"
    assert html =~ "node-chart-node"
    assert html =~ "data-portfolio-grid"
    assert html =~ "data-site-search"
    assert html =~ ~s(id="site-search-input")
    assert html =~ "data-spotlight-tab"
    refute html =~ "data-portfolio-search"
    refute html =~ ~s(id="portfolio-top-search")
    refute html =~ ~s(id="portfolio-search")
    refute html =~ "data-portfolio-sort"
    assert html =~ ~s(href="/?project=newer")
    assert html =~ ~s(href="/?project=older")
    assert html =~ ~s(aria-current="page")
    assert html =~ "in-progress"
    assert html =~ "node"
    assert html =~ ~s(rel="canonical" href="http://localhost:4000/")
    assert html =~ ~s(name="description")
    assert html =~ "Skip to content"
    assert html =~ "Powered by Cadence"
    assert html =~ ~s(data-portfolio-block="spotlight")
    assert html =~ ~s(data-portfolio-block="projects")
    assert html =~ ~s(data-block-count="1")
    assert html =~ ~s(href="/favicon.svg")
    refute html =~ "--color-primary:"
    refute html =~ "No public projects yet."
  end

  test "saved Portfolio Studio settings drive the public dashboard's branding, palette, layout, and redaction",
       %{conn: conn} do
    project = insert_project("studio", "Studio project", ~U[2026-10-24 00:00:00Z])
    secret = "ghp_123456789012345678901234567890123456"
    insert_node(project, %{message: "leak #{secret}", created_at: ~U[2026-10-26 00:00:00Z]})

    assert {:ok, _settings} =
             PortfolioSettings.save(%{
               "palette" => "custom",
               "custom_accent" => "#336699",
               "site_title" => "Ada Lovelace",
               "banner_title" => "Selected work",
               "banner_subtitle" => "Selected experiments.",
               "layout" => [["projects", "spotlight"]]
             })

    html = conn |> get("/") |> html_response(200)

    assert html =~ "<title>Ada Lovelace</title>"
    assert html =~ ~s(<span class="brand-wordmark">Ada Lovelace</span>)
    assert html =~ "Ada Lovelace · local-first project history"
    assert html =~ "Powered by Cadence"
    assert html =~ ~s(<h1 class="display-xl">Selected work</h1>)
    assert html =~ "Selected experiments."
    assert html =~ ":root,[data-theme=dark]{--color-primary:#89a6c4"
    assert html =~ "[data-theme=light]{--color-primary:#336699"
    refute html =~ "{@preview_css}"
    assert html =~ ~s(href="/favicon.svg")
    assert html =~ ~s(data-block-count="2")
    assert html =~ ~s(data-portfolio-row="0")

    {projects_pos, _} = :binary.match(html, ~s(data-portfolio-block="projects"))
    {spotlight_pos, _} = :binary.match(html, ~s(data-portfolio-block="spotlight"))
    assert projects_pos < spotlight_pos

    refute html =~ secret
    assert html =~ "[REDACTED]"
  end

  test "private projects are hidden from the anonymous portfolio", %{conn: conn} do
    public = insert_project("public-card", "Public Card", ~U[2026-10-24 00:00:00Z])

    private =
      insert_project("private-card", "Private Card", ~U[2026-10-24 00:00:00Z], %{
        visibility: :private
      })

    insert_node(public, %{created_at: ~U[2026-10-26 00:00:00Z]})
    insert_node(private, %{created_at: ~U[2026-10-27 00:00:00Z]})

    html = conn |> get("/") |> html_response(200)
    assert html =~ "Public Card"
    refute html =~ "Private Card"
    refute html =~ "/private-card"
  end

  test "error pages fall back to saved palette settings safely", %{conn: conn} do
    assert {:ok, _settings} =
             PortfolioSettings.save(%{
               "palette" => "custom",
               "custom_accent" => "#336699",
               "site_title" => "Ada"
             })

    html = conn |> get("/does-not-exist") |> html_response(404)
    assert html =~ "Page not found"
    assert html =~ "--color-primary:#336699"
    assert html =~ "site-header"
  end

  test "a saved curated palette applies its light/dark colors and logo styling", %{conn: conn} do
    assert {:ok, _settings} = PortfolioSettings.save(%{"palette" => "evergreen"})

    html = conn |> get("/") |> html_response(200)
    assert html =~ "--color-primary:#1f6b4a"
    assert html =~ "--color-primary:#7bd3a6"
    assert html =~ "brand-logo"
  end

  test "renders saved Bio, stats, activity, and note blocks with profile photo, redaction, and escaping",
       %{conn: conn} do
    project = insert_project("blocks", "Blocks project", ~U[2026-10-24 00:00:00Z])
    secret = "ghp_123456789012345678901234567890123456"

    insert_node(project, %{
      message: "leak #{secret}",
      flags: [:functioning],
      created_at: ~U[2026-10-26 00:00:00Z]
    })

    insert_node(project, %{message: "second session", created_at: ~U[2026-10-27 00:00:00Z]})

    user = Ash.Seed.seed!(User, %{email: "portfolio-owner@example.com", name: "Ada"})

    assert {:ok, _photo} =
             ProfilePhotos.set_upload(
               user.id,
               <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, "png">>
             )

    assert {:ok, _cropped} = ProfilePhotos.update_crop(user.id, 25, 75, 2.0)

    blocks = [
      %{"id" => "spotlight", "type" => "spotlight", "variant" => "default", "config" => %{}},
      %{"id" => "projects", "type" => "projects", "variant" => "default", "config" => %{}},
      %{
        "id" => "bio-1",
        "type" => "bio",
        "variant" => "compact",
        "config" => %{
          "title" => "Ada Lovelace",
          "subtitle" => "Engineer",
          "body" => "Line one\nLine two",
          "photo_source" => "account",
          "photo_url" => ""
        }
      },
      %{"id" => "stats-1", "type" => "stats", "variant" => "inline", "config" => %{}},
      %{"id" => "activity-1", "type" => "activity", "variant" => "cards", "config" => %{}},
      %{
        "id" => "note-1",
        "type" => "note",
        "variant" => "card",
        "config" => %{
          "title" => "Contact",
          "body" => "**Email** [me](https://example.com)\n\n<script>alert(1)</script>"
        }
      }
    ]

    assert {:ok, _settings} =
             PortfolioSettings.save(%{
               "profile_user_id" => user.id,
               "blocks" => blocks,
               "layout" => [
                 ["bio-1", "stats-1"],
                 ["activity-1"],
                 ["note-1"],
                 ["spotlight"],
                 ["projects"]
               ]
             })

    html = conn |> get("/") |> html_response(200)

    assert html =~ ~s(data-portfolio-block="bio-1")
    assert html =~ ~s(data-block-type="bio")
    assert html =~ ~s(data-block-variant="compact")
    assert html =~ "data-portfolio-bio"
    assert html =~ ~s(src="/avatars/#{user.id}?v=)
    assert html =~ "object-position: 25% 75%"
    assert html =~ "scale(2)"
    assert html =~ "Ada Lovelace"
    assert html =~ "Engineer"
    assert html =~ "Line one\nLine two"

    assert html =~ "data-portfolio-stats"
    assert html =~ "stats-inline"
    assert html =~ "<strong>1</strong> project"
    assert html =~ "<strong>2</strong> sessions"

    assert html =~ "data-portfolio-activity"
    assert html =~ "activity-cards"
    assert html =~ "second session"
    refute html =~ secret
    assert html =~ "[REDACTED]"

    assert html =~ "data-portfolio-note"
    assert html =~ "Contact"
    assert html =~ "<strong>Email</strong>"
    assert html =~ ~s(<a href="https://example.com")
    assert html =~ ">me</a>"
    refute html =~ "<script>alert(1)</script>"
    assert html =~ ~s(data-block-count="2")
  end

  test "Bio block supports a custom HTTPS photo URL and text/no-photo variants", %{conn: conn} do
    insert_project("bio", "Bio project", ~U[2026-10-24 00:00:00Z])

    blocks = [
      %{"id" => "spotlight", "type" => "spotlight", "variant" => "default", "config" => %{}},
      %{"id" => "projects", "type" => "projects", "variant" => "default", "config" => %{}},
      %{
        "id" => "bio-url",
        "type" => "bio",
        "variant" => "portrait",
        "config" => %{
          "title" => "Ada",
          "subtitle" => "",
          "body" => "",
          "photo_source" => "url",
          "photo_url" => "https://example.com/ada.jpg"
        }
      },
      %{
        "id" => "bio-text",
        "type" => "bio",
        "variant" => "text",
        "config" => %{"title" => "Ada", "photo_source" => "none"}
      }
    ]

    assert {:ok, _settings} = PortfolioSettings.save(%{"blocks" => blocks})

    html = conn |> get("/") |> html_response(200)
    assert html =~ ~s(src="https://example.com/ada.jpg")
    assert html =~ "bio-text"
    assert html =~ "bio-url"
  end

  test "selects the requested spotlight project", %{conn: conn} do
    older = insert_project("older", "Older project", ~U[2026-10-20 00:00:00Z])
    newer = insert_project("newer", "Newer project", ~U[2026-10-24 00:00:00Z])
    insert_node(older, %{created_at: ~U[2026-10-25 00:00:00Z]})
    insert_node(newer, %{created_at: ~U[2026-10-27 00:00:00Z]})

    html = conn |> get("/?project=older") |> html_response(200)

    assert html =~ ~r/id="spotlight-panel-older"[^>]*>/
    refute html =~ ~r/id="spotlight-panel-older"[^>]*hidden/
    assert html =~ ~r/id="spotlight-panel-newer"[^>]*hidden/
    assert html =~ "spotlight-tab hl is-selected"
    assert html =~ ~s(data-spotlight-tab="older")
    assert html =~ ~s(href="/?project=older")
  end

  test "only starred projects appear in the spotlight and its primer is shown", %{conn: conn} do
    featured =
      insert_project("featured", "Featured project", ~U[2026-10-24 00:00:00Z], %{
        description: "A short primer for the featured project."
      })

    hidden =
      insert_project("hidden", "Hidden project", ~U[2026-10-23 00:00:00Z], %{
        starred: false
      })

    insert_node(featured, %{created_at: ~U[2026-10-27 00:00:00Z]})
    insert_node(hidden, %{created_at: ~U[2026-10-26 00:00:00Z]})

    html = conn |> get("/") |> html_response(200)

    assert html =~ ~s(data-spotlight-tab="featured")
    refute html =~ ~s(data-spotlight-tab="hidden")
    assert html =~ "A short primer for the featured project."
    assert html =~ ~s(data-project-card)
    assert html =~ "Hidden project"
  end

  test "renders an empty portfolio", %{conn: conn} do
    html = conn |> get("/") |> html_response(200)

    assert html =~ "No public projects yet."
  end

  defp insert_project(slug, name, created_at, attrs \\ %{}) do
    %Project{}
    |> Project.changeset(
      Map.merge(
        %{
          name: name,
          slug: slug,
          owner_id: Ecto.UUID.generate(),
          created_at: created_at,
          starred: true
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  defp insert_node(project, attrs) do
    attrs =
      Map.merge(
        %{
          project_id: project.id,
          git_commit_sha: String.duplicate("d", 40),
          created_by: project.owner_id,
          created_at: DateTime.utc_now(),
          docs_state: :pending,
          flags: [:"in-progress"],
          message: "node"
        },
        attrs
      )

    %Node{}
    |> Node.changeset(attrs)
    |> Repo.insert!()
  end
end

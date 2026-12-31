defmodule Cadence.ServerWeb.PortfolioPageTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Phoenix.ConnTest

  alias Cadence.Server.{PortfolioSettings, Repo}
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
    assert html =~ "data-portfolio-search"
    assert html =~ ~s(id="portfolio-top-search")
    assert html =~ ~s(id="portfolio-search")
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
    assert html =~ "<span>Ada Lovelace</span>"
    assert html =~ "Ada Lovelace · local-first project history"
    assert html =~ "Powered by Cadence"
    assert html =~ ~s(<h1 class="display-xl">Selected work</h1>)
    assert html =~ "Selected experiments."
    assert html =~ ":root,[data-theme=light]{--color-primary:#336699"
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

  test "renders an empty portfolio", %{conn: conn} do
    html = conn |> get("/") |> html_response(200)

    assert html =~ "No public projects yet."
  end

  defp insert_project(slug, name, created_at) do
    %Project{}
    |> Project.changeset(%{
      name: name,
      slug: slug,
      owner_id: Ecto.UUID.generate(),
      created_at: created_at
    })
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

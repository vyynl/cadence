defmodule Cadence.ServerWeb.PortfolioPageTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Phoenix.ConnTest

  alias Cadence.Server.Repo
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
    refute html =~ "No public projects yet."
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

defmodule Cadence.ServerWeb.SearchControllerTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Cadence.ServerFixtures
  import Phoenix.ConnTest

  alias Cadence.Server.SearchCache

  setup do
    SearchCache.clear()
    :ok
  end

  test "returns grouped JSON results with presentation metadata and URLs", %{conn: conn} do
    project = project(Ecto.UUID.generate(), %{name: "Cadence Demo", slug: "cadence-demo"})

    node =
      node_with_snapshot(
        project,
        %{"README.md" => "# Demo\nThis project has a unique phrase.\n"},
        %{
          message: "Add search",
          flags: [:functioning],
          pinned: true,
          created_at: ~U[2026-12-31 12:00:00.000000Z]
        }
      )

    conn = get(conn, "/search/suggest", %{"q" => "unique phrase"})
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    body = json_response(conn, 200)
    assert body["query"] == "unique phrase"
    assert body["terms"] == ["unique", "phrase"]

    contents = Enum.find(body["groups"], &(&1["kind"] == "contents"))
    item = Enum.find(contents["items"], &(&1["title"] == "README.md"))

    assert item["type"] == "content"
    assert item["url"] == "/p/cadence-demo/n/#{node.id}/blob/README.md"
    assert item["language"] == "Markdown"
    assert item["snippet"] =~ "unique phrase"
    assert item["subtitle"] == "Cadence Demo · /cadence-demo"
  end

  test "formats project, node, and language results", %{conn: conn} do
    project = project(Ecto.UUID.generate(), %{name: "Cadence Demo", slug: "cadence-demo"})

    node =
      node_with_snapshot(
        project,
        %{"lib/app.ex" => "defmodule App do\nend\n"},
        %{message: "Add search", flags: [:functioning], created_at: ~U[2026-12-31 12:00:00Z]}
      )

    projects = conn |> get("/search/suggest", %{"q" => "cadence"}) |> json_response(200)
    project_item = hd(Enum.find(projects["groups"], &(&1["kind"] == "projects"))["items"])
    assert project_item["url"] == "/p/cadence-demo"
    assert project_item["subtitle"] == "/cadence-demo"

    nodes = conn |> get("/search/suggest", %{"q" => "add search"}) |> json_response(200)
    node_item = hd(Enum.find(nodes["groups"], &(&1["kind"] == "nodes"))["items"])
    assert node_item["url"] == "/p/cadence-demo/n/#{node.id}"
    assert node_item["flag"] == "functioning"
    assert node_item["meta"] =~ "functioning"

    languages = conn |> get("/search/suggest", %{"q" => "lang:elixir"}) |> json_response(200)
    language_item = hd(Enum.find(languages["groups"], &(&1["kind"] == "languages"))["items"])
    assert language_item["query"] == "lang:elixir"
    assert language_item["subtitle"] == "1 file · 1 project"
  end

  test "includes private projects only for members and site admins", %{conn: conn} do
    owner =
      Ash.Seed.seed!(Cadence.Server.Accounts.User, %{
        email: "search-owner@example.com",
        name: "Owner"
      })

    private =
      project(owner.id, %{name: "Private Finder", slug: "private-finder", visibility: :private})

    membership(private, owner.id, :owner)

    anon = conn |> get("/search/suggest", %{"q" => "private"}) |> json_response(200)
    refute inspect(anon) =~ "private-finder"

    member =
      signed_conn(conn, owner)
      |> get("/search/suggest", %{"q" => "private"})
      |> json_response(200)

    assert inspect(member) =~ "/p/private-finder"

    outsider =
      Ash.Seed.seed!(Cadence.Server.Accounts.User, %{
        email: "search-outsider@example.com",
        name: "Out"
      })

    outsider_body =
      signed_conn(conn, outsider)
      |> get("/search/suggest", %{"q" => "private"})
      |> json_response(200)

    refute inspect(outsider_body) =~ "private-finder"

    admin =
      Ash.Seed.seed!(Cadence.Server.Accounts.User, %{
        email: "search-admin@example.com",
        name: "Admin"
      })

    {:ok, admin} = Cadence.Server.Accounts.set_site_admin(admin, true)

    admin_body =
      signed_conn(conn, admin)
      |> get("/search/suggest", %{"q" => "private"})
      |> json_response(200)

    assert inspect(admin_body) =~ "/p/private-finder"
  end

  test "handles blank and malformed queries", %{conn: conn} do
    body = conn |> get("/search/suggest") |> json_response(200)
    assert body["query"] == ""
    assert body["groups"] == []

    malformed = conn |> get("/search/suggest", %{"q" => %{"not" => "text"}}) |> json_response(200)
    assert malformed["query"] == ""
  end

  defp signed_conn(conn, user) do
    conn = init_test_session(conn, %{})
    {conn, _session} = Cadence.ServerWeb.UserAuth.log_in(conn, user)
    conn
  end
end

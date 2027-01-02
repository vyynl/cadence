defmodule Cadence.Server.SearchTest do
  use ExUnit.Case, async: false

  import Cadence.ServerFixtures

  alias Cadence.Server.{Incidents, Repo, Search, SearchCache}
  alias Cadence.Shared.Project

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: false)
    SearchCache.clear()
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  @t0 ~U[2026-12-31 12:00:00.000000Z]

  describe "suggest/2" do
    test "returns recent projects and sessions for an empty query" do
      project = project(Ecto.UUID.generate(), %{name: "Cadence Demo", slug: "cadence-demo"})

      node =
        node_with_snapshot(
          project,
          %{"README.md" => "# Demo\n"},
          %{message: "Add greeting helper", flags: [:functioning], created_at: @t0}
        )

      result = Search.suggest("")

      assert result.query == ""
      assert result.terms == []
      assert result.lang_filter == nil

      projects = Enum.find(result.groups, &(&1.kind == "projects"))
      nodes = Enum.find(result.groups, &(&1.kind == "nodes"))
      assert Enum.any?(projects.items, &(&1.slug == "cadence-demo"))
      assert Enum.any?(nodes.items, &(&1.id == node.id and &1.message == "Add greeting helper"))
      assert is_nil(Enum.find(result.groups, &(&1.kind == "contents")))
    end

    test "ranks projects, nodes, and file paths fuzzily" do
      project = project(Ecto.UUID.generate(), %{name: "Cadence Demo", slug: "cadence-demo"})

      node =
        node_with_snapshot(
          project,
          %{
            "README.md" => "# Cadence\nA calm, expressive source control browser.\n",
            "lib/greeter.ex" => "defmodule Greeter do\n  def greet, do: :hello\nend\n",
            "assets/app.js" => "export const greet = () => 'hello'\n"
          },
          %{message: "Add greeting helper", flags: [:functioning], pinned: true, created_at: @t0}
        )

      project_result = Search.suggest("cad dem")

      assert [%{type: "project", slug: "cadence-demo"}] =
               group(project_result, "projects").items

      node_result = Search.suggest("greet")
      assert Enum.any?(group(node_result, "nodes").items, &(&1.id == node.id))

      content_result = Search.suggest("Greeter")
      file = Enum.find(group(content_result, "contents").items, &(&1.path == "lib/greeter.ex"))
      assert file.language == "Elixir"
      assert file.project_slug == "cadence-demo"
      assert file.node_id == node.id
    end

    test "private projects are excluded from public suggestions but visible to members" do
      public = project(Ecto.UUID.generate(), %{name: "Visible Search", slug: "visible-search"})
      owner_id = Ecto.UUID.generate()

      private =
        project(owner_id, %{
          name: "Hidden Search",
          slug: "hidden-search",
          visibility: :private
        })

      membership(private, owner_id, :owner)

      node_with_snapshot(public, %{"README.md" => "# Visible\n"}, %{
        message: "visible session",
        created_at: @t0
      })

      hidden_node =
        node_with_snapshot(
          private,
          %{"README.md" => "# Hidden secretphrase\n"},
          %{message: "hidden session", created_at: @t0}
        )

      empty = Search.suggest("")
      projects = Enum.find(empty.groups, &(&1.kind == "projects"))
      assert Enum.any?(projects.items, &(&1.slug == "visible-search"))
      refute Enum.any?(projects.items, &(&1.slug == "hidden-search"))

      hidden = Search.suggest("hidden")

      refute Enum.any?(Enum.flat_map(hidden.groups, & &1.items), fn item ->
               Map.get(item, :project_slug) == "hidden-search" or
                 Map.get(item, :slug) == "hidden-search"
             end)

      assert Enum.all?(Search.suggest("secretphrase").groups, &(&1.kind not in ["contents"]))

      member = Search.suggest("secretphrase", viewer: %{id: owner_id})
      contents = Enum.find(member.groups, &(&1.kind == "contents"))
      assert Enum.any?(contents.items, &(&1.node_id == hidden_node.id))

      member_projects = Search.suggest("hidden", viewer: %{id: owner_id})
      project_items = Enum.find(member_projects.groups, &(&1.kind == "projects")).items
      assert Enum.any?(project_items, &(&1.slug == "hidden-search"))
    end

    test "ignored patterns exclude historical content and bypass stale cached indexes" do
      project = project(Ecto.UUID.generate(), %{name: "Ignored", slug: "ignored"})

      node_with_snapshot(
        project,
        %{
          "README.md" => "# Docs\n",
          "mise_dev.db" => "unique leakphrase here\n"
        },
        %{message: "Docs", flags: [:functioning], created_at: @t0}
      )

      before = Search.suggest("leakphrase")
      assert Enum.any?(group(before, "contents").items, &(&1.path == "mise_dev.db"))

      {:ok, _updated} =
        project
        |> Project.changeset(%{ignore_patterns: ["*.db*"]})
        |> Repo.update()

      after_update = Search.suggest("leakphrase")
      assert is_nil(group(after_update, "contents"))
      refute inspect(after_update) =~ "mise_dev.db"
    end

    test "single-character queries return no results" do
      project = project(Ecto.UUID.generate(), %{name: "Cadence Demo", slug: "cadence-demo"})

      node_with_snapshot(
        project,
        %{"README.md" => "# Demo\n"},
        %{message: "Add greeting helper", flags: [:functioning], created_at: @t0}
      )

      for query <- ["a", "e", "_", "🦄"] do
        assert Search.suggest(query).groups == []
      end
    end

    test "a query matches only nodes whose messages actually contain the term" do
      demo = project(Ecto.UUID.generate(), %{name: "Cadence Demo", slug: "cadence-demo"})
      meld = project(Ecto.UUID.generate(), %{name: "Meld Review", slug: "meld-review"})

      greeting =
        node_with_snapshot(
          demo,
          %{"README.md" => "# Demo\n"},
          %{message: "Add greeting helper", flags: [:functioning], created_at: @t0}
        )

      node_with_snapshot(
        meld,
        %{"README.md" => "# Meld\n"},
        %{message: "Guard the session watcher", flags: [:functioning], created_at: @t0}
      )

      result = Search.suggest("greet")
      nodes = group(result, "nodes").items
      assert Enum.any?(nodes, &(&1.id == greeting.id))
      refute Enum.any?(nodes, &(&1.message == "Guard the session watcher"))
    end

    test "matches file contents and returns a readable snippet" do
      project = project(Ecto.UUID.generate(), %{name: "Docs", slug: "docs"})

      node_with_snapshot(
        project,
        %{
          "README.md" =>
            "# Docs\n\nThis project keeps an expressive source control history in one place.\n",
          "notes.txt" => "unrelated line\n"
        },
        %{message: "Docs", flags: [:functioning], created_at: @t0}
      )

      result = Search.suggest("expressive source control")
      file = Enum.find(group(result, "contents").items, &(&1.path == "README.md"))

      assert file.language == "Markdown"
      assert file.snippet =~ "expressive source control"
    end

    test "supports lang: filters and exposes language suggestions" do
      project = project(Ecto.UUID.generate(), %{name: "Mixed", slug: "mixed"})

      node_with_snapshot(
        project,
        %{
          "lib/app.ex" => "defmodule App do\nend\n",
          "assets/app.js" => "export const app = true\n",
          "README.md" => "# Mixed\n"
        },
        %{message: "Add app", flags: [:functioning], created_at: @t0}
      )

      filtered = Search.suggest("lang:elixir")
      assert filtered.lang_filter == "elixir"
      assert filtered.terms == []
      contents = group(filtered, "contents").items
      assert Enum.map(contents, & &1.path) == ["lib/app.ex"]
      assert Enum.all?(contents, &(&1.language == "Elixir"))

      languages = group(filtered, "languages").items
      assert [%{name: "Elixir", slug: "elixir", query: "lang:elixir", file_count: 1}] = languages
      assert is_nil(group(filtered, "projects"))
      assert is_nil(group(filtered, "nodes"))

      suggestion = Search.suggest("elixir")
      assert Enum.any?(group(suggestion, "languages").items, &(&1.slug == "elixir"))
      assert Enum.any?(group(suggestion, "contents").items, &(&1.language == "Elixir"))
    end

    test "redacts node messages and skips quarantined snapshots" do
      secret = Cadence.ServerFixtures.github_token()

      project = project(Ecto.UUID.generate(), %{name: "Safe", slug: "safe"})

      node_with_snapshot(
        project,
        %{"README.md" => "# Safe\n"},
        %{message: "leak #{secret}", flags: [:functioning], created_at: @t0}
      )

      results = Search.suggest("leak")
      node = Enum.find(group(results, "nodes").items, &(&1.project_slug == "safe"))
      assert node.message =~ "[REDACTED]"
      refute node.message =~ secret

      quarantined = project(Ecto.UUID.generate(), %{name: "Quarantined", slug: "quarantined"})

      node_with_snapshot(
        quarantined,
        %{".env" => "API_KEY=1234567890abcdef", "README.md" => "# hidden hello\n"},
        %{message: "hidden secret", flags: [:functioning], created_at: @t0}
      )

      hidden = Search.suggest("hidden hello")
      assert is_nil(group(hidden, "contents"))
      refute inspect(hidden) =~ "# hidden hello"
    end

    test "a false-positive released snapshot is indexed from redacted content" do
      owner = Ecto.UUID.generate()
      project = project(owner, %{name: "Released", slug: "released"})
      membership(project, owner, :owner)
      token = Cadence.ServerFixtures.github_token()

      node =
        node_with_snapshot(
          project,
          %{"notes.txt" => "unique needle #{token}\n"},
          %{message: "Released", flags: [:functioning], created_at: @t0}
        )

      assert is_nil(group(Search.suggest("unique needle"), "contents"))

      {:ok, incident} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected",
          details: %{stage: :push_scan, patterns: [:github_token]}
        })

      assert {:ok, _resolved} =
               Incidents.resolve(%{id: owner}, project.id, incident.id,
                 resolution: :false_positive
               )

      result = Search.suggest("unique needle")
      files = group(result, "contents").items
      assert Enum.any?(files, &(&1.path == "notes.txt"))
      refute inspect(result) =~ token
      assert inspect(result) =~ "[REDACTED]"
    end

    test "binary blobs are not indexed" do
      project = project(Ecto.UUID.generate(), %{name: "Files", slug: "files"})

      node_with_snapshot(
        project,
        %{
          "public.txt" => "unique needle text\n",
          "image.bin" => <<0, 1, 2, 3, 4>>
        },
        %{message: "Files", flags: [:functioning], created_at: @t0}
      )

      result = Search.suggest("unique needle")
      files = group(result, "contents").items
      assert Enum.any?(files, &(&1.path == "public.txt"))
      refute Enum.any?(files, &(&1.path == "image.bin"))
    end

    test "a snapshot with a sensitive path is quarantined from content search" do
      project = project(Ecto.UUID.generate(), %{name: "Keys", slug: "keys"})

      node_with_snapshot(
        project,
        %{
          "public.txt" => "unique needle text\n",
          "secret.pem" => "not a real key\n"
        },
        %{message: "Keys", flags: [:functioning], created_at: @t0}
      )

      result = Search.suggest("unique needle")
      assert is_nil(group(result, "contents"))
      refute inspect(result) =~ "unique needle text"
    end
  end

  describe "language_for/1" do
    test "maps common source extensions and special basenames" do
      assert Search.language_for("lib/app.ex") == "Elixir"
      assert Search.language_for("ui/App.tsx") == "TypeScript"
      assert Search.language_for("README.md") == "Markdown"
      assert Search.language_for("Dockerfile") == "Dockerfile"
      assert Search.language_for("Makefile") == "Makefile"
      assert Search.language_for("LICENSE") == nil
    end
  end

  defp group(result, kind) do
    Enum.find(result.groups, &(&1.kind == kind))
  end
end

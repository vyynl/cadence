defmodule Cadence.Server.NodeScansTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  import Cadence.ServerFixtures

  alias Cadence.Server.{Incident, Incidents, NodeScans, Repo}
  alias Cadence.Shared.Project

  @secret Cadence.ServerFixtures.github_token()

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  describe "scan_node/2" do
    test "opens a critical secret incident for a secret value" do
      project = project(Ecto.UUID.generate())

      node =
        node_with_snapshot(project, %{
          "README.md" => "# Secret\n",
          "config.txt" => "token: #{@secret}\n"
        })

      assert :ok = NodeScans.scan_node(project.id, node)

      assert [incident] = open_incidents(project)
      assert incident.kind == :secret_detected
      assert incident.severity == :critical
      assert incident.node_id == node.id
      assert incident.details["stage"] == "push_scan"
      assert "github_token" in incident.details["patterns"]
      assert incident.details["sensitive_paths"] == 0
    end

    test "opens a critical incident for a sensitive non-example path" do
      project = project(Ecto.UUID.generate())

      node =
        node_with_snapshot(project, %{
          ".env" => "SAFE=1\n",
          "README.md" => "# Env\n"
        })

      assert :ok = NodeScans.scan_node(project.id, node)

      assert [incident] = open_incidents(project)
      assert incident.kind == :secret_detected
      assert incident.severity == :critical
      assert incident.details["sensitive_paths"] == 1
      assert incident.details["patterns"] == []
    end

    test "ignored secret-bearing paths do not open an incident" do
      project =
        project(Ecto.UUID.generate(), %{ignore_patterns: ["*.db*", "backups"]})

      node =
        node_with_snapshot(project, %{
          "README.md" => "# Clean\n",
          "mise.db" => "token: #{@secret}\n",
          "backups/key.txt" => "token: #{@secret}\n"
        })

      assert :ok = NodeScans.scan_node(project.id, node)
      assert open_incidents(project) == []
    end

    test "opens nothing for a clean snapshot" do
      project = project(Ecto.UUID.generate())

      node =
        node_with_snapshot(project, %{
          "README.md" => "# Clean\n",
          "src/app.ex" => "defmodule App do\nend\n"
        })

      assert :ok = NodeScans.scan_node(project.id, node)
      assert open_incidents(project) == []
    end

    test "opens a critical scan_incomplete incident when the file cap overflows" do
      with_scan_limit(:scan_max_files, 1, fn ->
        project = project(Ecto.UUID.generate())

        node =
          node_with_snapshot(project, %{
            "README.md" => "# Clean\n",
            "src/app.ex" => "defmodule App do\nend\n"
          })

        assert :ok = NodeScans.scan_node(project.id, node)

        assert [incident] = open_incidents(project)
        assert incident.kind == :scan_incomplete
        assert incident.severity == :critical
        assert incident.details["stage"] == "push_scan"
        assert incident.details["reason"] == "too_many_files"
      end)
    end

    test "opens a high missing_objects incident for an unreadable snapshot" do
      project = project(Ecto.UUID.generate())
      # Ensure the project store exists, then point the node at a bogus commit.
      _existing = node_with_snapshot(project, %{"README.md" => "# One\n"})
      node = node_fixture(project, %{git_commit_sha: String.duplicate("b", 40)})

      assert :ok = NodeScans.scan_node(project.id, node)

      assert [incident] = open_incidents(project)
      assert incident.kind == :missing_objects
      assert incident.severity == :high
      assert incident.details["reason"] == "missing_object"
    end

    test "repeated scans reuse the single open incident" do
      project = project(Ecto.UUID.generate())
      node = node_with_snapshot(project, %{"config.txt" => "token: #{@secret}\n"})

      assert :ok = NodeScans.scan_node(project.id, node)
      assert [first] = open_incidents(project)

      assert :ok = NodeScans.scan_node(project.id, node)
      assert [second] = open_incidents(project)
      assert second.id == first.id
      assert Repo.aggregate(Incident, :count) == 1
    end

    test "details never contain the secret value or file content" do
      project = project(Ecto.UUID.generate())

      node =
        node_with_snapshot(project, %{
          "config.txt" => "deploy_key: #{@secret}\n",
          "notes.md" => "# Notes\n"
        })

      assert :ok = NodeScans.scan_node(project.id, node)

      assert [incident] = open_incidents(project)
      details = inspect(incident.details)

      refute details =~ @secret
      refute details =~ "deploy_key"
      refute details =~ "# Notes"
    end
  end

  describe "recheck_open_incidents/0" do
    test "auto-resolves push-scan incidents whose snapshot now scans clean" do
      project = project(Ecto.UUID.generate())
      node = node_with_snapshot(project, %{"README.md" => "# Clean\n"})

      {:ok, incident} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected in pushed snapshot",
          details: %{stage: :push_scan, patterns: [:generic_assignment], sensitive_paths: 0}
        })

      assert %{checked: 1, resolved: 1, kept: 0} = NodeScans.recheck_open_incidents()

      resolved = Repo.get!(Incident, incident.id)
      assert resolved.status == :resolved
      assert is_nil(resolved.resolved_by)
      assert %DateTime{} = resolved.resolved_at
      refute Incidents.blocking_node?(project.id, node.id)
    end

    test "resolves once a newly ignored path hides the only finding" do
      project = project(Ecto.UUID.generate())
      node = node_with_snapshot(project, %{".env" => "SAFE=1\n"})

      assert :ok = NodeScans.scan_node(project.id, node)
      assert [incident] = open_incidents(project)
      assert %{checked: 1, resolved: 0, kept: 1} = NodeScans.recheck_open_incidents()

      _updated =
        Repo.get!(Project, project.id)
        |> Project.changeset(%{ignore_patterns: [".env"]})
        |> Repo.update!()

      assert %{checked: 1, resolved: 1, kept: 0} = NodeScans.recheck_open_incidents()
      assert Repo.get!(Incident, incident.id).status == :resolved
    end

    test "resolves when a newly ignored path hides a secret-content finding" do
      project = project(Ecto.UUID.generate())
      node = node_with_snapshot(project, %{"mise.db" => "token: #{@secret}\n"})

      {:ok, incident} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected in pushed snapshot",
          details: %{stage: :push_scan, patterns: [:github_token], sensitive_paths: 0}
        })

      assert %{checked: 1, resolved: 0, kept: 1} = NodeScans.recheck_open_incidents()

      _updated =
        Repo.get!(Project, project.id)
        |> Project.changeset(%{ignore_patterns: ["*.db*"]})
        |> Repo.update!()

      assert %{checked: 1, resolved: 1, kept: 0} = NodeScans.recheck_open_incidents()
      assert Repo.get!(Incident, incident.id).status == :resolved
    end

    test "keeps incidents open when the snapshot still contains a secret" do
      project = project(Ecto.UUID.generate())
      node = node_with_snapshot(project, %{"config.txt" => "token: #{@secret}\n"})

      assert :ok = NodeScans.scan_node(project.id, node)
      assert [incident] = open_incidents(project)
      assert %{checked: 1, resolved: 0, kept: 1} = NodeScans.recheck_open_incidents()
      assert Repo.get!(Incident, incident.id).status == :open
    end

    test "resolves scan_incomplete once the file cap allows a clean scan" do
      project = project(Ecto.UUID.generate())

      node =
        node_with_snapshot(project, %{
          "README.md" => "# Clean\n",
          "src/app.ex" => "defmodule App do\nend\n"
        })

      with_scan_limit(:scan_max_files, 1, fn ->
        assert :ok = NodeScans.scan_node(project.id, node)
        assert [incident] = open_incidents(project)
        assert incident.kind == :scan_incomplete
        assert %{checked: 1, resolved: 0, kept: 1} = NodeScans.recheck_open_incidents()

        Application.put_env(:cadence_server, :scan_max_files, 2)
        assert %{checked: 1, resolved: 1, kept: 0} = NodeScans.recheck_open_incidents()
        assert Repo.get!(Incident, incident.id).status == :resolved
      end)
    end

    test "keeps incidents open when the snapshot is unreadable" do
      project = project(Ecto.UUID.generate())
      _existing = node_with_snapshot(project, %{"README.md" => "# One\n"})
      node = node_fixture(project, %{git_commit_sha: String.duplicate("c", 40)})

      {:ok, incident} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected in pushed snapshot",
          details: %{stage: :push_scan, patterns: [:github_token], sensitive_paths: 0}
        })

      assert %{checked: 1, resolved: 0, kept: 1} = NodeScans.recheck_open_incidents()
      assert Repo.get!(Incident, incident.id).status == :open
    end

    test "skips node incidents whose stage is not push_scan" do
      project = project(Ecto.UUID.generate())
      node = node_with_snapshot(project, %{"README.md" => "# Clean\n"})

      {:ok, incident} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected",
          details: %{stage: :approval_integrity, patterns: [:github_token]}
        })

      assert %{checked: 0, resolved: 0, kept: 0} = NodeScans.recheck_open_incidents()
      assert Repo.get!(Incident, incident.id).status == :open
    end

    test "ignores non-push-scan and non-node incidents" do
      project = project(Ecto.UUID.generate())

      {:ok, _proposal_incident} =
        Incidents.open(%{
          project_id: project.id,
          proposal_id: Ecto.UUID.generate(),
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected in meld result",
          details: %{stage: :push_scan, patterns: [:github_token]}
        })

      {:ok, _high} =
        Incidents.open(%{
          project_id: project.id,
          kind: :meld_failed,
          severity: :high,
          title: "Meld failed",
          details: %{reason: :timeout}
        })

      assert %{checked: 0, resolved: 0, kept: 0} = NodeScans.recheck_open_incidents()
    end
  end

  describe "scan_nodes/2" do
    test "scans every node in a mixed batch" do
      project = project(Ecto.UUID.generate())

      clean =
        node_with_snapshot(project, %{
          "README.md" => "# Clean\n",
          "src/app.ex" => "defmodule App do\nend\n"
        })

      secret = node_with_snapshot(project, %{"config.txt" => "token: #{@secret}\n"})

      assert :ok = NodeScans.scan_nodes(project.id, [clean, secret])

      assert [incident] = open_incidents(project)
      assert incident.node_id == secret.id
      assert incident.kind == :secret_detected
    end

    test "an empty batch is a no-op" do
      project = project(Ecto.UUID.generate())

      assert :ok = NodeScans.scan_nodes(project.id, [])
      assert open_incidents(project) == []
    end
  end

  defp open_incidents(project) do
    Repo.all(
      from(i in Incident,
        where: i.project_id == ^project.id and i.status == :open,
        order_by: [asc: i.id]
      )
    )
  end

  defp with_scan_limit(key, value, fun) do
    previous = Application.get_env(:cadence_server, key)
    Application.put_env(:cadence_server, key, value)
    on_exit(fn -> restore_env(key, previous) end)
    fun.()
  end

  defp restore_env(key, nil), do: Application.delete_env(:cadence_server, key)
  defp restore_env(key, value), do: Application.put_env(:cadence_server, key, value)
end

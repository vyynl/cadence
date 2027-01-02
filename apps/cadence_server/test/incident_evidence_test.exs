defmodule Cadence.Server.IncidentEvidenceTest do
  use ExUnit.Case, async: false

  import Cadence.ServerFixtures

  alias Cadence.Server.{IncidentEvidence, Incidents, Repo}

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)

    owner = Ecto.UUID.generate()
    project = project(owner, %{name: "Evidence", slug: "evidence"})
    membership(project, owner, :owner)

    %{owner: owner, project: project}
  end

  test "highlights flagged lines and redacts values by default", %{project: project} do
    token = Cadence.ServerFixtures.github_token()

    node =
      node_with_snapshot(project, %{
        "config.txt" => "before\ntoken: #{token}\nafter\n"
      })

    {:ok, incident} =
      Incidents.open(%{
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        title: "Secret detected",
        details: %{stage: :push_scan, patterns: [:github_token]}
      })

    evidence = IncidentEvidence.build(project, incident)

    assert evidence.status == :ok
    assert [file] = evidence.files
    assert file.path == "config.txt"
    assert :github_token in file.patterns
    refute file.sensitive_path?
    assert file.redacted?
    assert Enum.any?(file.lines, & &1.highlighted?)

    text = text_of(file)

    assert text =~ "[REDACTED]"
    refute text =~ token

    assert Enum.any?(file.lines, fn line ->
             Enum.any?(line.segments, &(&1.highlight? and &1.text == "[REDACTED]"))
           end)

    raw = IncidentEvidence.build(project, incident, raw?: true)
    [raw_file] = raw.files
    assert text_of(raw_file) =~ token
    refute raw_file.redacted?
  end

  test "flags a sensitive path and only shows its body in raw mode", %{
    project: project
  } do
    node =
      node_with_snapshot(project, %{".env" => "API_KEY=AbCd1234+/EfGhIj==\n"})

    {:ok, incident} =
      Incidents.open(%{
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        title: "Sensitive path",
        details: %{stage: :push_scan, patterns: [], sensitive_paths: 1}
      })

    redacted = IncidentEvidence.build(project, incident)
    assert redacted.status == :ok
    assert [file] = redacted.files
    assert file.path == ".env"
    assert file.sensitive_path?
    assert :generic_assignment in file.patterns
    assert file.lines == []

    raw = IncidentEvidence.build(project, incident, raw?: true)
    assert [raw_file] = raw.files
    assert text_of(raw_file) =~ "API_KEY=AbCd1234+/EfGhIj=="
  end

  test "reports clean snapshots as clean evidence", %{project: project} do
    node = node_with_snapshot(project, %{"README.md" => "# Clean\n"})

    {:ok, incident} =
      Incidents.open(%{
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        title: "Old finding",
        details: %{stage: :push_scan, patterns: [:generic_assignment]}
      })

    evidence = IncidentEvidence.build(project, incident)
    assert evidence.status == :clean
    assert evidence.files == []
    assert evidence.notice =~ "No flagged content"
  end

  test "handles project-scoped and unreadable targets without crashing", %{
    project: project
  } do
    {:ok, project_incident} =
      Incidents.open(%{
        project_id: project.id,
        kind: :meld_failed,
        severity: :high,
        title: "Meld failed",
        details: %{reason: :timeout}
      })

    assert IncidentEvidence.build(project, project_incident).status == :none

    node = node_fixture(project, %{git_commit_sha: String.duplicate("c", 40)})

    {:ok, missing} =
      Incidents.open(%{
        project_id: project.id,
        node_id: node.id,
        kind: :missing_objects,
        severity: :high,
        title: "Missing",
        details: %{stage: :push_scan, reason: :missing_object}
      })

    assert IncidentEvidence.build(project, missing).status == :unavailable
  end

  defp text_of(file) do
    file.lines
    |> Enum.map(fn line -> Enum.map_join(line.segments, "", & &1.text) end)
    |> Enum.join("\n")
  end
end

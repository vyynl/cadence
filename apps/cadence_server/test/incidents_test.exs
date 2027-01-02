defmodule Cadence.Server.IncidentsTest do
  use ExUnit.Case, async: false

  import Cadence.ServerFixtures

  alias Cadence.Server.{Incident, Incidents, Portfolio, Repo}

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  describe "open/1 and list_open/2" do
    test "opens an incident and lists it for project members, critical first" do
      owner = Ecto.UUID.generate()
      viewer = Ecto.UUID.generate()
      stranger = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      membership(project, viewer, :viewer)
      node = node_fixture(project)

      assert {:ok, high} =
               Incidents.open(%{
                 project_id: project.id,
                 node_id: node.id,
                 kind: :scan_incomplete,
                 severity: :high,
                 title: "Scan incomplete",
                 details: %{reason: :caps_exceeded}
               })

      assert {:ok, critical} =
               Incidents.open(%{
                 project_id: project.id,
                 node_id: node.id,
                 kind: :secret_detected,
                 severity: :critical,
                 title: "Secret detected",
                 details: %{patterns: [:github_token]}
               })

      assert {:ok, [first, second]} = Incidents.list_open(actor(viewer), project.id)
      assert first.id == critical.id
      assert second.id == high.id

      assert Incidents.list_open(actor(stranger), project.id) == {:error, :forbidden}
      assert Incidents.list_open(actor(viewer), Ecto.UUID.generate()) == {:error, :not_found}
      assert Incidents.list_open(actor(viewer), "not-a-uuid") == {:error, :not_found}
    end

    test "list_open/2 caps the result at the most recent open incidents" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)

      for _ <- 1..(Incidents.max_open_incidents() + 2) do
        node = node_fixture(project)

        {:ok, _incident} =
          Incidents.open(%{
            project_id: project.id,
            node_id: node.id,
            kind: :scan_incomplete,
            severity: :high,
            title: "Scan incomplete",
            details: %{reason: :caps_exceeded}
          })
      end

      assert {:ok, incidents} = Incidents.list_open(actor(owner), project.id)
      assert length(incidents) == Incidents.max_open_incidents()
    end

    test "re-opening the same target and kind returns the existing incident" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)

      attrs = %{
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        title: "Secret detected",
        details: %{patterns: [:openai_key]}
      }

      assert {:ok, first} = Incidents.open(attrs)
      assert {:ok, second} = Incidents.open(attrs)
      assert second.id == first.id

      assert Repo.aggregate(Incident, :count) == 1
    end

    test "allows project-scoped incidents and dedupes them per project and kind" do
      owner = Ecto.UUID.generate()
      project = project(owner)

      attrs = %{
        project_id: project.id,
        kind: :meld_failed,
        severity: :high,
        title: "Meld failed",
        details: %{reason: :timeout}
      }

      assert {:ok, first} = Incidents.open(attrs)
      assert {:ok, again} = Incidents.open(attrs)
      assert again.id == first.id
      assert Repo.aggregate(Incident, :count) == 1

      other = project(Ecto.UUID.generate())
      assert {:ok, other_incident} = Incidents.open(%{attrs | project_id: other.id})
      assert other_incident.id != first.id
    end

    test "rejects an incident without a project" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Incidents.open(%{
                 kind: :meld_failed,
                 severity: :high,
                 title: "Meld failed",
                 details: %{}
               })

      assert changeset.errors[:project_id]
    end

    test "proposal-linked dedupe is unchanged by project-scoped incidents" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      proposal_id = Ecto.UUID.generate()

      attrs = %{
        project_id: project.id,
        proposal_id: proposal_id,
        kind: :agent_output_invalid,
        severity: :high,
        title: "Invalid agent output",
        details: %{reason: :malformed}
      }

      assert {:ok, first} = Incidents.open(attrs)
      assert {:ok, second} = Incidents.open(attrs)
      assert second.id == first.id
    end

    test "rejects secret-looking values in details" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      node = node_fixture(project)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Incidents.open(%{
                 project_id: project.id,
                 node_id: node.id,
                 kind: :secret_detected,
                 severity: :critical,
                 title: "Secret detected",
                 details: %{note: "api_key = #{Cadence.ServerFixtures.github_token()}"}
               })

      assert changeset.errors[:details]
    end
  end

  describe "blocking checks" do
    test "only open critical incidents block proposals and nodes" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)
      proposal_id = Ecto.UUID.generate()

      {:ok, high} =
        Incidents.open(%{
          project_id: project.id,
          proposal_id: proposal_id,
          kind: :meld_failed,
          severity: :high,
          title: "Meld failed",
          details: %{}
        })

      refute Incidents.blocking_proposal?(proposal_id)

      {:ok, critical} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected",
          details: %{patterns: [:github_token]}
        })

      assert Incidents.blocking_node?(project.id, node.id)
      refute Incidents.blocking_node?(project.id, Ecto.UUID.generate())

      {:ok, _resolved} = Incidents.resolve(actor(owner), project.id, critical.id)
      refute Incidents.blocking_node?(project.id, node.id)

      assert {:ok, _resolved} = Incidents.resolve(actor(owner), project.id, high.id)
      refute Incidents.blocking_proposal?(proposal_id)
    end
  end

  describe "resolve/4" do
    test "owners and granted approvers may resolve; viewers and plain trusted may not" do
      owner = Ecto.UUID.generate()
      trusted = Ecto.UUID.generate()
      approver = Ecto.UUID.generate()
      viewer = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      membership(project, trusted, :trusted)
      membership(project, approver, :trusted, %{approver: true})
      membership(project, viewer, :viewer)
      node = node_fixture(project)

      incident = open_incident(project, node)

      assert Incidents.resolve(actor(viewer), project.id, incident.id) == {:error, :forbidden}

      assert Incidents.resolve(actor(trusted), project.id, incident.id) ==
               {:error, :forbidden}

      assert {:ok, resolved} = Incidents.resolve(actor(approver), project.id, incident.id)
      assert resolved.status == :resolved
      assert resolved.resolved_by == approver
      assert %DateTime{} = resolved.resolved_at
    end

    test "resolving twice is idempotent" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)
      incident = open_incident(project, node)

      assert {:ok, resolved} = Incidents.resolve(actor(owner), project.id, incident.id)
      assert {:ok, again} = Incidents.resolve(actor(owner), project.id, incident.id)
      assert again.id == resolved.id
      assert again.resolved_at == resolved.resolved_at
      assert again.resolved_by == resolved.resolved_by
    end

    test "a failed verification leaves the incident open" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)
      incident = open_incident(project, node)

      assert Incidents.resolve(actor(owner), project.id, incident.id,
               verify: fn _incident -> {:error, :still_risky} end
             ) == {:error, :still_risky}

      assert Incidents.blocking_node?(project.id, node.id)
      assert Repo.get!(Incident, incident.id).status == :open
    end

    test "re-resolving a resolved incident skips verification" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)
      incident = open_incident(project, node)

      assert {:ok, resolved} = Incidents.resolve(actor(owner), project.id, incident.id)

      assert {:ok, again} =
               Incidents.resolve(actor(owner), project.id, incident.id,
                 verify: fn _incident -> flunk("verification must not run twice") end
               )

      assert again.resolved_at == resolved.resolved_at
    end

    test "unknown or wrong-project incidents are not found" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      other = project(Ecto.UUID.generate())
      membership(project, owner, :owner)
      membership(other, owner, :owner)
      node = node_fixture(project)
      incident = open_incident(project, node)

      assert Incidents.resolve(actor(owner), other.id, incident.id) == {:error, :not_found}

      assert Incidents.resolve(actor(owner), project.id, Ecto.UUID.generate()) ==
               {:error, :not_found}
    end

    test "false-positive resolution records the outcome and skips risk verification" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)

      node =
        node_with_snapshot(project, %{"config.txt" => "token: #{github_token()}\n"})

      incident = open_incident(project, node)

      assert {:ok, resolved} =
               Incidents.resolve(actor(owner), project.id, incident.id,
                 resolution: :false_positive,
                 verify: fn _incident -> flunk("false-positive override must skip verify") end
               )

      assert resolved.status == :resolved
      assert resolved.resolution == :false_positive
      assert resolved.resolved_by == owner
      assert is_binary(resolved.resolution_meta["scan_fingerprint"])

      assert {:ok, again} = Incidents.resolve(actor(owner), project.id, incident.id)
      assert again.resolution == :false_positive
    end

    test "false-positive resolution is refused for non-disregardable incidents" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_with_snapshot(project, %{"config.txt" => "token: #{github_token()}\n"})

      {:ok, high} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :missing_objects,
          severity: :high,
          title: "Missing objects",
          details: %{stage: :push_scan, reason: :missing_object}
        })

      {:ok, project_wide} =
        Incidents.open(%{
          project_id: project.id,
          kind: :scan_incomplete,
          severity: :critical,
          title: "Project scan incomplete",
          details: %{reason: :too_many_files}
        })

      assert Incidents.resolve(actor(owner), project.id, high.id, resolution: :false_positive) ==
               {:error, :not_disregardable}

      assert Incidents.resolve(
               actor(owner),
               project.id,
               project_wide.id,
               resolution: :false_positive
             ) == {:error, :not_disregardable}

      assert Repo.get!(Incident, high.id).status == :open
      assert Repo.get!(Incident, project_wide.id).status == :open
    end

    test "invalid resolutions are refused" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)
      incident = open_incident(project, node)

      assert Incidents.resolve(actor(owner), project.id, incident.id, resolution: :bogus) ==
               {:error, :invalid_resolution}
    end
  end

  describe "get/3 and comments" do
    test "owners and granted approvers can read and add comments; others cannot" do
      owner = Ecto.UUID.generate()
      approver = Ecto.UUID.generate()
      trusted = Ecto.UUID.generate()
      viewer = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      membership(project, approver, :trusted, %{approver: true})
      membership(project, trusted, :trusted)
      membership(project, viewer, :viewer)
      node = node_fixture(project)
      incident = open_incident(project, node)
      Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

      assert {:ok, fetched} = Incidents.get(actor(approver), project.id, incident.id)
      assert fetched.id == incident.id
      assert Incidents.get(actor(viewer), project.id, incident.id) == {:error, :forbidden}
      assert Incidents.get(actor(trusted), project.id, incident.id) == {:error, :forbidden}

      assert {:ok, first} =
               Incidents.add_comment(actor(owner), project.id, incident.id, "  Is this fake?  ")

      assert first.body == "Is this fake?"
      assert first.author_id == owner

      assert_receive {:incident_comment_added, project_id, incident_id, comment_id}
      assert project_id == project.id
      assert incident_id == incident.id
      assert comment_id == first.id

      assert {:ok, second} =
               Incidents.add_comment(
                 actor(approver),
                 project.id,
                 incident.id,
                 "Probably a fixture."
               )

      assert {:ok, comments} = Incidents.list_comments(actor(approver), project.id, incident.id)
      assert Enum.map(comments, & &1.id) == [first.id, second.id]

      assert Incidents.add_comment(actor(viewer), project.id, incident.id, "nope") ==
               {:error, :forbidden}

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Incidents.add_comment(actor(owner), project.id, incident.id, "   ")

      too_long = String.duplicate("a", Cadence.Server.IncidentComment.max_body_length() + 1)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Incidents.add_comment(actor(owner), project.id, incident.id, too_long)
    end
  end

  describe "false-positive clearance" do
    test "a node is cleared only when every critical incident kind is false positive" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)

      node =
        node_with_snapshot(project, %{"config.txt" => "token: #{github_token()}\n"})

      {:ok, secret} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected",
          details: %{stage: :push_scan, patterns: [:generic_assignment]}
        })

      refute Incidents.node_false_positive_clearance?(project.id, node.id)

      assert {:ok, _resolved} =
               Incidents.resolve(actor(owner), project.id, secret.id, resolution: :false_positive)

      assert Incidents.node_false_positive_clearance?(project.id, node.id)

      {:ok, scan} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :scan_incomplete,
          severity: :critical,
          title: "Push scan incomplete",
          details: %{stage: :push_scan, reason: :too_many_files}
        })

      refute Incidents.node_false_positive_clearance?(project.id, node.id)

      assert {:ok, _resolved} =
               Incidents.resolve(actor(owner), project.id, scan.id, resolution: :false_positive)

      assert Incidents.node_false_positive_clearance?(project.id, node.id)

      # A later confirmed incident takes precedence.
      {:ok, later} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected again",
          details: %{stage: :push_scan, patterns: [:github_token]}
        })

      assert {:ok, _resolved} = Incidents.resolve(actor(owner), project.id, later.id)
      refute Incidents.node_false_positive_clearance?(project.id, node.id)
    end

    test "clearance expires when current evidence no longer matches the review fingerprint" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)

      old_files = %{"config.txt" => "token: #{github_token()}\n", "keep.txt" => "old\n"}

      new_files = %{
        "config.txt" => "first\nsecond\ntoken: #{github_token()}\n",
        "keep.txt" => "new\n"
      }

      node = node_with_snapshot(project, old_files)
      replacement_sha = snapshot(project, new_files, "replacement")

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
               Incidents.resolve(actor(owner), project.id, incident.id,
                 resolution: :false_positive
               )

      assert Incidents.node_false_positive_clearance?(project.id, node.id)

      node
      |> Ecto.Changeset.change(git_commit_sha: replacement_sha)
      |> Repo.update!()

      refute Incidents.node_false_positive_clearance?(project.id, node.id)
    end

    test "over-cap scan_incomplete clearance releases quarantine until caps reveal a risky scan" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)

      node =
        node_with_snapshot(project, %{
          "config.txt" => "token: #{github_token()}\n",
          "keep.txt" => "clean\n"
        })

      put_scan_config(:scan_max_files, 1)

      {:ok, scan} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :scan_incomplete,
          severity: :critical,
          title: "Push scan incomplete",
          details: %{stage: :push_scan, reason: :too_many_files}
        })

      assert {:ok, _resolved} =
               Incidents.resolve(actor(owner), project.id, scan.id, resolution: :false_positive)

      assert Incidents.node_false_positive_clearance?(project.id, node.id)
      # The scan still overflows the cap, but clearance releases quarantine.
      assert Portfolio.quarantine_status_with_source(project, node) == {:ok, :ok}
      assert Portfolio.quarantine_status(project, node) == :ok

      put_scan_config(:scan_max_files, 10_000)

      refute Incidents.node_false_positive_clearance?(project.id, node.id)
      assert Portfolio.quarantine_status(project, node) == :quarantined
    end

    test "proposal clearance follows the same latest-resolution rule" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      parent = node_with_snapshot(project, %{"config.txt" => "token: none\n"})

      result =
        snapshot_tree(project, %{"config.txt" => "token: #{github_token()}\n"}, "secret result")

      proposal =
        meld_proposal(project, owner, [parent, node_with_snapshot(project, %{})], result)

      {:ok, incident} =
        Incidents.open(%{
          project_id: project.id,
          proposal_id: proposal.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected in meld result",
          details: %{patterns: [:github_token]}
        })

      refute Incidents.proposal_false_positive_clearance?(project.id, proposal.id)

      assert {:ok, _resolved} =
               Incidents.resolve(actor(owner), project.id, incident.id,
                 resolution: :false_positive
               )

      assert Incidents.proposal_false_positive_clearance?(project.id, proposal.id)
    end
  end

  describe "resolve_automatically/1" do
    test "resolves without a deciding actor and broadcasts once" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      node = node_fixture(project)
      incident = open_incident(project, node)
      Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

      assert {:ok, resolved} = Incidents.resolve_automatically(incident)
      assert resolved.status == :resolved
      assert is_nil(resolved.resolved_by)
      assert %DateTime{} = resolved.resolved_at
      refute Incidents.blocking_node?(project.id, node.id)

      assert_receive {:incidents_changed, project_id, incident_id, _proposal_id, _node_id}
      assert project_id == project.id
      assert incident_id == incident.id

      assert {:ok, again} = Incidents.resolve_automatically(incident)
      assert again.resolved_at == resolved.resolved_at
      refute_receive {:incidents_changed, _project_id, _incident_id, _proposal_id, _node_id}
    end

    test "returns not_found for a missing incident" do
      assert {:error, :not_found} =
               Incidents.resolve_automatically(%Incident{
                 id: Ecto.UUID.generate(),
                 project_id: Ecto.UUID.generate()
               })
    end
  end

  describe "broadcasts" do
    test "a new incident broadcasts its ids on the project topic" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)

      Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

      assert {:ok, incident} =
               Incidents.open(%{
                 project_id: project.id,
                 node_id: node.id,
                 kind: :secret_detected,
                 severity: :critical,
                 title: "Secret detected",
                 details: %{patterns: [:github_token]}
               })

      assert_receive {:incidents_changed, project_id, incident_id, proposal_id, node_id}
      assert project_id == project.id
      assert incident_id == incident.id
      assert is_nil(proposal_id)
      assert node_id == node.id
    end

    test "a duplicate open sends no second event" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)

      attrs = %{
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        title: "Secret detected",
        details: %{patterns: [:github_token]}
      }

      Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

      assert {:ok, first} = Incidents.open(attrs)
      assert_receive {:incidents_changed, _project_id, first_id, _proposal_id, _node_id}
      assert first_id == first.id

      assert {:ok, second} = Incidents.open(attrs)
      assert second.id == first.id
      refute_receive {:incidents_changed, _project_id, _incident_id, _proposal_id, _node_id}
    end

    test "resolving an open incident broadcasts once; re-resolving is silent" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)
      incident = open_incident(project, node)

      Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

      assert {:ok, _resolved} = Incidents.resolve(actor(owner), project.id, incident.id)

      assert_receive {:incidents_changed, project_id, incident_id, _proposal_id, _node_id}
      assert project_id == project.id
      assert incident_id == incident.id

      assert {:ok, _again} = Incidents.resolve(actor(owner), project.id, incident.id)
      refute_receive {:incidents_changed, _project_id, _incident_id, _proposal_id, _node_id}
    end

    test "a failed verification broadcasts nothing" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)
      incident = open_incident(project, node)

      Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

      assert Incidents.resolve(actor(owner), project.id, incident.id,
               verify: fn _incident -> {:error, :still_risky} end
             ) == {:error, :still_risky}

      refute_receive {:incidents_changed, _project_id, _incident_id, _proposal_id, _node_id}
    end

    test "a subscriber only receives its own project's events" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      other = project(owner)
      membership(project, owner, :owner)
      membership(other, owner, :owner)
      other_node = node_fixture(other)

      Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

      assert {:ok, _incident} =
               Incidents.open(%{
                 project_id: other.id,
                 node_id: other_node.id,
                 kind: :secret_detected,
                 severity: :critical,
                 title: "Secret detected",
                 details: %{patterns: [:github_token]}
               })

      refute_receive {:incidents_changed, _project_id, _incident_id, _proposal_id, _node_id}
    end

    test "the write succeeds even when broadcasting is unavailable" do
      owner = Ecto.UUID.generate()
      project = project(owner)
      membership(project, owner, :owner)
      node = node_fixture(project)

      :ok = Supervisor.terminate_child(Cadence.Server.Supervisor, Phoenix.PubSub.Supervisor)
      on_exit(fn -> restart_pubsub() end)

      assert {:ok, incident} =
               Incidents.open(%{
                 project_id: project.id,
                 node_id: node.id,
                 kind: :secret_detected,
                 severity: :critical,
                 title: "Secret detected",
                 details: %{patterns: [:github_token]}
               })

      assert Repo.get!(Incident, incident.id).status == :open
    end
  end

  defp put_scan_config(key, value) do
    previous = Application.get_env(:cadence_server, key)
    Application.put_env(:cadence_server, key, value)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:cadence_server, key),
        else: Application.put_env(:cadence_server, key, previous)
    end)
  end

  defp restart_pubsub do
    case Supervisor.restart_child(Cadence.Server.Supervisor, Phoenix.PubSub.Supervisor) do
      {:ok, _pid} -> :ok
      {:error, :running} -> :ok
    end
  end

  defp open_incident(project, node) do
    {:ok, incident} =
      Incidents.open(%{
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        title: "Secret detected",
        details: %{patterns: [:github_token]}
      })

    incident
  end

  defp actor(user_id), do: %{id: user_id}
end

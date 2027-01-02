defmodule Cadence.ServerWeb.IncidentLiveTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Cadence.ServerFixtures
  import Phoenix.LiveViewTest

  alias Cadence.Server.{Incidents, Portfolio, ProposalView, Repo}
  alias Cadence.Server.Accounts.User

  setup do
    owner = seed_user("incident-owner@example.com", "Olive Owner")
    project = project(owner.id, %{name: "Incident Demo", slug: "incident-demo"})
    membership(project, owner.id, :owner)
    token = Cadence.ServerFixtures.github_token()

    node =
      node_with_snapshot(
        project,
        %{
          "README.md" => "# Incident\n",
          "config.txt" => "before\ntoken: #{token}\nafter\n"
        },
        %{message: "secret node"}
      )

    {:ok, incident} =
      Incidents.open(%{
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        title: "Secret detected in pushed snapshot",
        details: %{stage: :push_scan, patterns: [:github_token], sensitive_paths: 0}
      })

    %{owner: owner, project: project, node: node, token: token, incident: incident}
  end

  describe "authorization" do
    test "only owners and granted approvers can open incident review", %{
      conn: conn,
      owner: owner,
      project: project,
      incident: incident
    } do
      viewer = seed_user("incident-viewer@example.com", "Vic Viewer")
      membership(project, viewer.id, :viewer)
      trusted = seed_user("incident-trusted@example.com", "Tess Trusted")
      membership(project, trusted.id, :trusted)
      approver = seed_user("incident-approver@example.com", "Ada Approver")
      membership(project, approver.id, :trusted, %{approver: true})

      assert {:error, {:live_redirect, %{to: "/p/incident-demo"}}} =
               live(conn, "/p/incident-demo/incidents/#{incident.id}")

      for user <- [viewer, trusted] do
        assert {:error, {:live_redirect, %{to: "/p/incident-demo"}}} =
                 live(signed_conn(conn, user), "/p/incident-demo/incidents/#{incident.id}")
      end

      {:ok, _owner_view, _html} =
        live(
          signed_conn(conn, owner),
          "/p/incident-demo/incidents/#{incident.id}"
        )

      {:ok, approver_view, _html} =
        live(
          signed_conn(conn, approver),
          "/p/incident-demo/incidents/#{incident.id}"
        )

      assert render_async(approver_view) =~ "Secret detected in pushed snapshot"
    end
  end

  describe "evidence" do
    test "shows highlighted redacted code and toggles raw reveal", %{
      conn: conn,
      owner: owner,
      incident: incident,
      token: token
    } do
      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      html = render_async(view)

      assert html =~ "Flagged content"
      assert html =~ "config.txt"
      assert html =~ "incident-hit"
      assert html =~ "[REDACTED]"
      assert html =~ "Some values were redacted for security."
      refute html =~ token

      render_click(view, "toggle_raw")
      raw = render_async(view)
      assert raw =~ "Raw view — unfiltered content."
      refute raw =~ "Reveal raw values"
      assert raw =~ "Hide raw values"
      assert raw =~ token

      render_click(view, "toggle_raw")
      hidden = render_async(view)
      refute hidden =~ token
      assert hidden =~ "[REDACTED]"
      assert hidden =~ "Reveal raw values"
    end

    test "shows the disregard action only for critical findings", %{
      conn: conn,
      owner: owner,
      project: project
    } do
      node = node_with_snapshot(project, %{"README.md" => "# Clean\n"})

      {:ok, high} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :missing_objects,
          severity: :high,
          title: "Missing objects",
          details: %{stage: :push_scan, reason: :missing_object}
        })

      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{high.id}")

      html = render_async(view)
      assert html =~ "Acknowledge"
      refute html =~ "Disregard as false positive"
    end
  end

  describe "discussion" do
    test "adds comments, shows authors, and broadcasts live updates", %{
      conn: conn,
      owner: owner,
      incident: incident
    } do
      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      assert render_async(view) =~ "No comments yet."

      {:ok, other_view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      render_async(other_view)

      posted =
        view
        |> form("form.comment-form", %{"body" => "Looks like a test fixture."})
        |> render_submit()

      assert posted =~ "Comment added."
      assert render_async(view) =~ "Looks like a test fixture."
      assert render_async(view) =~ "incident-owner@example.com"
      assert render_async(other_view) =~ "Looks like a test fixture."

      {:ok, comments} = Incidents.list_comments(%{id: owner.id}, incident.project_id, incident.id)
      assert [comment] = comments
      assert comment.body == "Looks like a test fixture."
      assert comment.author_id == owner.id
    end

    test "rejects a blank comment without crashing", %{
      conn: conn,
      owner: owner,
      incident: incident
    } do
      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      render_async(view)

      html =
        view
        |> form("form.comment-form", %{"body" => "   "})
        |> render_submit()

      assert html =~ "Comments must be non-blank"
    end
  end

  describe "decisions" do
    test "confirming a finding keeps the node quarantined", %{
      conn: conn,
      owner: owner,
      project: project,
      node: node,
      incident: incident
    } do
      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      render_async(view)
      html = view |> element("button", "Confirm finding") |> render_click()
      html = render_async(view) |> then(fn _ -> html end)
      assert html =~ "Incident resolved."

      stored = Repo.get!(Cadence.Server.Incident, incident.id)
      assert stored.status == :resolved
      assert stored.resolution == :acknowledged
      assert stored.resolved_by == owner.id
      assert Portfolio.quarantine_status(project, node) == :quarantined
    end

    test "disregarding all flags releases the node from quarantine but keeps redaction", %{
      conn: conn,
      owner: owner,
      project: project,
      node: node,
      incident: incident,
      token: token
    } do
      {:ok, scan_incident} =
        Incidents.open(%{
          project_id: project.id,
          node_id: node.id,
          kind: :scan_incomplete,
          severity: :critical,
          title: "Push scan incomplete",
          details: %{stage: :push_scan, reason: :too_many_files}
        })

      assert Portfolio.quarantine_status(project, node) == :quarantined

      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      render_async(view)
      html = view |> element("button", "Disregard as false positive") |> render_click()
      html = render_async(view) |> then(fn _ -> html end)
      assert html =~ "Incident disregarded as a false positive."

      stored = Repo.get!(Cadence.Server.Incident, incident.id)
      assert stored.status == :resolved
      assert stored.resolution == :false_positive
      assert stored.resolved_by == owner.id

      # One critical flag (scan_incomplete) still blocks the node.
      assert Portfolio.quarantine_status(project, node) == :quarantined

      {:ok, scan_view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{scan_incident.id}")

      render_async(scan_view)
      scan_view |> element("button", "Disregard as false positive") |> render_click()

      assert Repo.get!(Cadence.Server.Incident, scan_incident.id).resolution == :false_positive
      assert Portfolio.quarantine_status(project, node) == :ok

      assert {:ok, file} = Portfolio.read_file(project, node, "config.txt")
      assert file.redacted?
      assert file.content =~ "[REDACTED]"
      refute file.content =~ token
    end

    test "a resolved incident remains readable with its decision", %{
      conn: conn,
      owner: owner,
      incident: incident
    } do
      {:ok, _resolved} =
        Incidents.resolve(%{id: owner.id}, incident.project_id, incident.id,
          resolution: :false_positive
        )

      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      html = render_async(view)
      assert html =~ "resolved as false positive"
      refute html =~ "Disregard as false positive"
      refute html =~ "Confirm finding"
      assert html =~ "Discussion"
    end

    test "a proposal false-positive disregard releases its result quarantine", %{
      conn: conn,
      owner: owner,
      project: project,
      token: token
    } do
      parent = node_with_snapshot(project, %{"config.txt" => "token: none\n"})

      result =
        snapshot_tree(project, %{"config.txt" => "token: #{token}\n"}, "secret result")

      proposal =
        meld_proposal(project, owner.id, [parent, node_with_snapshot(project, %{})], result)

      {:ok, incident} =
        Incidents.open(%{
          project_id: project.id,
          proposal_id: proposal.id,
          kind: :secret_detected,
          severity: :critical,
          title: "Secret detected in meld result",
          details: %{patterns: [:github_token]}
        })

      assert {:ok, %{quarantined?: true}} = ProposalView.result(project, proposal)

      {:ok, view, _html} =
        live(signed_conn(conn, owner), "/p/incident-demo/incidents/#{incident.id}")

      html = render_async(view)
      assert html =~ "config.txt"
      assert html =~ "[REDACTED]"
      refute html =~ token

      view |> element("button", "Disregard as false positive") |> render_click()

      assert Repo.get!(Cadence.Server.Incident, incident.id).resolution == :false_positive
      assert {:ok, %{quarantined?: false}} = ProposalView.result(project, proposal)

      assert {:ok, diffs} = ProposalView.review_diffs(project, proposal)
      refute inspect(diffs) =~ token
      assert inspect(diffs) =~ "[REDACTED]"
    end
  end

  test "a revoked approver cannot post a comment or decide", %{
    conn: conn,
    project: project,
    incident: incident
  } do
    approver =
      seed_user("incident-revoked@example.com", "Revoked Approver")

    membership(project, approver.id, :trusted, %{approver: true})

    {:ok, view, _html} =
      live(signed_conn(conn, approver), "/p/incident-demo/incidents/#{incident.id}")

    assert render_async(view) =~ "Disregard as false positive"

    approver
    |> then(&Repo.get_by!(Cadence.Shared.Membership, project_id: project.id, user_id: &1.id))
    |> Ecto.Changeset.change(approver: false)
    |> Repo.update!()

    refused =
      view
      |> form("form.comment-form", %{"body" => "Still deciding"})
      |> render_submit()

    assert refused =~ "Only the project owner or a granted approver may comment."
    assert Repo.get!(Cadence.Server.Incident, incident.id).status == :open
    assert Repo.aggregate(Cadence.Server.IncidentComment, :count) == 0

    refused = render_click(view, "resolve")
    assert refused =~ "Only the project owner or a granted approver may decide incidents."
    assert Repo.get!(Cadence.Server.Incident, incident.id).status == :open
  end

  test "an unknown incident renders a not-found state", %{
    conn: conn,
    owner: owner
  } do
    {:ok, view, _html} =
      live(
        signed_conn(conn, owner),
        "/p/incident-demo/incidents/#{Ecto.UUID.generate()}"
      )

    assert render_async(view) =~ "Incident not found"
  end

  defp seed_user(email, name), do: Ash.Seed.seed!(User, %{email: email, name: name})

  defp signed_conn(conn, user) do
    conn = init_test_session(conn, %{})
    {conn, _session} = Cadence.ServerWeb.UserAuth.log_in(conn, user)
    conn
  end
end

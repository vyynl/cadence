defmodule Cadence.Server.ProjectAdminTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Cadence.Server.{
    ActionRun,
    DeletedProject,
    Incident,
    IncidentComment,
    ProjectAdmin,
    ProjectGit,
    Proposal,
    Repo
  }

  alias Cadence.Shared.{Membership, Node, Project}

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  test "sets a node's pinned flag" do
    project = insert_project()
    node = insert_node(project)

    assert {:ok, updated} = ProjectAdmin.set_pinned(project.id, node.id, true)
    assert updated.pinned
    assert Repo.get!(Node, node.id).pinned

    assert {:ok, updated} = ProjectAdmin.set_pinned(project.id, node.id, false)
    refute updated.pinned
  end

  test "pinning and unpinning bump the pull cursor; a no-op does not" do
    project = insert_project()
    node = insert_node(project)
    original = seq(node.id)

    assert {:ok, _pinned} = ProjectAdmin.set_pinned(project.id, node.id, true)
    pinned_seq = seq(node.id)
    assert pinned_seq > original

    assert {:ok, _again} = ProjectAdmin.set_pinned(project.id, node.id, true)
    assert seq(node.id) == pinned_seq

    assert {:ok, _unpinned} = ProjectAdmin.set_pinned(project.id, node.id, false)
    assert seq(node.id) > pinned_seq
  end

  test "updates and clears a project primer through the project changeset" do
    project = insert_project()

    assert {:ok, updated} = ProjectAdmin.update_primer(project.id, "  A short\n primer. ")
    assert updated.description == "A short primer."
    assert Repo.get!(Project, project.id).description == "A short primer."

    assert {:ok, cleared} = ProjectAdmin.update_primer(project.id, "   ")
    assert cleared.description == nil

    assert {:error, %Ecto.Changeset{}} =
             ProjectAdmin.update_primer(project.id, String.duplicate("a", 241))

    assert ProjectAdmin.update_primer("not-an-id", "primer") == {:error, :not_found}
  end

  test "stars and unstars a project" do
    project = insert_project()

    assert {:ok, starred} = ProjectAdmin.set_starred(project.id, true)
    assert starred.starred
    assert Repo.get!(Project, project.id).starred

    assert {:ok, unstarred} = ProjectAdmin.set_starred(project.id, false)
    refute unstarred.starred
    refute Repo.get!(Project, project.id).starred

    assert ProjectAdmin.set_starred(project.id, :yes) == {:error, :not_found}
    assert ProjectAdmin.set_starred("not-an-id", true) == {:error, :not_found}
  end

  test "sets a project's visibility and rejects invalid values" do
    project = insert_project()

    assert {:ok, private} = ProjectAdmin.set_visibility(project.id, :private)
    assert private.visibility == :private
    assert Repo.get!(Project, project.id).visibility == :private

    assert {:ok, public} = ProjectAdmin.set_visibility(project.id, "public")
    assert public.visibility == :public

    assert ProjectAdmin.set_visibility(project.id, :secret) == {:error, :not_found}
    assert ProjectAdmin.set_visibility("not-an-id", :private) == {:error, :not_found}
  end

  test "deletes project-owned rows, tombstone, files, and broadcasts" do
    project = insert_project("delete-me")
    node = insert_node(project)
    owner_id = project.owner_id
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    %Membership{}
    |> Membership.changeset(%{user_id: owner_id, project_id: project.id, role: :owner})
    |> Repo.insert!()

    incident =
      Repo.insert!(%Incident{
        id: Ecto.UUID.generate(),
        project_id: project.id,
        node_id: node.id,
        kind: :secret_detected,
        severity: :critical,
        status: :open,
        title: "Secret",
        details: %{},
        created_at: now
      })

    Repo.insert!(%IncidentComment{
      id: Ecto.UUID.generate(),
      project_id: project.id,
      incident_id: incident.id,
      author_id: owner_id,
      body: "Reviewing this",
      created_at: now
    })

    Repo.insert!(%Proposal{
      id: Ecto.UUID.generate(),
      token: "delete-proposal-token",
      project_id: project.id,
      proposer_id: owner_id,
      kind: :promotion,
      target_node_id: node.id,
      status: :pending,
      created_at: now
    })

    run =
      Repo.insert!(%ActionRun{
        id: Ecto.UUID.generate(),
        project_id: project.id,
        node_id: node.id,
        user_id: owner_id,
        action_name: "run",
        command: "echo hi",
        status: :succeeded,
        created_at: now,
        updated_at: now
      })

    artifact_dir = Path.join(Cadence.Server.Actions.artifact_path(), run.id)
    volume_dir = Path.join(Cadence.Server.Actions.volume_path(), run.id)
    File.mkdir_p!(artifact_dir)
    File.mkdir_p!(volume_dir)
    File.write!(Path.join(volume_dir, "code.txt"), "x")

    store = ProjectGit.init(project.id)
    Cadence.Shared.GitStore.write_blob(store, "x")
    assert File.dir?(ProjectGit.path(project.id))

    Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")

    assert {:ok, deleted} = ProjectAdmin.delete_project(project.id, owner_id)
    assert deleted.id == project.id

    assert Repo.get(Project, project.id) == nil
    assert Repo.all(from(r in Node, where: r.project_id == ^project.id)) == []
    assert Repo.all(from(m in Membership, where: m.project_id == ^project.id)) == []
    assert Repo.all(from(i in Incident, where: i.project_id == ^project.id)) == []
    assert Repo.all(from(c in IncidentComment, where: c.project_id == ^project.id)) == []
    assert Repo.all(from(p in Proposal, where: p.project_id == ^project.id)) == []
    assert Repo.all(from(r in ActionRun, where: r.project_id == ^project.id)) == []

    assert %DeletedProject{deleted_by: ^owner_id} = Repo.get!(DeletedProject, project.id)
    refute File.exists?(ProjectGit.path(project.id))
    refute File.exists?(artifact_dir)
    refute File.exists?(volume_dir)
    assert_receive {:project_deleted, project_id} when project_id == project.id

    assert ProjectAdmin.delete_project(project.id) == {:error, :not_found}
  end

  test "rejects nodes outside the project and invalid flags" do
    project = insert_project()
    other = insert_project("other")
    node = insert_node(other)

    assert ProjectAdmin.set_pinned(project.id, node.id, true) == {:error, :not_found}
    assert ProjectAdmin.set_pinned(project.id, "bad-id", true) == {:error, :not_found}
    assert ProjectAdmin.set_pinned(project.id, node.id, :yes) == {:error, :not_found}
  end

  defp seq(node_id) do
    Repo.one(from(n in Node, where: n.id == ^node_id, select: fragment("seq")))
  end

  defp insert_project(slug \\ "admin") do
    %Project{}
    |> Project.changeset(%{
      name: "Admin",
      slug: slug,
      owner_id: Ecto.UUID.generate()
    })
    |> Repo.insert!()
  end

  defp insert_node(project) do
    %Node{}
    |> Node.changeset(%{
      project_id: project.id,
      git_commit_sha: String.duplicate("e", 40),
      created_by: project.owner_id,
      created_at: DateTime.utc_now(),
      docs_state: :pending,
      flags: [:"in-progress"],
      message: "node"
    })
    |> Repo.insert!()
  end
end

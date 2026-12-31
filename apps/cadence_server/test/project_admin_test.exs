defmodule Cadence.Server.ProjectAdminTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Cadence.Server.{ProjectAdmin, Repo}
  alias Cadence.Shared.{Node, Project}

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

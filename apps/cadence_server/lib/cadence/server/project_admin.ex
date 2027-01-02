defmodule Cadence.Server.ProjectAdmin do
  @moduledoc """
  Owner-level project mutations from the web UI.

  Authorization lives in the LiveView/controller boundary; this context only
  performs the validated database update.

  `pinned` is server-authoritative and mutable. An actual change bumps the
  node's pull cursor (`Cadence.Server.Sync.touch_node/1`) and wakes members'
  daemons (`Cadence.Server.SyncNotifier`), so daemons converge without a
  full re-pull (spec §10.3, §10.5). Setting the current value is a no-op.

  The cursor bump runs **after** the pin transaction commits: `nextval` values
  are not visible until commit, so bumping inside the transaction could hand
  out a sequence value below a cursor another pull already advanced past.
  Bumping afterwards guarantees the next pull sees the changed row.
  """

  import Ecto.Query

  require Logger

  alias Cadence.Server.{
    ActionRun,
    Actions,
    DeletedProject,
    Incident,
    IncidentComment,
    Portfolio,
    Proposal,
    ProposalCache,
    ProjectGit,
    Repo,
    SearchCache,
    Sync,
    SyncNotifier
  }

  alias Cadence.Shared.{Membership, Node, Project}

  @doc "Set a node's pinned flag, ensuring it belongs to the project."
  @spec set_pinned(Ecto.UUID.t() | String.t(), Ecto.UUID.t() | String.t(), boolean()) ::
          {:ok, Node.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def set_pinned(project_id, node_id, pinned) when is_boolean(pinned) do
    case Portfolio.node_for_project(project_id, node_id) do
      nil ->
        {:error, :not_found}

      _node ->
        result =
          Repo.transaction(fn ->
            locked =
              Repo.one(
                from(n in Node,
                  where: n.project_id == ^project_id and n.id == ^node_id,
                  lock: "FOR UPDATE"
                )
              ) || Repo.rollback(:not_found)

            if locked.pinned == pinned do
              {locked, false}
            else
              case locked |> Ecto.Changeset.change(pinned: pinned) |> Repo.update() do
                {:ok, updated} -> {updated, true}
                {:error, changeset} -> Repo.rollback(changeset)
              end
            end
          end)

        finish(result)
    end
  end

  def set_pinned(_project_id, _node_id, _pinned), do: {:error, :not_found}

  @doc """
  Update a project's short primer/description.

  The project changeset normalizes whitespace and enforces the 240-character
  limit; callers own the role check.
  """
  @spec update_primer(Ecto.UUID.t() | String.t(), String.t() | nil) ::
          {:ok, Project.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def update_primer(project_id, description) do
    with {:ok, id} <- Ecto.UUID.cast(project_id),
         %Project{} = project <- Repo.get(Project, id) do
      project
      |> Project.changeset(%{description: description})
      |> Repo.update()
    else
      _other -> {:error, :not_found}
    end
  end

  @doc "Star or unstar a project in the dashboard Spotlight (site-admin UI)."
  @spec set_starred(Ecto.UUID.t() | String.t(), boolean()) ::
          {:ok, Project.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def set_starred(project_id, starred) when is_boolean(starred) do
    with {:ok, id} <- Ecto.UUID.cast(project_id),
         %Project{} = project <- Repo.get(Project, id) do
      project
      |> Project.changeset(%{starred: starred})
      |> Repo.update()
    else
      _other -> {:error, :not_found}
    end
  end

  def set_starred(_project_id, _starred), do: {:error, :not_found}

  @doc "Set a project's visibility (`:public` or `:private`)."
  @spec set_visibility(Ecto.UUID.t() | String.t(), :public | :private | String.t()) ::
          {:ok, Project.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def set_visibility(project_id, visibility) do
    with {:ok, id} <- Ecto.UUID.cast(project_id),
         %Project{} = project <- Repo.get(Project, id),
         {:ok, visibility} <- normalize_visibility(visibility) do
      project
      |> Project.changeset(%{visibility: visibility})
      |> Repo.update()
    else
      _other -> {:error, :not_found}
    end
  end

  defp normalize_visibility(visibility) when visibility in [:public, :private],
    do: {:ok, visibility}

  defp normalize_visibility("public"), do: {:ok, :public}
  defp normalize_visibility("private"), do: {:ok, :private}
  defp normalize_visibility(_visibility), do: :error

  @doc """
  Permanently delete a project and all of its project-owned rows, then clean up
  its files, caches, and broadcast the deletion.

  A tombstone row records the deleted project ID so a daemon still holding the
  old local project cannot silently re-provision it. The slug is freed for a
  fresh project ID. Filesystem cleanup is best-effort after the transaction
  commits so a missing file cannot turn a successful row deletion into an
  error.
  """
  @spec delete_project(Ecto.UUID.t() | String.t(), Ecto.UUID.t() | String.t() | nil) ::
          {:ok, Project.t()} | {:error, :not_found | term()}
  def delete_project(project_id, deleted_by \\ nil) do
    with {:ok, id} <- Ecto.UUID.cast(project_id) do
      result =
        Repo.transaction(fn ->
          case Repo.one(from(p in Project, where: p.id == ^id, lock: "FOR UPDATE")) do
            nil ->
              Repo.rollback(:not_found)

            %Project{} = project ->
              run_ids = Repo.all(from(r in ActionRun, where: r.project_id == ^id, select: r.id))

              tombstone = %DeletedProject{
                project_id: id,
                deleted_at: DateTime.utc_now() |> DateTime.truncate(:microsecond),
                deleted_by: cast_uuid(deleted_by)
              }

              Repo.insert!(tombstone, on_conflict: :nothing)
              Repo.delete_all(from(r in ActionRun, where: r.project_id == ^id))
              Repo.delete_all(from(c in IncidentComment, where: c.project_id == ^id))
              Repo.delete_all(from(i in Incident, where: i.project_id == ^id))
              Repo.delete_all(from(p in Proposal, where: p.project_id == ^id))
              Repo.delete_all(from(n in Node, where: n.project_id == ^id))
              Repo.delete_all(from(m in Membership, where: m.project_id == ^id))
              Repo.delete!(project)
              {project, run_ids}
          end
        end)

      case result do
        {:ok, {project, run_ids}} ->
          cleanup_project_storage(id, run_ids)
          SearchCache.clear()
          ProposalCache.clear()
          broadcast_deleted(id)
          {:ok, project}

        {:error, :not_found} ->
          {:error, :not_found}

        {:error, reason} ->
          {:error, reason}
      end
    else
      :error -> {:error, :not_found}
    end
  end

  defp cast_uuid(nil), do: nil

  defp cast_uuid(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp cleanup_project_storage(project_id, run_ids) do
    _ = File.rm_rf(ProjectGit.path(project_id))

    Enum.each(run_ids, fn run_id ->
      _ = File.rm_rf(Path.join(Actions.artifact_path(), run_id))
      _ = File.rm_rf(Path.join(Actions.volume_path(), run_id))
    end)

    :ok
  rescue
    error ->
      Logger.warning("project deletion cleanup failed: #{inspect(error.__struct__)}")
      :ok
  end

  defp broadcast_deleted(project_id) do
    Phoenix.PubSub.broadcast(
      Cadence.Server.PubSub,
      "project:#{project_id}",
      {:project_deleted, project_id}
    )

    :ok
  rescue
    error ->
      Logger.warning("project deletion broadcast failed: #{inspect(error.__struct__)}")
      :ok
  catch
    kind, _reason ->
      Logger.warning("project deletion broadcast failed: #{inspect(kind)}")
      :ok
  end

  defp finish({:ok, {node, false}}), do: {:ok, node}

  defp finish({:ok, {node, true}}) do
    # Committed already; a failed bump must not turn a successful pin into an
    # error. Convergence catches up on the next change or poll.
    case Sync.touch_node(node.id) do
      :ok -> :ok
      {:error, reason} -> Logger.warning("pin cursor bump failed: #{inspect(reason)}")
    end

    SyncNotifier.project_changed(node.project_id)
    {:ok, node}
  end

  defp finish({:error, reason}), do: {:error, reason}
end

defmodule Cadence.Server.Projects do
  @moduledoc """
  Server-side project provisioning for daemons.

  A daemon registers its local project by ID (IDs are identity-mapped). The
  first caller becomes the owner; repeat calls from an existing `owner` or
  `trusted` member are idempotent. Project metadata is not overwritten after
  creation, except the monotonic union of daemon-reported `CAD_IGNORE`
  patterns (`ignore_patterns`) used for retroactive snapshot filtering.
  """

  import Ecto.Query

  alias Cadence.Server.{DeletedProject, Repo}
  alias Cadence.Shared.{Ignore, Membership, Project, UUID}

  @type user :: Ash.Resource.record()

  @doc """
  Provisions a project from a daemon payload.

  Accepts `%{"project" => %{"id", "name", "slug"}}` plus optional
  `"ignore_patterns"` (list of strings). Returns
  `{:ok, project, :created | :existing}` or `{:error, reason}`.
  """
  @spec provision(user(), map()) ::
          {:ok, Project.t(), :created | :existing} | {:error, term()}
  def provision(user, %{"project" => project}) when is_map(project) do
    with {:ok, project_id} <- UUID.cast(project["id"]),
         {:ok, name} <- required_string(project["name"]),
         {:ok, slug} <- required_string(project["slug"]),
         {:ok, ignore_patterns} <- parse_ignore_patterns(project) do
      case Repo.get(DeletedProject, project_id) do
        %DeletedProject{} ->
          {:error, :project_deleted}

        nil ->
          case Repo.get(Project, project_id) do
            nil -> create_project(user, project_id, name, slug, ignore_patterns)
            existing -> existing_project(user, existing, ignore_patterns)
          end
      end
    else
      :error -> {:error, :invalid_payload}
    end
  end

  def provision(_user, _params), do: {:error, :invalid_payload}

  defp parse_ignore_patterns(project) do
    case Map.fetch(project, "ignore_patterns") do
      :error ->
        {:ok, nil}

      {:ok, patterns} when is_list(patterns) ->
        if Enum.all?(patterns, &is_binary/1) do
          {:ok, Ignore.normalize(patterns)}
        else
          :error
        end

      {:ok, _other} ->
        :error
    end
  end

  defp create_project(user, project_id, name, slug, ignore_patterns) do
    if Repo.get_by(Project, slug: slug) do
      {:error, :project_conflict}
    else
      result =
        Repo.transaction(fn ->
          project =
            insert_project!(project_id, name, slug, ignore_patterns || [], user.id)

          insert_membership!(user.id, project.id, :owner)
          project
        end)

      case result do
        {:ok, project} -> {:ok, project, :created}
        {:error, %Ecto.Changeset{} = changeset} -> {:error, classify_changeset(changeset)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp existing_project(user, project, ignore_patterns) do
    case Repo.get_by(Membership, user_id: user.id, project_id: project.id) do
      %{role: role} when role in [:owner, :trusted] ->
        update_existing_project(project, ignore_patterns)

      %{role: :viewer} ->
        {:error, :forbidden}

      nil ->
        if project.owner_id == user.id do
          case insert_membership(user.id, project.id, :owner) do
            {:ok, _membership} -> update_existing_project(project, ignore_patterns)
            {:error, _changeset} -> {:error, :invalid_project}
          end
        else
          {:error, :project_conflict}
        end
    end
  end

  defp update_existing_project(project, nil), do: {:ok, project, :existing}

  defp update_existing_project(project, patterns) do
    result =
      Repo.transaction(fn ->
        locked =
          Repo.one(from(p in Project, where: p.id == ^project.id, lock: "FOR UPDATE")) ||
            Repo.rollback(:not_found)

        merged = Ignore.normalize_bounded((locked.ignore_patterns || []) ++ patterns)

        if merged == (locked.ignore_patterns || []) do
          locked
        else
          case locked |> Project.changeset(%{ignore_patterns: merged}) |> Repo.update() do
            {:ok, updated} -> updated
            {:error, _changeset} -> Repo.rollback(:invalid_project)
          end
        end
      end)

    case result do
      {:ok, updated} -> {:ok, updated, :existing}
      {:error, reason} -> {:error, reason}
    end
  end

  defp classify_changeset(%Ecto.Changeset{errors: errors}) do
    if Enum.any?(errors, fn
         {:slug, {"has already been taken", _opts}} -> true
         _ -> false
       end) do
      :project_conflict
    else
      :invalid_project
    end
  end

  defp insert_project!(project_id, name, slug, ignore_patterns, owner_id) do
    case %Project{}
         |> Project.changeset(%{
           id: project_id,
           name: name,
           slug: slug,
           ignore_patterns: ignore_patterns,
           owner_id: owner_id
         })
         |> Repo.insert() do
      {:ok, project} -> project
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp insert_membership!(user_id, project_id, role) do
    case insert_membership(user_id, project_id, role) do
      {:ok, membership} -> membership
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp insert_membership(user_id, project_id, role) do
    %Membership{}
    |> Membership.changeset(%{
      user_id: user_id,
      project_id: project_id,
      role: role
    })
    |> Repo.insert()
  end

  defp required_string(value) when is_binary(value) do
    case String.trim(value) do
      "" -> :error
      value -> {:ok, value}
    end
  end

  defp required_string(_value), do: :error
end

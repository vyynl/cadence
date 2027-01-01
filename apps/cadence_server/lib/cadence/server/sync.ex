defmodule Cadence.Server.Sync do
  @moduledoc """
  Server-side sync context: object import, node push, and cursor-based pull.

  Nodes keep the daemon's UUID as their cloud ID (identity mapping), which
  makes retries idempotent. Pushes are fail-fast and must be parents-first;
  melds remain server-side-only (spec §10.4, phase-2b plan §8).

  Newly inserted snapshots are scanned after the push transaction commits, so
  incidents never roll back a successful push and retries stay idempotent.
  Scanning is best-effort: see `Cadence.Server.NodeScans` (spec §6.7).
  """

  import Ecto.Query

  alias Cadence.Server.{Melds, NodeScans, ProjectGit, Repo, Storage, SyncNotifier}
  alias Cadence.Shared.{GitStore, Membership, Node, Project, UUID}
  alias Cadence.Shared.Sync.NodeCodec

  @writable_roles [:owner, :trusted]
  @default_max_push_parents 8

  @type user :: Ash.Resource.record()

  @doc """
  Push a batch of local nodes for one project.

  Returns the identity mappings on success. The caller must be an
  `:owner`/`:trusted` member; all nodes must belong to the same project.
  """
  @spec push_nodes(user(), map()) :: {:ok, %{mappings: [map()]}} | {:error, term()}
  def push_nodes(user, %{"nodes" => nodes}) when is_list(nodes) and nodes != [] do
    with {:ok, project_id} <- single_project(nodes),
         {:ok, role} <- authorize(user, project_id),
         {:ok, parsed} <- parse_nodes(nodes, project_id, user),
         {:ok, {mappings, created_nodes}} <-
           Repo.transaction(fn -> insert_nodes(parsed, project_id, role) end) do
      # Post-commit and best-effort: alerting must never fail the push.
      NodeScans.scan_nodes(project_id, created_nodes)
      broadcast(project_id, Enum.map(mappings, & &1.cloud_id))
      SyncNotifier.project_changed(project_id)
      # Storage maintenance is async and threshold-gated (spec §13 Phase 7b).
      Storage.maybe_repack(project_id)
      {:ok, %{mappings: mappings}}
    end
  end

  def push_nodes(_user, _params), do: {:error, :invalid_payload}

  @doc """
  Answers which of `shas` the project's object store already holds (spec §10.2,
  §10.6).

  The caller must be an `:owner`/`:trusted` member. Answers from loose files and
  pack indexes in one pass (`GitStore.present_shas/2`), not one lookup per SHA.
  Invalid SHAs are refused rather than silently reported absent; the request is
  capped by `CAD_SYNC_EXISTS_LIMIT`.
  """
  @spec objects_exist(user(), map()) :: {:ok, %{present: [String.t()]}} | {:error, term()}
  def objects_exist(user, %{"project_id" => project_id, "shas" => shas})
      when is_list(shas) do
    with {:ok, project_id} <- uuid(project_id),
         {:ok, _membership} <- authorize_membership(user, project_id),
         {:ok, shas} <- parse_shas(shas) do
      store = ProjectGit.open(project_id)
      {:ok, %{present: GitStore.present_shas(store, shas)}}
    end
  end

  def objects_exist(_user, _params), do: {:error, :invalid_payload}

  @doc """
  Imports a batch of complete Git objects or one chunk of an oversized object
  (spec §10.2, §10.6).

  Both shapes require an `:owner`/`:trusted` member. The batch shape validates
  and writes complete objects via `GitStore.import_objects/2`. The chunk shape
  stages numbered chunks under the project store and writes the object only
  once every chunk has arrived and the reassembled payload validates (SHA,
  type, structure, and `CAD_SYNC_MAX_OBJECT_BYTES`). Both shapes are
  content-addressed and therefore idempotent.
  """
  @spec upload_objects(user(), map()) :: {:ok, map()} | {:error, term()}
  def upload_objects(user, %{"project_id" => project_id, "objects" => objects})
      when is_list(objects) do
    with {:ok, project_id} <- uuid(project_id),
         {:ok, _membership} <- authorize_membership(user, project_id),
         {:ok, objects} <- NodeCodec.decode_objects(objects),
         :ok <- import_objects(ProjectGit.init(project_id), objects) do
      {:ok, %{stored: length(objects)}}
    end
  end

  def upload_objects(user, %{"project_id" => project_id} = params) do
    with {:ok, project_id} <- uuid(project_id),
         {:ok, _membership} <- authorize_membership(user, project_id),
         {:ok, chunk} <- parse_object_chunk(params) do
      import_object_chunk(ProjectGit.init(project_id), chunk)
    end
  end

  def upload_objects(_user, _params), do: {:error, :invalid_payload}

  @default_max_object_bytes 268_435_456
  @max_upload_chunks 100_000

  defp parse_object_chunk(params) do
    with {:ok, upload_id} <- chunk_upload_id(params["upload_id"]),
         {:ok, sha} <- chunk_sha(params["sha"]),
         {:ok, type} <- chunk_type(params["type"]),
         {:ok, index, total} <- chunk_range(params["index"], params["total"]),
         {:ok, data} <- chunk_data(params["data"]) do
      {:ok,
       %{
         upload_id: upload_id,
         sha: sha,
         type: type,
         index: index,
         total: total,
         data: data
       }}
    end
  end

  defp chunk_upload_id(upload_id) when is_binary(upload_id) do
    if Regex.match?(~r/^[0-9a-f]{32}$/, upload_id) do
      {:ok, upload_id}
    else
      {:error, :invalid_upload}
    end
  end

  defp chunk_upload_id(_upload_id), do: {:error, :invalid_upload}

  defp chunk_sha(sha) when is_binary(sha) do
    if valid_sha?(sha), do: {:ok, sha}, else: {:error, :invalid_sha}
  end

  defp chunk_sha(_sha), do: {:error, :invalid_sha}

  defp chunk_type(type) when is_binary(type) do
    case NodeCodec.decode_object_type(type) do
      {:ok, type} -> {:ok, type}
      {:error, _reason} -> {:error, :invalid_object_type}
    end
  end

  defp chunk_type(_type), do: {:error, :invalid_object_type}

  defp chunk_range(index, total)
       when is_integer(index) and is_integer(total) and index >= 0 and total >= 1 and
              total <= @max_upload_chunks and index < total do
    {:ok, index, total}
  end

  defp chunk_range(_index, _total), do: {:error, :invalid_upload}

  defp chunk_data(data) when is_binary(data) do
    case Base.decode64(data) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, :invalid_objects}
    end
  end

  defp chunk_data(_data), do: {:error, :invalid_objects}

  defp import_object_chunk(store, chunk) do
    if GitStore.has_object?(store, chunk.sha) do
      {:ok, %{stored: 0, complete: true}}
    else
      sha_dir = Path.join([store.home_dir, "objects", ".incoming", chunk.sha])
      upload_dir = Path.join(sha_dir, "#{chunk.upload_id}-#{chunk.total}")

      with :ok <- File.mkdir_p(upload_dir),
           :ok <- write_chunk(upload_dir, chunk.index, chunk.data) do
        if chunks_complete?(upload_dir, chunk.total) do
          assemble_object(store, sha_dir, upload_dir, chunk)
        else
          {:ok, %{stored: 0, complete: false}}
        end
      else
        {:error, _reason} -> {:error, :object_store_incomplete}
      end
    end
  end

  defp write_chunk(upload_dir, index, data) do
    tmp = Path.join(upload_dir, ".chunk-#{index}-#{System.unique_integer([:positive])}")

    with :ok <- File.write(tmp, data),
         :ok <- File.rename(tmp, Path.join(upload_dir, Integer.to_string(index))) do
      :ok
    else
      {:error, reason} ->
        _ = File.rm(tmp)
        {:error, reason}
    end
  end

  defp chunks_complete?(upload_dir, total) do
    case File.ls(upload_dir) do
      {:ok, files} ->
        present = MapSet.new(files)

        Enum.all?(0..(total - 1), fn index ->
          MapSet.member?(present, Integer.to_string(index))
        end)

      {:error, _reason} ->
        false
    end
  end

  defp assemble_object(store, sha_dir, upload_dir, chunk) do
    result =
      with :ok <- check_object_size(upload_dir, chunk.total),
           {:ok, data} <- read_chunks(upload_dir, chunk.total) do
        case GitStore.import_objects(store, [%{sha: chunk.sha, type: chunk.type, data: data}]) do
          :ok -> {:ok, %{stored: 1, complete: true}}
          {:error, reason} -> {:error, {:invalid_objects, reason}}
        end
      end

    _ = File.rm_rf(sha_dir)
    result
  end

  defp check_object_size(upload_dir, total) do
    size =
      Enum.reduce_while(0..(total - 1), 0, fn index, acc ->
        case File.stat(Path.join(upload_dir, Integer.to_string(index))) do
          {:ok, %File.Stat{size: size}} -> {:cont, acc + size}
          {:error, _reason} -> {:halt, :missing}
        end
      end)

    cond do
      size == :missing -> {:error, :invalid_upload}
      size > max_object_bytes() -> {:error, :object_too_large}
      true -> :ok
    end
  end

  defp read_chunks(upload_dir, total) do
    0..(total - 1)
    |> Enum.reduce_while({:ok, []}, fn index, {:ok, acc} ->
      case File.read(Path.join(upload_dir, Integer.to_string(index))) do
        {:ok, data} -> {:cont, {:ok, [data | acc]}}
        {:error, _reason} -> {:halt, {:error, :invalid_upload}}
      end
    end)
    |> case do
      {:ok, chunks} -> {:ok, chunks |> Enum.reverse() |> IO.iodata_to_binary()}
      {:error, reason} -> {:error, reason}
    end
  end

  defp max_object_bytes do
    case Application.get_env(:cadence_server, :sync_max_object_bytes) do
      limit when is_integer(limit) and limit > 0 -> limit
      _limit -> @default_max_object_bytes
    end
  end

  defp parse_shas(shas) do
    limit = Application.get_env(:cadence_server, :sync_exists_limit, 5_000)

    cond do
      length(shas) > limit -> {:error, :too_many_shas}
      Enum.all?(shas, &valid_sha?/1) -> {:ok, Enum.uniq(shas)}
      true -> {:error, :invalid_sha}
    end
  end

  defp valid_sha?(sha), do: is_binary(sha) and Regex.match?(~r/^[0-9a-f]{40}$/, sha)

  @doc """
  Requests a meld proposal for `parent_node_ids` (spec §6.5, §10.6).

  Synchronous: `Melds.propose/3` may call the meld model, so the caller's HTTP
  timeout must cover a model round trip. Authorization (`can_propose?/1`:
  owner or trusted) and parent validation live in `Melds.propose/3`. No node
  is created; the response is a pending proposal reference.
  """
  @spec union(user(), map()) :: {:ok, Cadence.Server.Proposal.t()} | {:error, term()}
  def union(user, %{"project_id" => project_id, "parent_node_ids" => parent_ids})
      when is_list(parent_ids) do
    with {:ok, project_id} <- uuid(project_id) do
      Melds.propose(user, project_id, parent_ids)
    end
  end

  def union(_user, _params), do: {:error, :invalid_payload}

  @doc """
  Pull nodes for a project after an integer cursor.

  Returns `%{nodes: [...], cursor: next_cursor, preferences: ...}`. Nodes include
  their reachable Git objects, base64-encoded for transport. Preferences are
  the caller's current per-project session state.
  """
  @spec pull_nodes(user(), String.t(), String.t() | nil) ::
          {:ok, %{nodes: [map()], cursor: String.t(), preferences: map()}}
          | {:error, term()}
  def pull_nodes(user, project_id, cursor) do
    with {:ok, project_id} <- uuid(project_id),
         {:ok, membership} <- authorize_membership(user, project_id),
         {:ok, since} <- parse_cursor(cursor) do
      limit = Application.get_env(:cadence_server, :sync_pull_limit, 100)
      store = ProjectGit.open(project_id)

      rows =
        Node
        |> where([n], n.project_id == ^project_id and fragment("seq") > ^since)
        |> order_by([n], asc: fragment("seq"))
        |> limit(^limit)
        |> select([n], %{node: n, seq: fragment("seq")})
        |> Repo.all()

      with {:ok, nodes} <- encode_nodes(rows, store) do
        next_cursor =
          case rows do
            [] -> Integer.to_string(since)
            _ -> rows |> Enum.map(& &1.seq) |> Enum.max() |> Integer.to_string()
          end

        {:ok,
         %{
           nodes: nodes,
           cursor: next_cursor,
           preferences: preferences_json(membership)
         }}
      end
    end
  end

  @doc """
  Pushes the caller's versioned per-project preferences.

  A write wins only when `updated_at` is strictly newer than the stored
  `preferences_updated_at`. Stale writes return the current preferences without
  changing the row. Accepted writes broadcast on the project topic.
  """
  @spec push_preferences(user(), map()) ::
          {:ok, %{preferences: map()}} | {:error, term()}
  def push_preferences(user, %{"project_id" => project_id} = params) do
    with {:ok, project_id} <- uuid(project_id),
         {:ok, membership} <- authorize_membership(user, project_id),
         {:ok, active_heads} <- uuid_list(params["active_heads"] || []),
         {:ok, session_pointer} <- optional_uuid(params["session_pointer"]),
         {:ok, updated_at} <- parse_updated_at(params["updated_at"]) do
      if newer_preferences?(updated_at, membership.preferences_updated_at) do
        update_preferences(membership, project_id, user, %{
          active_heads: active_heads,
          session_pointer: session_pointer,
          preferences_updated_at: updated_at,
          last_seen_at: DateTime.utc_now() |> DateTime.truncate(:second)
        })
      else
        {:ok, %{preferences: preferences_json(membership)}}
      end
    end
  end

  def push_preferences(_user, _params), do: {:error, :invalid_payload}

  ## Push

  defp single_project([%{"metadata" => %{"project_id" => project_id}} | _] = nodes)
       when is_binary(project_id) do
    with {:ok, project_id} <- uuid(project_id),
         true <-
           Enum.all?(nodes, fn node ->
             matched_project?(node_project_id(node), project_id)
           end) do
      {:ok, project_id}
    else
      false -> {:error, :mixed_projects}
      {:error, reason} -> {:error, reason}
    end
  end

  defp single_project(_nodes), do: {:error, :invalid_payload}

  defp authorize(user, project_id) do
    with {:ok, membership} <- authorize_membership(user, project_id) do
      {:ok, membership.role}
    end
  end

  defp authorize_membership(user, project_id) do
    case Repo.get(Project, project_id) do
      nil ->
        {:error, :not_found}

      _project ->
        case Repo.get_by(Membership, user_id: user.id, project_id: project_id) do
          %{role: role} = membership when role in @writable_roles -> {:ok, membership}
          _ -> {:error, :forbidden}
        end
    end
  end

  defp parse_nodes(nodes, project_id, user) do
    nodes
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn node, {:ok, acc, seen} ->
      case parse_node(node, project_id, user) do
        {:ok, parsed} ->
          if MapSet.member?(seen, parsed.local_id) do
            {:halt, {:error, :duplicate_local_id}}
          else
            {:cont, {:ok, [parsed | acc], MapSet.put(seen, parsed.local_id)}}
          end

        {:error, reason} ->
          {:halt, {:error, wrap_node_error(node, reason)}}
      end
    end)
    |> case do
      {:ok, parsed, _seen} -> {:ok, Enum.reverse(parsed)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp wrap_node_error(node, reason) do
    case node_local_id(node) do
      {:ok, local_id} -> {:node_error, local_id, reason}
      :error -> reason
    end
  end

  defp node_local_id(%{"local_id" => local_id}) do
    case uuid(local_id) do
      {:ok, local_id} -> {:ok, local_id}
      {:error, _reason} -> :error
    end
  end

  defp node_local_id(_node), do: :error

  defp parse_node(%{"local_id" => local_id, "metadata" => metadata} = node, project_id, user)
       when is_map(metadata) do
    with {:ok, local_id} <- uuid(local_id),
         true <- matched_project?(metadata["project_id"], project_id),
         {:ok, objects} <- NodeCodec.decode_objects(Map.get(node, "git_objects", [])),
         {:ok, attrs} <- node_attrs(metadata, local_id, project_id, user) do
      {:ok, %{local_id: local_id, objects: objects, attrs: attrs}}
    else
      false -> {:error, :mixed_projects}
      {:error, reason} -> {:error, reason}
    end
  end

  defp parse_node(_node, _project_id, _user), do: {:error, :invalid_payload}

  defp node_attrs(metadata, local_id, project_id, user) do
    with {:ok, sha} <- commit_sha(metadata["git_commit_sha"]),
         {:ok, parents} <- parents(metadata["parents"] || []),
         {:ok, session_metadata} <- session_metadata(metadata["session_metadata"]),
         :ok <- unique_parents(parents),
         {:ok, flags} <- flags(metadata["flags"] || []),
         {:ok, docs_state} <- docs_state(metadata["docs_state"]),
         {:ok, created_at} <- created_at(metadata["created_at"]),
         {:ok, message} <- message(metadata["message"]) do
      {:ok,
       %{
         id: local_id,
         project_id: project_id,
         git_commit_sha: sha,
         parents: parents,
         flags: flags,
         pinned: metadata["pinned"] == true,
         message: message,
         session_metadata: session_metadata,
         created_by: user.id,
         created_at: created_at,
         docs_state: docs_state
       }}
    end
  end

  defp commit_sha(sha) when is_binary(sha) do
    if Regex.match?(~r/^[0-9a-f]{40}$/, sha), do: {:ok, sha}, else: {:error, :invalid_commit_sha}
  end

  defp commit_sha(_sha), do: {:error, :invalid_commit_sha}

  defp parents(parents) when is_list(parents) do
    Enum.reduce_while(parents, {:ok, []}, fn parent, {:ok, acc} ->
      case uuid(parent) do
        {:ok, parent} -> {:cont, {:ok, [parent | acc]}}
        {:error, _} -> {:halt, {:error, :invalid_parent}}
      end
    end)
    |> case do
      {:ok, parents} -> {:ok, Enum.reverse(parents)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp parents(_parents), do: {:error, :invalid_parent}

  # Ordinary pushes carry one parent. An owner may preserve an imported Git
  # merge's topology, but only for a node the importer marked as such
  # (spec §10.2); every other role and node stays at one parent. Enforced for
  # new rows only: re-pushing an already-stored node stays idempotent even if
  # the configured cap was lowered after it was accepted.
  defp max_parents(parents, role, session_metadata) do
    case parent_limit(role, session_metadata) do
      limit when length(parents) <= limit -> :ok
      1 -> {:error, :multiple_parents}
      _limit -> {:error, :too_many_parents}
    end
  end

  defp parent_limit(:owner, %{"import" => %{"source" => "git"}}),
    do: sync_max_push_parents()

  defp parent_limit(_role, _session_metadata), do: 1

  # An absent key uses the default; an invalid or non-positive value falls back
  # to the ordinary one-parent rule (a typo cannot silently widen the policy).
  defp sync_max_push_parents do
    case Application.get_env(:cadence_server, :sync_max_push_parents) do
      nil -> @default_max_push_parents
      limit when is_integer(limit) and limit > 0 -> limit
      _limit -> 1
    end
  end

  defp unique_parents(parents) do
    if length(Enum.uniq(parents)) == length(parents), do: :ok, else: {:error, :duplicate_parent}
  end

  defp flags(flags) when is_list(flags) do
    case NodeCodec.decode_flags(flags) do
      {:ok, flags} -> {:ok, flags}
      {:error, _reason} -> {:error, :invalid_flag}
    end
  end

  defp flags(_flags), do: {:error, :invalid_flag}

  defp docs_state(state) do
    case NodeCodec.decode_docs_state(state) do
      {:ok, state} -> {:ok, state}
      {:error, reason} -> {:error, reason}
    end
  end

  defp session_metadata(metadata) when is_map(metadata), do: {:ok, metadata}
  defp session_metadata(nil), do: {:ok, %{}}
  defp session_metadata(_metadata), do: {:error, :invalid_session_metadata}

  defp created_at(nil), do: {:ok, DateTime.utc_now()}

  defp created_at(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> {:ok, DateTime.shift_zone!(datetime, "Etc/UTC")}
      _ -> {:error, :invalid_created_at}
    end
  end

  defp created_at(_value), do: {:error, :invalid_created_at}

  defp message(nil), do: {:ok, nil}
  defp message(message) when is_binary(message), do: {:ok, message}
  defp message(_message), do: {:error, :invalid_message}

  defp insert_nodes(parsed, project_id, role) do
    store = ProjectGit.init(project_id)

    result =
      Enum.reduce_while(parsed, {:ok, [], []}, fn node, {:ok, mappings, created_nodes} ->
        case insert_node(store, node, project_id, role) do
          {:ok, mapping, nil} ->
            {:cont, {:ok, [mapping | mappings], created_nodes}}

          {:ok, mapping, %Node{} = inserted} ->
            {:cont, {:ok, [mapping | mappings], [inserted | created_nodes]}}

          {:error, reason} ->
            {:halt, {:error, {:node_error, node.local_id, reason}}}
        end
      end)

    case result do
      {:ok, mappings, created_nodes} ->
        {Enum.reverse(mappings), Enum.reverse(created_nodes)}

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp insert_node(store, node, project_id, role) do
    case Repo.get(Node, node.local_id) do
      nil ->
        with :ok <- max_parents(node.attrs.parents, role, node.attrs.session_metadata),
             :ok <- import_objects(store, node.objects),
             :ok <- ensure_complete(store, node.attrs.git_commit_sha),
             :ok <- check_parents(node.attrs.parents, project_id),
             {:ok, inserted} <- insert_node_row(node.attrs, role) do
          {:ok, %{local_id: node.local_id, cloud_id: node.local_id}, inserted}
        end

      %Node{project_id: ^project_id} = existing ->
        if existing.git_commit_sha == node.attrs.git_commit_sha and
             existing.parents == node.attrs.parents do
          {:ok, %{local_id: node.local_id, cloud_id: node.local_id}, nil}
        else
          {:error, :conflict}
        end

      _other ->
        {:error, :conflict}
    end
  end

  defp import_objects(store, objects) do
    case GitStore.import_objects(store, objects) do
      :ok -> :ok
      {:error, reason} -> {:error, {:invalid_objects, reason}}
    end
  end

  defp ensure_complete(store, commit_sha) do
    case GitStore.objects_from(store, commit_sha) do
      {:ok, _objects} -> :ok
      {:error, :missing_object} -> {:error, :missing_commit}
      {:error, :not_a_commit} -> {:error, :missing_commit}
    end
  end

  defp check_parents([], _project_id), do: :ok

  defp check_parents(parents, project_id) do
    found =
      Repo.aggregate(
        from(n in Node, where: n.project_id == ^project_id and n.id in ^parents),
        :count,
        :id
      )

    if found == length(parents), do: :ok, else: {:error, :unknown_parent}
  end

  defp insert_node_row(attrs, role) do
    attrs = Map.put(attrs, :pinned, attrs.pinned and role == :owner)

    try do
      case attrs |> Node.changeset() |> Repo.insert() do
        {:ok, node} -> {:ok, node}
        {:error, _changeset} -> {:error, :invalid_node}
      end
    rescue
      Ecto.ConstraintError -> {:error, :conflict}
    end
  end

  ## Pull

  defp parse_cursor(nil), do: {:ok, 0}
  defp parse_cursor(""), do: {:ok, 0}

  defp parse_cursor(cursor) when is_binary(cursor) do
    case Integer.parse(cursor) do
      {value, ""} when value >= 0 -> {:ok, value}
      _ -> {:error, :invalid_cursor}
    end
  end

  defp parse_cursor(_cursor), do: {:error, :invalid_cursor}

  defp encode_nodes(rows, store) do
    Enum.reduce_while(rows, {:ok, []}, fn %{node: node}, {:ok, acc} ->
      case GitStore.objects_from(store, node.git_commit_sha) do
        {:ok, objects} ->
          {:cont, {:ok, [NodeCodec.encode_node(node, objects) | acc]}}

        {:error, _reason} ->
          {:halt, {:error, :object_store_incomplete}}
      end
    end)
    |> case do
      {:ok, nodes} -> {:ok, Enum.reverse(nodes)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp update_preferences(membership, project_id, user, attrs) do
    case membership |> Membership.changeset(attrs) |> Repo.update() do
      {:ok, membership} ->
        broadcast_preferences(project_id, user.id)
        SyncNotifier.user_changed(user.id, project_id)
        {:ok, %{preferences: preferences_json(membership)}}

      {:error, _changeset} ->
        {:error, :invalid_preferences}
    end
  end

  defp preferences_json(membership) do
    %{
      active_heads: membership.active_heads || [],
      session_pointer: membership.session_pointer,
      updated_at: NodeCodec.encode_datetime(membership.preferences_updated_at)
    }
  end

  defp newer_preferences?(_incoming, nil), do: true

  defp newer_preferences?(incoming, stored) do
    DateTime.compare(incoming, stored) == :gt
  end

  defp uuid_list(values) when is_list(values) do
    values
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      case uuid(value) do
        {:ok, uuid} -> {:cont, {:ok, [uuid | acc]}}
        {:error, _reason} -> {:halt, {:error, :invalid_active_heads}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp uuid_list(_values), do: {:error, :invalid_active_heads}

  defp optional_uuid(nil), do: {:ok, nil}
  defp optional_uuid(value), do: uuid(value)

  defp parse_updated_at(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> {:ok, DateTime.shift_zone!(datetime, "Etc/UTC")}
      _ -> {:error, :invalid_updated_at}
    end
  end

  defp parse_updated_at(_value), do: {:error, :invalid_updated_at}

  @doc """
  Bumps a node's pull cursor (`nodes.seq`) after a mutable field changed.

  Pull is cursor-based and `seq` is otherwise immutable. `pinned` is
  server-authoritative and mutable, so a pin/unpin must bump `seq` or members'
  daemons never receive the row again (spec §10.3). Reuses the cursor instead
  of adding an `updated_at` column. Scoped by node id; never raises on a bad
  id.
  """
  @spec touch_node(Ecto.UUID.t() | String.t()) :: :ok | {:error, :not_found | :failed}
  def touch_node(node_id) do
    case uuid(node_id) do
      {:ok, node_id} ->
        case Repo.query(
               "UPDATE nodes SET seq = nextval(pg_get_serial_sequence('nodes', 'seq')) WHERE id = $1",
               [Ecto.UUID.dump!(node_id)]
             ) do
          {:ok, %{num_rows: 1}} -> :ok
          {:ok, _result} -> {:error, :not_found}
          {:error, _reason} -> {:error, :failed}
        end

      {:error, _reason} ->
        {:error, :not_found}
    end
  end

  defp broadcast_preferences(project_id, user_id) do
    Phoenix.PubSub.broadcast(
      Cadence.Server.PubSub,
      "project:#{project_id}",
      {:preferences_updated, project_id, user_id}
    )
  end

  ## Shared

  defp uuid(value) do
    case UUID.cast(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, :invalid_uuid}
    end
  end

  defp matched_project?(value, project_id) when is_binary(value) do
    case uuid(value) do
      {:ok, ^project_id} -> true
      _ -> false
    end
  end

  defp matched_project?(_value, _project_id), do: false

  defp node_project_id(%{"metadata" => %{"project_id" => project_id}}), do: project_id
  defp node_project_id(_node), do: nil

  defp broadcast(project_id, node_ids) do
    Phoenix.PubSub.broadcast(
      Cadence.Server.PubSub,
      "project:#{project_id}",
      {:nodes_pushed, project_id, node_ids}
    )
  end
end

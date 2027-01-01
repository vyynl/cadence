defmodule Cadence.Daemon.SyncLedger do
  @moduledoc """
  Persistent daemon sync state: nodes waiting to upload, per-project pull
  cursors, and small global sync metadata (server user ID, backfill marker).

  The ledger owns queue reads and most writes so callers never race on SQLite.
  `CommitQueue` persists the initial row in the same transaction as the node
  (a lost notification cast must never leave a parent without a row), and the
  network worker reads `due_pending/2`/`pushable/3` and reports success/failure
  back here.
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Cadence.Daemon.{
    Env,
    Repo,
    SyncClient,
    SyncCursor,
    SyncPending,
    SyncPreference,
    SyncState
  }

  alias Cadence.Shared.{Ignore, Node, UUID}

  @backfill_key "backfill_v1"
  @server_user_key "server_user_id"
  @provisioned_prefix "provisioned:"
  @server_deleted_prefix "server_deleted:"
  @ignore_synced_prefix "ignore_synced:"

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Queues a node for upload. Idempotent for a given node ID."
  @spec enqueue(Ecto.UUID.t(), Ecto.UUID.t()) :: :ok
  def enqueue(project_id, node_id) do
    GenServer.cast(__MODULE__, {:enqueue, project_id, node_id, sync_ready?()})
  end

  @doc """
  Inserts a node's sync row synchronously. Idempotent for a given node ID.

  Call this inside the transaction that inserts the node (see `CommitQueue`
  and the docs child in `Cadence.Daemon.DocQueue`): a lost notification cast
  must never leave a parent without a row, which would let a child be pushed
  first (spec §9.5, parents-first).
  """
  @spec insert_pending!(Node.t()) :: :ok
  def insert_pending!(%Node{} = node) do
    now = DateTime.utc_now()

    case %SyncPending{
           node_id: node.id,
           project_id: node.project_id,
           enqueued_at: now,
           attempts: 0,
           next_attempt_at: now
         }
         |> Repo.insert(on_conflict: :nothing) do
      {:ok, _pending} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  @doc "All pending nodes for a project, ordered parents-first."
  @spec pending(Ecto.UUID.t()) :: [Node.t()]
  def pending(project_id) do
    GenServer.call(__MODULE__, {:pending, project_id})
  end

  @doc "Pending nodes whose retry time has arrived, ordered parents-first."
  @spec due_pending(Ecto.UUID.t(), DateTime.t()) :: [Node.t()]
  def due_pending(project_id, now \\ DateTime.utc_now()) do
    GenServer.call(__MODULE__, {:due_pending, project_id, now})
  end

  @doc """
  Returns up to `limit` pushable nodes in parents-first order.

  A node is pushable when it is due and every parent is either not pending
  locally or has already been selected in this pass. This keeps descendants of
  a backed-off parent pending instead of failing them as out-of-order.
  """
  @spec pushable(Ecto.UUID.t(), DateTime.t() | nil, pos_integer()) :: [Node.t()]
  def pushable(project_id, now \\ nil, limit \\ 100) do
    GenServer.call(__MODULE__, {:pushable, project_id, now, limit})
  end

  @doc "Project IDs with at least one due pending node."
  @spec pending_projects(DateTime.t()) :: [Ecto.UUID.t()]
  def pending_projects(now \\ DateTime.utc_now()) do
    GenServer.call(__MODULE__, {:pending_projects, now})
  end

  @doc """
  Removes pushed nodes from the pending queue.

  Accepts node IDs or `{node_id, pushed_sha}` pairs. The sync worker passes the
  SHA it actually sent so a node that changed while the push was in flight is
  not stamped with the newer local SHA.
  """
  @spec mark_pushed(
          Ecto.UUID.t()
          | [Ecto.UUID.t()]
          | [{Ecto.UUID.t(), String.t()}]
        ) :: :ok
  def mark_pushed(items) do
    GenServer.call(__MODULE__, {:mark_pushed, normalize_pushed(items)})
  end

  defp normalize_pushed(items) do
    items
    |> List.wrap()
    |> Enum.map(fn
      {id, sha} when is_binary(sha) -> {id, sha}
      id -> {id, nil}
    end)
  end

  @doc """
  Records a failed upload: increments attempts, stores the error, and schedules
  the next retry.
  """
  @spec mark_failed(Ecto.UUID.t(), term(), DateTime.t()) ::
          {:ok, SyncPending.t()} | {:error, term()}
  def mark_failed(node_id, reason, next_attempt_at) do
    GenServer.call(__MODULE__, {:mark_failed, node_id, reason, next_attempt_at})
  end

  @doc "The project's pull cursor, or `nil` before the first pull."
  @spec cursor(Ecto.UUID.t()) :: String.t() | nil
  def cursor(project_id) do
    GenServer.call(__MODULE__, {:cursor, project_id})
  end

  @doc "Stores the project's pull cursor."
  @spec put_cursor(Ecto.UUID.t(), String.t()) ::
          {:ok, SyncCursor.t()} | {:error, term()}
  def put_cursor(project_id, cursor) do
    GenServer.call(__MODULE__, {:put_cursor, project_id, cursor})
  end

  @doc """
  The project's preference sync state, or `nil` before any preference sync.
  """
  @spec preferences_state(Ecto.UUID.t()) ::
          %{
            pushed_updated_at: DateTime.t() | nil,
            remote_updated_at: DateTime.t() | nil,
            last_error: String.t() | nil
          }
          | nil
  def preferences_state(project_id) do
    GenServer.call(__MODULE__, {:preferences_state, project_id})
  end

  @doc "Records the local preference version accepted by the server."
  @spec mark_preferences_pushed(Ecto.UUID.t(), DateTime.t()) ::
          {:ok, SyncPreference.t()} | {:error, term()}
  def mark_preferences_pushed(project_id, version) do
    GenServer.call(__MODULE__, {:mark_preferences_pushed, project_id, version})
  end

  @doc "Records a remote preference version applied locally."
  @spec mark_preferences_remote(Ecto.UUID.t(), DateTime.t()) ::
          {:ok, SyncPreference.t()} | {:error, term()}
  def mark_preferences_remote(project_id, version) do
    GenServer.call(__MODULE__, {:mark_preferences_remote, project_id, version})
  end

  @doc "Records a preference sync failure without clearing the local version."
  @spec mark_preferences_error(Ecto.UUID.t(), term()) ::
          {:ok, SyncPreference.t()} | {:error, term()}
  def mark_preferences_error(project_id, reason) do
    GenServer.call(__MODULE__, {:mark_preferences_error, project_id, reason})
  end

  @doc "Wakes the sync worker after a local preference change when sync is ready."
  @spec preferences_changed(Ecto.UUID.t()) :: :ok
  def preferences_changed(project_id) do
    if sync_ready?() do
      GenServer.cast(__MODULE__, {:preferences_changed, project_id})
    else
      :ok
    end
  end

  @doc "The authenticated server user ID, or `nil` before `/sync/me` succeeds."
  @spec server_user_id() :: Ecto.UUID.t() | nil
  def server_user_id do
    GenServer.call(__MODULE__, :server_user_id)
  end

  @doc "Stores the authenticated server user ID."
  @spec put_server_user_id(Ecto.UUID.t()) :: {:ok, Ecto.UUID.t()} | {:error, term()}
  def put_server_user_id(server_user_id) do
    GenServer.call(__MODULE__, {:put_server_user_id, server_user_id})
  end

  @doc "Whether this project has been provisioned on the configured server."
  @spec provisioned?(Ecto.UUID.t()) :: boolean()
  def provisioned?(project_id) do
    GenServer.call(__MODULE__, {:provisioned?, project_id})
  end

  @doc "Marks a project as provisioned on the configured server."
  @spec mark_provisioned(Ecto.UUID.t()) :: :ok | {:error, :invalid_uuid}
  def mark_provisioned(project_id) do
    GenServer.call(__MODULE__, {:mark_provisioned, project_id})
  end

  @doc "Clears the provisioned marker (e.g. after the server loses the project)."
  @spec clear_provisioned(Ecto.UUID.t()) :: :ok | {:error, :invalid_uuid}
  def clear_provisioned(project_id) do
    GenServer.call(__MODULE__, {:clear_provisioned, project_id})
  end

  @doc "Whether the server permanently tombstoned this project ID (410)."
  @spec server_deleted?(Ecto.UUID.t()) :: boolean()
  def server_deleted?(project_id) do
    GenServer.call(__MODULE__, {:server_deleted?, project_id})
  end

  @doc "Records a server `410 project was deleted` provisioning refusal."
  @spec mark_server_deleted(Ecto.UUID.t()) :: :ok | {:error, :invalid_uuid}
  def mark_server_deleted(project_id) do
    GenServer.call(__MODULE__, {:mark_server_deleted, project_id})
  end

  @doc "Clears the server-deleted marker (operator retry)."
  @spec clear_server_deleted(Ecto.UUID.t()) :: :ok | {:error, :invalid_uuid}
  def clear_server_deleted(project_id) do
    GenServer.call(__MODULE__, {:clear_server_deleted, project_id})
  end

  @doc "Whether the normalized ignore patterns were last synced to the server."
  @spec ignore_patterns_synced?(Ecto.UUID.t(), [String.t()]) :: boolean()
  def ignore_patterns_synced?(project_id, patterns) do
    GenServer.call(__MODULE__, {:ignore_patterns_synced?, project_id, patterns})
  end

  @doc "Records the normalized ignore patterns accepted by the server."
  @spec mark_ignore_patterns_synced(Ecto.UUID.t(), [String.t()]) ::
          :ok | {:error, :invalid_uuid}
  def mark_ignore_patterns_synced(project_id, patterns) do
    GenServer.call(__MODULE__, {:mark_ignore_patterns_synced, project_id, patterns})
  end

  @doc "The pending node's attempt count, or `nil` if it is not queued."
  @spec attempts(Ecto.UUID.t()) :: non_neg_integer() | nil
  def attempts(node_id) do
    GenServer.call(__MODULE__, {:attempts, node_id})
  end

  @doc """
  Clears failure backoff on pending rows (all projects when `project_id` is
  `nil`), making them immediately due, and wakes the sync worker.

  Returns the number of rows reset. This is the operator recovery surface for
  nodes isolated by a permanent error (e.g. after fixing or upgrading the
  server) without waiting out the backoff.
  """
  @spec reset_failures(Ecto.UUID.t() | nil) ::
          {:ok, non_neg_integer()} | {:error, :invalid_uuid}
  def reset_failures(project_id \\ nil) do
    GenServer.call(__MODULE__, {:reset_failures, project_id})
  end

  @doc """
  Ensures local-only nodes are queued. Runs once, then marks the backfill
  complete. `force: true` re-runs it (tests/recovery).
  """
  @spec rehydrate(keyword()) :: :ok
  def rehydrate(opts \\ []) do
    GenServer.call(__MODULE__, {:rehydrate, opts}, :infinity)
  end

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_cast({:enqueue, project_id, node_id, ready?}, state) do
    with {:ok, project_id} <- UUID.cast(project_id),
         {:ok, node_id} <- UUID.cast(node_id) do
      now = DateTime.utc_now()

      case %SyncPending{
             node_id: node_id,
             project_id: project_id,
             enqueued_at: now,
             attempts: 0,
             next_attempt_at: now
           }
           |> Repo.insert(on_conflict: :nothing) do
        {:ok, _pending} ->
          if ready?, do: notify_worker(project_id)

        {:error, reason} ->
          Logger.error("failed to enqueue node #{node_id} for sync: #{inspect(reason)}")
      end
    else
      _ -> Logger.warning("ignoring sync enqueue with invalid ids")
    end

    {:noreply, state}
  end

  def handle_cast({:preferences_changed, project_id}, state) do
    case UUID.cast(project_id) do
      {:ok, project_id} ->
        notify_worker(project_id)

      :error ->
        Logger.warning("ignoring preference change with an invalid project id")
    end

    {:noreply, state}
  end

  @impl true
  def handle_call({:pending, project_id}, _from, state) do
    {:reply, pending_nodes(project_id, nil), state}
  end

  def handle_call({:due_pending, project_id, now}, _from, state) do
    {:reply, pending_nodes(project_id, now), state}
  end

  def handle_call({:pushable, project_id, now, limit}, _from, state) do
    {:reply, pushable_nodes(project_id, now || DateTime.utc_now(), limit), state}
  end

  def handle_call({:pending_projects, now}, _from, state) do
    projects =
      SyncPending
      |> where([p], p.next_attempt_at <= ^now)
      |> distinct(true)
      |> select([p], p.project_id)
      |> Repo.all()

    {:reply, projects, state}
  end

  def handle_call({:mark_pushed, items}, _from, state) do
    entries =
      items
      |> Enum.map(fn {id, sha} -> {cast_uuid(id), sha} end)
      |> Enum.reject(fn {id, _sha} -> is_nil(id) end)

    if entries != [] do
      mark_docs_pushed(entries)
      ids = Enum.map(entries, &elem(&1, 0))
      Repo.delete_all(from(p in SyncPending, where: p.node_id in ^ids))
    end

    {:reply, :ok, state}
  end

  def handle_call({:mark_failed, node_id, reason, next_attempt_at}, _from, state) do
    reply =
      with {:ok, node_id} <- UUID.cast(node_id),
           %SyncPending{} = pending <- Repo.get(SyncPending, node_id) do
        pending
        |> SyncPending.changeset(%{
          attempts: pending.attempts + 1,
          last_error: format_error(reason),
          next_attempt_at: next_attempt_at
        })
        |> Repo.update()
      else
        nil -> {:error, :not_found}
        :error -> {:error, :invalid_uuid}
      end

    {:reply, reply, state}
  end

  def handle_call({:cursor, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id),
           %SyncCursor{} = cursor <- Repo.get(SyncCursor, project_id) do
        cursor.cursor
      else
        _ -> nil
      end

    {:reply, reply, state}
  end

  def handle_call({:put_cursor, project_id, cursor}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id),
           true <- is_binary(cursor) do
        now = DateTime.utc_now()

        %SyncCursor{project_id: project_id, cursor: cursor, updated_at: now}
        |> Repo.insert(
          on_conflict: {:replace, [:cursor, :updated_at]},
          conflict_target: :project_id
        )
      else
        :error -> {:error, :invalid_uuid}
        false -> {:error, :invalid_cursor}
      end

    {:reply, reply, state}
  end

  def handle_call({:preferences_state, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id),
           %SyncPreference{} = preference <- Repo.get(SyncPreference, project_id) do
        %{
          pushed_updated_at: preference.pushed_updated_at,
          remote_updated_at: preference.remote_updated_at,
          last_error: preference.last_error
        }
      else
        _ -> nil
      end

    {:reply, reply, state}
  end

  def handle_call({:mark_preferences_pushed, project_id, version}, _from, state) do
    reply =
      put_preferences(project_id, %{
        pushed_updated_at: version,
        remote_updated_at: version,
        last_error: nil
      })

    {:reply, reply, state}
  end

  def handle_call({:mark_preferences_remote, project_id, version}, _from, state) do
    reply =
      put_preferences(project_id, %{
        pushed_updated_at: version,
        remote_updated_at: version,
        last_error: nil
      })

    {:reply, reply, state}
  end

  def handle_call({:mark_preferences_error, project_id, reason}, _from, state) do
    {:reply, put_preferences(project_id, %{last_error: format_error(reason)}), state}
  end

  def handle_call(:server_user_id, _from, state) do
    {:reply, state_value(@server_user_key), state}
  end

  def handle_call({:put_server_user_id, server_user_id}, _from, state) do
    reply =
      with {:ok, server_user_id} <- UUID.cast(server_user_id) do
        put_state(@server_user_key, server_user_id)
        {:ok, server_user_id}
      else
        :error -> {:error, :invalid_uuid}
      end

    {:reply, reply, state}
  end

  def handle_call({:provisioned?, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        state_value(provisioned_key(project_id)) == "true"
      else
        :error -> false
      end

    {:reply, reply, state}
  end

  def handle_call({:mark_provisioned, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        put_state(provisioned_key(project_id), "true")
        :ok
      else
        :error -> {:error, :invalid_uuid}
      end

    {:reply, reply, state}
  end

  def handle_call({:clear_provisioned, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        case Repo.get(SyncState, provisioned_key(project_id)) do
          nil ->
            :ok

          row ->
            Repo.delete(row)
            :ok
        end
      else
        :error -> {:error, :invalid_uuid}
      end

    {:reply, reply, state}
  end

  def handle_call({:server_deleted?, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        state_value(deleted_key(project_id)) == "true"
      else
        :error -> false
      end

    {:reply, reply, state}
  end

  def handle_call({:mark_server_deleted, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        put_state(deleted_key(project_id), "true")
        :ok
      else
        :error -> {:error, :invalid_uuid}
      end

    {:reply, reply, state}
  end

  def handle_call({:clear_server_deleted, project_id}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        delete_state(deleted_key(project_id))
      else
        :error -> {:error, :invalid_uuid}
      end

    {:reply, reply, state}
  end

  def handle_call({:ignore_patterns_synced?, project_id, patterns}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        state_value(ignore_synced_key(project_id)) == ignore_digest(patterns)
      else
        :error -> false
      end

    {:reply, reply, state}
  end

  def handle_call({:mark_ignore_patterns_synced, project_id, patterns}, _from, state) do
    reply =
      with {:ok, project_id} <- UUID.cast(project_id) do
        put_state(ignore_synced_key(project_id), ignore_digest(patterns))
        :ok
      else
        :error -> {:error, :invalid_uuid}
      end

    {:reply, reply, state}
  end

  def handle_call({:attempts, node_id}, _from, state) do
    reply =
      with {:ok, node_id} <- UUID.cast(node_id),
           %SyncPending{attempts: attempts} <- Repo.get(SyncPending, node_id) do
        attempts
      else
        _ -> nil
      end

    {:reply, reply, state}
  end

  def handle_call({:reset_failures, project_id}, _from, state) do
    reply =
      case normalize_optional_project(project_id) do
        {:ok, nil} ->
          now = DateTime.utc_now()

          {count, _} =
            Repo.update_all(
              from(p in SyncPending,
                update: [set: [attempts: 0, last_error: nil, next_attempt_at: ^now]]
              ),
              []
            )

          Repo.delete_all(
            from(s in SyncState,
              where: like(s.key, "server_deleted:%") or like(s.key, "ignore_synced:%")
            )
          )

          if sync_ready?(), do: Cadence.Daemon.SyncWorker.wake_all()
          {:ok, count}

        {:ok, project_id} ->
          now = DateTime.utc_now()

          {count, _} =
            Repo.update_all(
              from(p in SyncPending,
                where: p.project_id == ^project_id,
                update: [set: [attempts: 0, last_error: nil, next_attempt_at: ^now]]
              ),
              []
            )

          delete_state(deleted_key(project_id))
          delete_state(ignore_synced_key(project_id))
          notify_worker(project_id)
          {:ok, count}

        {:error, reason} ->
          {:error, reason}
      end

    {:reply, reply, state}
  end

  def handle_call({:rehydrate, opts}, _from, state) do
    {:reply, backfill(Keyword.get(opts, :force, false)), state}
  end

  defp pushable_nodes(project_id, now, limit) do
    with {:ok, project_id} <- UUID.cast(project_id),
         true <- is_integer(limit) and limit > 0 do
      all_rows =
        from(n in Node,
          join: p in SyncPending,
          on: p.node_id == n.id,
          where: p.project_id == ^project_id and n.project_id == ^project_id,
          order_by: [asc: n.created_at, asc: n.id],
          select: {n, p.next_attempt_at}
        )
        |> Repo.all()

      # Held parents stay in `pending_ids` so their children are not selected
      # before them; only selection is gated (spec §9.5).
      pending_ids = MapSet.new(all_rows, fn {node, _next_attempt_at} -> node.id end)
      rows = Enum.reject(all_rows, fn {node, _next_attempt_at} -> docs_pending?(node) end)

      {selected, _selected_ids} =
        Enum.reduce(rows, {[], MapSet.new()}, fn {node, next_attempt_at},
                                                 {selected, selected_ids} ->
          if due?(next_attempt_at, now) and
               parents_selected?(node.parents || [], pending_ids, selected_ids) do
            {[node | selected], MapSet.put(selected_ids, node.id)}
          else
            {selected, selected_ids}
          end
        end)

      selected
      |> Enum.reverse()
      |> Enum.take(limit)
    else
      _ -> []
    end
  end

  defp due?(next_attempt_at, now), do: DateTime.compare(next_attempt_at, now) != :gt

  defp parents_selected?(parents, pending_ids, selected_ids) do
    Enum.all?(parents, fn parent ->
      not MapSet.member?(pending_ids, parent) or MapSet.member?(selected_ids, parent)
    end)
  end

  defp pending_nodes(project_id, now) do
    with {:ok, project_id} <- UUID.cast(project_id) do
      query =
        from(n in Node,
          join: p in SyncPending,
          on: p.node_id == n.id,
          where: p.project_id == ^project_id
        )

      query =
        if now do
          where(query, [n, p], p.next_attempt_at <= ^now)
        else
          query
        end

      query
      |> order_by([n], asc: n.created_at, asc: n.id)
      |> select([n], n)
      |> Repo.all()
    else
      :error -> []
    end
  end

  defp backfill(force) do
    if not force and state_value(@backfill_key) do
      :ok
    else
      now = DateTime.utc_now()

      rows =
        Node
        |> Repo.all()
        |> Enum.map(fn node ->
          at = node.created_at || now

          %{
            node_id: node.id,
            project_id: node.project_id,
            enqueued_at: at,
            attempts: 0,
            last_error: nil,
            next_attempt_at: at
          }
        end)

      if rows != [] do
        Repo.insert_all(SyncPending, rows, on_conflict: :nothing)
      end

      put_state(@backfill_key, "done")
      :ok
    end
  rescue
    e in Exqlite.Error ->
      if missing_table?(e) do
        Logger.warning("sync ledger rehydrate skipped before migrations: #{Exception.message(e)}")
        :ok
      else
        reraise e, __STACKTRACE__
      end
  end

  defp missing_table?(error) do
    String.contains?(Exception.message(error), "no such table")
  end

  defp put_preferences(project_id, attrs) do
    with {:ok, project_id} <- UUID.cast(project_id),
         :ok <- validate_preference_attrs(attrs) do
      now = DateTime.utc_now()
      fields = [:updated_at | Map.keys(attrs)]

      case %SyncPreference{project_id: project_id}
           |> SyncPreference.changeset(
             Map.merge(attrs, %{project_id: project_id, updated_at: now})
           )
           |> Repo.insert(on_conflict: {:replace, fields}, conflict_target: :project_id) do
        {:ok, _preference} -> {:ok, Repo.get!(SyncPreference, project_id)}
        {:error, _changeset} = error -> error
      end
    else
      :error -> {:error, :invalid_uuid}
      {:error, reason} -> {:error, reason}
    end
  end

  defp validate_preference_attrs(%{
         pushed_updated_at: %DateTime{},
         remote_updated_at: %DateTime{}
       }),
       do: :ok

  defp validate_preference_attrs(%{last_error: error}) when is_binary(error), do: :ok
  defp validate_preference_attrs(_attrs), do: {:error, :invalid_preference_state}

  defp state_value(key) do
    case Repo.get(SyncState, key) do
      %SyncState{value: value} -> value
      nil -> nil
    end
  rescue
    # The notification socket reads this before the first migration; a missing
    # state table means "nothing set", not a fatal boot error.
    e in Exqlite.Error ->
      if missing_table?(e), do: nil, else: reraise(e, __STACKTRACE__)
  end

  defp put_state(key, value) do
    now = DateTime.utc_now()

    %SyncState{key: key, value: value, updated_at: now}
    |> Repo.insert!(
      on_conflict: {:replace, [:value, :updated_at]},
      conflict_target: :key
    )
  end

  defp provisioned_key(project_id), do: @provisioned_prefix <> project_id

  defp deleted_key(project_id), do: @server_deleted_prefix <> project_id

  defp ignore_synced_key(project_id), do: @ignore_synced_prefix <> project_id

  defp ignore_digest(patterns) do
    patterns
    |> Ignore.normalize()
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp delete_state(key) do
    case Repo.get(SyncState, key) do
      nil ->
        :ok

      row ->
        Repo.delete(row)
        :ok
    end
  end

  defp notify_worker(project_id) do
    if sync_ready?(), do: Cadence.Daemon.SyncWorker.wake(project_id)
  end

  defp sync_ready? do
    Env.sync_enabled?() and SyncClient.configured?() and
      Process.whereis(Cadence.Daemon.SyncWorker) != nil
  end

  defp cast_uuid(value) do
    case UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp normalize_optional_project(nil), do: {:ok, nil}

  defp normalize_optional_project(project_id) do
    case UUID.cast(project_id) do
      {:ok, project_id} -> {:ok, project_id}
      :error -> {:error, :invalid_uuid}
    end
  end

  # Once a node is on the server its SHA is immutable. Remember the pushed SHA
  # at the top level (not inside `docs`) so the ledger never rewrites the docs
  # state machine, and so skipped nodes (which have no `docs` map) are protected
  # too. A node that gets docs after a push attaches them as a child node
  # (`Cadence.Daemon.DocQueue`, spec §9.5).
  defp mark_docs_pushed(entries) do
    Enum.each(entries, fn {node_id, pushed_sha} ->
      case Repo.get(Node, node_id) do
        %Node{} = node ->
          sha = pushed_sha || node.git_commit_sha

          if node.session_metadata["docs_pushed_sha"] == sha do
            :ok
          else
            metadata = Map.put(node.session_metadata, "docs_pushed_sha", sha)

            case node |> Node.changeset(%{session_metadata: metadata}) |> Repo.update() do
              {:ok, _node} -> :ok
              {:error, _changeset} -> :ok
            end
          end

        nil ->
          :ok
      end
    end)
  end

  # A node whose doc job is still outstanding is held back so the server
  # normally receives one node pointing at the follow-up docs commit (D5,
  # spec §9.5). Legacy nodes (docs_state `:pending` without this marker) are
  # unaffected.
  defp docs_pending?(%Node{session_metadata: %{"docs" => %{"state" => "pending"}}}), do: true
  defp docs_pending?(_node), do: false

  defp format_error(reason) do
    reason
    |> inspect(limit: 20, printable_limit: 1_000)
    |> String.slice(0, 1_000)
  end
end

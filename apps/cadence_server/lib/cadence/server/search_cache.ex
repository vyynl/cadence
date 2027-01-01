defmodule Cadence.Server.SearchCache do
  @moduledoc """
  Bounded FIFO cache of per-snapshot content search indexes.

  A search over file paths, languages, and contents walks the project's preview
  snapshot once and scans it for secrets before exposing any snippet. That
  filtered view is a pure function of the immutable commit and the configured
  scan caps, so it can be reused across keystrokes and requests. The key is
  `{project_id, preview_commit_sha, scan_max_files, scan_max_bytes,
  ignore_patterns}`.

  Quarantined or unverifiable snapshots cache an empty index; a mutable
  incident-derived isolation check happens before this cache is consulted, so a
  new incident cannot be hidden by an older entry. Errors are never cached.

  Like `Cadence.Server.ProposalCache`, the ETS table is owned by this GenServer
  and is read lock-free from request processes. The entry bound is
  `Application.get_env(:cadence_server, :search_cache_entries, 24)`; a
  non-positive value disables caching. When the process is not running (for
  example a bare `mix run --no-start`), reads miss and writes are ignored.
  """

  use GenServer

  @table :cadence_search_cache
  @default_entries 24

  @doc false
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    ensure_table()
    {:ok, %{order: :queue.new()}}
  end

  @doc "Configured entry bound. A non-positive value disables the cache."
  @spec entry_limit() :: integer()
  def entry_limit do
    case Application.get_env(:cadence_server, :search_cache_entries, @default_entries) do
      value when is_integer(value) -> value
      _other -> @default_entries
    end
  end

  @doc "Look up a cached search index."
  @spec get(term()) :: {:ok, term()} | :miss
  def get(key) do
    if entry_limit() > 0 and table?() do
      case :ets.lookup(@table, key) do
        [{^key, value}] -> {:ok, value}
        _other -> :miss
      end
    else
      :miss
    end
  rescue
    ArgumentError -> :miss
  end

  @doc "Store a search index, evicting the oldest entry when the bound is reached."
  @spec put(term(), term()) :: :ok
  def put(key, value) do
    if entry_limit() > 0 and table?() and is_pid(Process.whereis(__MODULE__)) do
      GenServer.call(__MODULE__, {:put, key, value})
    else
      :ok
    end
  catch
    :exit, _reason -> :ok
  end

  @doc "Drop every cached index."
  @spec clear() :: :ok
  def clear do
    cond do
      not table?() ->
        :ok

      is_pid(Process.whereis(__MODULE__)) ->
        GenServer.call(__MODULE__, :clear)

      true ->
        delete_all()
    end
  catch
    :exit, _reason -> :ok
  end

  @doc "Number of cached indexes (0 when disabled or the table is absent)."
  @spec size() :: non_neg_integer()
  def size do
    if entry_limit() > 0 and table?() do
      case :ets.info(@table, :size) do
        count when is_integer(count) -> count
        _other -> 0
      end
    else
      0
    end
  rescue
    ArgumentError -> 0
  end

  @impl true
  def handle_call({:put, key, value}, _from, state) do
    state = if table?(), do: put_entry(state, key, value), else: state
    {:reply, :ok, state}
  end

  def handle_call(:clear, _from, state) do
    if table?(), do: delete_all()
    {:reply, :ok, %{state | order: :queue.new()}}
  end

  defp put_entry(state, key, value) do
    limit = entry_limit()

    cond do
      limit <= 0 ->
        state

      :ets.member(@table, key) ->
        :ets.insert(@table, {key, value})
        state

      true ->
        state = make_room(state, limit)
        :ets.insert(@table, {key, value})
        %{state | order: :queue.in(key, state.order)}
    end
  end

  defp make_room(state, limit) do
    if :ets.info(@table, :size) >= limit do
      case :queue.out(state.order) do
        {{:value, oldest}, rest} ->
          :ets.delete(@table, oldest)
          make_room(%{state | order: rest}, limit)

        {:empty, _queue} ->
          delete_all()
          %{state | order: :queue.new()}
      end
    else
      state
    end
  end

  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [
        :named_table,
        :protected,
        :set,
        read_concurrency: true,
        write_concurrency: true
      ])
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp delete_all do
    :ets.delete_all_objects(@table)
    :ok
  rescue
    ArgumentError -> :ok
  end

  defp table?(), do: :ets.whereis(@table) != :undefined
end

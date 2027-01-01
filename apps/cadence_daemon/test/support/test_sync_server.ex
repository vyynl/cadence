defmodule Cadence.Daemon.TestSyncServer do
  @moduledoc """
  Small stateful fake of the cloud sync API for daemon integration tests.

  State lives in an `Agent` so it works both when `Sync.sync/1` is called in the
  test process and when `SyncWorker` runs it in a task.
  """

  @doc "Starts a fake server state for `user_id`."
  def start(user_id) do
    Agent.start_link(fn ->
      %{
        user_id: user_id,
        projects: %{},
        ignore_patterns: %{},
        echo_ignore_patterns: true,
        nodes: [],
        preferences: %{},
        next_seq: 1,
        next_failure: nil,
        next_push_failure: nil,
        next_node_failure: nil,
        next_upload_failure: nil,
        last_union: nil,
        present: MapSet.new(),
        provision_calls: 0,
        exists_calls: 0,
        push_calls: 0,
        push_batches: [],
        push_sizes: [],
        upload_calls: 0,
        upload_sizes: [],
        upload_batches: [],
        upload_chunks: 0,
        upload_limit: nil,
        chunk_staging: %{},
        reject_empty_push: false,
        last_provision: nil
      }
    end)
  end

  @doc "Registers this fake server as the `Req.Test` plug under `name`."
  def stub(name, server) do
    Req.Test.stub(name, fn conn -> handle(server, conn) end)
  end

  @doc "Makes the next request fail with `status`/`body`."
  def fail_next(server, status, body \\ %{"error" => "forced failure"}) do
    Agent.update(server, &%{&1 | next_failure: {status, body}})
  end

  @doc """
  Makes the next `times` `/sync/nodes` requests fail with `status`/`body`.
  """
  def fail_next_push(
        server,
        status,
        body \\ %{"error" => "forced failure"},
        times \\ 1
      ) do
    Agent.update(server, &%{&1 | next_push_failure: {status, body, times}})
  end

  @doc "Makes the next push containing `node_id` fail with `status`/`body`."
  def fail_next_node(server, node_id, status \\ 422, body \\ %{"error" => "node failed"}) do
    Agent.update(server, &%{&1 | next_node_failure: {node_id, status, body}})
  end

  @doc "Makes the next `/sync/objects` upload request fail with `status`/`body`."
  def fail_next_upload(server, status, body \\ %{"error" => "forced failure"}) do
    Agent.update(server, &%{&1 | next_upload_failure: {status, body}})
  end

  @doc "Rejects `/sync/objects` requests whose encoded body exceeds `limit` bytes with 413."
  def set_upload_limit(server, limit) when is_integer(limit) and limit > 0 do
    Agent.update(server, &%{&1 | upload_limit: limit})
  end

  @doc "Seeds a remote wire node for pull tests."
  def seed_node(server, project_id, wire) do
    Agent.update(server, fn state ->
      entry = %{seq: state.next_seq, project_id: project_id, wire: wire}
      %{state | nodes: state.nodes ++ [entry], next_seq: state.next_seq + 1}
    end)
  end

  @doc "Returns the pushed wire nodes currently stored by the fake server."
  def nodes(server) do
    Agent.get(server, fn state -> Enum.map(state.nodes, & &1.wire) end)
  end

  @doc "Returns the stored server-side project map for `project_id`."
  def project(server, project_id) do
    Agent.get(server, fn state -> Map.get(state.projects, project_id) end)
  end

  @doc "Seeds stored preferences for `project_id` (string-keyed map)."
  def seed_preferences(server, project_id, preferences) do
    Agent.update(server, fn state ->
      %{state | preferences: Map.put(state.preferences, project_id, preferences)}
    end)
  end

  @doc "Returns the stored preferences for `project_id`, or the empty value."
  def preferences(server, project_id) do
    Agent.get(server, fn state ->
      Map.get(state.preferences, project_id) || empty_preferences()
    end)
  end

  @doc "Returns the last `/sync/union` request body, or `nil`."
  def last_union(server), do: Agent.get(server, & &1.last_union)

  @doc "Marks `shas` as already held by the fake server."
  def set_present(server, shas) when is_list(shas) do
    Agent.update(server, &%{&1 | present: MapSet.new(shas)})
  end

  @doc "Number of `/sync/projects` requests received."
  def provision_calls(server), do: Agent.get(server, & &1.provision_calls)

  @doc "The last `/sync/projects` project payload received, or `nil`."
  def last_provision(server), do: Agent.get(server, & &1.last_provision)

  @doc "Models an older server that omits `ignore_patterns` from provision responses."
  def omit_ignore_patterns(server) do
    Agent.update(server, &%{&1 | echo_ignore_patterns: false})
  end

  @doc "Number of `/sync/objects/exists` requests received."
  def exists_calls(server), do: Agent.get(server, & &1.exists_calls)

  @doc "Number of `/sync/nodes` requests received."
  def push_calls(server), do: Agent.get(server, & &1.push_calls)

  @doc "Node IDs included in each `/sync/nodes` request, in arrival order."
  def push_batches(server), do: Agent.get(server, & &1.push_batches)

  @doc "Encoded JSON byte sizes of each `/sync/nodes` request."
  def push_sizes(server), do: Agent.get(server, & &1.push_sizes)

  @doc "Number of `/sync/objects` requests received."
  def upload_calls(server), do: Agent.get(server, & &1.upload_calls)

  @doc "Encoded JSON byte sizes of each `/sync/objects` request."
  def upload_sizes(server), do: Agent.get(server, & &1.upload_sizes)

  @doc "Object SHAs included in each `/sync/objects` batch request."
  def upload_batches(server), do: Agent.get(server, & &1.upload_batches)

  @doc "Number of `/sync/objects` chunk requests received."
  def upload_chunks(server), do: Agent.get(server, & &1.upload_chunks)

  @doc """
  Makes the next push with any empty `git_objects` list fail with 422.

  Models a real server whose `ensure_complete/2` rejects a node after a stale
  handshake answer. The flag is cleared by that push attempt.
  """
  def reject_empty_push_once(server) do
    Agent.update(server, &%{&1 | reject_empty_push: true})
  end

  defp handle(server, conn) do
    if conn.method == "POST" and conn.request_path == "/sync/projects" do
      Agent.update(server, &%{&1 | provision_calls: &1.provision_calls + 1})
    end

    case take_failure(server) do
      {status, body} ->
        json(conn, status, body)

      nil ->
        route(server, conn)
    end
  end

  defp route(server, %{method: "GET", request_path: "/sync/me"} = conn) do
    state = Agent.get(server, & &1)
    json(conn, 200, %{user_id: state.user_id, email: "sync@example.com", name: "sync"})
  end

  defp route(server, %{method: "POST", request_path: "/sync/projects"} = conn) do
    project = conn.body_params["project"] || %{}
    Agent.update(server, &%{&1 | last_provision: project})

    incoming =
      case project["ignore_patterns"] do
        patterns when is_list(patterns) -> patterns
        _other -> []
      end

    with {:ok, id} <- project_id(project["id"]),
         name when is_binary(name) and name != "" <- project["name"],
         slug when is_binary(slug) and slug != "" <- project["slug"] do
      {status, response} =
        Agent.get_and_update(server, fn state ->
          existing? = Map.has_key?(state.projects, id)

          patterns =
            Cadence.Shared.Ignore.normalize_bounded(
              Map.get(state.ignore_patterns, id, []) ++ incoming
            )

          stored = %{
            "id" => id,
            "name" => name,
            "slug" => slug,
            "owner_id" => state.user_id,
            "ignore_patterns" => patterns
          }

          response =
            if state.echo_ignore_patterns, do: stored, else: Map.delete(stored, "ignore_patterns")

          {
            {if(existing?, do: 200, else: 201), response},
            %{
              state
              | projects: Map.put(state.projects, id, stored),
                ignore_patterns: Map.put(state.ignore_patterns, id, patterns)
            }
          }
        end)

      json(conn, status, %{project: response})
    else
      _ -> json(conn, 422, %{"error" => "invalid project"})
    end
  end

  defp route(server, %{method: "POST", request_path: "/sync/union"} = conn) do
    state = Agent.get(server, & &1)
    project_id = conn.body_params["project_id"]
    parent_ids = conn.body_params["parent_node_ids"] || []

    valid_parents? =
      is_list(parent_ids) and length(parent_ids) >= 2 and length(parent_ids) <= 8 and
        length(Enum.uniq(parent_ids)) == length(parent_ids) and
        Enum.all?(parent_ids, &match?({:ok, _uuid}, Ecto.UUID.cast(&1)))

    cond do
      not Map.has_key?(state.projects, project_id) ->
        json(conn, 404, %{"error" => "project not found"})

      not valid_parents? ->
        json(conn, 422, %{"error" => "invalid parent"})

      true ->
        Agent.update(server, fn state ->
          %{
            state
            | last_union: %{project_id: project_id, parent_node_ids: parent_ids}
          }
        end)

        token = "proposal-token-#{System.unique_integer([:positive])}"

        json(conn, 201, %{
          "proposal_id" => Ecto.UUID.generate(),
          "proposal_token" => token,
          "proposal_url" => "https://public.example/proposals/#{token}",
          "status" => "pending",
          "kind" => "meld"
        })
    end
  end

  defp route(server, %{method: "POST", request_path: "/sync/objects/exists"} = conn) do
    params = conn.body_params
    project_id = params["project_id"]
    shas = params["shas"]

    cond do
      not is_list(shas) ->
        json(conn, 422, %{"error" => "invalid sync payload"})

      not known_project?(server, project_id) ->
        json(conn, 404, %{"error" => "project not found"})

      true ->
        present =
          Agent.get_and_update(server, fn state ->
            present = Enum.filter(shas, &MapSet.member?(state.present, &1))
            {present, %{state | exists_calls: state.exists_calls + 1}}
          end)

        json(conn, 200, %{present: present})
    end
  end

  defp route(server, %{method: "POST", request_path: "/sync/objects"} = conn) do
    params = conn.body_params

    case params["objects"] do
      objects when is_list(objects) ->
        upload_objects_batch(server, conn, params, objects)

      _ ->
        upload_object_chunk(server, conn, params)
    end
  end

  defp route(server, %{method: "POST", request_path: "/sync/nodes"} = conn) do
    nodes = conn.body_params["nodes"] || []
    ids = Enum.map(nodes, & &1["local_id"])
    size = byte_size(Jason.encode!(%{"nodes" => nodes}))

    Agent.update(server, fn state ->
      %{
        state
        | push_calls: state.push_calls + 1,
          push_batches: state.push_batches ++ [ids],
          push_sizes: state.push_sizes ++ [size]
      }
    end)

    case take_push_failure(server) do
      {status, body} ->
        json(conn, status, body)

      nil ->
        case take_node_failure(server, nodes) do
          {status, body, node_id} ->
            json(conn, status, Map.put(body, "failed_local_id", node_id))

          nil ->
            case take_empty_push_rejection(server, nodes) do
              {status, body, node_id} ->
                json(conn, status, Map.put(body, "failed_local_id", node_id))

              nil ->
                push_nodes(server, conn, nodes)
            end
        end
    end
  end

  defp route(server, %{method: "POST", request_path: "/sync/preferences"} = conn) do
    params = conn.body_params
    project_id = params["project_id"]

    with true <- known_project?(server, project_id),
         {:ok, incoming} <- parse_version(params["updated_at"]) do
      stored =
        Agent.get_and_update(server, fn state ->
          current = Map.get(state.preferences, project_id) || empty_preferences()

          case parse_version(current["updated_at"]) do
            {:ok, nil} ->
              {new_preferences(params),
               %{
                 state
                 | preferences: Map.put(state.preferences, project_id, new_preferences(params))
               }}

            {:ok, current_version} ->
              if DateTime.compare(incoming, current_version) == :gt do
                updated = new_preferences(params)
                {updated, %{state | preferences: Map.put(state.preferences, project_id, updated)}}
              else
                {current, state}
              end

            :error ->
              {current, state}
          end
        end)

      json(conn, 200, %{preferences: stored})
    else
      false -> json(conn, 404, %{"error" => "project not found"})
      :error -> json(conn, 422, %{"error" => "invalid updated_at"})
    end
  end

  defp route(server, %{method: "GET", request_path: "/sync/nodes"} = conn) do
    project_id = conn.query_params["project_id"]
    since = parse_since(conn.query_params["since"])

    if known_project?(server, project_id) do
      {nodes, cursor, preferences} =
        Agent.get(server, fn state ->
          selected =
            state.nodes
            |> Enum.filter(&(&1.project_id == project_id and &1.seq > since))
            |> Enum.sort_by(& &1.seq)

          cursor =
            case selected do
              [] -> since
              _ -> List.last(selected).seq
            end

          preferences = Map.get(state.preferences, project_id) || empty_preferences()

          {Enum.map(selected, & &1.wire), cursor, preferences}
        end)

      json(conn, 200, %{
        nodes: nodes,
        cursor: Integer.to_string(cursor),
        preferences: preferences
      })
    else
      json(conn, 404, %{"error" => "project not found"})
    end
  end

  defp route(_server, conn) do
    json(conn, 404, %{"error" => "not found"})
  end

  defp upload_objects_batch(server, conn, params, objects) do
    size = byte_size(Jason.encode!(%{"project_id" => params["project_id"], "objects" => objects}))
    shas = Enum.map(objects, & &1["sha"])

    Agent.update(server, fn state ->
      %{
        state
        | upload_calls: state.upload_calls + 1,
          upload_sizes: state.upload_sizes ++ [size],
          upload_batches: state.upload_batches ++ [shas]
      }
    end)

    case take_upload_failure(server) do
      {status, body} ->
        json(conn, status, body)

      nil ->
        cond do
          upload_too_large?(server, size) ->
            json(conn, 413, %{"error" => "Content Too Large"})

          not known_project?(server, params["project_id"]) ->
            json(conn, 404, %{"error" => "project not found"})

          not Enum.all?(objects, &valid_upload_object?/1) ->
            json(conn, 422, %{"error" => "invalid git objects"})

          true ->
            Agent.update(server, fn state ->
              %{state | present: MapSet.union(state.present, MapSet.new(shas))}
            end)

            json(conn, 200, %{"stored" => length(objects)})
        end
    end
  end

  defp upload_object_chunk(server, conn, params) do
    size = byte_size(Jason.encode!(params))

    Agent.update(server, fn state ->
      %{
        state
        | upload_calls: state.upload_calls + 1,
          upload_sizes: state.upload_sizes ++ [size],
          upload_chunks: state.upload_chunks + 1
      }
    end)

    case take_upload_failure(server) do
      {status, body} ->
        json(conn, status, body)

      nil ->
        cond do
          upload_too_large?(server, size) ->
            json(conn, 413, %{"error" => "Content Too Large"})

          not known_project?(server, params["project_id"]) ->
            json(conn, 404, %{"error" => "project not found"})

          not valid_chunk?(params) ->
            json(conn, 422, %{"error" => "invalid object upload"})

          MapSet.member?(Agent.get(server, & &1.present), params["sha"]) ->
            json(conn, 200, %{"stored" => 0, "complete" => true})

          true ->
            {stored, complete} =
              Agent.get_and_update(server, fn state ->
                key = {params["upload_id"], params["total"]}

                seen =
                  state.chunk_staging |> Map.get(key, MapSet.new()) |> MapSet.put(params["index"])

                staging = Map.put(state.chunk_staging, key, seen)
                complete = MapSet.size(seen) == params["total"]

                state =
                  if complete do
                    %{
                      state
                      | present: MapSet.put(state.present, params["sha"]),
                        chunk_staging: Map.delete(staging, key)
                    }
                  else
                    %{state | chunk_staging: staging}
                  end

                {{if(complete, do: 1, else: 0), complete}, state}
              end)

            json(conn, 200, %{"stored" => stored, "complete" => complete})
        end
    end
  end

  defp valid_upload_object?(%{"sha" => sha, "type" => type, "data" => data}) do
    is_binary(sha) and is_binary(type) and is_binary(data)
  end

  defp valid_upload_object?(_object), do: false

  defp valid_chunk?(%{
         "upload_id" => upload_id,
         "sha" => sha,
         "type" => type,
         "index" => index,
         "total" => total,
         "data" => data
       }) do
    is_binary(upload_id) and is_binary(sha) and is_binary(type) and is_binary(data) and
      is_integer(index) and is_integer(total) and total > 0 and index >= 0 and index < total
  end

  defp valid_chunk?(_params), do: false

  defp upload_too_large?(server, size) do
    case Agent.get(server, & &1.upload_limit) do
      nil -> false
      limit -> size > limit
    end
  end

  defp push_nodes(server, conn, nodes) do
    with [project_id] <- nodes |> Enum.map(&get_in(&1, ["metadata", "project_id"])) |> Enum.uniq(),
         true <- known_project?(server, project_id),
         :ok <- objects_available?(server, nodes) do
      mappings =
        Agent.get_and_update(server, fn state ->
          {state, mappings} =
            Enum.reduce(nodes, {state, []}, fn node, {state, mappings} ->
              id = node["local_id"]
              metadata = node["metadata"] || %{}
              wire = Map.merge(metadata, %{"id" => id, "created_by" => state.user_id})
              wire = Map.put(wire, "git_objects", node["git_objects"] || [])

              state =
                if Enum.any?(state.nodes, &(&1.wire["id"] == id)) do
                  state
                else
                  entry = %{seq: state.next_seq, project_id: metadata["project_id"], wire: wire}
                  %{state | nodes: state.nodes ++ [entry], next_seq: state.next_seq + 1}
                end

              {state, [%{"local_id" => id, "cloud_id" => id} | mappings]}
            end)

          {Enum.reverse(mappings), state}
        end)

      json(conn, 200, %{mappings: mappings})
    else
      [] ->
        json(conn, 422, %{"error" => "empty batch"})

      false ->
        json(conn, 404, %{"error" => "project not found"})

      {:missing_object, node_id} ->
        json(conn, 422, %{
          "error" => "commit object missing from push",
          "failed_local_id" => node_id
        })

      _ ->
        json(conn, 422, %{"error" => "mixed projects"})
    end
  end

  # A real server re-walks every commit, so an omitted commit it does not hold
  # is a 422 even when the rest of the node looks fine.
  defp objects_available?(server, nodes) do
    present = Agent.get(server, & &1.present)

    case Enum.find(nodes, fn node ->
           Map.get(node, "git_objects", []) == [] and
             not MapSet.member?(present, get_in(node, ["metadata", "git_commit_sha"]))
         end) do
      nil -> :ok
      node -> {:missing_object, node["local_id"]}
    end
  end

  defp take_empty_push_rejection(server, nodes) do
    Agent.get_and_update(server, fn state ->
      if state.reject_empty_push do
        case Enum.find(nodes, &(&1["git_objects"] == [])) do
          nil ->
            {nil, %{state | reject_empty_push: false}}

          node ->
            {{422, %{"error" => "commit object missing from push"}, node["local_id"]},
             %{state | reject_empty_push: false}}
        end
      else
        {nil, state}
      end
    end)
  end

  defp take_node_failure(server, nodes) do
    Agent.get_and_update(server, fn state ->
      case state.next_node_failure do
        {node_id, status, body} ->
          if Enum.any?(nodes, &(&1["local_id"] == node_id)) do
            {{status, body, node_id}, %{state | next_node_failure: nil}}
          else
            {nil, state}
          end

        nil ->
          {nil, state}
      end
    end)
  end

  defp take_failure(server) do
    Agent.get_and_update(server, fn state ->
      {state.next_failure, %{state | next_failure: nil}}
    end)
  end

  defp take_push_failure(server) do
    Agent.get_and_update(server, fn state ->
      case state.next_push_failure do
        {status, body, remaining} when remaining > 1 ->
          {{status, body}, %{state | next_push_failure: {status, body, remaining - 1}}}

        {status, body, _remaining} ->
          {{status, body}, %{state | next_push_failure: nil}}

        nil ->
          {nil, state}
      end
    end)
  end

  defp take_upload_failure(server) do
    Agent.get_and_update(server, fn state ->
      {state.next_upload_failure, %{state | next_upload_failure: nil}}
    end)
  end

  defp known_project?(server, project_id) do
    Agent.get(server, fn state -> Map.has_key?(state.projects, project_id) end)
  end

  defp project_id(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> {:ok, id}
      :error -> :error
    end
  end

  defp empty_preferences do
    %{"active_heads" => [], "session_pointer" => nil, "updated_at" => nil}
  end

  defp new_preferences(params) do
    %{
      "active_heads" => params["active_heads"] || [],
      "session_pointer" => params["session_pointer"],
      "updated_at" => params["updated_at"]
    }
  end

  defp parse_version(nil), do: {:ok, nil}

  defp parse_version(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> {:ok, DateTime.shift_zone!(datetime, "Etc/UTC")}
      _ -> :error
    end
  end

  defp parse_version(_value), do: :error

  defp parse_since(nil), do: 0

  defp parse_since(value) do
    case Integer.parse(value) do
      {since, ""} when since >= 0 -> since
      _ -> 0
    end
  end

  defp json(conn, status, body) do
    conn
    |> Plug.Conn.put_status(status)
    |> Req.Test.json(body)
  end
end

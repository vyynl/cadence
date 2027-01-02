defmodule Cadence.ServerWeb.Components.NodeChart do
  @moduledoc """
  Compact horizontal recent-history chart used on the public portfolio.

  Renders real recent nodes left-to-right (topological oldest to newest), keeps
  parent edges that fall inside the sampled window, and gives every node a real
  link to its project node page with a hover/focus tooltip. It is shared by the
  project cards and the project spotlight so both carry the same visual and
  interaction language.

  Imported Git nodes carry author timestamps, which can tie or go backwards
  along the parent chain. The chart therefore selects a connected recent
  window by walking ancestors from a tip and orders the selected nodes
  topologically (timestamp only breaks unrelated ties) before laying out x
  positions and lanes.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Presentation

  @flag_priority [:broken, :"in-progress", :sandbox, :functioning, :imported]

  @variants %{
    card: %{
      width: 300,
      height: 96,
      padding: 22,
      center_y: 74,
      max_wave: 12,
      hit_radius: 14,
      dot_radius: 4.5,
      pin_radius: 7.5,
      tooltip_width: 176,
      tooltip_height: 42
    },
    spotlight: %{
      width: 640,
      height: 128,
      padding: 28,
      center_y: 64,
      max_wave: 30,
      lane_step_cap: 30.0,
      hit_radius: 16,
      dot_radius: 5.5,
      pin_radius: 9,
      tooltip_width: 240,
      tooltip_height: 50
    }
  }

  attr(:nodes, :list, required: true)
  attr(:project_slug, :string, required: true)
  attr(:project_name, :string, default: nil)
  attr(:variant, :atom, default: :card, values: [:card, :spotlight])
  attr(:limit, :integer, default: nil)

  def node_chart(assigns) do
    limit = assigns.limit || if(assigns.variant == :spotlight, do: 8, else: 6)
    nodes = recent_window(assigns.nodes, limit)
    chart = layout(nodes, assigns.variant)

    assigns =
      assigns
      |> assign(:chart, chart)
      |> assign(:chart_nodes, chart.nodes)

    ~H"""
    <div class={["node-chart", "node-chart-#{@variant}"]}>
      <p :if={@chart_nodes == []} class="node-chart-empty">No sessions yet.</p>
      <svg
        :if={@chart_nodes != []}
        class="node-chart-svg"
        viewBox={"0 0 #{@chart.width} #{@chart.height}"}
        role="group"
        aria-label={chart_label(@project_name)}
        fill="none"
      >
        <g class="node-chart-edges" aria-hidden="true">
          <path
            :for={edge <- @chart.edges}
            class="node-chart-edge"
            data-from={edge.from}
            data-to={edge.to}
            d={edge.path}
          />
        </g>
        <g class="node-chart-nodes">
          <.link
            :for={node <- @chart_nodes}
            href={~p"/p/#{@project_slug}/n/#{node.id}"}
            class="node-chart-node"
            data-node-id={node.id}
            aria-label={node_label(node)}
          >
            <circle
              class="node-chart-hit"
              cx={node.x}
              cy={node.y}
              r={@chart.hit_radius}
            />
            <circle
              class={["node-chart-dot", "flag-#{node.flag || "unknown"}"]}
              cx={node.x}
              cy={node.y}
              r={@chart.dot_radius}
            />
            <circle
              :if={node.pinned}
              class="node-chart-pin"
              cx={node.x}
              cy={node.y}
              r={@chart.pin_radius}
            />
            <foreignObject
              class="node-chart-tooltip"
              x={node.tooltip_x}
              y={node.tooltip_y}
              width={@chart.tooltip_width}
              height={@chart.tooltip_height}
              aria-hidden="true"
            >
              <div xmlns="http://www.w3.org/1999/xhtml" class="node-chart-tooltip-body">
                <strong>{node.message || "(no message)"}</strong>
                <span>
                  {Presentation.format_flags(node.flags, node.pinned)} · {Presentation.age(
                    node.created_at
                  )}
                </span>
              </div>
            </foreignObject>
          </.link>
        </g>
      </svg>
    </div>
    """
  end

  @doc """
  Select up to `limit` recent nodes as a connected topological window.

  The input may be newest-first (as returned by `Portfolio.list_projects/1`);
  the result is oldest-first and parent-before-child. Starting at a tip in the
  supplied pool, ancestors are walked until `limit` nodes are collected; any
  remaining slots are filled from the newest leftover pool nodes when the
  ancestry ends early. This keeps an imported history contiguous even when
  author timestamps tie or invert across a parent/child pair.
  """
  @spec recent_window([map()], pos_integer()) :: [map()]
  def recent_window(nodes, limit) when is_list(nodes) and is_integer(limit) and limit > 0 do
    pool = Enum.uniq_by(nodes, & &1.id)

    cond do
      pool == [] ->
        []

      length(pool) <= limit ->
        topo_sort(pool)

      true ->
        by_id = Map.new(pool, &{&1.id, &1})
        seed = seed_node(pool, by_id)
        selected = collect_ancestors([seed.id], by_id, limit, MapSet.new(), [])
        selected_ids = MapSet.new(selected, & &1.id)

        filled =
          if length(selected) < limit do
            remaining =
              pool
              |> Enum.reject(&MapSet.member?(selected_ids, &1.id))
              |> Enum.sort_by(&sort_key/1, :desc)
              |> Enum.take(limit - length(selected))

            selected ++ remaining
          else
            selected
          end

        topo_sort(filled)
    end
  end

  @doc """
  Lay out chronological nodes for the horizontal chart.

  `nodes` are ordered parent-before-child topologically (ties broken by
  timestamp) before x positions and lanes are assigned. Returns the SVG metrics
  plus nodes with `x`, `y`, `flag`, and tooltip placement, and cubic edges for
  parent links inside the window.
  """
  @spec layout([map()], :card | :spotlight) :: map()
  def layout(nodes, variant \\ :card) do
    dims = Map.fetch!(@variants, variant)
    nodes = topo_sort(nodes)
    count = length(nodes)
    lanes = assign_lanes(nodes)
    lane_values = Map.values(lanes)
    min_lane = Enum.min(lane_values, fn -> 0 end)
    max_lane = Enum.max(lane_values, fn -> 0 end)
    center_lane = (min_lane + max_lane) / 2
    span = max_lane - min_lane
    lane_step_cap = Map.get(dims, :lane_step_cap, 18.0)

    lane_step =
      if span > 0,
        do: min(lane_step_cap, dims.max_wave * 2 / span),
        else: 0.0

    positioned =
      nodes
      |> Enum.with_index()
      |> Enum.map(fn {node, index} ->
        x = x_for(index, count, dims.width, dims.padding)
        lane = Map.get(lanes, node.id, 0)
        y = Float.round(dims.center_y + (lane - center_lane) * lane_step, 1)

        node
        |> Map.put(:x, x)
        |> Map.put(:y, y)
        |> Map.put(:flag, primary_flag(node.flags || []))
        |> Map.put(:tooltip_x, tooltip_x(x, dims.width, dims.tooltip_width))
        |> Map.put(:tooltip_y, tooltip_y(y, dims))
      end)

    by_id = Map.new(positioned, &{&1.id, &1})

    edges =
      positioned
      |> Enum.with_index()
      |> Enum.flat_map(fn {node, _node_index} ->
        node.parents
        |> Enum.filter(&Map.has_key?(by_id, &1))
        |> Enum.with_index()
        |> Enum.map(fn {parent_id, edge_index} ->
          parent = Map.fetch!(by_id, parent_id)

          %{
            from: parent.id,
            to: node.id,
            path: edge_path(parent, node, positioned, dims, edge_index)
          }
        end)
      end)

    %{
      width: dims.width,
      height: dims.height,
      hit_radius: dims.hit_radius,
      dot_radius: dims.dot_radius,
      pin_radius: dims.pin_radius,
      tooltip_width: dims.tooltip_width,
      tooltip_height: dims.tooltip_height,
      nodes: positioned,
      edges: edges
    }
  end

  defp chart_label(nil), do: "Recent project sessions"
  defp chart_label(name), do: "Recent sessions for #{name}"

  defp node_label(node) do
    "Open session: #{node.message || "(no message)"}. Status: #{Presentation.format_flags(node.flags || [], node.pinned == true)}."
  end

  defp x_for(_index, 1, width, _padding), do: Float.round(width / 2, 1)

  defp x_for(index, count, width, padding) do
    step = (width - padding * 2) / (count - 1)
    Float.round(padding + index * step, 1)
  end

  defp tooltip_x(x, width, tooltip_width) do
    x
    |> Kernel.-(tooltip_width / 2)
    |> max(2.0)
    |> min(width - tooltip_width - 2.0)
    |> Float.round(1)
  end

  # Keep hover cards clear of their node: above when there is room, otherwise
  # below. This lets the node lanes themselves sit centered in the chart.
  defp tooltip_y(node_y, dims) do
    above = node_y - dims.tooltip_height - 8
    below = node_y + 14

    cond do
      above >= 0 ->
        Float.round(above, 1)

      below + dims.tooltip_height <= dims.height ->
        Float.round(below, 1)

      true ->
        Float.round(
          min(max(above, 0.0), max(dims.height - dims.tooltip_height, 0.0)),
          1
        )
    end
  end

  defp edge_path(parent, child, nodes, dims, edge_index) do
    direction = if child.x >= parent.x, do: 1.0, else: -1.0
    inset = dims.dot_radius + 1.5
    sx = Float.round(parent.x + direction * inset, 1)
    ex = Float.round(child.x - direction * inset, 1)
    dx = ex - sx

    cond do
      abs(dx) < 0.5 ->
        "M #{sx} #{parent.y}"

      abs(child.y - parent.y) < 0.5 and
          not same_lane_obstacle?(parent, child, nodes) ->
        "M #{sx} #{parent.y} L #{ex} #{child.y}"

      abs(child.y - parent.y) < 0.5 ->
        bend = if rem(edge_index, 2) == 0, do: -dims.max_wave, else: dims.max_wave
        c1 = Float.round(sx + dx * 0.25, 1)
        c2 = Float.round(ex - dx * 0.25, 1)

        "M #{sx} #{parent.y} C #{c1} #{parent.y + bend}, #{c2} #{child.y + bend}, #{ex} #{child.y}"

      true ->
        c1 = Float.round(sx + dx * 0.4, 1)
        c2 = Float.round(ex - dx * 0.4, 1)

        "M #{sx} #{parent.y} C #{c1} #{parent.y}, #{c2} #{child.y}, #{ex} #{child.y}"
    end
  end

  defp same_lane_obstacle?(parent, child, nodes) do
    left = min(parent.x, child.x) + 0.1
    right = max(parent.x, child.x) - 0.1

    Enum.any?(nodes, fn node ->
      node.id not in [parent.id, child.id] and
        node.x > left and node.x < right and
        abs(node.y - parent.y) < 1.0
    end)
  end

  # Keep a linear history on one lane, split sibling branches symmetrically
  # up/down (the newest sibling stays centered for odd counts), and average a
  # meld's parent lanes so branches visibly merge back together.
  defp assign_lanes(nodes) do
    child_offsets =
      nodes
      |> Enum.flat_map(fn node ->
        Enum.map(node.parents || [], &{&1, node.id})
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {parent_id, child_ids} ->
        count = length(child_ids)

        offsets =
          child_ids
          |> Enum.with_index()
          |> Map.new(fn {child_id, index} ->
            {child_id, child_offset(index, count)}
          end)

        {parent_id, offsets}
      end)

    Enum.reduce(nodes, %{}, fn node, lanes ->
      parents = Enum.filter(node.parents || [], &Map.has_key?(lanes, &1))

      lane =
        case parents do
          [] ->
            0.0

          [parent_id] ->
            offset = get_in(child_offsets, [parent_id, node.id]) || 0.0
            Map.get(lanes, parent_id, 0.0) + offset

          parent_ids ->
            parent_ids
            |> Enum.map(&Map.get(lanes, &1, 0.0))
            |> then(fn values -> Enum.sum(values) / length(values) end)
        end

      Map.put(lanes, node.id, lane)
    end)
  end

  defp child_offset(_index, 1), do: 0.0

  defp child_offset(index, count) do
    if rem(count, 2) == 1 and index == count - 1 do
      0.0
    else
      pair = div(index, 2) + 1
      if rem(index, 2) == 0, do: -pair * 1.0, else: pair * 1.0
    end
  end

  defp primary_flag(flags) do
    Enum.find(@flag_priority, &(&1 in flags))
  end

  defp seed_node(pool, by_id) do
    parent_ids =
      pool
      |> Enum.flat_map(fn node ->
        Enum.filter(node.parents || [], &Map.has_key?(by_id, &1))
      end)
      |> MapSet.new()

    leaves = Enum.reject(pool, &MapSet.member?(parent_ids, &1.id))
    candidates = if leaves == [], do: pool, else: leaves
    Enum.max_by(candidates, &sort_key/1)
  end

  defp collect_ancestors(_queue, _by_id, limit, _visited, acc)
       when length(acc) >= limit,
       do: Enum.reverse(acc)

  defp collect_ancestors([], _by_id, _limit, _visited, acc), do: Enum.reverse(acc)

  defp collect_ancestors([id | rest], by_id, limit, visited, acc) do
    if MapSet.member?(visited, id) or not Map.has_key?(by_id, id) do
      collect_ancestors(rest, by_id, limit, visited, acc)
    else
      node = Map.fetch!(by_id, id)

      parents =
        node.parents
        |> List.wrap()
        |> Enum.filter(&Map.has_key?(by_id, &1))
        |> Enum.sort_by(fn parent_id -> sort_key(Map.fetch!(by_id, parent_id)) end, :desc)

      collect_ancestors(
        rest ++ parents,
        by_id,
        limit,
        MapSet.put(visited, id),
        [node | acc]
      )
    end
  end

  defp topo_sort(nodes) when is_list(nodes) do
    nodes = Enum.uniq_by(nodes, & &1.id)
    ids = MapSet.new(nodes, & &1.id)
    by_id = Map.new(nodes, &{&1.id, &1})

    indegree =
      Map.new(nodes, fn node ->
        {node.id, Enum.count(node.parents || [], &MapSet.member?(ids, &1))}
      end)

    children =
      Enum.reduce(nodes, %{}, fn node, acc ->
        Enum.reduce(node.parents || [], acc, fn parent_id, acc ->
          if MapSet.member?(ids, parent_id) do
            Map.update(acc, parent_id, [node.id], &[node.id | &1])
          else
            acc
          end
        end)
      end)

    topo_loop(ids, indegree, children, by_id, [])
  end

  defp topo_loop(remaining, indegree, children, by_id, acc) do
    if MapSet.size(remaining) == 0 do
      Enum.reverse(acc)
    else
      ready =
        remaining
        |> MapSet.to_list()
        |> Enum.filter(fn id -> Map.get(indegree, id, 0) == 0 end)

      case ready do
        [] ->
          # A malformed cycle is impossible for stored DAG nodes; fail safe by
          # appending the remaining nodes in timestamp order.
          rest =
            remaining
            |> MapSet.to_list()
            |> Enum.map(&Map.fetch!(by_id, &1))
            |> Enum.sort_by(&sort_key/1)

          Enum.reverse(acc) ++ rest

        _ready ->
          next_id = Enum.min_by(ready, fn id -> sort_key(Map.fetch!(by_id, id)) end)

          next_indegree =
            Enum.reduce(Map.get(children, next_id, []), indegree, fn child_id, ind ->
              Map.update(ind, child_id, 0, &(&1 - 1))
            end)

          topo_loop(
            MapSet.delete(remaining, next_id),
            next_indegree,
            children,
            by_id,
            [Map.fetch!(by_id, next_id) | acc]
          )
      end
    end
  end

  defp sort_key(node) do
    {datetime_key(node.created_at), node.id}
  end

  defp datetime_key(%DateTime{} = datetime), do: DateTime.to_unix(datetime, :microsecond)
  defp datetime_key(_other), do: 0
end

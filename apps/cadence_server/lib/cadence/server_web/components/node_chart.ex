defmodule Cadence.ServerWeb.Components.NodeChart do
  @moduledoc """
  Compact horizontal recent-history chart used on the public portfolio.

  Renders real recent nodes left-to-right (oldest to newest), keeps parent
  edges that fall inside the sampled window, and gives every node a real link
  to its project node page with a hover/focus tooltip. It is shared by the
  project cards and the project spotlight so both carry the same visual and
  interaction language.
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
    nodes = assigns.nodes |> Enum.take(limit) |> Enum.reverse()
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
  Lay out chronological nodes for the horizontal chart.

  `nodes` must be oldest first. Returns the SVG metrics plus nodes with `x`,
  `y`, `flag`, and tooltip placement, and cubic edges for parent links inside
  the window.
  """
  @spec layout([map()], :card | :spotlight) :: map()
  def layout(nodes, variant \\ :card) do
    dims = Map.fetch!(@variants, variant)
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
end

defmodule Cadence.ServerWeb.Components.NodeChartTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Cadence.ServerWeb.Components.NodeChart

  @base ~U[2026-10-24 12:00:00Z]

  test "lays out chronological nodes left to right and keeps parent edges inside the window" do
    nodes = [
      node("root", [], ~U[2026-10-24 12:00:00Z]),
      node("a", ["root"], ~U[2026-10-24 12:01:00Z], [:"in-progress"]),
      node("b", ["root"], ~U[2026-10-24 12:02:00Z], [:broken]),
      node("meld", ["a", "b"], ~U[2026-10-24 12:03:00Z], [:functioning], true)
    ]

    chart = NodeChart.layout(nodes, :spotlight)

    assert Enum.map(chart.nodes, & &1.id) == ["root", "a", "b", "meld"]
    assert Enum.map(chart.nodes, & &1.x) == Enum.sort(Enum.map(chart.nodes, & &1.x))

    assert Enum.map(chart.edges, &{&1.from, &1.to}) == [
             {"root", "a"},
             {"root", "b"},
             {"a", "meld"},
             {"b", "meld"}
           ]

    by_id = Map.new(chart.nodes, &{&1.id, &1})
    assert by_id["a"].y < by_id["root"].y
    assert by_id["b"].y > by_id["root"].y
    assert_in_delta by_id["meld"].y, by_id["root"].y, 0.1
    assert by_id["b"].flag == :broken
    assert by_id["meld"].flag == :functioning
    assert by_id["meld"].pinned == true
  end

  test "centers a single node and drops parents outside the window" do
    chart = NodeChart.layout([node("only", ["missing"], @base)], :card)

    assert [%{id: "only", x: x, tooltip_x: tooltip_x}] = chart.nodes
    assert x == 150.0
    assert tooltip_x >= 2.0
    assert chart.edges == []
    assert NodeChart.layout([], :card).nodes == []
  end

  test "renders real node links with hover tooltips" do
    html =
      render_component(&NodeChart.node_chart/1, %{
        nodes: [node("abc", [], @base, [:functioning], true)],
        project_slug: "demo",
        project_name: "Demo",
        variant: :card
      })

    assert html =~ ~s(href="/p/demo/n/abc")
    assert html =~ "node-chart-node"
    assert html =~ "node-chart-tooltip"
    assert html =~ "functioning · pinned"
    assert html =~ ~s(aria-label="Recent sessions for Demo")
  end

  defp node(id, parents, created_at, flags \\ [:"in-progress"], pinned \\ false) do
    %{
      id: id,
      message: "session #{id}",
      flags: flags,
      pinned: pinned,
      parents: parents,
      created_at: created_at
    }
  end
end

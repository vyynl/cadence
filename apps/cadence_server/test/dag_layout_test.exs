defmodule Cadence.ServerWeb.DAGLayoutTest do
  use ExUnit.Case, async: true

  alias Cadence.ServerWeb.DAGLayout

  @t0 ~U[2026-10-24 12:00:00.000000Z]

  describe "layout/2" do
    test "returns an empty layout" do
      layout = DAGLayout.layout([])

      assert layout.nodes == []
      assert layout.edges == []
      assert layout.default_id == nil
      assert layout.count == 0
    end

    test "lays out a linear chain top to bottom" do
      nodes = [
        node("a", [], created_at: @t0),
        node("b", ["a"], created_at: @t0),
        node("c", ["b"], created_at: @t0)
      ]

      layout = DAGLayout.layout(nodes, default_id: "c", intro_ms: 1000)

      assert layout.count == 3
      assert layout.default_id == "c"
      assert Enum.map(layout.nodes, & &1.id) == ["a", "b", "c"]
      assert [a, b, c] = layout.nodes
      assert a.y < b.y and b.y < c.y
      assert a.x == b.x and b.x == c.x
      assert length(layout.edges) == 2
      assert Enum.all?(layout.edges, & &1.intro?)
      assert Enum.all?(layout.nodes, & &1.intro?)
      assert layout.pulse_delay == 550
      assert layout.rest_delay == 950
      assert layout.pane_delay == 950
    end

    test "lays out a trimmed window whose boundary parent is missing" do
      # A→B→C rendered as only the newest two nodes: B keeps its trimmed
      # parent's depth offset, and the phantom A→B edge is dropped.
      nodes = [
        node("c", ["b"], created_at: @t0),
        node("b", ["a"], created_at: @t0)
      ]

      layout = DAGLayout.layout(nodes, default_id: "c", intro_ms: 1000)

      assert layout.count == 2
      assert [b, c] = layout.nodes
      assert b.id == "b"
      assert c.id == "c"
      assert b.depth == 1
      assert c.depth == 2
      assert b.y < c.y
      assert [%{from: "b", to: "c"}] = layout.edges
    end

    test "keeps a meld's rendered parent and drops the trimmed one" do
      nodes = [
        node("kept", [], created_at: @t0),
        node("meld", ["kept", "trimmed"], created_at: DateTime.add(@t0, 1, :second))
      ]

      layout = DAGLayout.layout(nodes, default_id: "meld", intro_ms: 0)

      kept = Enum.find(layout.nodes, &(&1.id == "kept"))
      meld = Enum.find(layout.nodes, &(&1.id == "meld"))

      assert meld.depth == kept.depth + 1
      assert [%{from: "kept", to: "meld"}] = layout.edges
    end

    test "ignores a default id outside the rendered window" do
      nodes = [
        node("b", ["a"], created_at: @t0),
        node("c", ["b"], created_at: DateTime.add(@t0, 1, :second))
      ]

      layout = DAGLayout.layout(nodes, default_id: "a", intro_ms: 1000)

      assert layout.default_id == nil
      assert layout.intro_ms == 0
      assert layout.pulse_delay == 0
      assert layout.rest_delay == 0
      assert layout.pane_delay == 0
    end

    test "orders branches and melds" do
      nodes = [
        node("root", [], created_at: @t0),
        node("left", ["root"], created_at: DateTime.add(@t0, 1, :second)),
        node("right", ["root"], created_at: DateTime.add(@t0, 2, :second)),
        node("meld", ["left", "right"], created_at: DateTime.add(@t0, 3, :second))
      ]

      layout = DAGLayout.layout(nodes, default_id: "meld", intro_ms: 1000)

      left = Enum.find(layout.nodes, &(&1.id == "left"))
      right = Enum.find(layout.nodes, &(&1.id == "right"))
      meld = Enum.find(layout.nodes, &(&1.id == "meld"))

      assert left.y == right.y
      assert left.x < right.x
      assert meld.y > left.y
      assert length(layout.edges) == 4
      assert Enum.all?(layout.nodes, & &1.intro?)
    end

    test "width follows the columns actually used, not max_columns" do
      chain = [node("a", [], created_at: @t0), node("b", ["a"], created_at: @t0)]

      # One column: the default max_columns (10) must not reserve 444px.
      assert DAGLayout.layout(chain, intro_ms: 0).width == 24 * 2

      branch = [
        node("root", [], created_at: @t0),
        node("left", ["root"], created_at: @t0),
        node("right", ["root"], created_at: @t0)
      ]

      assert DAGLayout.layout(branch, intro_ms: 0).width == 24 * 2 + 44
    end

    test "wraps a wide layer into bands with break lines" do
      nodes =
        for i <- 1..12 do
          node("n#{i}", [], created_at: DateTime.add(@t0, i, :second))
        end

      layout = DAGLayout.layout(nodes, default_id: "n1", intro_ms: 1000, max_columns: 4)

      assert layout.count == 12
      assert length(layout.break_lines) == 2
      assert layout.width == 24 * 2 + 3 * 44

      ys = layout.nodes |> Enum.map(& &1.y) |> Enum.uniq() |> Enum.sort()
      assert length(ys) == 3
    end

    test "marks only the default node's ancestor lineage as intro" do
      nodes = [
        node("root", [], created_at: @t0),
        node("a", ["root"], created_at: DateTime.add(@t0, 1, :second)),
        node("default", ["a"], created_at: DateTime.add(@t0, 2, :second)),
        node("other_root", [], created_at: DateTime.add(@t0, 3, :second)),
        node("other", ["other_root"], created_at: DateTime.add(@t0, 4, :second))
      ]

      layout = DAGLayout.layout(nodes, default_id: "default", intro_ms: 1000)

      assert ids(layout.nodes, & &1.intro?) == ["a", "default", "root"]
      assert ids(layout.nodes, &(not &1.intro?)) == ["other", "other_root"]

      intro_edges = layout.edges |> Enum.filter(& &1.intro?) |> Enum.map(& &1.to)
      assert Enum.sort(intro_edges) == ["a", "default"]
    end

    test "uses the preview node when no default is supplied" do
      nodes = [
        node("root", [], flags: [:"in-progress"], created_at: @t0),
        node("functioning", ["root"],
          flags: [:functioning],
          created_at: DateTime.add(@t0, 1, :second)
        ),
        node("newer", ["root"],
          flags: [:"in-progress"],
          created_at: DateTime.add(@t0, 2, :second)
        )
      ]

      layout = DAGLayout.layout(nodes, intro_ms: 1000)

      assert layout.default_id == "functioning"
    end
  end

  describe "horizontal layout" do
    test "lays out a chain left to right in a wide strip" do
      nodes = [
        node("a", [], created_at: @t0),
        node("b", ["a"], created_at: @t0),
        node("c", ["b"], created_at: @t0)
      ]

      layout =
        DAGLayout.layout(nodes,
          default_id: "c",
          intro_ms: 0,
          orientation: :horizontal,
          min_width: 400
        )

      assert layout.orientation == :horizontal
      assert layout.width >= 400
      assert layout.height >= 172
      assert layout.break_lines == []

      [a, b, c] = layout.nodes
      assert a.x < b.x and b.x < c.x
      assert a.y == b.y and b.y == c.y
      assert Enum.map(layout.edges, &{&1.from, &1.to}) == [{"a", "b"}, {"b", "c"}]
      assert Enum.all?(layout.edges, &(&1.path =~ ~r/^M /))
    end

    test "splits sibling branches into vertical lanes and centers a meld" do
      nodes = [
        node("root", [], created_at: @t0),
        node("left", ["root"], created_at: DateTime.add(@t0, 1, :second)),
        node("right", ["root"], created_at: DateTime.add(@t0, 2, :second)),
        node("meld", ["left", "right"], created_at: DateTime.add(@t0, 3, :second))
      ]

      layout =
        DAGLayout.layout(nodes, intro_ms: 0, orientation: :horizontal, min_width: 400)

      left = Enum.find(layout.nodes, &(&1.id == "left"))
      right = Enum.find(layout.nodes, &(&1.id == "right"))
      meld = Enum.find(layout.nodes, &(&1.id == "meld"))
      root = Enum.find(layout.nodes, &(&1.id == "root"))

      assert left.x == right.x
      assert left.y < right.y
      assert root.x < left.x
      assert meld.x > left.x
      assert length(layout.edges) == 4
    end

    test "expands the canvas width for deep histories" do
      nodes =
        for i <- 1..20,
            do:
              node(
                "n#{String.pad_leading("#{i}", 2, "0")}",
                ["n#{String.pad_leading("#{i - 1}", 2, "0")}"],
                created_at: @t0
              )

      nodes = List.update_at(nodes, 0, fn n -> %{n | parents: []} end)

      layout = DAGLayout.layout(nodes, intro_ms: 0, orientation: :horizontal)

      assert layout.orientation == :horizontal
      assert layout.width > 960
      assert Enum.all?(layout.nodes, &is_float(&1.x))
    end
  end

  defp node(id, parents, opts) do
    %{
      id: id,
      parents: parents,
      flags: Keyword.get(opts, :flags, [:"in-progress"]),
      pinned: Keyword.get(opts, :pinned, false),
      message: Keyword.get(opts, :message, "node #{id}"),
      created_at: Keyword.get(opts, :created_at, @t0)
    }
  end

  defp ids(nodes, fun), do: nodes |> Enum.filter(fun) |> Enum.map(& &1.id) |> Enum.sort()
end

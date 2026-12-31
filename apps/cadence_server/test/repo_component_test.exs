defmodule Cadence.ServerWeb.Components.RepoTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Cadence.ServerWeb.Components.Repo

  test "renders Markdown files as prose and non-Markdown files with mono lines" do
    base = %{
      content: "line\n",
      binary?: false,
      truncated?: false,
      redacted?: false
    }

    markdown_html =
      render_component(&Repo.file/1, %{
        file: Map.put(base, :path, "docs/guide.md"),
        html: "<h1>Guide</h1><p>Hello <strong>world</strong></p>",
        project_slug: "demo",
        node_id: "n1"
      })

    assert markdown_html =~ ~s(class="markdown markdown-body file-markdown")
    assert markdown_html =~ "<h2>Guide</h2>"
    assert markdown_html =~ "<strong>world</strong>"
    refute markdown_html =~ "line-number"
    refute markdown_html =~ "file-lines-mono"

    code_html =
      render_component(&Repo.file/1, %{
        file: Map.put(base, :path, "lib/demo.ex"),
        project_slug: "demo",
        node_id: "n1"
      })

    assert code_html =~ ~s(class="file-lines file-lines-mono")
    assert code_html =~ "line-number"
  end

  test "renders a submodule entry as text, not a file link" do
    entries = [
      %{name: "lib", type: :tree, path: "lib"},
      %{name: "vendor", type: :commit, path: "vendor"}
    ]

    html =
      render_component(&Repo.tree/1, %{
        entries: entries,
        hidden_count: 0,
        truncated?: false,
        project_slug: "demo",
        node_id: "n1",
        current_path: ""
      })

    assert html =~ "submodule"
    assert html =~ ~s(href="/p/demo/n/n1/tree/lib")
    refute html =~ ~s(href="/p/demo/n/n1/blob/vendor")
    refute html =~ ~s(href="/p/demo/n/n1/tree/vendor")
  end
end

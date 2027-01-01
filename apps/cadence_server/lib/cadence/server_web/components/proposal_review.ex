defmodule Cadence.ServerWeb.Components.ProposalReview do
  @moduledoc """
  Member review workspace for a clean meld result (spec §7.2, §7.6).

  Renders the changed-file list beside the selected file's bounded line-level
  diff. All paths/content come from `Cadence.Server.ProposalView.review_diffs/3`
  after path filtering and secret quarantine; this component never runs its own
  store reads. Sensitive paths are omitted with a generic hidden count and are
  never passed in as diff content.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Presentation

  attr :diffs, :map, required: true
  attr :selected_file, :string, default: nil
  attr :selected_line, :integer, default: nil
  attr :project_slug, :string, required: true
  attr :proposal_id, :string, required: true

  def workspace(assigns) do
    selected =
      Enum.find(assigns.diffs.files, &(&1.path == assigns.selected_file)) ||
        Enum.find(
          assigns.diffs.files,
          &(&1.status in [:modified, :added] and &1.lines != [])
        ) ||
        Enum.find(assigns.diffs.files, &(&1.lines != [])) ||
        List.first(assigns.diffs.files)

    assigns = assign(assigns, :selected, selected)

    ~H"""
    <h2>Result</h2>

    <p class="muted text-sm">
      {@diffs.summary.added} added · {@diffs.summary.modified} modified · {@diffs.summary.deleted} deleted
      — compared with the first parent.
    </p>

    <div :if={@diffs.files != []} class="review-workspace">
      <nav class="review-files" aria-label="Changed files">
        <ul class="file-tree">
          <li :for={file <- @diffs.files}>
            <.link
              patch={~p"/p/#{@project_slug}/reviews/#{@proposal_id}?#{[file: file.path]}"}
              class={["file-row hl review-file-row", @selected && @selected.path == file.path && "is-selected"]}
              aria-current={@selected && @selected.path == file.path && "true"}
            >
              <span class={Presentation.file_status_class(file.status)}>{file.status}</span>
              <span class="file-name">{file.path}</span>
              <span class="review-file-counts" aria-hidden="true">
                <span :if={change_count(file, :add) > 0} class="diff-count-add">
                  +{change_count(file, :add)}
                </span>
                <span :if={change_count(file, :del) > 0} class="diff-count-del">
                  -{change_count(file, :del)}
                </span>
              </span>
            </.link>
          </li>
        </ul>

        <p :if={@diffs.hidden_count > 0} class="muted text-sm">
          {@diffs.hidden_count} {if @diffs.hidden_count == 1, do: "file", else: "files"} hidden for security.
        </p>
        <p :if={@diffs.truncated?} class="muted text-sm">The file list is truncated.</p>
      </nav>

      <section
        :if={@selected}
        class="review-diff-pane"
        aria-label={"Diff for #{@selected.path}"}
      >
        <header class="review-diff-header">
          <span class={Presentation.file_status_class(@selected.status)}>
            {@selected.status}
          </span>
          <h3>{@selected.path}</h3>
          <span class="review-file-counts">
            <span :if={change_count(@selected, :add) > 0} class="diff-count-add">
              +{change_count(@selected, :add)}
            </span>
            <span :if={change_count(@selected, :del) > 0} class="diff-count-del">
              -{change_count(@selected, :del)}
            </span>
          </span>
        </header>

        <p :if={@selected.redacted?} class="muted text-sm p-3">
          Some values were redacted for security.
        </p>
        <p :if={@selected.binary} class="muted text-sm p-3">Binary file not shown.</p>
        <p
          :if={not @selected.binary and @selected.truncated and @selected.lines == []}
          class="muted text-sm p-3"
        >
          Diff too large to display.
        </p>
        <p
          :if={not @selected.binary and @selected.truncated and @selected.lines != []}
          class="muted text-sm p-3"
        >
          Diff truncated for display.
        </p>
        <p
          :if={
            not @selected.binary and not @selected.truncated and @selected.lines == []
          }
          class="muted text-sm p-3"
        >
          No textual changes.
        </p>

        <div
          :if={@selected.lines != []}
          id={"review-diff-#{@proposal_id}"}
          class="diff-lines file-lines-mono"
          phx-hook="ReviewDiff"
          data-review-diff
          data-review-file={@selected.path}
          data-scroll-line={@selected_line || "first-change"}
          aria-label={"Line diff for #{@selected.path}"}
        >
          <div
            :for={line <- @selected.lines}
            class={[
              "diff-line",
              "diff-line-#{line.kind}",
              target_line?(@selected_line, line) && "is-target"
            ]}
            data-line-number={line_number(line)}
            data-target-line={target_line?(@selected_line, line) && "true"}
          >
            <span class="diff-sign" aria-hidden="true">{line_sign(line.kind)}</span>
            <span class="line-number diff-old-line">{line.old_line}</span>
            <span class="line-number diff-new-line">{line.new_line}</span>
            <span class="line-text">{line.text}</span>
          </div>
        </div>
      </section>
    </div>

    <p :if={@diffs.files == []} class="muted text-sm">
      No file changes against the first parent.
    </p>

    <p :if={@diffs.files == [] and @diffs.hidden_count > 0} class="muted text-sm">
      {@diffs.hidden_count} {if @diffs.hidden_count == 1, do: "file", else: "files"} hidden for security.
    </p>
    <p :if={@diffs.files == [] and @diffs.truncated?} class="muted text-sm">
      The file list is truncated.
    </p>
    """
  end

  defp change_count(file, kind), do: Enum.count(file.lines, &(&1.kind == kind))

  defp line_sign(:add), do: "+"
  defp line_sign(:del), do: "-"
  defp line_sign(_kind), do: ""

  defp line_number(%{new_line: new_line}) when is_integer(new_line), do: new_line
  defp line_number(%{old_line: old_line}) when is_integer(old_line), do: old_line
  defp line_number(_line), do: nil

  defp target_line?(nil, _line), do: false

  defp target_line?(selected_line, line) do
    line_number(line) == selected_line
  end
end

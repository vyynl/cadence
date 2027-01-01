defmodule Cadence.ServerWeb.HistoryLive.Index do
  @moduledoc """
  Public paged commit history for a project (spec §7.1, §7.3).

  The DAG renders only the newest `CAD_DAG_MAX_NODES` nodes; this page is the
  escape hatch for everything older. It is newest first and offset-paged 50 at
  a time under `?page=N`, using the same ordering as the DAG window
  (`Cadence.Server.Portfolio.node_page/3`).

  ## Audience

  Public, like `ProjectLive`: anonymous visitors may read it. Commit messages
  are passed through `Cadence.Server.PublicContent.redact_message/1` inside the
  async load, so a detected secret never reaches the page. The imported author
  *display name* is shown; the author email is not rendered here at all.

  ## Paging

  `Cadence.Server.Portfolio.node_page/3` clamps the requested page into
  `1..total_pages` before reading, so junk means page 1 and a giant page shows
  the last page instead of an empty one. The rendered page number is derived
  from the **loaded** offset, never from the requested `?page` (the same rule as
  `RunLive.Index`): an async reload keeps its previous result renderable.

  ## Freshness

  This is a snapshot list: it is not subscribed to PubSub and refreshes on
  navigation. `mount/3` stays database-free.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.Server.{Authorization, Portfolio, PublicContent}
  alias Cadence.ServerWeb.{Metadata, Presentation}
  alias Cadence.ServerWeb.Components.Core

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "History",
       project: nil,
       not_found: false,
       page: 1
     )}
  end

  @impl true
  def handle_params(params, uri, socket) do
    case Portfolio.get_visible_project_by_slug(params["slug"], socket.assigns[:current_user]) do
      {:ok, project} ->
        page = Presentation.page_number(params["page"])
        path = URI.parse(uri).path || "/p/#{project.slug}/history"

        membership =
          with %{id: user_id} <- socket.assigns[:current_user],
               %{} = membership <- Portfolio.membership_for(user_id, project.id),
               true <- Authorization.can_view?(membership) do
            membership
          else
            _other -> nil
          end

        socket =
          assign(socket,
            page_title: "History · #{project.name}",
            project: project,
            active_tab: :history,
            membership: membership,
            page: page,
            not_found: false,
            canonical_url: Metadata.canonical(path)
          )

        {:noreply, assign_async(socket, :node_page, fn -> load_page(project, page) end)}

      {:error, :not_found} ->
        {:noreply, assign(socket, page_title: "Project not found", project: nil, not_found: true)}
    end
  end

  @impl true
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <article class="history-page space-y-6">
      <%= if @not_found do %>
        <Core.page_header
          eyebrow="404"
          title="Project not found"
          subtitle="There is no project at this address."
        >
          <:actions>
            <Core.button href="/" variant={:outline} size={:sm}>
              <Core.icon name="arrow-left" class="size-4" /> Back to Cadence
            </Core.button>
          </:actions>
        </Core.page_header>
      <% else %>
        <Core.page_header
          eyebrow="History"
          title={@project.name}
          subtitle={"Commits in #{@project.slug}, newest first."}
        >
          <:actions>
            <Core.button navigate={~p"/p/#{@project.slug}"} variant={:outline} size={:sm}>
              <Core.icon name="arrow-left" class="size-4" /> Back to project
            </Core.button>
          </:actions>
        </Core.page_header>

        <section
          class="history-section"
          aria-label="Commit history"
          data-local-vt-target="history"
        >
          <.async_result :let={page_data} assign={@node_page}>
            <:loading>
              <div class="space-y-3" aria-busy="true">
                <p class="sr-only">Loading history…</p>
                <div class="skeleton-block h-16 w-full"></div>
                <div class="skeleton-block h-16 w-full"></div>
                <div class="skeleton-block h-16 w-full"></div>
              </div>
            </:loading>

            <:failed>
              <Core.callout kind={:error} title="History unavailable">
                <p>The commit history could not be loaded.</p>
              </Core.callout>
            </:failed>

            <% current_page = Presentation.page_for(page_data.offset, page_data.limit) %>

            <div :if={page_data.total == 0} id="history-empty">
              <Core.empty_state
                icon="clock"
                title="No commits yet."
                message="Commits appear here as soon as the project receives history."
              />
            </div>

            <ul :if={page_data.nodes != []} class="history-list">
              <li :for={node <- page_data.nodes} id={"node-#{node.id}"} class="history-row">
                <.link
                  class="history-message hl"
                  navigate={~p"/p/#{@project.slug}/n/#{node.id}"}
                >
                  {node.message || "(no message)"}
                </.link>

                <span class="history-author">
                  {Presentation.import_author(node.session_metadata) || "—"}
                </span>

                <time class="history-date" datetime={DateTime.to_iso8601(node.created_at)}>
                  {Presentation.format_time(node.created_at)}
                </time>

                <.link
                  class="history-sha hl"
                  navigate={~p"/p/#{@project.slug}/n/#{node.id}"}
                >
                  <code>{String.slice(node.git_commit_sha, 0, 12)}</code>
                </.link>
              </li>
            </ul>

            <Core.pager
              :if={page_data.total == 0 or page_data.has_prev or page_data.has_next}
              class="history-pager"
              label="Commit history pages"
              page={current_page}
              total_pages={page_data.total_pages}
              prev_path={page_data.has_prev && ~p"/p/#{@project.slug}/history?#{[page: current_page - 1]}"}
              next_path={page_data.has_next && ~p"/p/#{@project.slug}/history?#{[page: current_page + 1]}"}
              prev_label="← Newer"
              next_label="Older →"
            />
          </.async_result>
        </section>
      <% end %>
    </article>
    """
  end

  defp load_page(project, page) do
    page_data = Portfolio.node_page(project.id, page)

    # Redaction happens on the loaded rows, inside the async task; the row in
    # the database is never mutated.
    nodes =
      Enum.map(page_data.nodes, fn node ->
        %{node | message: PublicContent.redact_message(node.message)}
      end)

    {:ok, %{node_page: %{page_data | nodes: nodes}}}
  end
end

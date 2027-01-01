defmodule Cadence.ServerWeb.RunLive.Index do
  @moduledoc """
  Member-only action run history for a project (spec §7.2, §8.3).

  The list is project-scoped and newest first. It is the traceable entry point
  from a run back to the immutable snapshot it executed: every row links the
  node that triggered it and the run detail page.

  ## Paging

  Rows are offset-paged 50 at a time under `?page=N` (≥ 1; junk means page 1),
  with newer/older `patch` links. `has_next` comes from the context's
  `limit + 1` read, so an empty page can only come from a hand-edited URL and
  links back to the newest runs.

  The rendered page number is derived from the **loaded** offset, never from the
  requested `?page`: an async reload keeps the previous result renderable until
  the new one arrives, so a synchronous page label would briefly disagree with
  the rows and could link to page N+1 twice. The `page` assign only drives the
  next reload.

  ## Freshness

  Authorization runs in `handle_params/3` because a refused visitor must be
  redirected, and an `assign_async` failure cannot navigate. `mount/3` stays
  database-free. Once connected, the socket subscribes to `project:<id>` and a
  `{:action_run_updated, …}` reloads the list **at the current offset**, so a
  viewer reading older history is never yanked back to page 1. Events are ids
  only; logs and commands never travel over PubSub.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.Server.Actions
  alias Cadence.Server.Actions.Runs
  alias Cadence.ServerWeb.{Presentation, ProjectPane, ReviewAccess}
  alias Cadence.ServerWeb.Components.Core

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Runs",
       project: nil,
       not_found: false,
       page: 1,
       subscribed_project_id: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case ReviewAccess.authorize(socket.assigns[:current_user], params["slug"]) do
      {:ok, project, membership} ->
        if Actions.enabled?() do
          user_id = socket.assigns.current_user.id
          page = Presentation.page_number(params["page"])

          socket =
            socket
            |> maybe_subscribe(project)
            |> assign(
              page_title: "Runs · #{project.name}",
              project: project,
              active_tab: :runs,
              membership: membership,
              page: page,
              not_found: false
            )

          {:noreply, assign_async(socket, :run_page, fn -> load_runs(project, user_id, page) end)}
        else
          {:noreply,
           socket
           |> put_flash(:error, "Action runs are disabled for this deployment.")
           |> push_navigate(to: ~p"/p/#{project.slug}")}
        end

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> put_flash(:error, "Only project members can see action runs.")
         |> push_navigate(to: ~p"/p/#{params["slug"]}")}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> unsubscribe()
         |> assign(page_title: "Project not found", project: nil, not_found: true)}
    end
  end

  @impl true
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:action_run_updated, project_id, _run_id, _status}, socket) do
    case socket.assigns.project do
      %{id: ^project_id} = project ->
        user_id = socket.assigns.current_user.id
        page = socket.assigns.page

        {:noreply, assign_async(socket, :run_page, fn -> load_runs(project, user_id, page) end)}

      _other ->
        {:noreply, socket}
    end
  end

  def handle_info({:project_deleted, project_id}, socket) do
    ProjectPane.project_deleted(socket, project_id)
  end

  # This socket also receives proposal/incident/push/preference events; none of
  # them can change the run list.
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <article class="run-page space-y-5">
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
          eyebrow="Action runs"
          title={@project.name}
          subtitle="Docker action runs executed against project snapshots."
        >
          <:actions>
            <Core.button navigate={~p"/p/#{@project.slug}"} variant={:outline} size={:sm}>
              <Core.icon name="arrow-left" class="size-4" /> Back to project
            </Core.button>
          </:actions>
        </Core.page_header>

        <Core.section_card class="run-queue" title="Runs">
          <div data-local-vt-target="runs">
          <.async_result :let={page_data} assign={@run_page}>
            <:loading>
              <div class="space-y-3" aria-busy="true">
                <p class="sr-only">Loading runs…</p>
                <div class="skeleton-block h-14 w-full"></div>
                <div class="skeleton-block h-14 w-full"></div>
              </div>
            </:loading>

            <:failed>
              <Core.callout kind={:error} title="Runs unavailable">
                <p>The run list could not be loaded.</p>
              </Core.callout>
            </:failed>

            <% current_page = Presentation.page_for(page_data.offset, page_data.limit) %>

            <Core.empty_state
              :if={page_data.runs == [] and current_page == 1}
              icon="play"
              title="No action runs yet."
              message="Run a project action from a node pane to see it here."
            />

            <Core.empty_state
              :if={page_data.runs == [] and current_page > 1}
              icon="play"
              title="No runs on this page."
              message="This page is past the newest runs."
            >
              <:actions>
                <Core.button patch={~p"/p/#{@project.slug}/runs?#{[page: 1]}"} variant={:outline} size={:sm}>
                  Back to the newest runs
                </Core.button>
              </:actions>
            </Core.empty_state>

            <ul :if={page_data.runs != []} class="run-list">
              <li :for={run <- page_data.runs} id={"run-#{run.id}"} class="run-row">
                <span class={Presentation.run_status_class(run.status)}>
                  {Presentation.run_status_label(run.status)}
                </span>

                <.link class="file-name hl" navigate={~p"/p/#{@project.slug}/runs/#{run.id}"}>
                  {run.action_name}
                </.link>

                <.link
                  class="muted text-xs"
                  navigate={~p"/p/#{@project.slug}/n/#{run.node_id}"}
                >
                  node {String.slice(run.node_id, 0, 8)}
                </.link>

                <span :if={is_integer(run.exit_code)} class="muted text-xs">
                  exit {run.exit_code}
                </span>

                <span :if={Presentation.run_duration(run.started_at, run.finished_at)} class="muted text-xs">
                  {Presentation.run_duration(run.started_at, run.finished_at)}
                </span>

                <span :if={run.created_at} class="muted text-xs">
                  <time datetime={DateTime.to_iso8601(run.created_at)}>
                    {Presentation.age(run.created_at)}
                  </time>
                </span>
              </li>
            </ul>

            <Core.pager
              :if={page_data.runs != [] and (page_data.has_prev or page_data.has_next)}
              class="run-pager"
              label="Run history pages"
              page={current_page}
              prev_path={page_data.has_prev && ~p"/p/#{@project.slug}/runs?#{[page: current_page - 1]}"}
              next_path={page_data.has_next && ~p"/p/#{@project.slug}/runs?#{[page: current_page + 1]}"}
              prev_label="← Newer runs"
              next_label="Older runs →"
            />
          </.async_result>
          </div>
        </Core.section_card>
      <% end %>
    </article>
    """
  end

  defp load_runs(project, user_id, page) do
    size = Runs.page_size()
    opts = [limit: size, offset: (page - 1) * size]

    # The async result carries one nested map: `assign_async/3` turns every key
    # in the returned map into an AsyncResult, so the page fields must live
    # under the single assigned key.
    case Runs.page(%{id: user_id}, project.id, opts) do
      {:ok, page_data} -> {:ok, %{run_page: page_data}}
      {:error, _reason} -> {:error, :not_loaded}
    end
  end

  # The project id is only known once the slug resolves, so subscription
  # happens in `handle_params/3`, never `mount/3`.
  defp maybe_subscribe(%{assigns: %{subscribed_project_id: current}} = socket, project) do
    cond do
      not connected?(socket) ->
        socket

      current == project.id ->
        socket

      true ->
        if current, do: Phoenix.PubSub.unsubscribe(Cadence.Server.PubSub, "project:#{current}")
        Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project.id}")
        assign(socket, :subscribed_project_id, project.id)
    end
  end

  defp unsubscribe(%{assigns: %{subscribed_project_id: nil}} = socket), do: socket

  defp unsubscribe(socket) do
    Phoenix.PubSub.unsubscribe(
      Cadence.Server.PubSub,
      "project:#{socket.assigns.subscribed_project_id}"
    )

    assign(socket, :subscribed_project_id, nil)
  end
end

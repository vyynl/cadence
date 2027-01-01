defmodule Cadence.ServerWeb.ProjectLive do
  @moduledoc """
  Public LiveView for a project's DAG and repository browser.

  This module owns the route, the root events, and the subscription lifecycle.
  The reads and state transitions behind them live in
  `Cadence.ServerWeb.ProjectPane` (including the quarantine cache and its
  rationale), and the selected-node markup lives in
  `Cadence.ServerWeb.Components.NodePane`. Keeping this module thin is
  deliberate: the pane and its data reads are the parts that change most.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.ServerWeb.Components.{Core, DAG, NodePane}
  alias Cadence.ServerWeb.ProjectPane

  @impl true
  def mount(_params, _session, socket) do
    {:ok, ProjectPane.base_assigns(socket)}
  end

  @impl true
  def handle_params(params, uri, socket) do
    case ProjectPane.handle_params(socket, params, uri) do
      {:loaded, socket, project_id} ->
        socket = subscribe(socket, project_id)
        {:noreply, ProjectPane.load_pane(socket, params)}

      {:redirect, socket} ->
        {:noreply, socket}

      {:not_found, socket, previous_project_id} ->
        {:noreply, unsubscribe(socket, previous_project_id)}
    end
  end

  @impl true
  def handle_event("toggle_pin", %{"id" => node_id}, socket) do
    ProjectPane.toggle_pin(socket, node_id)
  end

  def handle_event("toggle_starred", _params, socket) do
    ProjectPane.toggle_starred(socket)
  end

  def handle_event("toggle_visibility", _params, socket) do
    ProjectPane.toggle_visibility(socket)
  end

  def handle_event("cancel_delete_project", _params, socket) do
    ProjectPane.cancel_delete_project(socket)
  end

  def handle_event("delete_project", %{"slug" => slug}, socket) do
    ProjectPane.delete_project(socket, slug)
  end

  def handle_event("delete_project", _params, socket) do
    ProjectPane.delete_project(socket, "")
  end

  def handle_event("edit_primer", _params, socket) do
    ProjectPane.edit_primer(socket)
  end

  def handle_event("cancel_primer", _params, socket) do
    ProjectPane.cancel_primer(socket)
  end

  def handle_event("save_primer", %{"primer" => primer}, socket) do
    ProjectPane.save_primer(socket, primer)
  end

  def handle_event("save_primer", _params, socket) do
    ProjectPane.save_primer(socket, "")
  end

  def handle_event("toggle_raw", _params, socket) do
    ProjectPane.toggle_raw(socket)
  end

  @impl true
  def handle_event("run_action", %{"action" => action_name}, socket) do
    ProjectPane.run_action(socket, action_name)
  end

  def handle_event("run_action", _params, socket) do
    ProjectPane.run_forbidden(socket)
  end

  @impl true
  def handle_info({:incidents_changed, project_id, _incident_id, _proposal_id, node_id}, socket) do
    ProjectPane.incidents_changed(socket, project_id, node_id)
  end

  # A subscribed socket receives every project event; only incident changes can
  # affect the rendered pane (live DAG refresh is deliberately out of scope).
  def handle_info({:proposal_created, _project_id, _proposal_id}, socket), do: {:noreply, socket}

  def handle_info({:proposal_decided, _project_id, _proposal_id, _status}, socket),
    do: {:noreply, socket}

  def handle_info({:nodes_pushed, project_id, _node_ids}, socket) do
    ProjectPane.nodes_pushed(socket, project_id)
  end

  def handle_info({:preferences_updated, _project_id, _user_id}, socket), do: {:noreply, socket}

  # The project page does not render run state; a run started here navigates to
  # the run page, which owns its own subscription. Ignoring the event keeps the
  # pane from re-rendering on every status change.
  def handle_info({:action_run_updated, _project_id, _run_id, _status}, socket),
    do: {:noreply, socket}

  def handle_info({:project_deleted, project_id}, socket) do
    ProjectPane.project_deleted(socket, project_id)
  end

  # Future project-topic events must not crash the public page.
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <%= if @not_found do %>
      <article>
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
      </article>
    <% else %>
      <article class="space-y-5">
        <Core.page_header
          eyebrow="Project"
          title={@project.name}
          subtitle={@project.description}
        >
          <:meta>
            <div class="flex flex-wrap items-center gap-2 text-sm">
              <span class="muted">/{@project.slug}</span>
              <span :if={@imported?} class="flag-badge">imported</span>
              <span :if={@project.visibility == :private} class="flag-badge privacy-badge">
                private
              </span>
            </div>
          </:meta>
          <:actions>
            <Core.button
              :if={@can_manage? and !@editing_primer?}
              type="button"
              variant={:ghost}
              size={:sm}
              phx-click="edit_primer"
            >
              {if @project.description, do: "Edit primer", else: "Add primer"}
            </Core.button>
            <Core.button
              :if={@can_toggle_visibility?}
              type="button"
              variant={if @project.visibility == :private, do: :primary, else: :outline}
              size={:sm}
              class="visibility-button"
              phx-click="toggle_visibility"
              aria-pressed={to_string(@project.visibility == :private)}
              title={
                if @project.visibility == :private,
                  do: "Make project public",
                  else: "Make project private"
              }
            >
              <Core.icon
                name={if @project.visibility == :private, do: "lock", else: "eye"}
                class="size-4"
              />
              {if @project.visibility == :private, do: "Private", else: "Public"}
            </Core.button>
            <Core.button
              :if={@site_admin?}
              type="button"
              variant={if @project.starred, do: :primary, else: :outline}
              size={:sm}
              class={["star-button", @project.starred && "is-starred"]}
              phx-click="toggle_starred"
              aria-pressed={to_string(@project.starred)}
              title={if @project.starred, do: "Remove from dashboard spotlight", else: "Star for dashboard spotlight"}
            >
              <Core.icon name="star" class="size-4" />
              {if @project.starred, do: "Starred", else: "Star"}
            </Core.button>
          </:actions>
        </Core.page_header>

        <form :if={@editing_primer?} class="primer-form section-card" phx-submit="save_primer">
          <Core.field
            label="Project primer"
            for="project-primer"
            hint="One or two sentences (max 240 characters), shown here and on the portfolio spotlight."
            error={@primer_error}
          >
            <textarea
              id="project-primer"
              name="primer"
              maxlength="240"
              rows="2"
              class="textarea textarea-bordered w-full"
              placeholder="What is this project about?"
            >{@primer_value}</textarea>
          </Core.field>
          <div class="studio-form-actions">
            <Core.button type="submit" variant={:primary} size={:sm}>Save primer</Core.button>
            <Core.button type="button" variant={:ghost} size={:sm} phx-click="cancel_primer">
              Cancel
            </Core.button>
          </div>
        </form>

        <div class="project-home">
          <Core.callout :if={@node_total > @dag_layout.count} kind={:note}>
            <p>
              Showing the newest {@dag_layout.count} of {@node_total} commits.
              <.link class="link text-primary font-medium" navigate={~p"/p/#{@project.slug}/history"}>
                Browse the full history
              </.link>
            </p>
          </Core.callout>

          <div class={["project-overview", if(!@members, do: "project-overview-solo")]}>
            <section :if={@members} class="members-panel section-card" aria-label="Project members">
              <p class="eyebrow members-panel-title">Members ({length(@members)})</p>
              <ul>
                <li :for={%{membership: membership, user: user} <- @members}>
                  <span>{member_name(user, membership.user_id)}</span>
                  <span class="role-badge">{membership.role}</span>
                  <span :if={membership.approver} class="muted text-xs">approver</span>
                </li>
              </ul>
            </section>

            <div class="dag-rail" data-project-graph>
              <DAG.dag
                layout={@dag_layout}
                selected_id={@selected_node && @selected_node.id}
                project_slug={@project.slug}
              />
            </div>
          </div>

          <NodePane.pane
            project={@project}
            selected_node={@selected_node}
            docs_child={@docs_child}
            can_manage?={@can_manage?}
            can_pin?={@can_pin?}
            raw_view?={@raw_view?}
            quarantine={@quarantine}
            actions={@actions}
            membership={@membership}
            repo_action={@repo_action}
            current_path={@current_path}
            tree={@tree}
            file={@file}
            file_html={@file_html}
            readme_html={@readme_html}
            readme_name={@readme_name}
            readme_redacted?={@readme_redacted?}
            readme_notice={@readme_notice}
            path_error={@path_error}
            pane_delay={@dag_layout.pane_delay}
            provenance={@provenance}
            node_in_graph?={@node_in_graph?}
            history_page={@history_page}
          />
        </div>

        <details :if={@can_delete?} class="danger-zone section-card" open={@deleting_project?}>
          <summary class="btn btn-outline btn-error btn-sm hl">
            <Core.icon name="trash" class="size-4" /> Delete project
          </summary>
          <form phx-submit="delete_project">
            <p>
              This permanently deletes <strong>{@project.name}</strong>
              and its nodes, proposals, incidents, action runs, and stored objects.
              Type <strong>{@project.slug}</strong> to confirm.
            </p>
            <Core.field
              label="Project slug"
              for="delete-project-slug"
              error={@delete_error}
              hint={"Type #{@project.slug} exactly."}
            >
              <input
                id="delete-project-slug"
                name="slug"
                type="text"
                value={@delete_value}
                class={["input input-bordered w-full", @delete_error && "input-error"]}
                autocomplete="off"
                required
              />
            </Core.field>
            <div class="mt-2 flex flex-wrap items-center gap-2">
              <Core.button
                type="submit"
                variant={:error}
                size={:sm}
                phx-disable-with="Deleting…"
              >
                Delete permanently
              </Core.button>
              <Core.button
                type="button"
                variant={:ghost}
                size={:sm}
                phx-click="cancel_delete_project"
              >
                Cancel
              </Core.button>
            </div>
          </form>
        </details>
      </article>
    <% end %>
    """
  end

  defp member_name(nil, user_id), do: user_id
  defp member_name(user, _user_id), do: user.name || user.email || user.id

  # The project id is only known after the slug resolves, so subscription
  # happens in `handle_params/3`, never `mount/3`. The assign keeps repeated
  # patches idempotent and moves the subscription when the slug changes.
  defp subscribe(%{assigns: %{subscribed_project_id: current}} = socket, project_id) do
    cond do
      not connected?(socket) ->
        socket

      current == project_id ->
        socket

      true ->
        if current, do: Phoenix.PubSub.unsubscribe(Cadence.Server.PubSub, "project:#{current}")
        Phoenix.PubSub.subscribe(Cadence.Server.PubSub, "project:#{project_id}")
        assign(socket, :subscribed_project_id, project_id)
    end
  end

  defp unsubscribe(socket, nil), do: assign(socket, :subscribed_project_id, nil)

  defp unsubscribe(socket, project_id) do
    Phoenix.PubSub.unsubscribe(Cadence.Server.PubSub, "project:#{project_id}")
    assign(socket, :subscribed_project_id, nil)
  end
end

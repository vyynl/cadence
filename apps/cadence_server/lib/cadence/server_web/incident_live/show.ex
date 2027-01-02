defmodule Cadence.ServerWeb.IncidentLive.Show do
  @moduledoc """
  Decision-capable incident review page (spec §6.7, §7.2).

  Owners and granted approvers can inspect the flagged code with highlighted
  excerpts, toggle an explicit raw-value reveal, discuss the finding in a live
  comment thread, and resolve it as confirmed/acknowledged or disregard it as
  a false positive. Every event re-checks the fresh decider role.

  Evidence is loaded with `assign_async/3` and bounded by the same scan caps as
  public scanning. Raw evidence is never persisted or logged; comments are
  plain text escaped by HEEx.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.Server.{
    Accounts,
    Authorization,
    Incident,
    IncidentEvidence,
    Incidents,
    ProposalView
  }

  alias Cadence.ServerWeb.Components.Core
  alias Cadence.ServerWeb.{Presentation, ProjectPane, ReviewAccess}
  alias Cadence.Shared.UUID
  alias Phoenix.LiveView.AsyncResult

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Incident",
       project: nil,
       incident_id: nil,
       not_found: false,
       can_decide?: false,
       raw_view?: false,
       comment_body: "",
       subscribed_project_id: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case ReviewAccess.authorize_decider(socket.assigns[:current_user], params["slug"]) do
      {:ok, project, membership} ->
        socket =
          socket
          |> maybe_subscribe(project)
          |> assign(
            page_title: "Incident · #{project.name}",
            project: project,
            active_tab: :reviews,
            membership: membership,
            can_decide?: Authorization.can_decide?(membership),
            incident_id: normalize_id(params["incident_id"]),
            not_found: false,
            raw_view?: false,
            comment_body: ""
          )

        {:noreply, load_incident(socket)}

      {:error, :forbidden} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Only the project owner or a granted approver can review incidents."
         )
         |> push_navigate(to: ~p"/p/#{params["slug"]}")}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> unsubscribe()
         |> assign(
           page_title: "Project not found",
           project: nil,
           not_found: true,
           incident_id: nil
         )}
    end
  end

  @impl true
  def handle_event("add_comment", %{"body" => body}, socket) do
    project = socket.assigns.project
    user = socket.assigns[:current_user]

    if fresh_decider?(user, project) do
      case Incidents.add_comment(user, project.id, socket.assigns.incident_id, body) do
        {:ok, _comment} ->
          {:noreply,
           socket
           |> assign(:comment_body, "")
           |> put_flash(:info, "Comment added.")
           |> load_incident()}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           socket
           |> assign(:comment_body, body)
           |> put_flash(:error, comment_error(changeset))}

        {:error, :not_found} ->
          {:noreply,
           socket
           |> put_flash(:error, "This incident no longer exists.")
           |> load_incident()}

        {:error, _reason} ->
          {:noreply,
           socket
           |> assign(:comment_body, body)
           |> put_flash(:error, "The comment could not be added.")}
      end
    else
      {:noreply,
       revoked_access(socket, "Only the project owner or a granted approver may comment.")}
    end
  end

  def handle_event("toggle_raw", _params, socket) do
    project = socket.assigns.project
    user = socket.assigns[:current_user]

    if fresh_decider?(user, project) do
      {:noreply,
       socket
       |> assign(:raw_view?, not socket.assigns.raw_view?)
       |> load_incident()}
    else
      {:noreply,
       revoked_access(
         socket,
         "Only the project owner or a granted approver may view raw evidence."
       )}
    end
  end

  def handle_event("confirm", _params, socket), do: decide(socket, :confirmed)
  def handle_event("acknowledge", _params, socket), do: decide(socket, :acknowledged)
  def handle_event("resolve", _params, socket), do: decide(socket, :acknowledged)
  def handle_event("disregard", _params, socket), do: decide(socket, :false_positive)

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:incidents_changed, project_id, incident_id, _proposal_id, _node_id}, socket) do
    {:noreply,
     with_fresh_decider(socket, project_id, fn socket ->
       if socket.assigns.incident_id == incident_id, do: load_incident(socket), else: socket
     end)}
  end

  def handle_info({:incident_comment_added, project_id, incident_id, _comment_id}, socket) do
    {:noreply,
     with_fresh_decider(socket, project_id, fn socket ->
       if socket.assigns.incident_id == incident_id, do: load_incident(socket), else: socket
     end)}
  end

  def handle_info({:proposal_created, project_id, _proposal_id}, socket) do
    {:noreply, with_fresh_decider(socket, project_id, & &1)}
  end

  def handle_info({:proposal_decided, project_id, _proposal_id, _status}, socket) do
    {:noreply, with_fresh_decider(socket, project_id, & &1)}
  end

  def handle_info({:nodes_pushed, project_id, _node_ids}, socket) do
    {:noreply, with_fresh_decider(socket, project_id, & &1)}
  end

  def handle_info({:preferences_updated, project_id, _user_id}, socket) do
    {:noreply, with_fresh_decider(socket, project_id, & &1)}
  end

  def handle_info({:project_deleted, project_id}, socket) do
    ProjectPane.project_deleted(socket, project_id)
  end

  # Other project events cannot change this incident page.
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <article class="review-page incident-page space-y-5">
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
        <.async_result :let={state} assign={@incident_state}>
          <:loading>
            <div class="space-y-4" aria-busy="true">
              <p class="sr-only">Loading the incident…</p>
              <div class="skeleton-block h-10 w-2/3"></div>
              <div class="skeleton-block h-40 w-full"></div>
              <div class="skeleton-block h-32 w-full"></div>
            </div>
          </:loading>

          <:failed :let={reason}>
            <Core.page_header
              eyebrow="Incident review"
              title={if reason == {:error, :not_found}, do: "Incident not found", else: "Incident unavailable"}
              subtitle={
                if reason == {:error, :not_found},
                  do: "This project has no incident with that address.",
                  else: "The incident could not be loaded."
              }
            >
              <:actions>
                <Core.button navigate={~p"/p/#{@project.slug}/reviews"} variant={:outline} size={:sm}>
                  <Core.icon name="arrow-left" class="size-4" /> Back to reviews
                </Core.button>
              </:actions>
            </Core.page_header>
          </:failed>

          <Core.page_header eyebrow="Incident review" title={state.incident.title}>
            <:meta>
              <div class="space-y-1.5 text-sm">
                <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
                  <span class={Presentation.severity_badge_class(state.incident.severity)}>
                    {state.incident.severity}
                  </span>
                  <span class="incident-kind">{kind_label(state.incident.kind)}</span>
                  <span class={resolution_badge_class(state.incident)}>
                    {status_label(state.incident)}
                  </span>
                  <span :if={state.incident.created_at} class="muted">
                    opened
                    <time datetime={DateTime.to_iso8601(state.incident.created_at)}>
                      {Presentation.format_time(state.incident.created_at)}
                    </time>
                  </span>
                </div>
                <p class="muted flex flex-wrap items-center gap-2">
                  <span :if={state.incident.node_id}>
                    <a class="link text-primary" href={~p"/p/#{@project.slug}/n/#{state.incident.node_id}"}>
                      Node {String.slice(state.incident.node_id, 0, 8)}
                    </a>
                  </span>
                  <span :if={state.incident.proposal_id}>
                    <a
                      class="link text-primary"
                      href={~p"/p/#{@project.slug}/reviews/#{state.incident.proposal_id}"}
                    >
                      Proposal {String.slice(state.incident.proposal_id, 0, 8)}
                    </a>
                  </span>
                  <span :if={is_nil(state.incident.node_id) and is_nil(state.incident.proposal_id)}>
                    Project-wide
                  </span>
                </p>
              </div>
            </:meta>
            <:actions>
              <Core.button navigate={~p"/p/#{@project.slug}/reviews"} variant={:outline} size={:sm}>
                <Core.icon name="arrow-left" class="size-4" /> Reviews
              </Core.button>
            </:actions>
          </Core.page_header>

          <Core.section_card title="Flagged content" class="incident-evidence">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <p class="muted text-sm">
                {evidence_intro(state.evidence, state.incident)}
              </p>
              <Core.button
                :if={@can_decide? and state.evidence.files != []}
                variant={:outline}
                size={:sm}
                phx-click="toggle_raw"
                phx-disable-with="Loading…"
              >
                {if @raw_view?, do: "Hide raw values", else: "Reveal raw values"}
              </Core.button>
            </div>

            <div :if={@raw_view?} class="mt-3">
              <Core.callout kind={:warning}>
                <p>Raw view — unfiltered content. Do not share this screen.</p>
              </Core.callout>
            </div>

            <div :if={state.evidence.notice} class="mt-3">
              <Core.callout kind={if state.evidence.status == :clean, do: :success, else: :note}>
                <p>{state.evidence.notice}</p>
              </Core.callout>
            </div>

            <div :if={state.evidence.files != []} class="incident-evidence-files mt-4">
              <section
                :for={file <- state.evidence.files}
                class="incident-file"
                aria-label={"Flagged file #{file.path}"}
              >
                <header class="incident-file-head">
                  <code>{file.path}</code>
                  <span :if={file.sensitive_path?} class="badge status-badge status-pending">
                    sensitive path
                  </span>
                  <span :for={pattern <- file.patterns} class="badge status-badge status-rejected">
                    {pattern}
                  </span>
                </header>

                <p :if={file.redacted?} class="muted text-xs">
                  {if @raw_view?, do: "Raw values shown.", else: "Some values were redacted for security."}
                </p>
                <p :if={file.binary?} class="muted text-sm">Binary file not shown.</p>
                <p
                  :if={not file.binary? and file.lines == [] and not file.truncated?}
                  class="muted text-sm"
                >
                  {if file.sensitive_path?,
                    do: "Sensitive path body hidden. Reveal raw values to inspect this file.",
                    else: "No lines available for this file."}
                </p>
                <p
                  :if={not file.binary? and file.lines == [] and file.truncated?}
                  class="muted text-sm"
                >
                  File too large to show an excerpt.
                </p>

                <div
                  :if={file.lines != []}
                  class="incident-code file-lines-mono"
                  role="group"
                  aria-label={"Flagged lines for #{file.path}"}
                >
                  <div
                    :for={line <- file.lines}
                    class={["incident-code-line", line.highlighted? && "is-flagged"]}
                    data-line-number={line.number}
                  >
                    <span class="line-number">{line.number}</span>
                    <span class="line-text">
                      <span
                        :for={segment <- line.segments}
                        class={segment.highlight? && "incident-hit"}
                      >{segment.text}</span>
                    </span>
                  </div>
                </div>

                <p :if={file.truncated?} class="muted text-xs">Excerpt truncated.</p>
              </section>
            </div>

            <p :if={state.evidence.truncated?} class="muted text-sm mt-3">
              Additional flagged files or lines were omitted to keep this view bounded.
            </p>
          </Core.section_card>

          <Core.section_card title="Finding details" class="incident-detail-meta">
            <dl class="incident-details">
              <%= for {label, value} <- details_pairs(state.incident.details) do %>
                <dt>{label}</dt>
                <dd>{value}</dd>
              <% end %>
              <dt :if={state.resolved_by_user}>resolved by</dt>
              <dd :if={state.resolved_by_user}>{identity(state.resolved_by_user)}</dd>
              <dt :if={state.incident.resolved_at}>resolved</dt>
              <dd :if={state.incident.resolved_at}>
                <time datetime={DateTime.to_iso8601(state.incident.resolved_at)}>
                  {Presentation.format_time(state.incident.resolved_at)}
                </time>
              </dd>
            </dl>
          </Core.section_card>

          <Core.section_card
            :if={@can_decide? and state.incident.status == :open}
            title="Decision"
            class="space-y-3"
          >
            <p class="muted text-sm">
              Confirm keeps the quarantine in place. Disregard records a false-positive
              resolution and releases scan quarantine when no other open critical finding remains.
            </p>
            <div class="flex flex-wrap items-center gap-2">
              <Core.button
                variant={:primary}
                phx-click={if confirmable?(state.incident), do: "confirm", else: "acknowledge"}
                phx-disable-with="Resolving…"
              >
                {resolve_label(state.incident)}
              </Core.button>
              <Core.button
                :if={disregardable?(state.incident)}
                variant={:soft}
                phx-click="disregard"
                phx-disable-with="Disregarding…"
              >
                Disregard as false positive
              </Core.button>
            </div>
          </Core.section_card>

          <Core.section_card :if={state.incident.status != :open} title="Decision">
            <p class="muted text-sm">
              This incident was resolved as {resolution_label(state.incident.resolution)}
              <span :if={state.incident.resolved_at}>
                at {Presentation.format_time(state.incident.resolved_at)}
              </span>.
            </p>
          </Core.section_card>

          <Core.section_card title="Discussion" class="incident-comments">
            <p :if={state.comments == []} class="muted text-sm">
              No comments yet. Use this thread to discuss the finding with other reviewers.
            </p>
            <ul :if={state.comments != []} class="comment-list">
              <li :for={comment <- state.comments} class="comment-row">
                <p class="comment-meta">
                  <strong>{identity(Map.get(state.authors, comment.author_id))}</strong>
                  <span class="muted">
                    <time datetime={DateTime.to_iso8601(comment.created_at)}>
                      {Presentation.format_time(comment.created_at)}
                    </time>
                  </span>
                </p>
                <p class="comment-body">{comment.body}</p>
              </li>
            </ul>

            <form
              :if={@can_decide?}
              phx-submit="add_comment"
              class="comment-form space-y-2"
            >
              <label for="incident-comment-body" class="field-label">Add a comment</label>
              <textarea
                id="incident-comment-body"
                name="body"
                rows="3"
                maxlength={Cadence.Server.IncidentComment.max_body_length()}
                class="textarea textarea-bordered w-full"
                placeholder="Share your assessment…"
                required
              >{@comment_body}</textarea>
              <Core.button type="submit" variant={:primary} size={:sm} phx-disable-with="Posting…">
                Post comment
              </Core.button>
            </form>
          </Core.section_card>
        </.async_result>
      <% end %>
    </article>
    """
  end

  defp load_incident(socket) do
    project = socket.assigns.project
    incident_id = socket.assigns.incident_id
    user_id = socket.assigns.current_user.id
    raw_view? = socket.assigns.raw_view?

    assign_async(socket, :incident_state, fn ->
      load_payload(project, incident_id, user_id, raw_view?)
    end)
  end

  defp load_payload(project, incident_id, user_id, raw_view?) do
    actor = %{id: user_id}

    with {:ok, incident} <- Incidents.get(actor, project.id, incident_id),
         {:ok, comments} <- Incidents.list_comments(actor, project.id, incident_id) do
      author_ids =
        [incident.resolved_by | Enum.map(comments, & &1.author_id)]
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      authors = Accounts.users_by_ids(author_ids)
      evidence = IncidentEvidence.build(project, incident, raw?: raw_view?)

      {:ok,
       %{
         incident_state: %{
           incident: incident,
           comments: comments,
           authors: authors,
           resolved_by_user: Map.get(authors, incident.resolved_by),
           evidence: evidence
         }
       }}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp decide(socket, resolution) do
    project = socket.assigns.project
    user = socket.assigns[:current_user]

    if fresh_decider?(user, project) do
      result =
        Incidents.resolve(user, project.id, socket.assigns.incident_id,
          resolution: resolution,
          verify: &ProposalView.verify_resolution/1
        )

      socket =
        socket
        |> refresh_roles(project)
        |> flash_resolution(result)

      socket =
        if socket.assigns.can_decide? do
          load_incident(socket)
        else
          revoked_access(
            socket,
            "Only the project owner or a granted approver may decide incidents."
          )
        end

      {:noreply, socket}
    else
      {:noreply,
       revoked_access(
         socket,
         "Only the project owner or a granted approver may decide incidents."
       )}
    end
  end

  defp refresh_roles(socket, nil) do
    assign(socket, membership: nil, can_decide?: false)
  end

  defp refresh_roles(socket, %{} = project) do
    membership = Authorization.membership(socket.assigns.current_user.id, project.id)

    assign(socket,
      membership: membership,
      can_decide?: Authorization.can_decide?(membership)
    )
  end

  defp with_fresh_decider(socket, project_id, fun) do
    if matching_project?(socket, project_id) do
      socket = refresh_roles(socket, socket.assigns.project)

      if socket.assigns.can_decide? do
        fun.(socket)
      else
        revoked_access(
          socket,
          "Only the project owner or a granted approver can review incidents."
        )
      end
    else
      socket
    end
  end

  defp revoked_access(socket, message) do
    socket =
      socket
      |> assign(
        raw_view?: false,
        can_decide?: false,
        incident_state: AsyncResult.loading()
      )
      |> put_flash(:error, message)

    case socket.assigns.project do
      %{slug: slug} ->
        socket
        |> unsubscribe()
        |> push_navigate(to: ~p"/p/#{slug}")

      _other ->
        socket
    end
  end

  defp matching_project?(socket, project_id) do
    match?(%{id: ^project_id}, socket.assigns.project)
  end

  defp fresh_decider?(_user, nil), do: false
  defp fresh_decider?(nil, _project), do: false

  defp fresh_decider?(%{id: user_id}, %{} = project) do
    Authorization.can_decide?(Authorization.membership(user_id, project.id))
  end

  defp flash_resolution(socket, {:ok, %Incident{resolution: :false_positive}}) do
    put_flash(socket, :info, "Incident disregarded as a false positive.")
  end

  defp flash_resolution(socket, {:ok, _incident}) do
    put_flash(socket, :info, "Incident resolved.")
  end

  defp flash_resolution(socket, {:error, :still_risky}) do
    put_flash(
      socket,
      :error,
      "The result still contains sensitive content. Reject the proposal and re-propose."
    )
  end

  defp flash_resolution(socket, {:error, :unverifiable}) do
    put_flash(socket, :error, "The result could not be scanned, so the incident stays open.")
  end

  defp flash_resolution(socket, {:error, :integrity_failed}) do
    put_flash(
      socket,
      :error,
      "The stored result is no longer verifiable against the proposal, so the incident stays open. Reject it and re-propose."
    )
  end

  defp flash_resolution(socket, {:error, :not_disregardable}) do
    put_flash(socket, :error, "This incident cannot be disregarded as a false positive.")
  end

  defp flash_resolution(socket, {:error, :not_found}) do
    put_flash(socket, :error, "This incident no longer exists.")
  end

  defp flash_resolution(socket, {:error, :forbidden}) do
    put_flash(
      socket,
      :error,
      "Only the project owner or a granted approver may decide incidents."
    )
  end

  defp flash_resolution(socket, {:error, _reason}) do
    put_flash(socket, :error, "The incident could not be resolved.")
  end

  defp comment_error(%Ecto.Changeset{}) do
    "Comments must be non-blank and at most #{Cadence.Server.IncidentComment.max_body_length()} characters."
  end

  defp evidence_intro(%{status: :ok}, _incident) do
    "The excerpts below show this finding's current scanner evidence. Highlighted spans are the flagged values."
  end

  defp evidence_intro(_evidence, _incident) do
    "Current scanner evidence for this incident."
  end

  defp status_label(%Incident{status: :open}), do: "open"

  defp status_label(%Incident{status: :resolved, resolution: resolution}),
    do: resolution_label(resolution)

  defp resolution_badge_class(%Incident{status: :resolved, resolution: :false_positive}),
    do: "badge status-badge status-approved"

  defp resolution_badge_class(%Incident{status: :resolved}),
    do: "badge status-badge status-rejected"

  defp resolution_badge_class(%Incident{status: :open}),
    do: "badge status-badge status-pending"

  defp resolution_label(:false_positive), do: "false positive"
  defp resolution_label(:confirmed), do: "confirmed"
  defp resolution_label(:acknowledged), do: "acknowledged"
  defp resolution_label(_other), do: "resolved"

  defp confirmable?(%Incident{kind: kind})
       when kind in [:secret_detected, :scan_incomplete],
       do: true

  defp confirmable?(_incident), do: false

  defp resolve_label(%Incident{} = incident) do
    if confirmable?(incident), do: "Confirm finding", else: "Acknowledge"
  end

  defp disregardable?(%Incident{
         severity: :critical,
         kind: kind,
         node_id: node_id,
         proposal_id: proposal_id
       })
       when kind in [:secret_detected, :scan_incomplete] and
              (is_binary(node_id) or is_binary(proposal_id)),
       do: true

  defp disregardable?(_incident), do: false

  defp kind_label(:secret_detected), do: "secret detected"
  defp kind_label(:scan_incomplete), do: "scan incomplete"
  defp kind_label(:meld_failed), do: "meld failed"
  defp kind_label(:agent_output_invalid), do: "agent output invalid"
  defp kind_label(:missing_objects), do: "missing objects"
  defp kind_label(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp kind_label(_kind), do: "incident"

  defp details_pairs(details) when is_map(details) do
    [
      {"patterns", patterns_value(Map.get(details, "patterns", Map.get(details, :patterns)))},
      {"sensitive paths",
       sensitive_paths_value(
         Map.get(details, "sensitive_paths", Map.get(details, :sensitive_paths))
       )},
      {"stage", reason_value(Map.get(details, "stage", Map.get(details, :stage)))},
      {"reason", reason_value(Map.get(details, "reason", Map.get(details, :reason)))}
    ]
    |> Enum.reject(fn {_label, value} -> is_nil(value) end)
  end

  defp details_pairs(_details), do: []

  defp patterns_value(patterns) when is_list(patterns) and patterns != [] do
    names =
      patterns
      |> Enum.filter(&(is_binary(&1) or is_atom(&1)))
      |> Enum.map(&to_string/1)
      |> Enum.take(8)

    if names == [], do: nil, else: Enum.join(names, ", ")
  end

  defp patterns_value(_patterns), do: nil

  defp sensitive_paths_value(count) when is_integer(count) and count > 0 do
    "#{count} sensitive #{if count == 1, do: "path", else: "paths"} hidden"
  end

  defp sensitive_paths_value(_count), do: nil

  defp reason_value(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp reason_value(value) when is_atom(value) and not is_nil(value),
    do: Atom.to_string(value)

  defp reason_value(_value), do: nil

  defp identity(nil), do: "unknown"
  defp identity(%{email: email}) when is_binary(email) and email != "", do: email
  defp identity(%{name: name}) when is_binary(name) and name != "", do: name
  defp identity(%{id: id}) when is_binary(id), do: id
  defp identity(_user), do: "unknown"

  defp normalize_id(id) do
    case UUID.cast(id) do
      {:ok, uuid} -> uuid
      :error -> id
    end
  end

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

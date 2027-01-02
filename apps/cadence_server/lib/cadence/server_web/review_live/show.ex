defmodule Cadence.ServerWeb.ReviewLive.Show do
  @moduledoc """
  Decision-capable review page for one proposal (spec §6.6, §6.7, §7.2).

  Shows the decision state, the proposer/reviewer identities (members only —
  the public `/proposals/:token` page never renders identities), the parents or
  promotion target, and a bounded line-level review workspace for a clean,
  non-isolated meld result (spec §7.6), plus an integrity notice when the stored
  result cannot be verified. The workspace defaults to the first changed file
  and supports `?file=path&line=N` selection; quarantined/isolated results use
  the generic hidden notice and never compute file content.

  Decisions go through `Cadence.Server.Proposals`, never through this module:
  the LiveView re-checks `can_decide?/1` on every event (Iron Law 10) and maps
  the context's errors to flashes. Diff content is escaped plain text; there is
  no raw toggle or Markdown rendering of result files.

  Authorization runs in `handle_params/3` (a refused visitor must be redirected)
  while the review payload is loaded with `assign_async/3`, so the expiring
  work — the capped result walks and the integrity walk — never runs in
  `mount/3`. An isolated proposal skips the result walks entirely.

  ## Freshness

  The payload (including `isolated?`, and the result diff when the result is not
  isolated) is recomputed on every `handle_params`, after every decision, and
  when the project topic announces this proposal's decision or an incident that
  touches it. An incident is
  relevant when it is proposal-linked, or when it quarantines the node approval
  would promote/attach (`Proposals.decision_node/1`): that node blocks the
  decision even though it does not isolate the result. Incidents on unrelated
  nodes are ignored so they never pay the capped blob walks. Every handled
  project event re-reads the membership, and a revoked grant fails closed by
  clearing the page payload and redirecting out of the review page. The
  decision itself also re-reads the membership and the context re-checks
  incidents and roles, so a stale click still fails closed with
  `:blocked`/`:forbidden`.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.Server.{
    Accounts,
    Authorization,
    Incidents,
    Portfolio,
    ProposalView,
    Proposals,
    PublicContent
  }

  alias Cadence.ServerWeb.Components.{Core, ProposalResult, ProposalReview}
  alias Cadence.ServerWeb.{Presentation, ProjectPane, ReviewAccess}
  alias Cadence.Shared.{Project, UUID}
  alias Phoenix.LiveView.AsyncResult

  @review_error "Only the project owner or a granted approver can review proposals."

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Review",
       project: nil,
       proposal_id: nil,
       not_found: false,
       can_decide?: false,
       can_manage?: false,
       selected_file: nil,
       selected_line: nil,
       subscribed_project_id: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case ReviewAccess.authorize_decider(socket.assigns[:current_user], params["slug"]) do
      {:ok, project, membership} ->
        proposal_id = normalize_id(params["proposal_id"])

        same_review? =
          case socket.assigns[:project] do
            %Project{id: id} ->
              id == project.id and socket.assigns[:proposal_id] == proposal_id and
                review_loaded?(socket)

            _other ->
              false
          end

        socket =
          socket
          |> maybe_subscribe(project)
          |> assign(
            page_title: "Review · #{project.name}",
            project: project,
            active_tab: :reviews,
            membership: membership,
            proposal_id: proposal_id,
            selected_file: normalize_file(params["file"]),
            selected_line: parse_line(params["line"]),
            not_found: false,
            can_decide?: Authorization.can_decide?(membership),
            can_manage?: Authorization.can_manage?(membership)
          )

        if same_review? do
          {:noreply, socket}
        else
          {:noreply, load_review(socket)}
        end

      {:error, :forbidden} ->
        # `push_navigate/2` accepts only :to/:replace — a `flash:` option is
        # silently dropped. Put the flash on the socket so the live_redirect
        # payload carries it.
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Only the project owner or a granted approver can review proposals."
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
           can_decide?: false,
           can_manage?: false
         )}
    end
  end

  @impl true
  def handle_event("approve", _params, socket), do: decide(socket, :approved)

  def handle_event("reject", _params, socket), do: decide(socket, :rejected)

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:proposal_decided, project_id, proposal_id, _status}, socket) do
    {:noreply,
     with_fresh_decider(socket, project_id, @review_error, fn socket ->
       if socket.assigns.proposal_id == proposal_id, do: load_review(socket), else: socket
     end)}
  end

  def handle_info({:incidents_changed, project_id, _incident_id, proposal_id, node_id}, socket) do
    {:noreply,
     with_fresh_decider(socket, project_id, @review_error, fn socket ->
       if incident_relevant?(socket, proposal_id, node_id), do: load_review(socket), else: socket
     end)}
  end

  # A subscribed socket receives every project event; a creation elsewhere, a
  # pushed node, and preference writes cannot change this proposal, but they
  # still re-check the decider role so a revoked grant fails closed.
  def handle_info({:proposal_created, project_id, _proposal_id}, socket) do
    {:noreply, with_fresh_decider(socket, project_id, @review_error, & &1)}
  end

  def handle_info({:nodes_pushed, project_id, _node_ids}, socket) do
    {:noreply, with_fresh_decider(socket, project_id, @review_error, & &1)}
  end

  def handle_info({:preferences_updated, project_id, _user_id}, socket) do
    {:noreply, with_fresh_decider(socket, project_id, @review_error, & &1)}
  end

  def handle_info({:project_deleted, project_id}, socket) do
    ProjectPane.project_deleted(socket, project_id)
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <article class="review-page space-y-5">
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
        <.async_result :let={review} assign={@review}>
          <:loading>
            <div class="space-y-4" aria-busy="true">
              <p class="sr-only">Loading the proposal…</p>
              <div class="skeleton-block h-10 w-2/3"></div>
              <div class="skeleton-block h-40 w-full"></div>
              <div class="skeleton-block h-40 w-full"></div>
            </div>
          </:loading>

          <:failed :let={reason}>
            <Core.page_header
              eyebrow="Review"
              title={if reason == {:error, :not_found}, do: "Proposal not found", else: "Proposal unavailable"}
              subtitle={
                if reason == {:error, :not_found},
                  do: "This project has no proposal with that address.",
                  else: "The proposal could not be loaded."
              }
            >
              <:actions>
                <Core.button navigate={~p"/p/#{@project.slug}/reviews"} variant={:outline} size={:sm}>
                  <Core.icon name="arrow-left" class="size-4" /> Back to reviews
                </Core.button>
              </:actions>
            </Core.page_header>
          </:failed>

          <Core.page_header
            eyebrow="Proposal"
            title={Presentation.kind_title(review.proposal.kind)}
          >
            <:meta>
              <div class="space-y-1.5 text-sm">
                <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
                  <span class={Presentation.status_badge_class(review.proposal.status)}>
                    {review.proposal.status}
                  </span>
                  <span :if={review.proposal.created_at} class="muted">
                    opened
                    <time datetime={DateTime.to_iso8601(review.proposal.created_at)}>
                      {Presentation.format_time(review.proposal.created_at)}
                    </time>
                  </span>
                  <span :if={review.proposal.decided_at} class="muted">
                    decided
                    <time datetime={DateTime.to_iso8601(review.proposal.decided_at)}>
                      {Presentation.format_time(review.proposal.decided_at)}
                    </time>
                  </span>
                </div>
                <p class="muted">
                  Proposed by {identity(review.proposer, @can_manage?)}
                  <span :if={review.reviewer}>
                    · Reviewed by {identity(review.reviewer, @can_manage?)}
                  </span>
                </p>
                <p :if={Portfolio.public?(@project)}>
                  <a
                    class="link text-primary font-medium"
                    href={~p"/proposals/#{review.proposal.token}?public=1"}
                  >
                    Public read-only link
                  </a>
                </p>
              </div>
            </:meta>
            <:actions>
              <Core.button navigate={~p"/p/#{@project.slug}/reviews"} variant={:outline} size={:sm}>
                <Core.icon name="arrow-left" class="size-4" /> Reviews
              </Core.button>
            </:actions>
          </Core.page_header>

          <Core.section_card
            :if={@can_decide? and review.proposal.status == :pending}
            title="Decision"
            class="space-y-3"
          >
            <%= if approvable?(review) do %>
              <Core.button
                variant={:primary}
                phx-click="approve"
                phx-disable-with="Deciding…"
              >
                Approve
              </Core.button>
            <% else %>
              <p class="muted text-sm">{blocked_reason(review)}</p>
            <% end %>

            <Core.button
              variant={:error}
              phx-click="reject"
              phx-disable-with="Deciding…"
            >
              Reject
            </Core.button>
          </Core.section_card>

          <Core.section_card
            :if={review.proposal.status != :pending}
            title="Decision"
            class="proposal-result"
          >
            <p class="muted text-sm">
              This proposal was {review.proposal.status}. Only pending proposals can be decided.
            </p>
            <p :if={review.result_node}>
              <a class="link text-primary font-medium" href={~p"/p/#{@project.slug}/n/#{review.result_node.id}"}>
                View the {if review.proposal.kind == :meld, do: "meld", else: "promoted"} node
              </a>
            </p>
          </Core.section_card>

          <Core.section_card class="proposal-result">
            <%= if review.diffs do %>
              <ProposalReview.workspace
                diffs={review.diffs}
                selected_file={selected_file(review, @selected_file)}
                selected_line={@selected_line}
                project_slug={@project.slug}
                proposal_id={review.proposal.id}
              />
            <% else %>
              <ProposalResult.result
                result={if review.isolated?, do: :isolated, else: review.result}
                audience={:review}
                project_slug={@project.slug}
                target_node={review.target_node}
              />
            <% end %>

            <Core.callout :if={review.integrity != :ok} kind={:warning}>
              <p>
                The stored result could not be verified ({integrity_label(review.integrity)}), so it cannot be approved.
              </p>
            </Core.callout>
          </Core.section_card>

          <Core.section_card title="Parents" class="proposal-parents">
            <ul :if={review.parents != []} class="file-tree">
              <li :for={parent <- review.parents} class="space-y-1">
                <a class="file-row hl" href={~p"/p/#{@project.slug}/n/#{parent.id}"}>
                  <span class="file-kind">node</span>
                  <span class="file-name">{redact_message(parent.message) || "(no message)"}</span>
                </a>
                <p class="muted flex flex-wrap items-center gap-2 px-3 pb-2 text-xs">
                  <span class="flag-badge">{Presentation.format_flags(parent.flags, parent.pinned)}</span>
                  <code>{String.slice(parent.git_commit_sha, 0, 12)}</code>
                </p>
              </li>
            </ul>

            <p :if={review.parents == []} class="muted text-sm">No parent nodes are available.</p>
          </Core.section_card>
        </.async_result>
      <% end %>
    </article>
    """
  end

  defp load_review(%{assigns: %{can_decide?: false}} = socket), do: socket

  defp load_review(socket) do
    socket = refresh_project(socket)
    project = socket.assigns.project
    proposal_id = socket.assigns.proposal_id
    user_id = socket.assigns.current_user.id

    assign_async(socket, :review, fn -> load_payload(project, proposal_id, user_id) end)
  end

  defp refresh_project(%{assigns: %{project: %Project{id: id}}} = socket) do
    case Portfolio.get_project(id) do
      {:ok, fresh} -> assign(socket, :project, fresh)
      _other -> socket
    end
  end

  defp refresh_project(socket), do: socket

  # The project id is only known once the slug resolves, so subscription
  # happens in `handle_params/3`, never `mount/3`. The assign keeps repeated
  # patches idempotent and lets a project switch move the subscription rather
  # than join a second topic.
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

  # An incident matters when it touches this proposal or the node the decision
  # would promote/attach. Anything else keeps the page — and the capped blob
  # walks — untouched.
  defp incident_relevant?(socket, proposal_id, node_id) do
    incident_relevant?(
      socket.assigns.proposal_id,
      decision_node_ids(socket),
      review_loaded?(socket),
      proposal_id,
      node_id
    )
  end

  @doc false
  # Pure decision used by `incident_relevant?/3`. Before the first successful
  # load there are no decision node ids, so every incident forces one reload
  # instead of being dropped; afterwards the proposal/node check applies.
  def incident_relevant?(local_proposal_id, decision_node_ids, loaded?, proposal_id, node_id) do
    proposal_id == local_proposal_id or node_id in decision_node_ids or not loaded?
  end

  defp review_loaded?(socket) do
    match?(%AsyncResult{ok?: true}, socket.assigns.review)
  end

  defp decision_node_ids(socket) do
    case socket.assigns.review do
      %AsyncResult{ok?: true, result: %{} = review} -> Map.get(review, :decision_node_ids, [])
      _other -> []
    end
  end

  defp with_fresh_decider(socket, project_id, message, fun) do
    if match?(%{id: ^project_id}, socket.assigns.project) do
      socket = refresh_roles(socket, socket.assigns.project)
      if socket.assigns.can_decide?, do: fun.(socket), else: revoked_access(socket, message)
    else
      socket
    end
  end

  # D6: a revoked grant must stop rendering the controls (and emails) on the
  # next project event, not only after a reload.
  defp refresh_roles(socket, project) do
    membership = Authorization.membership(socket.assigns.current_user.id, project.id)

    assign(socket,
      can_decide?: Authorization.can_decide?(membership),
      can_manage?: Authorization.can_manage?(membership)
    )
  end

  defp revoked_access(socket, message) do
    socket =
      socket
      |> assign(
        can_decide?: false,
        can_manage?: false,
        review: AsyncResult.loading()
      )
      |> put_flash(:error, message)

    case socket.assigns.project do
      %Project{slug: slug} ->
        socket
        |> unsubscribe()
        |> push_navigate(to: ~p"/p/#{slug}")

      _other ->
        socket
    end
  end

  defp load_payload(project, proposal_id, user_id) do
    case Proposals.get(%{id: user_id}, project.id, proposal_id) do
      {:ok, proposal} -> {:ok, %{review: review(project, proposal)}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp review(project, proposal) do
    identities =
      Accounts.users_by_ids(Enum.reject([proposal.proposer_id, proposal.reviewer_id], &is_nil/1))

    decision_node = Proposals.decision_node(proposal)
    isolated? = ProposalView.isolated?(proposal)
    base_result = if(isolated?, do: nil, else: ProposalView.result(project, proposal))

    {result, diffs} =
      case {isolated?, base_result} do
        {false, {:ok, %{quarantined?: false}}} ->
          case ProposalView.review_diffs(project, proposal) do
            {:ok, diffs} -> {base_result, diffs}
            {:error, reason} -> {{:error, reason}, nil}
            :none -> {base_result, nil}
          end

        _other ->
          {base_result, nil}
      end

    %{
      proposal: proposal,
      proposer: Map.get(identities, proposal.proposer_id),
      reviewer: Map.get(identities, proposal.reviewer_id),
      parents: ProposalView.parents(proposal),
      target_node: ProposalView.target_node(proposal),
      isolated?: isolated?,
      # Isolation hides the result, so its walks and cache entry would be dead
      # work. `isolated?` is read only by `approvable?/1` and `blocked_reason/1`;
      # the template maps it to `:isolated` and never reads `result` here, which
      # stays nil for an isolated proposal.
      result: result,
      diffs: diffs,
      integrity: Proposals.result_integrity(project.id, proposal),
      result_node: Proposals.result_node(proposal),
      # The context refuses approval when an open critical incident quarantines
      # this node (`Proposals.ensure_node_approvable/2`); the page must agree.
      node_blocked?:
        not is_nil(decision_node) and Incidents.blocking_node?(project.id, decision_node.id),
      decision_node_ids: if(decision_node, do: [decision_node.id], else: [])
    }
  end

  defp decide(socket, decision) do
    project = socket.assigns.project
    user = socket.assigns[:current_user]

    if fresh_decider?(user, project) do
      result = decision_call(user, project, socket.assigns.proposal_id, decision)

      socket =
        socket
        |> refresh_roles(project)
        |> flash_decision(result)

      socket =
        if socket.assigns.can_decide? do
          load_review(socket)
        else
          revoked_access(socket, "Only the project owner or a granted approver may decide.")
        end

      {:noreply, socket}
    else
      {:noreply,
       revoked_access(socket, "Only the project owner or a granted approver may decide.")}
    end
  end

  defp decision_call(%{id: user_id}, project, proposal_id, :approved),
    do: Proposals.approve(%{id: user_id}, project.id, proposal_id)

  defp decision_call(%{id: user_id}, project, proposal_id, :rejected),
    do: Proposals.reject(%{id: user_id}, project.id, proposal_id)

  defp flash_decision(socket, {:ok, proposal}) do
    put_flash(socket, :info, "Proposal #{proposal.status}.")
  end

  defp flash_decision(socket, {:error, reason}) do
    put_flash(socket, :error, decision_error(reason))
  end

  # Mount authorization is not enough: every event re-reads the membership.
  defp fresh_decider?(_user, nil), do: false
  defp fresh_decider?(nil, _project), do: false

  defp fresh_decider?(%{id: user_id}, %{} = project) do
    Authorization.can_decide?(Authorization.membership(user_id, project.id))
  end

  defp decision_error(:blocked),
    do: "A critical incident is open. Resolve it before deciding, or reject and re-propose."

  defp decision_error(:integrity_failed),
    do: "The meld result could not be verified, so the proposal was not approved."

  defp decision_error(:invalid_transition),
    do: "This proposal has already been decided."

  defp decision_error(:forbidden),
    do: "Only the project owner or a granted approver may decide."

  defp decision_error(:not_found), do: "This proposal no longer exists."

  defp decision_error(_reason), do: "The decision could not be recorded."

  # A decision may only be approved when the reviewer could actually see the
  # result: isolated, unverifiable, quarantined, too large, or missing results
  # are all "review blind" and must fail closed here as well as in the context.
  # The node the decision would move the line onto is checked too: a node
  # incident blocks the context even when the result itself is readable.
  defp approvable?(%{node_blocked?: true}), do: false
  defp approvable?(%{isolated?: true}), do: false
  defp approvable?(%{integrity: integrity}) when integrity != :ok, do: false
  defp approvable?(%{proposal: %{kind: :promotion}}), do: true

  defp approvable?(%{proposal: %{kind: :meld}, result: {:ok, %{quarantined?: false}}}), do: true

  defp approvable?(_review), do: false

  defp blocked_reason(%{node_blocked?: true}),
    do:
      "Approval is blocked: a critical incident quarantines the node this proposal would promote or attach. Resolve it first."

  defp blocked_reason(%{isolated?: true}),
    do:
      "Approval is blocked until the open critical incident is resolved, or reject and re-propose."

  defp blocked_reason(%{integrity: integrity}) when integrity != :ok,
    do: "Approval is blocked: the result could not be verified (#{integrity_label(integrity)})."

  defp blocked_reason(%{result: {:ok, %{quarantined?: true}}}),
    do:
      "Approval is blocked: the result is hidden for review. Resolve the incident or reject and re-propose."

  defp blocked_reason(%{result: {:error, :too_large}}),
    do: "Approval is blocked: the result is too large to review in the browser."

  defp blocked_reason(%{result: {:error, :missing_objects}}),
    do: "Approval is blocked: the result is not available yet."

  defp blocked_reason(_review),
    do: "Approval is blocked: the result cannot be reviewed."

  defp redact_message(message), do: PublicContent.redact_message(message)

  # `Proposals.get/3` casts the id and events carry the canonical lowercase
  # UUID, so the assign must be canonical too. Otherwise a mixed-case URL
  # renders the page but never matches an event, silently stopping live
  # updates. An invalid id is kept as-is so the not-found path still renders.
  defp normalize_id(id) do
    case UUID.cast(id) do
      {:ok, uuid} -> uuid
      :error -> id
    end
  end

  defp normalize_file(file) when is_binary(file) do
    case String.trim(file) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_file(_file), do: nil

  defp parse_line(line) when is_binary(line) do
    case Integer.parse(String.trim(line)) do
      {number, ""} when number > 0 -> number
      _other -> nil
    end
  end

  defp parse_line(_line), do: nil

  defp selected_file(%{diffs: %{files: files}}, requested) when is_list(files) do
    if is_binary(requested) and Enum.any?(files, &(&1.path == requested)) do
      requested
    end
  end

  defp selected_file(_review, _requested), do: nil

  defp integrity_label({:error, reason}) when is_atom(reason), do: Atom.to_string(reason)
  defp integrity_label(_integrity), do: "unknown"

  defp identity(nil, _can_manage?), do: "unknown"

  # Emails are only shown to the §7.2 manager audience (owner/trusted), the same
  # audience that may read the member list; viewers see a display name.
  defp identity(user, true), do: user.email || user.name || user.id
  defp identity(user, false), do: user.name || "a project member"
end

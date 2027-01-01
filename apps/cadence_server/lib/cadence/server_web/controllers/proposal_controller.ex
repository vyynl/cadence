defmodule Cadence.ServerWeb.ProposalController do
  @moduledoc """
  Public, read-only proposal page (spec §6.6).

  Anonymous visitors and non-members get the identity-free, path/status-only
  capability page. A signed-in project member is redirected to the member
  review workspace (`/p/:slug/reviews/:proposal_id`), which re-checks
  membership and exposes approve/reject only to owners and granted approvers.
  Members can force the public view with `?public=1`. There is no mutation
  surface on the public page, and anonymous/non-member renders never include
  identities.
  """

  use Cadence.ServerWeb, :controller

  alias Cadence.Server.{Authorization, Portfolio, ProposalView, Proposals, PublicContent}
  alias Cadence.ServerWeb.Metadata
  alias Cadence.Shared.Node

  def show(conn, %{"token" => token} = params) do
    with {:ok, proposal} <- Proposals.get_by_token(token),
         {:ok, project} <- Portfolio.get_project(proposal.project_id),
         :ok <- require_public(project) do
      if params["public"] != "1" and member_viewer?(conn, project) do
        redirect(conn, to: "/p/#{project.slug}/reviews/#{proposal.id}")
      else
        render_public(conn, project, proposal)
      end
    else
      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> render(:not_found,
          page_title: "Proposal not found",
          page_description: "Proposal not found on Cadence."
        )
    end
  end

  defp render_public(conn, project, proposal) do
    # Incidents isolate *result* content. A promotion renders no result, and
    # its target is a separate public node, so it is not isolated here.
    result =
      if proposal.kind == :meld and ProposalView.isolated?(proposal) do
        :isolated
      else
        ProposalView.result(project, proposal)
      end

    render(conn, :show,
      page_title: "Proposal",
      page_description: "A reviewable #{proposal.kind} proposal for #{project.name} on Cadence.",
      canonical_url: Metadata.canonical("/proposals/#{proposal.token}"),
      project: %{name: project.name, slug: project.slug},
      proposal: public_proposal(proposal),
      parents: Enum.map(ProposalView.parents(proposal), &public_node/1),
      target_node: public_node(ProposalView.target_node(proposal)),
      result: result
    )
  end

  defp member_viewer?(conn, project) do
    case conn.assigns[:current_user] do
      %{id: user_id} ->
        Authorization.can_view?(Authorization.membership(user_id, project.id))

      _other ->
        false
    end
  end

  defp require_public(project) do
    if Portfolio.public?(project), do: :ok, else: {:error, :not_found}
  end

  # Identity fields (`proposer_id`, `reviewer_id`) and internal row IDs never
  # reach the template.
  defp public_proposal(proposal) do
    Map.take(proposal, [:token, :kind, :status, :created_at, :decided_at])
  end

  defp public_node(nil), do: nil

  defp public_node(%Node{} = node) do
    %{
      id: node.id,
      message: PublicContent.redact_message(node.message),
      flags: node.flags,
      pinned: node.pinned,
      git_commit_sha: node.git_commit_sha,
      created_at: node.created_at
    }
  end
end

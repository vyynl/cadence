defmodule Cadence.ServerWeb.ReviewAccess do
  @moduledoc """
  The single access rule for member-only project surfaces (spec §6.6, §7.2).

  Runs use `authorize/2`: any project member who can view the project may read
  run history. Reviews and incident review pages use `authorize_decider/2`:
  only the project owner or a granted approver may enter — the same roles that
  can make decisions — because those surfaces can reveal flagged code and
  comments. Public pages (the portfolio, project home, `/proposals/:token`)
  never use this module.

  Callers run this in `handle_params/3` — a refused visitor must be redirected,
  and an `assign_async` failure cannot navigate.
  """

  alias Cadence.Server.{Authorization, Portfolio}

  @type refusal :: {:error, :not_found | :forbidden}

  @doc """
  Resolves the project and the visitor's membership for member-view surfaces
  (action runs).

  `:not_found` means the slug does not resolve; `:forbidden` covers anonymous
  visitors, non-members, and members whose role cannot view (spec §7.2).
  """
  @spec authorize(map() | nil, String.t() | nil) ::
          {:ok, Cadence.Shared.Project.t(), Cadence.Shared.Membership.t()} | refusal()
  def authorize(current_user, slug) do
    with %{id: user_id} <- current_user,
         {:ok, project} <- Portfolio.get_visible_project_by_slug(slug, current_user),
         %{} = membership <- Authorization.membership(user_id, project.id),
         true <- Authorization.can_view?(membership) do
      {:ok, project, membership}
    else
      {:error, :not_found} -> {:error, :not_found}
      _other -> {:error, :forbidden}
    end
  end

  @doc """
  Resolves the project and membership for decision-capable review surfaces.

  Only owners and trusted members with the per-project `approver` grant pass;
  viewers and plain trusted members are refused.
  """
  @spec authorize_decider(map() | nil, String.t() | nil) ::
          {:ok, Cadence.Shared.Project.t(), Cadence.Shared.Membership.t()} | refusal()
  def authorize_decider(current_user, slug) do
    with %{id: user_id} <- current_user,
         {:ok, project} <- Portfolio.get_visible_project_by_slug(slug, current_user),
         %{} = membership <- Authorization.membership(user_id, project.id),
         true <- Authorization.can_decide?(membership) do
      {:ok, project, membership}
    else
      {:error, :not_found} -> {:error, :not_found}
      _other -> {:error, :forbidden}
    end
  end
end

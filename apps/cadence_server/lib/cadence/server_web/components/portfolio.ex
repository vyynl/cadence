defmodule Cadence.ServerWeb.Components.Portfolio do
  @moduledoc """
  Shared public portfolio dashboard markup (spec §7.1, §7.8).

  The same component renders the public `/` page and the Portfolio Studio live
  preview, so saved palette/branding/layout settings are exercised through one
  path. Dashboard blocks are ordered in row groups; a row with multiple blocks
  is a flow grid whose cells share equal width and stretch to the tallest
  block.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.{Core, NodeChart}
  alias Cadence.ServerWeb.Presentation

  @flag_priority [:broken, :"in-progress", :sandbox, :functioning, :imported]

  attr :projects, :list, required: true
  attr :spotlight, :any, default: nil
  attr :settings, :any, required: true
  attr :preview, :boolean, default: false

  def page(assigns) do
    ~H"""
    <article class="portfolio-page space-y-8" data-portfolio-page data-preview={to_string(@preview)}>
      <header class="portfolio-header">
        <div class="min-w-0">
          <p class="eyebrow">Public portfolio</p>
          <%= if @preview do %>
            <p class="display-xl">{@settings.banner_title}</p>
          <% else %>
            <h1 class="display-xl">{@settings.banner_title}</h1>
          <% end %>
          <p :if={@settings.banner_subtitle != ""} class="portfolio-header-lede">
            {@settings.banner_subtitle}
          </p>
        </div>
        <p :if={@projects != []} class="portfolio-header-meta muted text-xs">
          {length(@projects)} {if length(@projects) == 1, do: "project", else: "projects"} · public and read-only
        </p>
      </header>

      <div :if={@projects != []} class="portfolio-top-search">
        <label class="sr-only" for="portfolio-top-search">Search projects</label>
        <div class="portfolio-search-field">
          <Core.icon name="search" class="portfolio-search-icon" />
          <input
            id="portfolio-top-search"
            type="search"
            placeholder="Search projects…"
            autocomplete="off"
            class="input input-bordered portfolio-top-search-input"
            data-portfolio-search
          />
        </div>
      </div>

      <div :if={@projects != []} class="portfolio-blocks" data-portfolio-blocks>
        <div
          :for={{row, row_index} <- Enum.with_index(@settings.layout)}
          class="portfolio-block-row"
          data-portfolio-row={row_index}
          data-block-count={length(row)}
        >
          <div
            :for={block_id <- row}
            class="portfolio-block"
            data-portfolio-block={block_id}
          >
            <%= case block_id do %>
              <% "spotlight" -> %>
                <.spotlight projects={@projects} spotlight={@spotlight} />
              <% "projects" -> %>
                <.project_index projects={@projects} />
            <% end %>
          </div>
        </div>
      </div>

      <Core.empty_state
        :if={@projects == []}
        icon="folder"
        title="No public projects yet."
        message="Projects appear here once a daemon registers and pushes history."
      />
    </article>
    """
  end

  attr :projects, :list, required: true
  attr :spotlight, :any, default: nil

  def spotlight(assigns) do
    ~H"""
    <section
      :if={@spotlight}
      class="portfolio-spotlight"
      aria-label="Project spotlight"
      data-portfolio-spotlight
    >
      <div class="spotlight-top">
        <p class="eyebrow">Spotlight</p>
        <nav class="spotlight-switcher" aria-label="Choose a project to spotlight">
          <.link
            :for={entry <- @projects}
            href={"/?project=#{entry.project.slug}"}
            data-spotlight-tab={entry.project.slug}
            class={
              if entry.project.slug == @spotlight.project.slug,
                do: "spotlight-tab hl is-selected",
                else: "spotlight-tab hl"
            }
            aria-current={
              if entry.project.slug == @spotlight.project.slug, do: "page", else: nil
            }
          >
            <span class={["spotlight-tab-dot", latest_flag_class(entry.latest_node)]}></span>
            <span>{entry.project.name}</span>
          </.link>
        </nav>
      </div>

      <div class="spotlight-panels">
        <div
          :for={entry <- @projects}
          id={"spotlight-panel-#{entry.project.slug}"}
          class="spotlight-panel"
          data-spotlight-panel
          data-project-slug={entry.project.slug}
          hidden={entry.project.slug != @spotlight.project.slug}
        >
          <div class="spotlight-body">
            <div class="spotlight-copy">
              <div class="spotlight-title-row">
                <h2 class="spotlight-title">
                  <.link href={"/p/#{entry.project.slug}"}>
                    {entry.project.name}
                  </.link>
                </h2>
                <Core.badge :if={entry.imported?} tone={:info} size={:sm}>
                  imported
                </Core.badge>
              </div>
              <p class="spotlight-slug">/{entry.project.slug}</p>

              <div :if={entry.latest_node} class="spotlight-latest">
                <p class="spotlight-latest-meta">
                  <span class={["spotlight-status-dot", latest_flag_class(entry.latest_node)]}></span>
                  <span>
                    {Presentation.format_flags(
                      entry.latest_node.flags,
                      entry.latest_node.pinned
                    )}
                  </span>
                  <span aria-hidden="true">·</span>
                  <span>{Presentation.age(entry.latest_node.created_at)}</span>
                </p>
                <p class="spotlight-latest-message">
                  {entry.latest_node.message || "(no message)"}
                </p>
              </div>
              <p :if={!entry.latest_node} class="muted text-sm">
                No sessions pushed yet.
              </p>

              <dl class="spotlight-stats">
                <div>
                  <dt class="eyebrow">Sessions</dt>
                  <dd>{entry.node_count}</dd>
                </div>
                <div>
                  <dt class="eyebrow">Updated</dt>
                  <dd>
                    {if entry.latest_node,
                      do: Presentation.age(entry.latest_node.created_at),
                      else: "—"}
                  </dd>
                </div>
                <div>
                  <dt class="eyebrow">Created</dt>
                  <dd>{project_month(entry.project.created_at)}</dd>
                </div>
              </dl>

              <div class="spotlight-actions">
                <Core.button
                  href={~p"/p/#{entry.project.slug}"}
                  variant={:primary}
                  size={:sm}
                >
                  Open project <Core.icon name="arrow-right" class="size-4" />
                </Core.button>
                <Core.button
                  href={~p"/p/#{entry.project.slug}/history"}
                  variant={:outline}
                  size={:sm}
                >
                  <Core.icon name="clock" class="size-4" /> History
                </Core.button>
              </div>
            </div>

            <div class="spotlight-chart-panel">
              <div class="spotlight-chart-head">
                <p class="eyebrow">Recent node web</p>
                <p class="muted text-xs">
                  {if entry.node_count > length(entry.recent_nodes),
                    do:
                      "Latest #{length(entry.recent_nodes)} of #{entry.node_count} nodes",
                    else:
                      "#{entry.node_count} #{if entry.node_count == 1, do: "node", else: "nodes"}"}
                </p>
              </div>
              <NodeChart.node_chart
                nodes={entry.recent_nodes}
                project_slug={entry.project.slug}
                project_name={entry.project.name}
                variant={:spotlight}
              />
              <p class="spotlight-chart-hint muted text-xs">
                Hover a node for its session; click to open it.
              </p>
            </div>
          </div>
        </div>
      </div>
    </section>
    """
  end

  attr :projects, :list, required: true

  def project_index(assigns) do
    ~H"""
    <section class="portfolio-index" aria-label="Projects">
      <header class="portfolio-index-head">
        <div>
          <p class="eyebrow">Index</p>
          <h2 class="display-lg">All projects</h2>
        </div>
        <div class="portfolio-tools">
          <label class="sr-only" for="portfolio-search">Search projects</label>
          <div class="portfolio-search-field">
            <Core.icon name="search" class="portfolio-search-icon" />
            <input
              id="portfolio-search"
              type="search"
              placeholder="Search projects…"
              autocomplete="off"
              class="input input-bordered input-sm portfolio-search"
              data-portfolio-search
            />
          </div>
        </div>
      </header>
      <p class="portfolio-index-meta muted text-xs" data-portfolio-count>
        {length(@projects)} {if length(@projects) == 1, do: "project", else: "projects"} · newest activity first
      </p>

      <div class="portfolio-grid" data-portfolio-grid>
        <article
          :for={
            {%{
               project: project,
               node_count: node_count,
               imported?: imported?,
               latest_node: latest_node,
               recent_nodes: recent_nodes
             }, index} <- Enum.with_index(@projects, 1)
          }
          class="project-card index-card hl motion-item"
          data-project-card
          data-name={project.name}
          data-slug={project.slug}
          data-nodes={node_count}
          data-updated={activity_timestamp(latest_node, project)}
          data-order={index}
        >
          <div class="project-card-top">
            <span class="project-card-ordinal">
              {index |> Integer.to_string() |> String.pad_leading(2, "0")}
            </span>
            <Core.badge :if={imported?} tone={:info} size={:sm}>imported</Core.badge>
          </div>

          <a class="project-card-main" href={"/p/#{project.slug}"}>
            <h2>{project.name}</h2>
            <p class="project-card-slug">/{project.slug}</p>
          </a>

          <a
            :if={latest_node}
            class="project-card-latest"
            href={"/p/#{project.slug}"}
          >
            <p class="project-card-latest-meta">
              <span class={["project-card-flag", latest_flag_class(latest_node)]}></span>
              <span>{Presentation.format_flags(latest_node.flags, latest_node.pinned)}</span>
              <span aria-hidden="true">·</span>
              <span>{Presentation.age(latest_node.created_at)}</span>
            </p>
            <p class="project-card-latest-message">
              {latest_node.message || "(no message)"}
            </p>
          </a>
          <p :if={!latest_node} class="project-card-latest-message muted">
            No sessions pushed yet.
          </p>

          <NodeChart.node_chart
            nodes={recent_nodes}
            project_slug={project.slug}
            project_name={project.name}
            variant={:card}
          />

          <a class="project-card-foot" href={"/p/#{project.slug}"}>
            <p class="project-card-count">
              {node_count} {if node_count == 1, do: "node", else: "nodes"}
            </p>
            <span class="project-card-arrow" aria-hidden="true">
              <Core.icon name="arrow-right" class="size-4" />
            </span>
          </a>
        </article>
      </div>

      <p class="portfolio-empty-filter muted text-sm" data-portfolio-empty hidden>
        No projects match that search.
      </p>
    </section>
    """
  end

  defp latest_flag_class(nil), do: "flag-unknown"

  defp latest_flag_class(node) do
    flag = Enum.find(@flag_priority, &(&1 in (node.flags || [])))
    "flag-#{flag || "unknown"}"
  end

  defp activity_timestamp(%{created_at: %DateTime{} = datetime}, _project) do
    DateTime.to_unix(datetime)
  end

  defp activity_timestamp(_latest, %{created_at: %DateTime{} = datetime}) do
    DateTime.to_unix(datetime)
  end

  defp activity_timestamp(_latest, _project), do: 0

  defp project_month(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%b %Y")
  defp project_month(_other), do: "—"
end

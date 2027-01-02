defmodule Cadence.ServerWeb.Components.Shell do
  @moduledoc """
  The responsive application chrome: brand, desktop nav, project/account
  contextual tabs, accessible user menu, theme toggle, footer, mobile bottom
  tabs, and the More drawer.

  The shell is a stateless component set so controllers, LiveViews, and error
  pages render the same chrome. Active state is passed explicitly through
  `active_nav`, `active_tab`, and `active_account_tab` assigns, which works in
  both dead views and LiveViews.
  """

  use Phoenix.Component

  alias Cadence.Server.Actions
  alias Cadence.Server.Authorization
  alias Cadence.Server.Passkeys.Config, as: PasskeysConfig
  alias Cadence.ServerWeb.Components.Brand
  alias Cadence.ServerWeb.Components.Core

  @doc "Primary header with brand, global search, theme toggle, and user menu."
  attr :current_user, :any, default: nil
  attr :app_scripts, :boolean, default: true
  attr :site_title, :string, default: "Cadence"
  attr :project, :any, default: nil
  attr :membership, :any, default: nil
  attr :active_tab, :atom, default: nil
  attr :active_nav, :atom, default: nil
  attr :active_account_tab, :atom, default: nil

  def header(assigns) do
    assigns =
      assigns
      |> assign(
        :project_tabs,
        project_tabs(assigns.project, assigns.membership, assigns.active_tab)
      )
      |> assign(:account_tabs, account_tabs(assigns.active_account_tab, assigns.current_user))

    ~H"""
    <header class="site-header app-header sticky top-0 z-40 border-b border-base-300 bg-base-100/95 backdrop-blur">
      <div class="page flex min-h-14 items-center gap-2">
        <a
          href="/"
          class="flex min-h-11 items-center gap-2 rounded-field px-1 text-lg font-semibold"
        >
          <Brand.logo size={26} class="brand-logo -translate-y-0.5 text-primary" />
          <span class="brand-wordmark">{@site_title}</span>
        </a>

        <div :if={@app_scripts} class="site-search" data-site-search>
          <form
            class="site-search-form"
            action="/"
            method="get"
            role="search"
            data-site-search-form
          >
            <label class="sr-only" for="site-search-input">
              Search projects, sessions, files, and languages
            </label>
            <Core.icon name="search" class="site-search-icon" />
            <input
              id="site-search-input"
              class="site-search-input"
              type="search"
              name="q"
              placeholder="Search projects, sessions, files…"
              autocomplete="off"
              spellcheck="false"
              role="combobox"
              aria-expanded="false"
              aria-controls="site-search-results"
              aria-autocomplete="list"
              aria-label="Search Cadence"
              data-site-search-input
            />
            <kbd class="site-search-kbd" aria-hidden="true">/</kbd>
          </form>
          <div
            id="site-search-results"
            class="site-search-panel"
            role="listbox"
            aria-label="Search results"
            data-site-search-panel
            hidden
          >
          </div>
        </div>

        <div class={["flex items-center gap-1.5", if(!@app_scripts, do: "ml-auto")]}>
          <div :if={@app_scripts} class="hidden lg:block">
            <.theme_toggle />
          </div>

          <.user_menu :if={@current_user} current_user={@current_user} />

          <Core.button :if={!@current_user} href="/sign-in" variant={:outline} size={:sm}>
            Sign in
          </Core.button>

          <label
            :if={@current_user}
            for="more-drawer"
            class="btn btn-ghost btn-sm btn-circle hl lg:hidden"
            role="button"
            tabindex="0"
            aria-label="Open more menu"
            aria-controls="more-drawer-panel"
            aria-expanded="false"
            data-more-toggle
            data-more-toggle-header
          >
            <Core.icon name="menu" class="size-5" />
          </label>
        </div>
      </div>

      <div :if={@project_tabs} class="border-t border-base-300/70">
        <div class="page flex items-center gap-3 overflow-x-auto py-1.5">
          <Core.tabs items={@project_tabs} label="Project sections" />
        </div>
      </div>

      <div :if={@account_tabs} class="border-t border-base-300/70">
        <div class="page flex items-center gap-3 overflow-x-auto py-1.5">
          <Core.tabs items={@account_tabs} label="Account sections" />
        </div>
      </div>
    </header>
    """
  end

  @doc "Public footer with the owner's site title and the Cadence watermark."
  attr :site_title, :string, default: "Cadence"

  def footer(assigns) do
    ~H"""
    <footer class="border-t border-base-300">
      <div class="page flex flex-wrap items-center justify-between gap-2 py-6 text-xs muted">
        <p>{@site_title} · local-first project history, readable in the browser.</p>
        <p>Powered by Cadence</p>
      </div>
    </footer>
    """
  end

  @doc "Mobile bottom tabs with the More drawer trigger."
  attr :current_user, :any, default: nil
  attr :project, :any, default: nil
  attr :membership, :any, default: nil
  attr :active_tab, :atom, default: nil
  attr :active_nav, :atom, default: nil
  attr :active_account_tab, :atom, default: nil

  def mobile_nav(assigns) do
    tabs =
      mobile_tabs(assigns.current_user, assigns.project, %{
        active_tab: assigns.active_tab,
        active_nav: assigns.active_nav
      })

    assigns = assign(assigns, :tabs, tabs)
    assigns = assign(assigns, :grid_class, grid_class(length(tabs) + 1))

    ~H"""
    <nav
      class="bottom-nav fixed inset-x-0 bottom-0 z-40 border-t border-base-300 bg-base-100/95 backdrop-blur lg:hidden"
      aria-label="Primary"
    >
      <div class={["mx-auto grid max-w-lg", @grid_class]}>
        <Core.tab_link
          :for={tab <- @tabs}
          path={tab.path}
          label={tab.label}
          icon={tab.icon}
          active={tab.active}
        />
        <label
          for="more-drawer"
          class="tab-link hl"
          role="button"
          tabindex="0"
          data-more-toggle
          aria-controls="more-drawer-panel"
          aria-expanded="false"
          aria-label="Open more menu"
        >
          <span class="tab-icon">
            <Core.icon name="menu" class="size-5" />
          </span>
          <span>More</span>
        </label>
      </div>
    </nav>
    """
  end

  @doc "The More drawer. A native checkbox keeps open/close instant and works without LiveView."
  attr :current_user, :any, default: nil
  attr :app_scripts, :boolean, default: true
  attr :project, :any, default: nil
  attr :membership, :any, default: nil
  attr :active_tab, :atom, default: nil
  attr :active_nav, :atom, default: nil
  attr :active_account_tab, :atom, default: nil

  def more_drawer(assigns) do
    assigns =
      assigns
      |> assign(
        :project_tabs,
        project_tabs(assigns.project, assigns.membership, assigns.active_tab)
      )

    ~H"""
    <input
      type="checkbox"
      id="more-drawer"
      class="peer sr-only"
      aria-label="More menu toggle"
      tabindex="-1"
    />

    <label
      for="more-drawer"
      class="fixed inset-0 z-40 hidden bg-black/40 peer-checked:block lg:peer-checked:hidden"
      aria-label="Close menu"
    ></label>

    <aside
      id="more-drawer-panel"
      class="more-drawer-panel fixed inset-y-0 right-0 z-50 w-[min(20rem,88vw)] translate-x-full overflow-y-auto overscroll-contain border-l border-base-300 bg-base-100 shadow-2xl pointer-events-none peer-checked:pointer-events-auto peer-checked:translate-x-0 lg:hidden"
      aria-label="More"
      aria-hidden="true"
      inert
    >
      <div class="flex items-center justify-between gap-2">
        <p class="display-lg">More</p>
        <label
          for="more-drawer"
          class="btn btn-ghost btn-sm btn-circle hl"
          aria-label="Close menu"
        >
          <Core.icon name="x" class="size-5" />
        </label>
      </div>

      <nav :if={@project} class="mt-4 space-y-1" aria-label="Project">
        <p class="eyebrow px-3 pb-1">Project</p>
        <Core.nav_link
          :for={tab <- @project_tabs}
          path={tab.path}
          label={tab.label}
          icon={tab.icon}
          active={tab.active}
          class="w-full"
        />
      </nav>

      <nav class="mt-4 space-y-1" aria-label="Account">
        <p class="eyebrow px-3 pb-1">Cadence</p>
        <Core.nav_link
          :if={@current_user}
          path="/account"
          label="Account"
          icon="user"
          active={@active_account_tab == :account}
          class="w-full"
        />
        <Core.nav_link
          :if={@current_user && Authorization.site_admin?(@current_user)}
          path="/account/portfolio"
          label="Portfolio Studio"
          icon="settings"
          active={@active_account_tab == :portfolio}
          class="w-full"
        />
        <Core.nav_link
          :if={@current_user && PasskeysConfig.enabled?()}
          path="/account/security"
          label="Security keys"
          icon="key"
          active={@active_account_tab == :security}
          class="w-full"
        />
      </nav>

      <div :if={@app_scripts} class="mt-6 border-t border-base-200 pt-4">
        <p class="eyebrow mb-2">Theme</p>
        <.theme_toggle />
      </div>

      <div :if={@current_user} class="mt-6 space-y-3 border-t border-base-200 pt-4">
        <div class="text-sm muted">
          <p class="truncate font-medium text-base-content">{to_string(@current_user.email)}</p>
        </div>
        <form action="/sign-out" method="post">
          <input
            type="hidden"
            name="_csrf_token"
            value={Plug.CSRFProtection.get_csrf_token()}
          />
          <Core.button type="submit" variant={:outline} size={:sm} class="w-full">
            Sign out
          </Core.button>
        </form>
      </div>
    </aside>
    """
  end

  @doc "Theme toggle (light/dark segmented control)."
  def theme_toggle(assigns) do
    ~H"""
    <div
      class="theme-toggle inline-flex items-center gap-0.5 rounded-full border border-base-300 bg-base-200 p-0.5"
      role="group"
      aria-label="Color theme"
    >
      <button
        type="button"
        class="hl grid size-9 place-items-center rounded-full text-base-content/70 hover:text-base-content"
        data-theme-option="light"
        aria-label="Use light theme"
        aria-pressed="false"
        title="Light theme"
      >
        <Core.icon name="sun" class="size-4" />
      </button>
      <button
        type="button"
        class="hl grid size-9 place-items-center rounded-full text-base-content/70 hover:text-base-content"
        data-theme-option="dark"
        aria-label="Use dark theme"
        aria-pressed="false"
        title="Dark theme"
      >
        <Core.icon name="moon" class="size-4" />
      </button>
    </div>
    """
  end

  @doc "Accessible account disclosure menu."
  attr :current_user, :any, required: true

  def user_menu(assigns) do
    ~H"""
    <details class="dropdown dropdown-end">
      <summary
        class="btn btn-ghost btn-sm btn-circle hl"
        aria-label={"Account menu for #{to_string(@current_user.email)}"}
      >
        <span
          class="grid size-8 place-items-center rounded-full bg-base-200 text-sm font-semibold uppercase"
          aria-hidden="true"
        >
          {user_initial(@current_user)}
        </span>
      </summary>
      <ul
        class="menu dropdown-content z-50 mt-2 max-h-[min(70dvh,24rem)] w-64 overflow-y-auto overscroll-contain rounded-box border border-base-300 bg-base-100 p-2 shadow-lg"
      >
        <li class="menu-title">
          <span class="truncate font-medium text-base-content">{to_string(@current_user.email)}</span>
        </li>
        <li>
          <a href="/account">
            <Core.icon name="user" class="size-4" /> Account
          </a>
        </li>
        <li :if={Authorization.site_admin?(@current_user)}>
          <a href="/account/portfolio">
            <Core.icon name="settings" class="size-4" /> Portfolio Studio
          </a>
        </li>
        <li :if={PasskeysConfig.enabled?()}>
          <a href="/account/security">
            <Core.icon name="key" class="size-4" /> Security keys
          </a>
        </li>
        <li class="mt-1 border-t border-base-200 pt-1">
          <form action="/sign-out" method="post" class="w-full">
            <input
              type="hidden"
              name="_csrf_token"
              value={Plug.CSRFProtection.get_csrf_token()}
            />
            <button
              type="submit"
              class="flex w-full items-center gap-2 text-left"
              aria-label="Sign out"
            >
              <Core.icon name="log-out" class="size-4 shrink-0" />
              <span>Sign out</span>
            </button>
          </form>
        </li>
      </ul>
    </details>
    """
  end

  @doc "Project contextual tabs with role/actions gating."
  def project_tabs(nil, _membership, _active_tab), do: nil

  def project_tabs(project, membership, active_tab) do
    active = active_tab || :overview
    can_view? = Authorization.can_view?(membership)
    can_decide? = Authorization.can_decide?(membership)

    tabs = [
      %{
        label: "Overview",
        path: "/p/#{project.slug}",
        icon: "git-branch",
        active: active == :overview
      },
      %{
        label: "History",
        path: "/p/#{project.slug}/history",
        icon: "clock",
        active: active == :history
      }
    ]

    tabs =
      if can_decide? do
        tabs ++
          [
            %{
              label: "Reviews",
              path: "/p/#{project.slug}/reviews",
              icon: "inbox",
              active: active == :reviews
            }
          ]
      else
        tabs
      end

    if can_view? and Actions.enabled?() do
      tabs ++
        [
          %{
            label: "Runs",
            path: "/p/#{project.slug}/runs",
            icon: "play",
            active: active == :runs
          }
        ]
    else
      tabs
    end
  end

  @doc """
  Account contextual tabs; Portfolio Studio is shown only to site admins and
  security keys only when passkeys are enabled.
  """
  def account_tabs(active_account_tab, current_user \\ nil)

  def account_tabs(nil, _current_user), do: nil

  def account_tabs(active_account_tab, current_user) do
    active = active_account_tab || :account

    tabs = [
      %{
        label: "Account",
        path: "/account",
        icon: "user",
        active: active == :account
      }
    ]

    tabs =
      if Authorization.site_admin?(current_user) do
        tabs ++
          [
            %{
              label: "Dashboard Config",
              path: "/account/portfolio",
              icon: "settings",
              active: active == :portfolio
            }
          ]
      else
        tabs
      end

    if PasskeysConfig.enabled?() do
      tabs ++
        [
          %{
            label: "Security keys",
            path: "/account/security",
            icon: "key",
            active: active == :security
          }
        ]
    else
      tabs
    end
  end

  @doc "Derive the active top-level section from assigns."
  def active_section(assigns) do
    cond do
      assigns[:active_nav] -> assigns[:active_nav]
      assigns[:active_account_tab] -> :account
      assigns[:project] -> :portfolio
      true -> nil
    end
  end

  defp mobile_tabs(current_user, project, activity) do
    active_tab = Map.get(activity, :active_tab)
    active_nav = Map.get(activity, :active_nav)

    project_links =
      if project do
        [
          %{
            label: "Project",
            path: "/p/#{project.slug}",
            icon: "git-branch",
            active: active_tab in [nil, :overview, :reviews, :runs]
          },
          %{
            label: "History",
            path: "/p/#{project.slug}/history",
            icon: "clock",
            active: active_tab == :history
          }
        ]
      else
        []
      end

    account_links =
      if current_user do
        [
          %{
            label: "Account",
            path: "/account",
            icon: "user",
            active: active_nav == :account
          }
        ]
      else
        [
          %{
            label: "Sign in",
            path: "/sign-in",
            icon: "lock",
            active: active_nav == :sign_in
          }
        ]
      end

    portfolio = %{
      label: "Home",
      path: "/",
      icon: "home",
      active: active_nav == :portfolio and project_links == []
    }

    if project_links == [] do
      [portfolio] ++ account_links
    else
      [portfolio] ++ project_links
    end
  end

  defp grid_class(2), do: "grid-cols-2"
  defp grid_class(3), do: "grid-cols-3"
  defp grid_class(_), do: "grid-cols-4"

  defp user_display(user) do
    name = Map.get(user, :name)

    if is_binary(name) and String.trim(name) != "",
      do: String.trim(name),
      else: to_string(user.email)
  end

  defp user_initial(user) do
    user
    |> user_display()
    |> String.trim()
    |> String.first()
    |> case do
      nil -> "?"
      char -> String.upcase(char)
    end
  end
end

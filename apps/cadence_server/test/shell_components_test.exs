defmodule Cadence.ServerWeb.ShellComponentsTest do
  @moduledoc """
  Accessibility and script-boundary checks for the shared shell and core UI
  components (spec §7.4, §11).
  """

  use Cadence.ServerWeb.ConnCase, async: false

  import Cadence.ServerFixtures
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Cadence.Server.Accounts.User
  alias Cadence.ServerWeb.Components.Core
  alias Cadence.ServerWeb.PasskeyTestHelpers, as: H

  defmodule HeaderHarness do
    use Phoenix.Component
    import Cadence.ServerWeb.Components.Core

    def render(assigns) do
      ~H"""
      <.page_header
        eyebrow="Portfolio"
        title="Projects"
        subtitle="Readable project histories."
      >
        <:meta><span class="meta-note">Updated today</span></:meta>
        <:actions>
          <.button variant={:primary}>New project</.button>
        </:actions>
      </.page_header>
      """
    end
  end

  describe "core components" do
    test "page_header renders exactly one h1 with eyebrow, subtitle, meta, and actions" do
      html = render_component(&HeaderHarness.render/1, %{})

      assert length(Regex.scan(~r/<h1[\s>]/, html)) == 1
      assert html =~ ~s(<h1 class="display-xl">Projects</h1>)
      assert html =~ "Portfolio"
      assert html =~ "Readable project histories."
      assert html =~ "Updated today"
      assert html =~ "New project"
    end

    test "icon is decorative by default and named when a title is given" do
      decorative = render_component(&Core.icon/1, %{name: "sun"})
      assert decorative =~ ~s(aria-hidden="true")
      assert decorative =~ ~s(focusable="false")
      assert decorative =~ "<path"

      named = render_component(&Core.icon/1, %{name: "lock", title: "Locked"})
      assert named =~ ~s(role="img")
      assert named =~ ~s(<title>Locked</title>)
    end

    test "input associates its label, hint, error, and aria-invalid" do
      html =
        render_component(&Core.input/1, %{
          label: "Email",
          name: "email",
          type: "email",
          hint: "We never share it.",
          error: "Enter a valid address."
        })

      assert html =~ ~s(<label class="field-label" for="email">Email</label>)
      assert html =~ ~s(id="email")
      assert html =~ ~s(name="email")
      assert html =~ ~s(aria-invalid="true")
      assert html =~ ~s(role="alert")
      assert html =~ "We never share it."
      assert html =~ "Enter a valid address."
    end

    test "button variants and sizes use the shared DaisyUI vocabulary" do
      primary =
        render_component(&Core.button/1, %{
          variant: :primary,
          size: :sm,
          inner_block: [%{inner_block: fn _, _ -> "Go" end}]
        })

      assert primary =~ "btn btn-primary btn-sm"

      ghost_link =
        render_component(&Core.button/1, %{
          variant: :ghost,
          href: "/x",
          inner_block: [%{inner_block: fn _, _ -> "X" end}]
        })

      assert ghost_link =~ ~s(href="/x")
      assert ghost_link =~ "btn btn-ghost"
    end

    test "flash_group renders role status/alert toasts with named dismiss and progress" do
      html = render_component(&Core.flash_group/1, %{flash: %{info: "Saved", error: "Boom"}})

      assert html =~ "Saved"
      assert html =~ "Boom"
      assert html =~ ~s(role="status")
      assert html =~ ~s(role="alert")
      assert html =~ ~s(aria-label="Dismiss notification")
      assert html =~ "data-flash-dismiss"
      assert html =~ "flash-progress"
      assert html =~ "lv:clear-flash"
    end

    test "error templates render one h1 and a back link" do
      html500 =
        Cadence.ServerWeb.ErrorHTML.render("500.html", %{})
        |> Phoenix.HTML.Safe.to_iodata()
        |> IO.iodata_to_binary()

      assert html500 =~ "Something went wrong"
      assert html500 =~ "Back to Cadence"
      assert length(Regex.scan(~r/<h1[\s>]/, html500)) == 1
    end
  end

  describe "app shell" do
    test "anonymous pages expose the theme toggle, mobile nav, drawer, and footer", %{
      conn: conn
    } do
      html = conn |> get("/") |> html_response(200)

      assert html =~ ~s|id="main"|
      assert html =~ ~s|id="main-content"|
      assert html =~ ~s(id="theme-color-meta" name="theme-color")

      assert html =~ ~s(data-theme-option="light")
      assert html =~ ~s(data-theme-option="dark")
      assert html =~ ~s(aria-label="Use light theme")
      assert html =~ ~s(aria-label="Use dark theme")
      assert html =~ ~s(aria-pressed="false")
      assert html =~ ~s(src="/assets/js/theme.js")
      assert html =~ ~s(src="/assets/js/app.js")
      refute html =~ ~r/<script(?![^>]*\bsrc=)[^>]*>/

      assert html =~ ~s(data-site-search)
      assert html =~ ~s(id="site-search-input")
      assert html =~ ~s(role="combobox")
      assert html =~ ~s(aria-label="Search Cadence")
      refute html =~ "top-nav"
      refute html =~ ~s(aria-label="Main")
      refute html =~ ~s(>Portfolio</span>)

      assert html =~ ~s(aria-label="Primary")
      assert html =~ ~s(id="more-drawer")
      assert html =~ ~s(id="more-drawer-panel")
      assert html =~ ~s(aria-label="More")
      assert html =~ ~s(aria-label="Open more menu")
      assert html =~ ~s(aria-label="Close menu")
      assert length(Regex.scan(~r/<h1[\s>]/, html)) == 1
      assert html =~ "local-first project history"
      assert html =~ "Powered by Cadence"
    end

    test "signed-in pages show the user menu with Account, Security keys, and Sign out", %{
      conn: conn
    } do
      user = Ash.Seed.seed!(User, %{email: "shell@example.com", name: "Shell User"})

      html =
        conn
        |> H.signed_conn(user)
        |> get("/")
        |> html_response(200)

      assert html =~ ~s(aria-label="Account menu for shell@example.com")
      assert html =~ "shell@example.com"
      assert html =~ ~s(href="/account")
      assert html =~ ~s(href="/account/security")
      assert html =~ ~s(action="/sign-out")
      assert html =~ ~s(name="_csrf_token")
      assert html =~ ~s(aria-label="Sign out")

      assert html =~
               ~s(<button type="submit" class="flex w-full items-center gap-2 text-left" aria-label="Sign out">)

      assert html =~ "<span>Sign out</span>"
    end

    test "token pages keep the shell styling with zero scripts and no theme toggle", %{
      conn: conn
    } do
      user = Ash.Seed.seed!(User, %{email: "token-shell@example.com", name: "Token User"})

      html =
        conn
        |> H.signed_conn(user)
        |> get("/auth/tokens/new")
        |> html_response(200)

      refute html =~ "<script"
      refute html =~ "/assets/js/theme.js"
      refute html =~ "data-theme-option"
      refute html =~ "data-site-search"

      assert html =~ ~s|<meta name="theme-color" content="#151618">|
      refute html =~ ~s|media="(prefers-color-scheme:|
      assert html =~ "site-header"
      assert html =~ ~s(aria-label="Account menu for token-shell@example.com")
      assert html =~ ~s(id="more-drawer-panel")
    end

    test "project tabs gate Reviews and Runs on membership and actions", %{conn: conn} do
      owner = Ash.Seed.seed!(User, %{email: "tabs-owner@example.com", name: "Tabs Owner"})
      project = project(owner.id, %{name: "Tabs Project", slug: "tabs-project"})
      membership(project, owner.id, :owner)
      node_fixture(project)

      public_html = conn |> get("/p/tabs-project") |> html_response(200)
      assert public_html =~ ~s(aria-label="Project sections")
      assert public_html =~ ~s(href="/p/tabs-project/history")
      refute public_html =~ ~s(href="/p/tabs-project/reviews")
      refute public_html =~ ~s(href="/p/tabs-project/runs")
      refute public_html =~ ~s(aria-current="page" href="/p/tabs-project")

      member_html =
        conn
        |> H.signed_conn(owner)
        |> get("/p/tabs-project")
        |> html_response(200)

      assert member_html =~ ~s(href="/p/tabs-project/reviews")
      assert member_html =~ ~s(href="/p/tabs-project/runs")
      assert member_html =~ "aria-current=\"page\""

      viewer = Ash.Seed.seed!(User, %{email: "tabs-viewer@example.com", name: "Tabs Viewer"})
      membership(project, viewer.id, :viewer)

      viewer_html =
        conn
        |> H.signed_conn(viewer)
        |> get("/p/tabs-project")
        |> html_response(200)

      refute viewer_html =~ ~s(href="/p/tabs-project/reviews")
      assert viewer_html =~ ~s(href="/p/tabs-project/runs")
    end

    test "error pages render a styled shell card with one h1", %{conn: conn} do
      html = conn |> get("/does-not-exist") |> html_response(404)

      assert html =~ "Page not found"
      assert html =~ "site-header"
      assert length(Regex.scan(~r/<h1[\s>]/, html)) == 1
    end

    test "account tabs show Account and, when passkeys are enabled, Security keys", %{
      conn: conn
    } do
      user = Ash.Seed.seed!(User, %{email: "tabs-account@example.com", name: "Tabs Account"})

      html =
        conn
        |> H.signed_conn(user)
        |> get("/account")
        |> html_response(200)

      assert html =~ ~s(aria-label="Account sections")
      assert html =~ ~s(href="/account")
      assert html =~ ~s(href="/account/security")

      original = Application.get_env(:cadence_server, :webauthn)
      Application.put_env(:cadence_server, :webauthn, Keyword.put(original, :enabled, false))
      on_exit(fn -> Application.put_env(:cadence_server, :webauthn, original) end)

      disabled_html =
        build_conn()
        |> H.signed_conn(user)
        |> get("/account")
        |> html_response(200)

      assert disabled_html =~ ~s(aria-label="Account sections")
      refute disabled_html =~ ~s(href="/account/security")
    end
  end
end

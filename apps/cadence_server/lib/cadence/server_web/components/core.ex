defmodule Cadence.ServerWeb.Components.Core do
  @moduledoc """
  Shared UI primitives for the Cadence web shell and pages.

  Components encode the accessible markup rules once: one `h1` per page via
  `page_header/1`, named icon-only controls, labeled fields, flash toasts with
  roles and dismiss controls, and link/button components that keep LiveView
  navigation and CSRF-safe forms intact.
  """

  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @icons %{
    "sun" => [
      "M8 12a4 4 0 1 0 8 0a4 4 0 1 0-8 0",
      "M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"
    ],
    "moon" => ["M21 12.8A8.5 8.5 0 1 1 11.2 3a6.5 6.5 0 0 0 9.8 9.8Z"],
    "menu" => ["M4 6h16M4 12h16M4 18h16"],
    "x" => ["M6 6l12 12M18 6L6 18"],
    "chevron-left" => ["M15 18l-6-6 6-6"],
    "chevron-right" => ["M9 18l6-6-6-6"],
    "chevron-down" => ["M6 9l6 6 6-6"],
    "arrow-left" => ["M19 12H5M12 19l-7-7 7-7"],
    "arrow-right" => ["M5 12h14M12 5l7 7-7 7"],
    "external-link" => [
      "M15 3h6v6M10 14L21 3M21 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h6"
    ],
    "copy" => [
      "M11 9h7a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2h-7a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2Z",
      "M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"
    ],
    "check" => ["M20 6L9 17l-5-5"],
    "alert-triangle" => [
      "M10.3 3.9L1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0Z",
      "M12 9v4M12 17h.01"
    ],
    "info" => [
      "M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0",
      "M12 16v-4M12 8h.01"
    ],
    "lock" => [
      "M5 11h14a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2Z",
      "M7 11V7a5 5 0 0 1 10 0v4"
    ],
    "key" => [
      "M3 15.5a4.5 4.5 0 1 0 9 0a4.5 4.5 0 1 0-9 0",
      "M10.8 12.2L20 3M15 8l3 3M18 5l2 2"
    ],
    "user" => [
      "M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2",
      "M8 7a4 4 0 1 0 8 0a4 4 0 1 0-8 0"
    ],
    "log-out" => ["M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4M16 17l5-5-5-5M21 12H9"],
    "search" => [
      "M11 19a8 8 0 1 0 0-16 8 8 0 0 0 0 16ZM21 21l-4.35-4.35"
    ],
    "folder" => [
      "M3 7a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z"
    ],
    "file" => [
      "M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z",
      "M14 2v6h6"
    ],
    "clock" => [
      "M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0",
      "M12 6v6l4 2"
    ],
    "play" => ["M6 4l14 8-14 8Z"],
    "list" => ["M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"],
    "terminal" => ["M4 17l6-5-6-5M12 19h8"],
    "shield" => ["M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10Z"],
    "git-branch" => [
      "M3 18a3 3 0 1 0 6 0a3 3 0 1 0-6 0",
      "M3 6a3 3 0 1 0 6 0a3 3 0 1 0-6 0",
      "M15 6a3 3 0 1 0 6 0a3 3 0 1 0-6 0",
      "M6 9v6M18 9c0 4-6 3-9 6"
    ],
    "inbox" => [
      "M22 12h-6l-2 3h-4l-2-3H2",
      "M5.5 5h13l3.5 7v5a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-5Z"
    ],
    "settings" => [
      "M4 6h9M17 6h3M4 12h3M11 12h9M4 18h7M15 18h5",
      "M13 6a2 2 0 1 0 4 0a2 2 0 1 0-4 0",
      "M7 12a2 2 0 1 0 4 0a2 2 0 1 0-4 0",
      "M11 18a2 2 0 1 0 4 0a2 2 0 1 0-4 0"
    ],
    "home" => ["M3 10.5L12 3l9 7.5V21a1 1 0 0 1-1 1h-5v-7H9v7H4a1 1 0 0 1-1-1Z"],
    "star" => [
      "M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.7-5.2 2.7 1-5.8-4.3-4.1 5.9-.9Z"
    ],
    "plus" => ["M12 5v14M5 12h14"],
    "eye" => [
      "M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z",
      "M9 12a3 3 0 1 0 6 0a3 3 0 1 0-6 0"
    ],
    "eye-off" => [
      "M3 3l18 18M10.6 5.2A10.8 10.8 0 0 1 12 5c6.5 0 10 7 10 7a18 18 0 0 1-3.2 4.2M6.5 6.7C3.6 8.6 2 12 2 12s3.5 7 10 7c1.7 0 3.2-.4 4.5-1.1M9.9 9.9a3 3 0 0 0 4.2 4.2"
    ],
    "download" => ["M12 3v12M7 10l5 5 5-5M4 21h16"],
    "trash" => [
      "M3 6h18M8 6V4h8v2M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6M10 11v6M14 11v6"
    ]
  }

  @doc "Inline SVG icon. Decorative by default; pass `title` to name it."
  attr :name, :string, required: true
  attr :class, :any, default: "size-4"
  attr :title, :string, default: nil

  def icon(assigns) do
    assigns = assign(assigns, :paths, Map.get(@icons, assigns.name, @icons["info"]))

    ~H"""
    <svg
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.75"
      stroke-linecap="round"
      stroke-linejoin="round"
      class={@class}
      role={if @title, do: "img", else: nil}
      aria-hidden={if @title, do: nil, else: "true"}
      focusable="false"
    >
      <title :if={@title}>{@title}</title>
      <path :for={d <- @paths} d={d} />
    </svg>
    """
  end

  @doc "Button or link styled with the shared DaisyUI button vocabulary."
  attr :variant, :atom,
    default: :outline,
    values: [:primary, :outline, :ghost, :error, :soft, :secondary, :neutral]

  attr :size, :atom, default: :md, values: [:xs, :sm, :md, :lg]
  attr :type, :string, default: "button"
  attr :navigate, :any, default: nil
  attr :patch, :any, default: nil
  attr :href, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def button(assigns) do
    assigns =
      assign(assigns, :classes, button_classes(assigns.variant, assigns.size, assigns.class))

    ~H"""
    <.link :if={@navigate} navigate={@navigate} class={@classes} {@rest}>
      {render_slot(@inner_block)}
    </.link>
    <.link :if={!@navigate && @patch} patch={@patch} class={@classes} {@rest}>
      {render_slot(@inner_block)}
    </.link>
    <a :if={!@navigate && !@patch && @href} href={@href} class={@classes} {@rest}>
      {render_slot(@inner_block)}
    </a>
    <button
      :if={!@navigate && !@patch && !@href}
      type={@type}
      class={@classes}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp button_classes(variant, size, class) do
    [
      "btn",
      case variant do
        :primary -> "btn-primary"
        :outline -> "btn-outline"
        :ghost -> "btn-ghost"
        :error -> "btn-error"
        :soft -> "btn-soft btn-primary"
        :secondary -> "btn-secondary"
        :neutral -> "btn-neutral"
      end,
      case size do
        :xs -> "btn-xs"
        :sm -> "btn-sm"
        :lg -> "btn-lg"
        :md -> nil
      end,
      class
    ]
  end

  @doc "A labeled field wrapper with optional hint and error text."
  attr :label, :string, required: true
  attr :for, :string, default: nil
  attr :hint, :string, default: nil
  attr :error, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def field(assigns) do
    ~H"""
    <div class={["field", @class]}>
      <label :if={@for} class="field-label" for={@for}>{@label}</label>
      <span :if={!@for} class="field-label">{@label}</span>
      {render_slot(@inner_block)}
      <p :if={@hint} class="field-hint" id={@for && "#{@for}-hint"}>{@hint}</p>
      <p :if={@error} class="field-error" role="alert">{@error}</p>
    </div>
    """
  end

  @doc "A labeled text-like input."
  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :id, :string, default: nil
  attr :type, :string, default: "text"
  attr :value, :any, default: nil
  attr :required, :boolean, default: false
  attr :autocomplete, :string, default: nil
  attr :autofocus, :boolean, default: false
  attr :placeholder, :string, default: nil
  attr :maxlength, :any, default: nil
  attr :hint, :string, default: nil
  attr :error, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global

  def input(assigns) do
    assigns = assign(assigns, :input_id, assigns.id || assigns.name)

    ~H"""
    <.field
      label={@label}
      for={@input_id}
      hint={@hint}
      error={@error}
      class={@class}
    >
      <input
        id={@input_id}
        name={@name}
        type={@type}
        value={@value}
        required={@required}
        autocomplete={@autocomplete}
        autofocus={@autofocus}
        placeholder={@placeholder}
        maxlength={@maxlength}
        class={["input input-bordered w-full", @error && "input-error"]}
        aria-invalid={@error && "true"}
        {@rest}
      />
    </.field>
    """
  end

  @doc "A labeled checkbox row."
  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :id, :string, default: nil
  attr :value, :string, default: "true"
  attr :checked, :boolean, default: false
  attr :hint, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global

  def checkbox_field(assigns) do
    assigns = assign(assigns, :input_id, assigns.id || assigns.name)

    ~H"""
    <div class={["flex flex-col gap-1", @class]}>
      <label class="label min-h-11 cursor-pointer justify-start gap-2 p-0" for={@input_id}>
        <input
          id={@input_id}
          type="checkbox"
          name={@name}
          value={@value}
          checked={@checked}
          class="checkbox checkbox-primary checkbox-sm"
          {@rest}
        />
        <span class="label-text">{@label}</span>
      </label>
      <p :if={@hint} class="field-hint">{@hint}</p>
    </div>
    """
  end

  @doc "Page header with the single `h1`, optional eyebrow/subtitle/meta/actions."
  attr :eyebrow, :string, default: nil
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  slot :meta
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header class="page-header">
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div class="min-w-0 space-y-1">
          <p :if={@eyebrow} class="eyebrow">{@eyebrow}</p>
          <h1 class="display-xl">{@title}</h1>
          <p :if={@subtitle} class="muted max-w-2xl text-sm sm:text-base">{@subtitle}</p>
          {render_slot(@meta)}
        </div>
        <div :if={@actions != []} class="flex flex-wrap items-center gap-2">
          {render_slot(@actions)}
        </div>
      </div>
    </header>
    """
  end

  @doc "A bordered content card with an optional heading row and actions."
  attr :eyebrow, :string, default: nil
  attr :title, :string, default: nil
  attr :subtitle, :string, default: nil
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  slot :actions
  slot :inner_block, required: true

  def section_card(assigns) do
    ~H"""
    <section id={@id} class={["section-card", @class]}>
      <header
        :if={@eyebrow || @title || @actions != []}
        class="mb-4 flex flex-wrap items-start justify-between gap-3"
      >
        <div class="min-w-0 space-y-0.5">
          <p :if={@eyebrow} class="eyebrow">{@eyebrow}</p>
          <h2 :if={@title} class="display-lg text-xl">{@title}</h2>
          <p :if={@subtitle} class="muted text-sm">{@subtitle}</p>
        </div>
        <div :if={@actions != []} class="flex flex-wrap items-center gap-2">
          {render_slot(@actions)}
        </div>
      </header>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc "A calm empty-state panel."
  attr :icon, :string, default: nil
  attr :title, :string, required: true
  attr :message, :string, default: nil
  slot :inner_block
  slot :actions

  def empty_state(assigns) do
    ~H"""
    <div class="empty-state">
      <.icon :if={@icon} name={@icon} class="size-6" />
      <h2 class="display-lg text-lg">{@title}</h2>
      <p :if={@message} class="max-w-md text-sm">{@message}</p>
      {render_slot(@inner_block)}
      <div :if={@actions != []} class="mt-2 flex flex-wrap justify-center gap-2">
        {render_slot(@actions)}
      </div>
    </div>
    """
  end

  @doc "An informational/warning/error callout."
  attr :kind, :atom,
    default: :note,
    values: [:note, :info, :warning, :protected, :error, :success]

  attr :title, :string, default: nil
  slot :inner_block, required: true

  def callout(assigns) do
    ~H"""
    <div class={["callout", "callout-#{@kind}"]}>
      <h2 :if={@title}>{@title}</h2>
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc "Previous/next pager for LiveView lists."
  attr :page, :integer, required: true
  attr :total_pages, :integer, default: nil
  attr :prev_path, :any, default: nil
  attr :next_path, :any, default: nil
  attr :prev_label, :string, default: "Newer"
  attr :next_label, :string, default: "Older"
  attr :label, :string, default: "Pagination"
  attr :class, :any, default: nil

  def pager(assigns) do
    ~H"""
    <nav class={["pager", @class]} aria-label={@label}>
      <div>
        <.button :if={@prev_path} patch={@prev_path} size={:sm} variant={:outline} class="hl">
          <.icon name="chevron-left" class="size-4" /> {@prev_label}
        </.button>
      </div>
      <p :if={@total_pages}>Page {@page} of {@total_pages}</p>
      <p :if={!@total_pages}>Page {@page}</p>
      <div>
        <.button :if={@next_path} patch={@next_path} size={:sm} variant={:outline} class="hl">
          {@next_label} <.icon name="chevron-right" class="size-4" />
        </.button>
      </div>
    </nav>
    """
  end

  @doc "A navigation link with active-state semantics."
  attr :path, :any, required: true
  attr :label, :string, required: true
  attr :icon, :string, default: nil
  attr :active, :boolean, default: false
  attr :class, :any, default: nil
  attr :rest, :global

  def nav_link(assigns) do
    ~H"""
    <.link
      navigate={@path}
      class={["nav-link hl", @class]}
      aria-current={@active && "page"}
      {@rest}
    >
      <.icon :if={@icon} name={@icon} class="size-4" />
      <span>{@label}</span>
    </.link>
    """
  end

  @doc "A bottom navigation link with icon."
  attr :path, :any, required: true
  attr :label, :string, required: true
  attr :icon, :string, required: true
  attr :active, :boolean, default: false
  attr :rest, :global

  def tab_link(assigns) do
    ~H"""
    <.link
      navigate={@path}
      class="tab-link hl"
      aria-current={@active && "page"}
      {@rest}
    >
      <span class="tab-icon">
        <.icon name={@icon} class="size-5" />
      </span>
      <span>{@label}</span>
    </.link>
    """
  end

  @doc "Shared tab strip backed by `Core.nav_link` semantics."
  attr :label, :string, default: "Sections"
  attr :items, :list, required: true
  attr :class, :any, default: nil
  attr :rest, :global

  def tabs(assigns) do
    ~H"""
    <nav class={["flex flex-wrap items-center gap-1", @class]} aria-label={@label}>
      <.nav_link
        :for={item <- @items}
        path={item.path}
        label={item.label}
        icon={Map.get(item, :icon)}
        active={Map.get(item, :active, false)}
        {@rest}
      />
    </nav>
    """
  end

  @doc "A small badge helper. Semantic status helpers live in Presentation."
  attr :tone, :atom,
    default: :neutral,
    values: [:neutral, :primary, :info, :success, :warning, :error]

  attr :size, :atom, default: :sm, values: [:xs, :sm, :md]
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span class={["badge", badge_classes(@tone, @size), @class]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp badge_classes(tone, size) do
    [
      case tone do
        :primary -> "badge-primary"
        :info -> "badge-info"
        :success -> "badge-success"
        :warning -> "badge-warning"
        :error -> "badge-error"
        :neutral -> "badge-neutral"
      end,
      case size do
        :xs -> "badge-xs"
        :sm -> "badge-sm"
        :md -> nil
      end
    ]
  end

  @doc "A single flash toast. Auto-hides after the progress countdown."
  attr :kind, :atom, default: :info, values: [:info, :error]
  attr :message, :string, required: true
  attr :id, :string, default: nil
  attr :auto_hide, :boolean, default: true

  def flash(assigns) do
    assigns =
      assigns
      |> assign_new(:id, fn -> "flash-#{assigns.kind}" end)
      |> assign(:role, if(assigns.kind == :error, do: "alert", else: "status"))

    ~H"""
    <div
      id={@id}
      class={["flash", "flash-#{@kind}", @auto_hide && "flash-auto-hide"]}
      role={@role}
      data-flash-auto-hide={to_string(@auto_hide)}
      data-flash-duration="6000"
    >
      <div class="flash-content">{@message}</div>
      <button
        type="button"
        class="flash-close hl"
        aria-label="Dismiss notification"
        data-flash-dismiss
        phx-click={JS.push("lv:clear-flash", value: %{key: to_string(@kind)})}
      >
        <.icon name="x" class="size-4" />
      </button>
      <span :if={@auto_hide} class="flash-progress" aria-hidden="true"></span>
    </div>
    """
  end

  @doc "The app-wide flash toast stack."
  attr :flash, :map, default: %{}
  attr :id, :string, default: "flash-group"

  def flash_group(assigns) do
    assigns = assign(assigns, :entries, flash_entries(assigns.flash))

    ~H"""
    <div id={@id} class="flash-stack" aria-live="polite">
      <.flash :for={{kind, message} <- @entries} kind={kind} message={message} />
    </div>
    """
  end

  defp flash_entries(flash) when is_map(flash) do
    for {kind, message} <- flash,
        is_binary(message) and message != "" do
      {normalize_flash_kind(kind), message}
    end
  end

  defp flash_entries(_flash), do: []

  defp normalize_flash_kind(kind) when kind in [:error, "error"], do: :error
  defp normalize_flash_kind(_kind), do: :info
end

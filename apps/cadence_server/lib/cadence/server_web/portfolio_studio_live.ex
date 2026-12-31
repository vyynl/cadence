defmodule Cadence.ServerWeb.PortfolioStudioLive do
  @moduledoc """
  Admin-only Portfolio Studio (spec §7.8): live preview, palette/custom RGB
  accent picker, site/banner branding, and reorderable/linkable dashboard block
  rows with save and reset.

  The route is gated by `UserAuth` on mount, and every event re-reads the
  account's current `site_admin` flag before touching draft or saved state.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.Server.{Accounts, Portfolio, PortfolioSettings}
  alias Cadence.ServerWeb.Components.{Brand, Core}
  alias Cadence.ServerWeb.Components.Portfolio, as: PortfolioView

  @form_keys ~w(site_title banner_title banner_subtitle palette custom_accent)

  @impl true
  def mount(_params, _session, socket) do
    settings = PortfolioSettings.current()
    projects = Portfolio.list_projects()

    socket =
      socket
      |> assign(:page_title, "Portfolio Studio · Cadence")
      |> assign(:active_nav, :account)
      |> assign(:active_account_tab, :portfolio)
      |> assign(:portfolio_settings, settings)
      |> assign(:portfolio_palette_css, PortfolioSettings.theme_css(settings))
      |> assign(:saved, settings)
      |> assign(:draft, settings)
      |> assign(:form_values, form_values(settings))
      |> assign(:rgb, rgb_from_hex(settings.custom_accent))
      |> assign(:errors, %{})
      |> assign(:projects, projects)
      |> assign(:spotlight, select_spotlight(projects, nil))
      |> assign(:palettes, PortfolioSettings.palettes())
      |> assign(:blocks, PortfolioSettings.blocks())
      |> assign(:preview_css, PortfolioSettings.preview_css(settings))
      |> assign(:preview_color, PortfolioSettings.palette_color(settings))

    {:ok, socket}
  end

  @impl true
  def handle_event(event, params, socket) do
    authorize_admin(socket, fn socket ->
      case event do
        "settings_changed" -> settings_changed(socket, params)
        "save" -> save_settings(socket, params)
        "reset" -> reset_settings(socket)
        "reorder_blocks" -> reorder_blocks(socket, params)
        "move_block" -> move_block(socket, params)
        "link_row" -> link_row(socket, params)
        "unlink_block" -> unlink_block(socket, params)
        _other -> {:noreply, socket}
      end
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="portfolio-studio space-y-5">
      <Core.page_header
        eyebrow="Account"
        title="Portfolio Studio"
        subtitle="Shape the public portfolio: palette, branding, and the layout of its dashboard blocks."
      >
        <:actions>
          <Core.button href="/" variant={:outline} size={:sm}>
            <Core.icon name="external-link" class="size-4" /> View portfolio
          </Core.button>
        </:actions>
      </Core.page_header>

      <Core.callout :if={@errors != %{}} kind={:error} title="Check the form">
        <ul class="studio-error-summary">
          <li :for={{_field, message} <- @errors}>{message}</li>
        </ul>
      </Core.callout>

      <div class="studio-grid">
        <form
          id="portfolio-studio-form"
          class="studio-form space-y-5"
          phx-change="settings_changed"
          phx-submit="save"
        >
          <div class="studio-form-actions studio-form-actions-top">
            <Core.button type="submit" variant={:primary} phx-disable-with="Saving…">
              Save changes
            </Core.button>
          </div>

          <Core.section_card title="Branding" class="studio-card">
            <p class="muted text-sm">
              The site title appears in the public browser tab, header, footer, and favicon label.
              Use Banner title for the large heading on the portfolio page.
            </p>
            <Core.input
              label="Site title"
              name="settings[site_title]"
              id="settings-site-title"
              value={@form_values["site_title"]}
              error={@errors[:site_title]}
              hint="Public browser-tab title, header wordmark, footer, and favicon label (default Cadence)."
              maxlength="80"
              required
            />
            <Core.input
              label="Banner title"
              name="settings[banner_title]"
              id="settings-banner-title"
              value={@form_values["banner_title"]}
              error={@errors[:banner_title]}
              hint="The large heading on the public portfolio, for example your name."
              maxlength="120"
            />
            <Core.input
              label="Banner subtitle"
              name="settings[banner_subtitle]"
              id="settings-banner-subtitle"
              value={@form_values["banner_subtitle"]}
              error={@errors[:banner_subtitle]}
              hint="A short line under the banner title."
              maxlength="240"
            />
          </Core.section_card>

          <Core.section_card title="Palette" class="studio-card">
            <p class="muted text-sm">
              The accent drives the on-page logo, links, buttons, and browser-tab favicon.
            </p>
            <fieldset class="field">
              <legend class="field-label">Accent palette</legend>
              <div class="studio-palette-grid">
                <label
                  :for={palette <- @palettes}
                  class="palette-option"
                  for={"palette-#{palette.id}"}
                >
                  <input
                    type="radio"
                    id={"palette-#{palette.id}"}
                    name="settings[palette]"
                    value={palette.id}
                    checked={@form_values["palette"] == palette.id}
                  />
                  <span
                    class="palette-swatch"
                    style={"background-color: #{palette.light}"}
                    aria-hidden="true"
                  >
                  </span>
                  <span>
                    <span class="palette-option-label">{palette.label}</span>
                    <span class="palette-option-desc">{palette.description}</span>
                  </span>
                </label>

                <label class="palette-option" for="palette-custom">
                  <input
                    type="radio"
                    id="palette-custom"
                    name="settings[palette]"
                    value="custom"
                    checked={@form_values["palette"] == "custom"}
                  />
                  <span
                    class="palette-swatch"
                    style={"background-color: #{color_value(@form_values["custom_accent"])}"}
                    aria-hidden="true"
                  >
                  </span>
                  <span>
                    <span class="palette-option-label">Custom RGB</span>
                    <span class="palette-option-desc">Pick any accent color with the RGB spectrum.</span>
                  </span>
                </label>
              </div>
              <p :if={@errors[:palette]} class="field-error" role="alert">{@errors[:palette]}</p>
            </fieldset>

            <div class="custom-rgb-picker" data-rgb-picker>
              <label class="field-label" for="custom-accent">Custom accent color</label>
              <div class="custom-rgb-row">
                <input
                  type="color"
                  id="custom-accent"
                  name="settings[custom_accent]"
                  value={color_value(@form_values["custom_accent"])}
                  data-rgb-color
                  aria-describedby="custom-accent-hint"
                />
                <code data-rgb-hex>{@form_values["custom_accent"]}</code>
              </div>
              <div class="rgb-sliders" aria-label="Custom RGB channels">
                <label class="rgb-slider" for="custom-r">
                  <span>R</span>
                  <input
                    id="custom-r"
                    type="range"
                    min="0"
                    max="255"
                    value={@rgb.r}
                    data-rgb-channel="r"
                  />
                  <output>{@rgb.r}</output>
                </label>
                <label class="rgb-slider" for="custom-g">
                  <span>G</span>
                  <input
                    id="custom-g"
                    type="range"
                    min="0"
                    max="255"
                    value={@rgb.g}
                    data-rgb-channel="g"
                  />
                  <output>{@rgb.g}</output>
                </label>
                <label class="rgb-slider" for="custom-b">
                  <span>B</span>
                  <input
                    id="custom-b"
                    type="range"
                    min="0"
                    max="255"
                    value={@rgb.b}
                    data-rgb-channel="b"
                  />
                  <output>{@rgb.b}</output>
                </label>
              </div>
              <p id="custom-accent-hint" class="field-hint">
                Use the spectrum picker or RGB sliders. Choose <strong>Custom RGB</strong> above to use it.
              </p>
              <p :if={@errors[:custom_accent]} class="field-error" role="alert">
                {@errors[:custom_accent]}
              </p>
            </div>
          </Core.section_card>

          <Core.section_card title="Dashboard blocks" class="studio-card">
            <p class="muted text-sm">
              Drag a block to reorder it, or drop it onto another row to link blocks into a shared
              row. Shared rows use equal widths and stretch to the tallest block. Keyboard controls
              are provided on every block.
            </p>

            <div
              id="studio-block-layout"
              class="studio-block-layout"
              phx-hook="PortfolioStudioBlocks"
              data-studio-block-layout
            >
              <div
                :for={{row, row_index} <- Enum.with_index(@draft.layout)}
                class="studio-block-row"
                data-studio-row={row_index}
                data-row-index={row_index}
              >
                <p class="studio-row-label">
                  Row {row_index + 1} · {length(row)} {if length(row) == 1, do: "block", else: "linked blocks"}
                </p>
                <div
                  class="studio-row-blocks"
                  data-studio-row-blocks
                  data-row-count={length(row)}
                >
                  <article
                    :for={{block_id, col_index} <- Enum.with_index(row)}
                    id={"studio-block-#{block_id}"}
                    class="studio-block"
                    data-studio-block={block_id}
                    data-block-id={block_id}
                    draggable="true"
                  >
                    <div class="studio-block-head">
                      <span class="studio-drag-handle" aria-hidden="true">
                        <Core.icon name="list" class="size-4" />
                      </span>
                      <div class="min-w-0">
                        <h3 class="studio-block-title">{block_label(block_id, @blocks)}</h3>
                        <p class="studio-block-desc">{block_description(block_id, @blocks)}</p>
                      </div>
                    </div>
                    <div class="studio-block-actions">
                      <button
                        type="button"
                        class="btn btn-outline btn-sm hl"
                        phx-click="move_block"
                        phx-value-id={block_id}
                        phx-value-direction="up"
                        disabled={first_block?(@draft.layout, row_index, col_index)}
                        aria-label={"Move #{block_label(block_id, @blocks)} up"}
                      >
                        ↑ Up
                      </button>
                      <button
                        type="button"
                        class="btn btn-outline btn-sm hl"
                        phx-click="move_block"
                        phx-value-id={block_id}
                        phx-value-direction="down"
                        disabled={last_block?(@draft.layout, row_index, col_index)}
                        aria-label={"Move #{block_label(block_id, @blocks)} down"}
                      >
                        ↓ Down
                      </button>
                      <button
                        :if={row_index > 0 and col_index == 0}
                        type="button"
                        class="btn btn-outline btn-sm hl"
                        phx-click="link_row"
                        phx-value-index={row_index}
                        aria-label={"Link #{block_label(block_id, @blocks)} with the row above"}
                      >
                        Link with row above
                      </button>
                      <button
                        :if={length(row) > 1}
                        type="button"
                        class="btn btn-outline btn-sm hl"
                        phx-click="unlink_block"
                        phx-value-id={block_id}
                        aria-label={"Unlink #{block_label(block_id, @blocks)} into its own row"}
                      >
                        Unlink
                      </button>
                    </div>
                  </article>
                </div>
              </div>
            </div>
          </Core.section_card>

          <div class="studio-form-actions">
            <Core.button type="submit" variant={:primary} phx-disable-with="Saving…">
              Save changes
            </Core.button>
            <Core.button
              type="button"
              variant={:outline}
              phx-click="reset"
              phx-disable-with="Resetting…"
              data-confirm="Reset the public portfolio to its default palette, branding, and layout?"
            >
              Reset to defaults
            </Core.button>
          </div>
        </form>

        <aside class="studio-preview-panel" aria-label="Live portfolio preview" data-studio-preview>
          <div class="studio-preview-chrome">
            <Brand.logo size={24} class="brand-logo text-primary" />
            <span class="font-semibold">{@draft.site_title}</span>
            <span
              class="studio-favicon-chip"
              style={"background-color: #{@preview_color}"}
              aria-hidden="true"
            >
            </span>
            <span class="muted text-xs">Favicon {String.upcase(@preview_color)}</span>
          </div>
          <style data-studio-preview-style><%= @preview_css %></style>
          <div class="studio-preview-stage">
            <PortfolioView.page
              projects={@projects}
              spotlight={@spotlight}
              settings={@draft}
              preview={true}
            />
          </div>
        </aside>
      </div>
    </div>
    """
  end

  ## Event handlers

  defp settings_changed(socket, params) do
    settings_params = Map.get(params, "settings", params)
    form = merge_form(socket.assigns.form_values, settings_params)
    candidate = candidate_from_form(socket.assigns.draft, form)

    socket =
      socket
      |> assign(:form_values, form)
      |> assign(:rgb, rgb_for_form(form["custom_accent"], socket.assigns.rgb))

    case PortfolioSettings.validate(candidate) do
      {:ok, config} ->
        {:noreply, update_draft(socket, config, %{})}

      {:error, errors} ->
        {:noreply, assign(socket, :errors, errors)}
    end
  end

  defp save_settings(socket, params) do
    settings_params = Map.get(params, "settings", params)
    form = merge_form(socket.assigns.form_values, settings_params)
    candidate = candidate_from_form(socket.assigns.draft, form)

    case PortfolioSettings.save(candidate) do
      {:ok, config} ->
        socket =
          socket
          |> assign(:saved, config)
          |> assign(:form_values, form_values(config))
          |> assign(:rgb, rgb_from_hex(config.custom_accent))
          |> assign(:errors, %{})
          |> assign(:portfolio_settings, config)
          |> assign(:portfolio_palette_css, PortfolioSettings.theme_css(config))
          |> update_draft(config, %{})
          |> put_flash(:info, "Portfolio settings saved.")

        {:noreply, socket}

      {:error, errors} ->
        socket =
          socket
          |> assign(:form_values, form)
          |> assign(:rgb, rgb_for_form(form["custom_accent"], socket.assigns.rgb))
          |> assign(:errors, errors)
          |> put_flash(:error, "Check the highlighted fields.")

        {:noreply, socket}
    end
  end

  defp reset_settings(socket) do
    case PortfolioSettings.reset() do
      {:ok, config} ->
        socket =
          socket
          |> assign(:saved, config)
          |> assign(:form_values, form_values(config))
          |> assign(:rgb, rgb_from_hex(config.custom_accent))
          |> assign(:errors, %{})
          |> assign(:portfolio_settings, config)
          |> assign(:portfolio_palette_css, PortfolioSettings.theme_css(config))
          |> update_draft(config, %{})
          |> put_flash(:info, "Portfolio settings reset to defaults.")

        {:noreply, socket}

      {:error, _errors} ->
        {:noreply, put_flash(socket, :error, "Could not reset portfolio settings.")}
    end
  end

  defp reorder_blocks(socket, %{"rows" => rows}) do
    case PortfolioSettings.parse_layout(rows) do
      {:ok, layout} ->
        {:noreply, update_layout(socket, layout)}

      {:error, errors} ->
        {:noreply,
         socket
         |> assign(:errors, Map.merge(socket.assigns.errors, errors))
         |> put_flash(:error, errors.layout)}
    end
  end

  defp reorder_blocks(socket, _params) do
    {:noreply, put_flash(socket, :error, "Could not reorder the dashboard blocks.")}
  end

  defp move_block(socket, %{"id" => id, "direction" => direction})
       when is_binary(id) and direction in ["up", "down"] do
    layout = PortfolioSettings.move_block(socket.assigns.draft.layout, id, direction)
    {:noreply, update_layout(socket, layout)}
  end

  defp move_block(socket, _params) do
    {:noreply, put_flash(socket, :error, "Could not move that dashboard block.")}
  end

  defp link_row(socket, %{"index" => index}) do
    case parse_index(index) do
      nil ->
        {:noreply, put_flash(socket, :error, "Could not link that dashboard row.")}

      row_index ->
        layout = PortfolioSettings.link_row(socket.assigns.draft.layout, row_index)
        {:noreply, update_layout(socket, layout)}
    end
  end

  defp link_row(socket, _params) do
    {:noreply, put_flash(socket, :error, "Could not link that dashboard row.")}
  end

  defp unlink_block(socket, %{"id" => id}) when is_binary(id) do
    layout = PortfolioSettings.unlink_block(socket.assigns.draft.layout, id)
    {:noreply, update_layout(socket, layout)}
  end

  defp unlink_block(socket, _params) do
    {:noreply, put_flash(socket, :error, "Could not unlink that dashboard block.")}
  end

  ## Authorization

  defp authorize_admin(socket, fun) do
    user = socket.assigns[:current_user]

    if user && Accounts.site_admin_user?(user.id) do
      fun.(socket)
    else
      {:noreply,
       socket
       |> put_flash(:error, "Site administrator access required.")
       |> push_navigate(to: "/account")}
    end
  end

  ## State helpers

  defp update_layout(socket, layout) do
    draft = %{socket.assigns.draft | layout: layout}

    socket
    |> assign(:errors, Map.delete(socket.assigns.errors, :layout))
    |> update_draft(draft, %{})
  end

  defp update_draft(socket, config, extra_errors) do
    socket
    |> assign(:draft, config)
    |> assign(:errors, extra_errors)
    |> assign(:preview_css, PortfolioSettings.preview_css(config))
    |> assign(:preview_color, PortfolioSettings.palette_color(config))
  end

  defp candidate_from_form(draft, form) do
    draft
    |> PortfolioSettings.encode()
    |> Map.merge(Map.take(form, @form_keys))
    |> Map.put("layout", draft.layout)
  end

  defp form_values(config) do
    Map.new(@form_keys, fn key -> {key, Map.fetch!(PortfolioSettings.encode(config), key)} end)
  end

  defp merge_form(form, params) when is_map(params) do
    Enum.reduce(@form_keys, form, fn key, acc ->
      case Map.fetch(params, key) do
        {:ok, value} when is_binary(value) -> Map.put(acc, key, value)
        _other -> acc
      end
    end)
  end

  defp merge_form(form, _params), do: form

  defp rgb_from_hex(hex) do
    case PortfolioSettings.hex_to_rgb(hex) do
      {r, g, b} -> %{r: r, g: g, b: b}
      nil -> %{r: 34, g: 86, b: 147}
    end
  end

  defp rgb_for_form(hex, fallback) do
    case PortfolioSettings.hex_to_rgb(hex) do
      {r, g, b} -> %{r: r, g: g, b: b}
      nil -> fallback
    end
  end

  defp color_value(value) do
    case PortfolioSettings.normalize_hex(value) do
      {:ok, hex} -> hex
      :error -> "#225693"
    end
  end

  defp parse_index(index) when is_integer(index), do: index

  defp parse_index(index) when is_binary(index) do
    case Integer.parse(index) do
      {value, ""} -> value
      _other -> nil
    end
  end

  defp parse_index(_index), do: nil

  defp block_label(id, blocks) do
    case Enum.find(blocks, &(&1.id == id)) do
      %{label: label} -> label
      nil -> id
    end
  end

  defp block_description(id, blocks) do
    case Enum.find(blocks, &(&1.id == id)) do
      %{description: description} -> description
      nil -> ""
    end
  end

  defp first_block?(layout, row_index, col_index) do
    row_index == 0 and col_index == 0 and layout != []
  end

  defp last_block?(layout, row_index, col_index) do
    row_index == length(layout) - 1 and
      col_index == length(Enum.at(layout, row_index, [])) - 1
  end

  defp select_spotlight([], _slug), do: nil
  defp select_spotlight(projects, _slug), do: hd(projects)
end

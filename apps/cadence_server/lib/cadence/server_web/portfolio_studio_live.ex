defmodule Cadence.ServerWeb.PortfolioStudioLive do
  @moduledoc """
  Admin-only Portfolio Studio (spec §7.8): live preview, palette/custom RGB
  accent picker, site/banner branding, profile picture management, a block
  catalog with variants, and draggable/reorderable/linkable block rows with
  save and reset.

  The route is gated by `UserAuth` on mount, and every event re-reads the
  account's current `site_admin` flag before touching draft or saved state.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.Server.{Accounts, Portfolio, PortfolioSettings, ProfilePhotos}
  alias Cadence.Server.PortfolioSettings.Block
  alias Cadence.ServerWeb.Components.{BlockPreview, Brand, Core, ProfilePhoto}
  alias Cadence.ServerWeb.Components.Portfolio, as: PortfolioView

  @form_keys ~w(site_title banner_title banner_subtitle palette custom_accent)
  @block_input_keys ~w(variant title subtitle body photo_source photo_url)

  @impl true
  def mount(_params, _session, socket) do
    settings = PortfolioSettings.current()
    user = socket.assigns.current_user
    draft = %{settings | profile_user_id: user.id}
    projects = Portfolio.list_projects()
    starred = Enum.filter(projects, & &1.project.starred)
    avatar = ProfilePhotos.summary(user.id)

    socket =
      socket
      |> assign(:page_title, "Portfolio Studio · Cadence")
      |> assign(:active_nav, :account)
      |> assign(:active_account_tab, :portfolio)
      |> assign(:portfolio_settings, settings)
      |> assign(:portfolio_palette_css, PortfolioSettings.theme_css(settings))
      |> assign(:profile_user_id, user.id)
      |> assign(:profile_photo, avatar)
      |> assign(:avatar, avatar)
      |> assign(:form_values, form_values(draft))
      |> assign(:block_values, block_values_from_blocks(draft.blocks))
      |> assign(:rgb, rgb_from_hex(draft.custom_accent))
      |> assign(:errors, %{})
      |> assign(:projects, projects)
      |> assign(:spotlight, select_spotlight(starred, nil))
      |> assign(:palettes, PortfolioSettings.palettes())
      |> assign(:addable_blocks, PortfolioSettings.addable_blocks())
      |> assign(:max_blocks, PortfolioSettings.max_blocks())
      |> sync_draft(draft)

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
        "add_block" -> add_block(socket, params)
        "remove_block" -> remove_block(socket, params)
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
        subtitle="Shape the public portfolio: palette, branding, profile picture, and the blocks in its layout."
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
        <div class="studio-editor space-y-5">
          <ProfilePhoto.card
            photo={@profile_photo}
            user={@current_user}
            return_to="/account/portfolio"
          />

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
                Drag a block's box to reorder it. Drop it onto another block to link them into a
                shared row, or into the gaps between rows to give it its own row. Shared rows use
                equal widths and stretch to the tallest block.
              </p>

              <div
                id="studio-block-layout"
                class="studio-block-layout"
                phx-hook="PortfolioStudioBlocks"
                data-studio-block-layout
              >
                <div class="studio-row-drop studio-row-drop-top" data-studio-row-drop="top" aria-hidden="true">
                  Drop here for a new row
                </div>
                <%= for {row, row_index} <- Enum.with_index(@layout_rows) do %>
                  <div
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
                        :for={block <- row}
                        id={"studio-block-#{block.id}"}
                        class="studio-block"
                        data-studio-block={block.id}
                        data-block-id={block.id}
                        data-block-type={block.type}
                        draggable="true"
                        tabindex="0"
                        aria-label={"#{block_label(block.type)} block. Drag to reorder or link."}
                      >
                        <div class="studio-block-head">
                          <div class="min-w-0">
                            <h3 class="studio-block-title">
                              {block_label(block.type)}
                              <span class="studio-block-variant">{variant_label(block.type, block_value(@block_values, block.id, "variant"))}</span>
                            </h3>
                            <p class="studio-block-desc">{block_description(block.type)}</p>
                          </div>
                          <button
                            :if={!core_block?(block.type)}
                            type="button"
                            class="btn btn-ghost btn-xs hl"
                            phx-click="remove_block"
                            phx-value-id={block.id}
                            data-confirm="Remove this block?"
                            aria-label={"Remove #{block_label(block.type)} block"}
                          >
                            Remove
                          </button>
                        </div>

                        <%= if render_block_fields?(block.type) do %>
                          <div class="studio-block-fields">
                            <Core.field
                              :if={length(variants_for(block.type)) > 1}
                              label="Variation"
                              for={"block-#{block.id}-variant"}
                            >
                              <select
                                id={"block-#{block.id}-variant"}
                                name={"blocks[#{block.id}][variant]"}
                                class="select select-bordered select-sm w-full"
                              >
                                <option
                                  :for={variant <- variants_for(block.type)}
                                  value={variant.id}
                                  selected={block_value(@block_values, block.id, "variant") == variant.id}
                                >
                                  {variant.label}
                                </option>
                              </select>
                            </Core.field>

                            <%= case block.type do %>
                              <% "bio" -> %>
                                <Core.field label="Name" for={"block-#{block.id}-title"}>
                                  <input
                                    id={"block-#{block.id}-title"}
                                    name={"blocks[#{block.id}][title]"}
                                    type="text"
                                    value={block_value(@block_values, block.id, "title")}
                                    maxlength="80"
                                    class="input input-bordered input-sm w-full"
                                    placeholder="Your name"
                                  />
                                </Core.field>
                                <Core.field label="Role or tagline" for={"block-#{block.id}-subtitle"}>
                                  <input
                                    id={"block-#{block.id}-subtitle"}
                                    name={"blocks[#{block.id}][subtitle]"}
                                    type="text"
                                    value={block_value(@block_values, block.id, "subtitle")}
                                    maxlength="120"
                                    class="input input-bordered input-sm w-full"
                                    placeholder="Developer, designer, …"
                                  />
                                </Core.field>
                                <Core.field label="Bio" for={"block-#{block.id}-body"}>
                                  <textarea
                                    id={"block-#{block.id}-body"}
                                    name={"blocks[#{block.id}][body]"}
                                    maxlength="600"
                                    rows="3"
                                    class="textarea textarea-bordered w-full"
                                    placeholder="A short introduction…"
                                  >{block_value(@block_values, block.id, "body")}</textarea>
                                </Core.field>
                                <Core.field label="Photo source" for={"block-#{block.id}-photo-source"}>
                                  <select
                                    id={"block-#{block.id}-photo-source"}
                                    name={"blocks[#{block.id}][photo_source]"}
                                    class="select select-bordered select-sm w-full"
                                  >
                                    <option
                                      value="account"
                                      selected={block_value(@block_values, block.id, "photo_source") == "account"}
                                    >
                                      Account profile picture
                                    </option>
                                    <option
                                      value="url"
                                      selected={block_value(@block_values, block.id, "photo_source") == "url"}
                                    >
                                      Image URL
                                    </option>
                                    <option
                                      value="none"
                                      selected={block_value(@block_values, block.id, "photo_source") == "none"}
                                    >
                                      No photo
                                    </option>
                                  </select>
                                </Core.field>
                                <Core.field
                                  :if={block_value(@block_values, block.id, "photo_source") == "url"}
                                  label="Photo URL"
                                  for={"block-#{block.id}-photo-url"}
                                >
                                  <input
                                    id={"block-#{block.id}-photo-url"}
                                    name={"blocks[#{block.id}][photo_url]"}
                                    type="url"
                                    value={block_value(@block_values, block.id, "photo_url")}
                                    class="input input-bordered input-sm w-full"
                                    placeholder="https://example.com/photo.jpg"
                                  />
                                </Core.field>
                                <p class="field-hint">
                                  Upload or replace your profile picture in the Profile picture panel above; every
                                  Bio block set to Account profile picture uses it.
                                </p>
                              <% "note" -> %>
                                <Core.field label="Title" for={"block-#{block.id}-title"}>
                                  <input
                                    id={"block-#{block.id}-title"}
                                    name={"blocks[#{block.id}][title]"}
                                    type="text"
                                    value={block_value(@block_values, block.id, "title")}
                                    maxlength="100"
                                    class="input input-bordered input-sm w-full"
                                    placeholder="About"
                                  />
                                </Core.field>
                                <Core.field
                                  label="Text (Markdown supported)"
                                  for={"block-#{block.id}-body"}
                                  hint="Supports Markdown headings, links, lists, emphasis, tables, and fenced code blocks. Raw HTML is disabled."
                                >
                                  <textarea
                                    id={"block-#{block.id}-body"}
                                    name={"blocks[#{block.id}][body]"}
                                    maxlength="1200"
                                    rows="4"
                                    class="textarea textarea-bordered w-full"
                                    placeholder="Write a note, contact details, or anything else…"
                                  >{block_value(@block_values, block.id, "body")}</textarea>
                                </Core.field>
                              <% _other -> %>
                            <% end %>
                          </div>
                        <% end %>
                      </article>
                    </div>
                  </div>
                  <div class="studio-row-drop" data-studio-row-drop={row_index} aria-hidden="true">
                    Drop here for a new row
                  </div>
                <% end %>
              </div>

              <div class="studio-block-library">
                <h3 class="display-lg text-lg">Add a block</h3>
                <p class="muted text-sm">
                  Choose a category and variation; new blocks start in their own row and can be
                  dragged anywhere in the layout. Save changes to publish them.
                </p>
                <div class="studio-library-grid">
                  <article :for={spec <- @addable_blocks} class="studio-library-item">
                    <div>
                      <p class="eyebrow">{spec.category}</p>
                      <h4 class="studio-library-title">{spec.label}</h4>
                      <p class="muted text-xs">{spec.description}</p>
                    </div>
                    <div class="studio-library-variants">
                      <div
                        :for={variant <- spec.variants}
                        class="studio-variant-option"
                      >
                        <button
                          type="button"
                          class="btn btn-outline btn-xs hl"
                          phx-click="add_block"
                          phx-value-type={spec.type}
                          phx-value-variant={variant.id}
                          disabled={length(@draft.blocks) >= @max_blocks}
                          title={variant.description}
                          aria-label={"Add #{spec.label}: #{variant.label}"}
                        >
                          Add {variant.label}
                        </button>
                        <div class="studio-variant-popover" aria-hidden="true">
                          <BlockPreview.preview
                            type={spec.type}
                            variant={variant.id}
                            label={variant.label}
                          />
                        </div>
                      </div>
                    </div>
                  </article>
                </div>
                <p :if={length(@draft.blocks) >= @max_blocks} class="field-hint">
                  Maximum of {@max_blocks} blocks reached.
                </p>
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
        </div>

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
              avatar={@avatar}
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
    block_values = merge_block_values(socket.assigns.block_values, Map.get(params, "blocks", %{}))
    candidate = candidate_from_state(socket, form, block_values)

    socket =
      socket
      |> assign(:form_values, form)
      |> assign(:block_values, block_values)
      |> assign(:rgb, rgb_for_form(form["custom_accent"], socket.assigns.rgb))

    case PortfolioSettings.validate(candidate) do
      {:ok, config} ->
        {:noreply, socket |> assign(:errors, %{}) |> sync_draft(config)}

      {:error, errors} ->
        {:noreply, assign(socket, :errors, errors)}
    end
  end

  defp save_settings(socket, params) do
    settings_params = Map.get(params, "settings", params)
    form = merge_form(socket.assigns.form_values, settings_params)
    block_values = merge_block_values(socket.assigns.block_values, Map.get(params, "blocks", %{}))
    candidate = candidate_from_state(socket, form, block_values)

    case PortfolioSettings.save(candidate) do
      {:ok, config} ->
        socket =
          socket
          |> assign(:form_values, form_values(config))
          |> assign(:block_values, block_values_from_blocks(config.blocks))
          |> assign(:rgb, rgb_from_hex(config.custom_accent))
          |> assign(:errors, %{})
          |> assign(:portfolio_settings, config)
          |> assign(:portfolio_palette_css, PortfolioSettings.theme_css(config))
          |> sync_draft(config)
          |> put_flash(:info, "Portfolio settings saved.")

        {:noreply, socket}

      {:error, errors} ->
        socket =
          socket
          |> assign(:form_values, form)
          |> assign(:block_values, block_values)
          |> assign(:rgb, rgb_for_form(form["custom_accent"], socket.assigns.rgb))
          |> assign(:errors, errors)
          |> put_flash(:error, "Check the highlighted fields.")

        {:noreply, socket}
    end
  end

  defp reset_settings(socket) do
    case PortfolioSettings.reset() do
      {:ok, config} ->
        draft = %{config | profile_user_id: socket.assigns.profile_user_id}

        socket =
          socket
          |> assign(:form_values, form_values(draft))
          |> assign(:block_values, block_values_from_blocks(draft.blocks))
          |> assign(:rgb, rgb_from_hex(draft.custom_accent))
          |> assign(:errors, %{})
          |> assign(:portfolio_settings, config)
          |> assign(:portfolio_palette_css, PortfolioSettings.theme_css(config))
          |> sync_draft(draft)
          |> put_flash(:info, "Portfolio settings reset to defaults.")

        {:noreply, socket}

      {:error, _errors} ->
        {:noreply, put_flash(socket, :error, "Could not reset portfolio settings.")}
    end
  end

  defp reorder_blocks(socket, %{"rows" => rows}) do
    case PortfolioSettings.parse_layout(rows, socket.assigns.draft.blocks) do
      {:ok, layout} ->
        draft = %{socket.assigns.draft | layout: layout}

        {:noreply,
         socket
         |> assign(:errors, Map.delete(socket.assigns.errors, :layout))
         |> sync_draft(draft)}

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

  defp add_block(socket, %{"type" => type, "variant" => variant}) do
    spec = PortfolioSettings.block_spec(type)

    cond do
      is_nil(spec) or spec.core? ->
        {:noreply, put_flash(socket, :error, "Choose a block from the library.")}

      length(socket.assigns.draft.blocks) >= socket.assigns.max_blocks ->
        {:noreply,
         put_flash(socket, :error, "Maximum of #{socket.assigns.max_blocks} blocks reached.")}

      true ->
        title =
          if type == "bio" do
            user_name(socket.assigns.current_user) || socket.assigns.draft.site_title
          else
            ""
          end

        case new_unique_block(type, variant, title, socket.assigns.draft.blocks) do
          {:ok, block} ->
            config = %{
              socket.assigns.draft
              | blocks: socket.assigns.draft.blocks ++ [block],
                layout: socket.assigns.draft.layout ++ [[block.id]]
            }

            block_values =
              Map.put(socket.assigns.block_values, block.id, block_values(block))

            socket =
              socket
              |> assign(:block_values, block_values)
              |> assign(:errors, Map.delete(socket.assigns.errors, :blocks))
              |> sync_draft(config)
              |> put_flash(:info, "Added #{block_label(type)} block. Save changes to publish it.")

            {:noreply, socket}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not add that block.")}
        end
    end
  end

  defp add_block(socket, _params) do
    {:noreply, put_flash(socket, :error, "Choose a block from the library.")}
  end

  defp remove_block(socket, %{"id" => id}) do
    case Enum.find(socket.assigns.draft.blocks, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      block ->
        if PortfolioSettings.core_block?(block.type) do
          {:noreply, put_flash(socket, :error, "Core blocks cannot be removed.")}
        else
          blocks = Enum.reject(socket.assigns.draft.blocks, &(&1.id == id))

          layout =
            socket.assigns.draft.layout
            |> Enum.map(&Enum.reject(&1, fn block_id -> block_id == id end))
            |> Enum.reject(&(&1 == []))

          config = %{socket.assigns.draft | blocks: blocks, layout: layout}
          block_values = Map.delete(socket.assigns.block_values, id)

          socket =
            socket
            |> assign(:block_values, block_values)
            |> sync_draft(config)
            |> put_flash(:info, "Removed #{block_label(block.type)} block.")

          {:noreply, socket}
        end
    end
  end

  defp remove_block(socket, _params), do: {:noreply, socket}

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

  defp sync_draft(socket, config) do
    blocks_by_id = Map.new(config.blocks, &{&1.id, &1})

    layout_rows =
      config.layout
      |> Enum.map(fn row ->
        row
        |> Enum.map(&Map.get(blocks_by_id, &1))
        |> Enum.reject(&is_nil/1)
      end)
      |> Enum.reject(&(&1 == []))

    socket
    |> assign(:draft, config)
    |> assign(:blocks_by_id, blocks_by_id)
    |> assign(:layout_rows, layout_rows)
    |> assign(:preview_css, PortfolioSettings.preview_css(config))
    |> assign(:preview_color, PortfolioSettings.palette_color(config))
  end

  defp candidate_from_state(socket, form, block_values) do
    draft = socket.assigns.draft

    draft
    |> PortfolioSettings.encode()
    |> Map.merge(Map.take(form, @form_keys))
    |> Map.put("profile_user_id", socket.assigns.profile_user_id)
    |> Map.put("layout", draft.layout)
    |> Map.put("blocks", blocks_from_values(draft.blocks, block_values))
  end

  defp form_values(config) do
    Map.new(@form_keys, fn key -> {key, Map.fetch!(PortfolioSettings.encode(config), key)} end)
  end

  defp block_values_from_blocks(blocks) do
    Map.new(blocks, fn block -> {block.id, block_values(block)} end)
  end

  defp block_values(%Block{} = block) do
    %{
      "variant" => block.variant || "default",
      "title" => Map.get(block.config, "title", ""),
      "subtitle" => Map.get(block.config, "subtitle", ""),
      "body" => Map.get(block.config, "body", ""),
      "photo_source" => Map.get(block.config, "photo_source", "account"),
      "photo_url" => Map.get(block.config, "photo_url", "")
    }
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

  defp merge_block_values(current, params) when is_map(params) do
    Enum.reduce(params, current, fn {id, raw}, acc ->
      if Map.has_key?(acc, id) and is_map(raw) do
        values =
          Enum.reduce(@block_input_keys, Map.get(acc, id, %{}), fn key, values ->
            case Map.fetch(raw, key) do
              {:ok, value} when is_binary(value) -> Map.put(values, key, value)
              _other -> values
            end
          end)

        Map.put(acc, id, values)
      else
        acc
      end
    end)
  end

  defp merge_block_values(current, _params), do: current

  defp blocks_from_values(blocks, block_values) do
    Enum.map(blocks, fn block ->
      values = Map.get(block_values, block.id, block_values(block))

      %{
        "id" => block.id,
        "type" => block.type,
        "variant" => Map.get(values, "variant", block.variant),
        "config" => block_config_from_values(block.type, values)
      }
    end)
  end

  defp block_config_from_values("bio", values) do
    %{
      "title" => Map.get(values, "title", ""),
      "subtitle" => Map.get(values, "subtitle", ""),
      "body" => Map.get(values, "body", ""),
      "photo_source" => Map.get(values, "photo_source", "account"),
      "photo_url" => Map.get(values, "photo_url", "")
    }
  end

  defp block_config_from_values("note", values) do
    %{"title" => Map.get(values, "title", ""), "body" => Map.get(values, "body", "")}
  end

  defp block_config_from_values(_type, _values), do: %{}

  defp new_unique_block(type, variant, title, existing) do
    Enum.reduce_while(1..5, {:error, :invalid_block}, fn _attempt, _acc ->
      case PortfolioSettings.new_block(type, variant, title) do
        {:ok, block} ->
          if Enum.any?(existing, &(&1.id == block.id)) do
            {:cont, {:error, :collision}}
          else
            {:halt, {:ok, block}}
          end

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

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

  defp block_value(values, id, key) do
    values |> Map.get(id, %{}) |> Map.get(key, "")
  end

  defp block_label(type) do
    case PortfolioSettings.block_spec(type) do
      %{label: label} -> label
      nil -> type
    end
  end

  defp block_description(type) do
    case PortfolioSettings.block_spec(type) do
      %{description: description} -> description
      nil -> ""
    end
  end

  defp variants_for(type) do
    case PortfolioSettings.block_spec(type) do
      %{variants: variants} -> variants
      nil -> []
    end
  end

  defp variant_label(type, variant_id) do
    case PortfolioSettings.variant_spec(type, variant_id) do
      %{label: label} -> label
      nil -> ""
    end
  end

  defp render_block_fields?(type), do: type in ["bio", "note", "stats", "activity"]

  defp core_block?(type), do: PortfolioSettings.core_block?(type)

  defp user_name(%{name: name}) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp user_name(_user), do: nil

  defp select_spotlight([], _slug), do: nil
  defp select_spotlight(projects, _slug), do: hd(projects)
end

defmodule Cadence.Server.PortfolioSettings do
  @moduledoc """
  Portfolio Studio settings and validation (spec §7.8).

  Settings are stored as one JSONB row in `portfolio_settings` (id = 1). The
  context exposes four curated palettes plus a validated custom accent,
  site/banner copy, a catalog of dashboard blocks (each with variants), and
  ordered block row groups. `spotlight` and `projects` are always-present core
  blocks; optional blocks (`bio`, `stats`, `activity`, `note`) can be added
  multiple times with stable generated IDs and configured per instance.

  `current/0` is safe to call from controller-rendered public pages and error
  layouts: any storage failure falls back to defaults that preserve the
  existing dashboard. Theme colors are emitted as CSS custom properties from
  validated `#rrggbb` values only; custom copy is HTML-escaped by HEEx. The
  curated `cobalt` palette emits no override so the default page keeps the
  exact existing theme.
  """

  alias Cadence.Server.{PortfolioSetting, ProfilePhotos, Repo}
  alias Cadence.Shared.UUID

  defmodule Block do
    @moduledoc "One dashboard block instance with a stable id, catalog type, variant, and config."
    defstruct id: nil, type: nil, variant: "default", config: %{}

    @type t :: %__MODULE__{}
  end

  defmodule Config do
    @moduledoc "Normalized Portfolio Studio settings."
    defstruct palette: "cobalt",
              custom_accent: "#225693",
              site_title: "Cadence",
              banner_title: "Projects",
              banner_subtitle:
                "Browse project histories, recent session webs, and read-only snapshots.",
              profile_user_id: nil,
              blocks: [
                %Cadence.Server.PortfolioSettings.Block{
                  id: "spotlight",
                  type: "spotlight",
                  variant: "default",
                  config: %{}
                },
                %Cadence.Server.PortfolioSettings.Block{
                  id: "projects",
                  type: "projects",
                  variant: "default",
                  config: %{}
                }
              ],
              layout: [["spotlight"], ["projects"]]
  end

  @type t :: %Config{}

  @palettes [
    %{
      id: "cobalt",
      label: "Cobalt",
      description: "Ink cobalt — the classic Cadence accent.",
      light: "#225693",
      dark: "#86b3ef"
    },
    %{
      id: "evergreen",
      label: "Evergreen",
      description: "Deep forest green with a fresh balance.",
      light: "#1f6b4a",
      dark: "#7bd3a6"
    },
    %{
      id: "terracotta",
      label: "Terracotta",
      description: "Warm clay with a grounded, editorial feel.",
      light: "#a44a2a",
      dark: "#f0a07d"
    },
    %{
      id: "plum",
      label: "Plum",
      description: "Muted violet with a quiet, creative tone.",
      light: "#6d3f8c",
      dark: "#cfa4ec"
    }
  ]

  @palette_ids Enum.map(@palettes, & &1.id)
  @custom_palette "custom"

  @core_block_ids ["spotlight", "projects"]
  @default_layout [["spotlight"], ["projects"]]
  @max_blocks 12

  @block_catalog [
    %{
      type: "bio",
      label: "Bio",
      category: "Bio",
      description: "Introduce yourself with an optional profile photo, role, and short bio.",
      core?: false,
      variants: [
        %{
          id: "portrait",
          label: "Portrait card",
          description: "Large photo with name, role, and bio."
        },
        %{
          id: "compact",
          label: "Compact row",
          description: "Small photo beside a short bio."
        },
        %{
          id: "text",
          label: "Text only",
          description: "Name, role, and bio without a photo."
        }
      ]
    },
    %{
      type: "stats",
      label: "Portfolio stats",
      category: "Automated",
      description: "Live project and session totals computed from your public projects.",
      core?: false,
      variants: [
        %{id: "cards", label: "Stat cards", description: "Three prominent metric cards."},
        %{id: "inline", label: "Inline metrics", description: "A compact single-line summary."}
      ]
    },
    %{
      type: "activity",
      label: "Recent activity",
      category: "Automated",
      description: "The newest public sessions across all your projects.",
      core?: false,
      variants: [
        %{id: "list", label: "Timeline list", description: "Vertical list of recent sessions."},
        %{id: "cards", label: "Card grid", description: "Compact cards for recent sessions."}
      ]
    },
    %{
      type: "note",
      label: "Note",
      category: "Text",
      description:
        "A custom heading and multi-line text block for an about, contact, or footer note.",
      core?: false,
      variants: [
        %{id: "card", label: "Bordered card", description: "A framed text card."},
        %{id: "plain", label: "Plain text", description: "Unframed prose block."}
      ]
    },
    %{
      type: "spotlight",
      label: "Project spotlight",
      category: "Projects",
      description: "Featured project switcher with its recent-node web.",
      core?: true,
      variants: [
        %{id: "default", label: "Standard", description: "The built-in spotlight block."}
      ]
    },
    %{
      type: "projects",
      label: "Project index",
      category: "Projects",
      description: "Searchable grid of every public project card.",
      core?: true,
      variants: [
        %{id: "default", label: "Standard", description: "The built-in project index block."}
      ]
    }
  ]

  @catalog_by_type Map.new(@block_catalog, &{&1.type, &1})
  @core_set MapSet.new(@core_block_ids)
  @hex_regex ~r/\A#[0-9a-fA-F]{6}\z/
  @single_line_control_regex ~r/[\x00-\x1F\x7F]/
  @multi_line_control_regex ~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/
  @block_id_regex ~r/\A[a-z0-9][a-z0-9_-]{0,63}\z/
  @photo_sources ["account", "url", "none"]

  @text_fields %{
    "site_title" => {:site_title, 80},
    "banner_title" => {:banner_title, 120},
    "banner_subtitle" => {:banner_subtitle, 240}
  }

  @body_fields %{
    "palette" => :palette,
    "custom_accent" => :custom_accent,
    "site_title" => :site_title,
    "banner_title" => :banner_title,
    "banner_subtitle" => :banner_subtitle,
    "blocks" => :blocks,
    "layout" => :layout,
    "profile_user_id" => :profile_user_id
  }

  @doc "The four curated palettes available in the Studio."
  @spec palettes() :: [map()]
  def palettes, do: @palettes

  @doc "Look up a curated palette by id (unknown ids fall back to cobalt)."
  @spec palette(String.t()) :: map()
  def palette(id) do
    Enum.find(@palettes, &(&1.id == id)) || hd(@palettes)
  end

  @doc "The full dashboard block catalog (optional blocks first, then core)."
  @spec block_catalog() :: [map()]
  def block_catalog, do: @block_catalog

  @doc "Legacy block summary list (`id` mirrors `type`)."
  @spec blocks() :: [map()]
  def blocks, do: Enum.map(@block_catalog, &Map.put(&1, :id, &1.type))

  @doc "Optional block types available to add in the Studio."
  @spec addable_blocks() :: [map()]
  def addable_blocks, do: Enum.reject(@block_catalog, & &1.core?)

  @doc "Look up a block catalog entry by type."
  @spec block_spec(String.t()) :: map() | nil
  def block_spec(type), do: Map.get(@catalog_by_type, type)

  @doc "Look up a variant inside a block type."
  @spec variant_spec(String.t() | nil, String.t() | nil) :: map() | nil
  def variant_spec(type, variant) do
    with %{} = spec <- block_spec(type) do
      Enum.find(spec.variants, &(&1.id == variant))
    end
  end

  @doc "Whether a block type is a required core block."
  @spec core_block?(String.t()) :: boolean()
  def core_block?(type), do: MapSet.member?(@core_set, type)

  @doc "Maximum number of block instances in a portfolio."
  @spec max_blocks() :: pos_integer()
  def max_blocks, do: @max_blocks

  @doc "The default settings that preserve the pre-Studio public dashboard."
  @spec defaults() :: t()
  def defaults, do: %Config{}

  @doc "Build a new block instance with a stable generated ID and default config."
  @spec new_block(String.t(), String.t() | nil, String.t()) ::
          {:ok, Block.t()} | {:error, atom()}
  def new_block(type, variant, title \\ "") do
    with %{} = spec <- block_spec(type),
         false <- spec.core?,
         %{} = variant_spec <- variant_spec(type, variant || hd(spec.variants).id) do
      id = generated_block_id(type)
      config = default_block_config(type, title)
      {:ok, %Block{id: id, type: type, variant: variant_spec.id, config: config}}
    else
      _other -> {:error, :invalid_block}
    end
  end

  @doc """
  Load the saved settings, falling back to `defaults/0` when there is no row
  or storage is unavailable. Safe for public controllers and error layouts.
  """
  @spec current() :: t()
  def current do
    case Repo.get(PortfolioSetting, 1) do
      %PortfolioSetting{settings: settings} when is_map(settings) -> decode(settings)
      _other -> defaults()
    end
  rescue
    _error -> defaults()
  end

  @doc "Normalize a decoded JSONB settings map, tolerating missing/unknown values."
  @spec decode(map() | term()) :: t()
  def decode(settings) when is_map(settings) do
    base = defaults()
    blocks = decode_blocks(fetch(settings, "blocks"))
    layout = sanitize_layout(fetch(settings, "layout"), blocks)

    %Config{
      palette: decode_palette(fetch(settings, "palette"), base.palette),
      custom_accent: decode_hex(fetch(settings, "custom_accent"), base.custom_accent),
      site_title: decode_text(settings, "site_title", base.site_title),
      banner_title: decode_text(settings, "banner_title", base.banner_title),
      banner_subtitle: decode_text(settings, "banner_subtitle", base.banner_subtitle),
      profile_user_id: decode_uuid(fetch(settings, "profile_user_id")),
      blocks: blocks,
      layout: layout
    }
  end

  def decode(_settings), do: defaults()

  @doc """
  Validate studio params into a normalized config.

  Returns `{:ok, %Config{}}` or `{:error, %{field => message}}`. Missing fields
  use defaults; invalid values are rejected rather than coerced.
  """
  @spec validate(map()) :: {:ok, t()} | {:error, %{optional(atom()) => String.t()}}
  def validate(params) when is_map(params) do
    base = defaults()

    checks = [
      {:palette, parse_palette(fetch(params, "palette"), base.palette)},
      {:custom_accent, parse_hex(fetch(params, "custom_accent"), base.custom_accent)},
      {:site_title, parse_text(fetch(params, "site_title"), base.site_title, :site_title)},
      {:banner_title,
       parse_text(fetch(params, "banner_title"), base.banner_title, :banner_title)},
      {:banner_subtitle,
       parse_text(fetch(params, "banner_subtitle"), base.banner_subtitle, :banner_subtitle)},
      {:profile_user_id, parse_profile_user_id(fetch(params, "profile_user_id"))}
    ]

    {blocks_result, layout_params} =
      case parse_blocks(fetch(params, "blocks")) do
        {:ok, blocks} ->
          layout_result = parse_layout(fetch(params, "layout"), blocks)
          {{:ok, blocks}, layout_result}

        {:error, error} ->
          {{:error, error}, {:ok, @default_layout}}
      end

    checks = checks ++ [{:blocks, blocks_result}, {:layout, layout_params}]

    errors =
      Enum.reduce(checks, %{}, fn
        {_field, {:ok, _value}}, acc -> acc
        {_field, {:error, field_errors}}, acc -> Map.merge(acc, field_errors)
      end)

    if map_size(errors) == 0 do
      values = Map.new(checks, fn {field, {:ok, value}} -> {field, value} end)
      {:ok, struct(Config, values)}
    else
      {:error, errors}
    end
  end

  def validate(_params), do: {:error, %{base: "Invalid settings."}}

  @doc "Validate and upsert the singleton settings row. Accepts a param map or `%Config{}`."
  @spec save(map() | t()) :: {:ok, t()} | {:error, %{optional(atom()) => String.t()}}
  def save(%Config{} = config), do: save(encode(config))

  def save(params) when is_map(params) do
    with {:ok, config} <- validate(params) do
      encoded = encode(config)
      now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

      try do
        Repo.insert!(
          %PortfolioSetting{id: 1, settings: encoded, inserted_at: now, updated_at: now},
          on_conflict: [set: [settings: encoded, updated_at: now]],
          conflict_target: :id
        )

        {:ok, config}
      rescue
        _error -> {:error, %{base: "Could not save portfolio settings."}}
      end
    end
  end

  def save(_params), do: {:error, %{base: "Invalid settings."}}

  @doc "Write the default settings to the singleton row (reset action)."
  @spec reset() :: {:ok, t()} | {:error, %{optional(atom()) => String.t()}}
  def reset, do: save(defaults())

  @doc "Encode a config as the JSONB settings map."
  @spec encode(t()) :: map()
  def encode(%Config{} = config) do
    %{
      "palette" => config.palette,
      "custom_accent" => config.custom_accent,
      "site_title" => config.site_title,
      "banner_title" => config.banner_title,
      "banner_subtitle" => config.banner_subtitle,
      "profile_user_id" => config.profile_user_id,
      "blocks" => Enum.map(config.blocks, &encode_block/1),
      "layout" => config.layout
    }
  end

  @doc "Resolve the effective light/dark accent and contrast text colors."
  @spec palette_colors(t()) :: %{
          light: String.t(),
          dark: String.t(),
          light_content: String.t(),
          dark_content: String.t()
        }
  def palette_colors(%Config{palette: @custom_palette, custom_accent: accent}) do
    colors(accent, dark_variant(accent))
  end

  def palette_colors(%Config{palette: id}) do
    palette = palette(id)
    colors(palette.light, palette.dark)
  end

  @doc "The light accent color used by the dynamic favicon."
  @spec palette_color(t()) :: String.t()
  def palette_color(%Config{} = config), do: palette_colors(config).light

  @doc "CSS custom-property overrides for the site palette (nil for default cobalt)."
  @spec theme_css(t()) :: String.t() | nil
  def theme_css(%Config{palette: "cobalt"}), do: nil

  def theme_css(%Config{} = config) do
    c = palette_colors(config)
    light = vars(c.light, c.light_content)
    dark = vars(c.dark, c.dark_content)

    ":root,[data-theme=light]{#{light}}[data-theme=dark]{#{dark}}" <>
      "@media (prefers-color-scheme:dark){:root:not([data-theme]){#{dark}}}"
  end

  @doc "Scoped preview CSS for the Studio live preview, using the draft config."
  @spec preview_css(t()) :: String.t()
  def preview_css(%Config{} = config) do
    c = palette_colors(config)
    light = vars(c.light, c.light_content)
    dark = vars(c.dark, c.dark_content)

    "[data-studio-preview]{#{light}}" <>
      "html[data-theme=dark] [data-studio-preview]{#{dark}}" <>
      "@media (prefers-color-scheme:dark){html:not([data-theme]) [data-studio-preview]{#{dark}}}"
  end

  @doc "Validate a hex color and return it normalized lowercase."
  @spec normalize_hex(term()) :: {:ok, String.t()} | :error
  def normalize_hex(value) when is_binary(value) do
    trimmed = String.trim(value)

    if Regex.match?(@hex_regex, trimmed), do: {:ok, String.downcase(trimmed)}, else: :error
  end

  def normalize_hex(_value), do: :error

  @doc "Parse a normalized hex color into `{r, g, b}` integers."
  @spec hex_to_rgb(term()) :: {0..255, 0..255, 0..255} | nil
  def hex_to_rgb(value) do
    with {:ok, hex} <- normalize_hex(value) do
      r = hex |> String.slice(1, 2) |> String.to_integer(16)
      g = hex |> String.slice(3, 2) |> String.to_integer(16)
      b = hex |> String.slice(5, 2) |> String.to_integer(16)
      {r, g, b}
    else
      :error -> nil
    end
  end

  @doc "Format an RGB triple as a lowercase `#rrggbb` color."
  @spec rgb_to_hex({integer(), integer(), integer()}) :: String.t()
  def rgb_to_hex({r, g, b}) do
    [r, g, b]
    |> Enum.map(fn value ->
      value
      |> max(0)
      |> min(255)
      |> Integer.to_string(16)
      |> String.downcase()
      |> String.pad_leading(2, "0")
    end)
    |> then(&("#" <> Enum.join(&1)))
  end

  @doc "A readable foreground color (`#ffffff` or `#101318`) for an accent."
  @spec contrast_text(String.t()) :: String.t()
  def contrast_text(hex) do
    {r, g, b} = hex_to_rgb(hex) || {0x22, 0x56, 0x93}
    lum = relative_luminance(r, g, b)
    white = 1.05 / (lum + 0.05)
    dark_lum = relative_luminance(0x10, 0x13, 0x18)
    dark = (lum + 0.05) / (dark_lum + 0.05)
    if white >= dark, do: "#ffffff", else: "#101318"
  end

  @doc "Derive a dark-mode accent from a custom light accent."
  @spec dark_variant(String.t()) :: String.t()
  def dark_variant(hex) do
    {r, g, b} = hex_to_rgb(hex) || {0x22, 0x56, 0x93}

    if relative_luminance(r, g, b) >= 0.35 do
      rgb_to_hex({r, g, b})
    else
      rgb_to_hex({blend(r, 255, 0.42), blend(g, 255, 0.42), blend(b, 255, 0.42)})
    end
  end

  @doc """
  Validate and normalize a dashboard layout (ordered rows of stable block IDs).

  `blocks` may be a list of `%Block{}`/maps or a list of ids; defaults to the
  two core blocks for the legacy 1-arity form. Every block appears exactly once;
  missing blocks are appended in order, and unknown/duplicate ids or malformed
  rows are errors.
  """
  @spec parse_layout(term(), [Block.t()] | [String.t()]) ::
          {:ok, [[String.t()]]} | {:error, %{layout: String.t()}}
  def parse_layout(rows), do: parse_layout(rows, defaults().blocks)
  def parse_layout(rows, blocks), do: do_parse_layout(rows, block_ids(blocks))

  defp do_parse_layout(nil, ids), do: {:ok, default_layout_for_ids(ids)}

  defp do_parse_layout(rows, block_ids) when is_list(rows) do
    if Enum.any?(rows, &(not is_list(&1))) do
      {:error, %{layout: "Layout must be a list of row lists."}}
    else
      flat = List.flatten(rows)

      cond do
        Enum.any?(flat, &(not is_binary(&1))) ->
          {:error, %{layout: "Layout blocks must be block ids."}}

        Enum.any?(flat, &(&1 not in block_ids)) ->
          {:error, %{layout: "Unknown dashboard block."}}

        length(flat) != length(Enum.uniq(flat)) ->
          {:error, %{layout: "Each block can appear only once."}}

        true ->
          cleaned =
            rows
            |> Enum.map(&Enum.filter(&1, fn id -> id in block_ids end))
            |> Enum.reject(&(&1 == []))

          missing = Enum.reject(block_ids, &(&1 in flat))
          {:ok, cleaned ++ Enum.map(missing, &[&1])}
      end
    end
  end

  defp do_parse_layout(_rows, _block_ids),
    do: {:error, %{layout: "Layout must be a list of row lists."}}

  @doc "Swap a block with its adjacent block in the flattened row order."
  @spec move_block([[String.t()]], String.t(), String.t()) :: [[String.t()]]
  def move_block(layout, id, direction) when direction in ["up", "down"] do
    flat = List.flatten(layout)

    case Enum.find_index(flat, &(&1 == id)) do
      nil ->
        layout

      index ->
        target = if direction == "up", do: index - 1, else: index + 1

        if target < 0 or target >= length(flat) do
          layout
        else
          swapped =
            flat |> List.replace_at(index, Enum.at(flat, target)) |> List.replace_at(target, id)

          regroup(swapped, Enum.map(layout, &length/1))
        end
    end
  end

  def move_block(layout, _id, _direction), do: layout

  @doc "Merge a row into the row above it (link blocks into a shared row)."
  @spec link_row([[String.t()]], non_neg_integer()) :: [[String.t()]]
  def link_row(layout, index) when is_integer(index) and index > 0 do
    if index < length(layout) do
      {before, [previous, current | rest]} = Enum.split(layout, index - 1)
      before ++ [previous ++ current] ++ rest
    else
      layout
    end
  end

  def link_row(layout, _index), do: layout

  @doc "Split one block out of a shared row into its own row below."
  @spec unlink_block([[String.t()]], String.t()) :: [[String.t()]]
  def unlink_block(layout, id) do
    case Enum.find_index(layout, &(&1 != [] and id in &1)) do
      nil ->
        layout

      index ->
        row = Enum.at(layout, index)

        if length(row) <= 1 do
          layout
        else
          rest = List.delete(row, id)
          {before, [_old | after_rows]} = Enum.split(layout, index)
          before ++ [rest, [id]] ++ after_rows
        end
    end
  end

  @doc "Normalize block config values for a given type (helpers for Studio forms)."
  @spec block_config_defaults(String.t(), String.t()) :: map()
  def block_config_defaults(type, title \\ "") do
    default_block_config(type, title)
  end

  ## Encoding/decoding blocks

  defp encode_block(%Block{} = block) do
    %{
      "id" => block.id,
      "type" => block.type,
      "variant" => block.variant,
      "config" => Map.new(block.config, fn {key, value} -> {to_string(key), value} end)
    }
  end

  defp encode_block(block) when is_map(block) do
    %{
      "id" => get(block, "id"),
      "type" => get(block, "type"),
      "variant" => get(block, "variant"),
      "config" => normalize_config_map(get(block, "config"))
    }
  end

  defp decode_blocks(nil), do: defaults().blocks

  defp decode_blocks(list) when is_list(list) do
    blocks =
      list
      |> Enum.take(@max_blocks)
      |> Enum.reduce([], fn raw, acc ->
        case decode_block(raw) do
          nil -> acc
          block -> if Enum.any?(acc, &(&1.id == block.id)), do: acc, else: [block | acc]
        end
      end)
      |> Enum.reverse()

    ensure_core_blocks(blocks)
  end

  defp decode_blocks(_other), do: defaults().blocks

  defp decode_block(raw) when is_map(raw) do
    id = get(raw, "id")
    type = get(raw, "type")

    with true <- is_binary(id) and Regex.match?(@block_id_regex, id),
         %{} = spec <- block_spec(type),
         true <- not (spec.core? and id != type),
         variant <- decode_variant(spec, get(raw, "variant")),
         config <- decode_config(type, get(raw, "config")) do
      %Block{id: id, type: type, variant: variant, config: config}
    else
      _other -> nil
    end
  end

  defp decode_block(_raw), do: nil

  defp decode_variant(spec, variant) do
    if is_binary(variant) and Enum.any?(spec.variants, &(&1.id == variant)) do
      variant
    else
      hd(spec.variants).id
    end
  end

  defp decode_config(type, raw) do
    config = normalize_config_map(raw)
    defaults = default_block_config(type)

    case type do
      "bio" ->
        %{
          "title" => safe_decode_line(config["title"], defaults["title"], 80),
          "subtitle" => safe_decode_line(config["subtitle"], defaults["subtitle"], 120),
          "body" => safe_decode_body(config["body"], defaults["body"], 600),
          "photo_source" =>
            if(config["photo_source"] in @photo_sources,
              do: config["photo_source"],
              else: defaults["photo_source"]
            ),
          "photo_url" =>
            case ProfilePhotos.normalize_url(config["photo_url"]) do
              {:ok, url} -> url
              _other -> ""
            end
        }

      "note" ->
        %{
          "title" => safe_decode_line(config["title"], defaults["title"], 100),
          "body" => safe_decode_body(config["body"], defaults["body"], 1200)
        }

      _other ->
        %{}
    end
  end

  defp decode_text(settings, key, default) do
    value = fetch(settings, key)
    {_atom, max} = Map.fetch!(@text_fields, key)

    if is_binary(value) do
      trimmed = String.trim(value)

      cond do
        Regex.match?(@single_line_control_regex, trimmed) -> default
        trimmed == "" -> default
        String.length(trimmed) > max -> default
        true -> trimmed
      end
    else
      default
    end
  end

  defp parse_blocks(nil), do: {:ok, defaults().blocks}

  defp parse_blocks(list) when is_list(list) do
    flat = if list == [], do: [], else: list

    if length(flat) > @max_blocks do
      {:error, %{blocks: "Use at most #{@max_blocks} dashboard blocks."}}
    else
      result =
        Enum.reduce_while(flat, {:ok, []}, fn raw, {:ok, acc} ->
          case parse_block(raw) do
            {:ok, block} ->
              if Enum.any?(acc, &(&1.id == block.id)) do
                {:halt, {:error, %{blocks: "Each block id must be unique."}}}
              else
                {:cont, {:ok, [block | acc]}}
              end

            {:error, message} ->
              {:halt, {:error, %{blocks: message}}}
          end
        end)

      with {:ok, parsed} <- result do
        {:ok, parsed |> Enum.reverse() |> ensure_core_blocks()}
      end
    end
  end

  defp parse_blocks(_other), do: {:error, %{blocks: "Blocks must be a list."}}

  defp parse_block(raw) when is_map(raw) do
    id = get(raw, "id")
    type = get(raw, "type")
    spec = block_spec(type)

    cond do
      not is_binary(id) or not Regex.match?(@block_id_regex, id) ->
        {:error, "Each block needs a valid id."}

      is_nil(spec) ->
        {:error, "Unknown dashboard block type."}

      spec.core? and id != type ->
        {:error, "Core blocks must keep their stable ids."}

      true ->
        variant = get(raw, "variant")

        if is_binary(variant) and Enum.any?(spec.variants, &(&1.id == variant)) do
          case parse_block_config(type, get(raw, "config")) do
            {:ok, config} -> {:ok, %Block{id: id, type: type, variant: variant, config: config}}
            {:error, message} -> {:error, message}
          end
        else
          {:error, "Choose a valid variant for #{spec.label}."}
        end
    end
  end

  defp parse_block(_raw), do: {:error, "Each block must be an object."}

  defp parse_block_config(type, raw) do
    config = normalize_config_map(raw)

    case type do
      "bio" ->
        with {:ok, title} <- parse_line(config["title"], 80, "Bio name"),
             {:ok, subtitle} <- parse_line(config["subtitle"], 120, "Bio role"),
             {:ok, body} <- parse_body(config["body"], 600, "Bio text"),
             {:ok, photo_source} <- parse_photo_source(config["photo_source"]),
             {:ok, photo_url} <- parse_photo_url(config["photo_url"], photo_source) do
          {:ok,
           %{
             "title" => title,
             "subtitle" => subtitle,
             "body" => body,
             "photo_source" => photo_source,
             "photo_url" => photo_url
           }}
        end

      "note" ->
        with {:ok, title} <- parse_line(config["title"], 100, "Note title"),
             {:ok, body} <- parse_body(config["body"], 1200, "Note text") do
          {:ok, %{"title" => title, "body" => body}}
        end

      _other ->
        {:ok, %{}}
    end
  end

  defp parse_line(value, max, label) do
    cond do
      is_nil(value) ->
        {:ok, ""}

      not is_binary(value) ->
        {:error, "#{label} must be text."}

      true ->
        trimmed = String.trim(value)

        cond do
          Regex.match?(@single_line_control_regex, trimmed) ->
            {:error, "#{label} must be a single line."}

          String.length(trimmed) > max ->
            {:error, "#{label} must be at most #{max} characters."}

          true ->
            {:ok, trimmed}
        end
    end
  end

  defp parse_body(value, max, label) do
    cond do
      is_nil(value) ->
        {:ok, ""}

      not is_binary(value) ->
        {:error, "#{label} must be text."}

      true ->
        normalized =
          value |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") |> String.trim()

        cond do
          Regex.match?(@multi_line_control_regex, normalized) ->
            {:error, "#{label} contains unsupported control characters."}

          String.length(normalized) > max ->
            {:error, "#{label} must be at most #{max} characters."}

          true ->
            {:ok, normalized}
        end
    end
  end

  defp parse_photo_source(nil), do: {:ok, "account"}
  defp parse_photo_source(""), do: {:ok, "account"}

  defp parse_photo_source(value) when value in @photo_sources, do: {:ok, value}
  defp parse_photo_source(_value), do: {:error, "Choose a valid Bio photo source."}

  defp parse_photo_url(nil, _source), do: {:ok, ""}
  defp parse_photo_url("", _source), do: {:ok, ""}

  defp parse_photo_url(value, "url") do
    case ProfilePhotos.normalize_url(value) do
      {:ok, url} -> {:ok, url}
      {:error, :invalid_url} -> {:error, "Enter a valid https:// image URL for the Bio photo."}
    end
  end

  defp parse_photo_url(value, _source) do
    case ProfilePhotos.normalize_url(value) do
      {:ok, url} -> {:ok, url}
      {:error, :invalid_url} -> {:ok, ""}
    end
  end

  defp ensure_core_blocks(blocks) do
    core_defaults = defaults().blocks

    missing =
      Enum.reject(core_defaults, fn core ->
        Enum.any?(blocks, &(&1.type == core.type))
      end)

    blocks ++ missing
  end

  defp sanitize_layout(value, blocks) do
    ids = block_ids(blocks)

    if is_list(value) and Enum.all?(value, &is_list/1) do
      {rows, seen} =
        Enum.reduce(value, {[], MapSet.new()}, fn row, {acc, seen} ->
          {kept, seen} =
            Enum.reduce(row, {[], seen}, fn id, {row_acc, seen} ->
              if id in ids and not MapSet.member?(seen, id) do
                {[id | row_acc], MapSet.put(seen, id)}
              else
                {row_acc, seen}
              end
            end)

          kept = Enum.reverse(kept)
          if kept == [], do: {acc, seen}, else: {[kept | acc], seen}
        end)

      rows = Enum.reverse(rows)
      missing = Enum.reject(ids, &MapSet.member?(seen, &1))
      layout = rows ++ Enum.map(missing, &[&1])
      if layout == [], do: default_layout_for_ids(ids), else: layout
    else
      default_layout_for_ids(ids)
    end
  end

  defp default_layout_for_ids(ids) do
    if Enum.sort(ids) == Enum.sort(@core_block_ids),
      do: @default_layout,
      else: Enum.map(ids, &[&1])
  end

  defp block_ids(blocks) do
    Enum.map(blocks, fn
      %Block{id: id} -> id
      id when is_binary(id) -> id
      map when is_map(map) -> get(map, "id")
    end)
  end

  defp parse_profile_user_id(nil), do: {:ok, nil}
  defp parse_profile_user_id(""), do: {:ok, nil}

  defp parse_profile_user_id(value) do
    case UUID.cast(value) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, %{profile_user_id: "Invalid profile account id."}}
    end
  end

  defp decode_uuid(value) do
    case UUID.cast(value) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp fetch(params, key) do
    case Map.fetch(params, key) do
      {:ok, value} ->
        value

      :error ->
        case Map.fetch(@body_fields, key) do
          {:ok, atom_key} -> Map.get(params, atom_key)
          :error -> nil
        end
    end
  end

  defp get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, safe_atom(key))
    end
  end

  defp safe_atom(key) do
    # Keys come only from our own fixed schema literals, never user input.
    String.to_existing_atom(key)
  rescue
    ArgumentError -> nil
  end

  defp normalize_config_map(nil), do: %{}

  defp normalize_config_map(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {to_string(key), value} end)
  end

  defp normalize_config_map(_other), do: %{}

  defp default_block_config(type), do: default_block_config(type, "")

  defp default_block_config("bio", title) do
    %{
      "title" => to_string(title || ""),
      "subtitle" => "",
      "body" => "",
      "photo_source" => "account",
      "photo_url" => ""
    }
  end

  defp default_block_config("note", title) do
    %{
      "title" => if(to_string(title || "") == "", do: "Note", else: to_string(title)),
      "body" => ""
    }
  end

  defp default_block_config(_type, _title), do: %{}

  defp parse_palette(nil, default), do: {:ok, default}
  defp parse_palette("", default), do: {:ok, default}

  defp parse_palette(value, _default) when is_binary(value) do
    if value in @palette_ids or value == @custom_palette do
      {:ok, value}
    else
      {:error, %{palette: "Choose one of the available palettes."}}
    end
  end

  defp parse_palette(value, _default) when is_atom(value) and not is_nil(value) do
    parse_palette(Atom.to_string(value), nil)
  end

  defp parse_palette(_value, _default),
    do: {:error, %{palette: "Choose one of the available palettes."}}

  defp parse_hex(nil, default), do: {:ok, default}
  defp parse_hex("", default), do: {:ok, default}

  defp parse_hex(value, _default) do
    case normalize_hex(value) do
      {:ok, hex} -> {:ok, hex}
      :error -> {:error, %{custom_accent: "Enter a valid #RRGGBB color."}}
    end
  end

  defp parse_text(nil, default, _field), do: {:ok, default}

  defp parse_text(value, default, field) when is_binary(value) do
    {_atom, max} = Map.fetch!(@text_fields, Atom.to_string(field))
    trimmed = String.trim(value)

    cond do
      Regex.match?(@single_line_control_regex, trimmed) ->
        {:error, %{field => "Use a single line of plain text."}}

      trimmed == "" ->
        {:ok, default}

      String.length(trimmed) > max ->
        {:error, %{field => "Use at most #{max} characters."}}

      true ->
        {:ok, trimmed}
    end
  end

  defp parse_text(_value, _default, field),
    do: {:error, %{field => "Use a single line of plain text."}}

  defp decode_palette(value, default) when is_binary(value) do
    if value in @palette_ids or value == @custom_palette, do: value, else: default
  end

  defp decode_palette(_value, default), do: default

  defp decode_hex(value, default) do
    case normalize_hex(value) do
      {:ok, hex} -> hex
      :error -> default
    end
  end

  defp safe_decode_line(value, default, max) do
    if is_binary(value) do
      trimmed = String.trim(value)

      cond do
        Regex.match?(@single_line_control_regex, trimmed) -> default
        String.length(trimmed) > max -> default
        true -> trimmed
      end
    else
      default
    end
  end

  defp safe_decode_body(value, default, max) do
    if is_binary(value) do
      normalized =
        value |> String.replace("\r\n", "\n") |> String.replace("\r", "\n") |> String.trim()

      cond do
        Regex.match?(@multi_line_control_regex, normalized) -> default
        String.length(normalized) > max -> default
        true -> normalized
      end
    else
      default
    end
  end

  defp generated_block_id(type) do
    suffix = :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
    "#{type}-#{suffix}"
  end

  defp regroup(_flat, []), do: @default_layout

  defp regroup(flat, sizes) do
    {rows, _remaining} =
      Enum.reduce(sizes, {[], flat}, fn size, {acc, remaining} ->
        {row, rest} = Enum.split(remaining, size)
        {[row | acc], rest}
      end)

    rows |> Enum.reverse() |> Enum.reject(&(&1 == []))
  end

  defp colors(light, dark) do
    %{
      light: light,
      dark: dark,
      light_content: contrast_text(light),
      dark_content: contrast_text(dark)
    }
  end

  defp vars(accent, content) do
    "--color-primary:#{accent};--color-primary-content:#{content};" <>
      "--color-accent:#{accent};--color-accent-content:#{content}"
  end

  defp blend(channel, toward, amount), do: round(channel + (toward - channel) * amount)

  defp relative_luminance(r, g, b) do
    0.2126 * channel_luminance(r) + 0.7152 * channel_luminance(g) +
      0.0722 * channel_luminance(b)
  end

  defp channel_luminance(value) do
    srgb = value / 255

    if srgb <= 0.04045 do
      srgb / 12.92
    else
      :math.pow((srgb + 0.055) / 1.055, 2.4)
    end
  end
end

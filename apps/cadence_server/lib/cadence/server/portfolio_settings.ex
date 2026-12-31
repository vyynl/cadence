defmodule Cadence.Server.PortfolioSettings do
  @moduledoc """
  Portfolio Studio settings and validation (spec §7.8).

  Settings are stored as one JSONB row in `portfolio_settings` (id = 1). The
  context exposes four curated palettes plus a validated custom accent, the
  site/banner copy, and ordered dashboard block rows. `current/0` is safe to
  call from controller-rendered public pages and error layouts: any storage
  failure falls back to the defaults that preserve the existing dashboard.

  Theme colors are emitted as CSS custom properties from validated `#rrggbb`
  values only; custom copy is HTML-escaped by HEEx. The curated `cobalt` palette
  emits no override so the default page keeps the exact existing theme.
  """

  alias Cadence.Server.{PortfolioSetting, Repo}

  defmodule Config do
    @moduledoc "Normalized Portfolio Studio settings."
    defstruct palette: "cobalt",
              custom_accent: "#225693",
              site_title: "Cadence",
              banner_title: "Projects",
              banner_subtitle:
                "Browse project histories, recent session webs, and read-only snapshots.",
              layout: [["spotlight"], ["projects"]]
  end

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

  @blocks [
    %{
      id: "spotlight",
      label: "Project spotlight",
      description: "Featured project switcher with its recent-node web."
    },
    %{
      id: "projects",
      label: "Project index",
      description: "Searchable grid of every public project card."
    }
  ]

  @block_ids Enum.map(@blocks, & &1.id)
  @default_layout [["spotlight"], ["projects"]]
  @hex_regex ~r/\A#[0-9a-fA-F]{6}\z/
  @control_regex ~r/[\x00-\x1F\x7F]/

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
    "layout" => :layout
  }

  @type t :: %Config{}

  @doc "The four curated palettes available in the Studio."
  @spec palettes() :: [map()]
  def palettes, do: @palettes

  @doc "Look up a curated palette by id (unknown ids fall back to cobalt)."
  @spec palette(String.t()) :: map()
  def palette(id) do
    Enum.find(@palettes, &(&1.id == id)) || hd(@palettes)
  end

  @doc "The dashboard block catalog with stable ids, labels, and descriptions."
  @spec blocks() :: [map()]
  def blocks, do: @blocks

  @doc "Look up a dashboard block by its stable id."
  @spec block(String.t()) :: map() | nil
  def block(id), do: Enum.find(@blocks, &(&1.id == id))

  @doc "The default settings that preserve the pre-Studio public dashboard."
  @spec defaults() :: t()
  def defaults, do: %Config{}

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

  @doc """
  Normalize a decoded JSONB settings map, tolerating missing/unknown values.
  """
  @spec decode(map() | term()) :: t()
  def decode(settings) when is_map(settings) do
    base = defaults()

    %Config{
      palette: decode_palette(fetch(settings, "palette"), base.palette),
      custom_accent: decode_hex(fetch(settings, "custom_accent"), base.custom_accent),
      site_title: decode_text(settings, "site_title", base.site_title),
      banner_title: decode_text(settings, "banner_title", base.banner_title),
      banner_subtitle: decode_text(settings, "banner_subtitle", base.banner_subtitle),
      layout: sanitize_layout(fetch(settings, "layout"))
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
      {:layout, parse_layout(fetch(params, "layout"))}
    ]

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

  @doc """
  Validate and upsert the singleton settings row. Accepts a param map or a
  `%Config{}`.
  """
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
      "layout" => config.layout
    }
  end

  @doc """
  Resolve the effective light/dark accent and contrast text colors for a
  config. Custom accents are lightened for dark mode when needed.
  """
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

  @doc """
  CSS custom-property overrides for the site palette. Returns `nil` for the
  default cobalt palette so the existing theme is untouched.
  """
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

    if Regex.match?(@hex_regex, trimmed) do
      {:ok, String.downcase(trimmed)}
    else
      :error
    end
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

  Every known block appears exactly once; missing blocks are appended in their
  default order, and unknown ids, duplicates, or malformed rows are errors.
  """
  @spec parse_layout(term()) :: {:ok, [[String.t()]]} | {:error, %{layout: String.t()}}
  def parse_layout(nil), do: {:ok, @default_layout}

  def parse_layout(rows) when is_list(rows) do
    if Enum.any?(rows, &(not is_list(&1))) do
      {:error, %{layout: "Layout must be a list of row lists."}}
    else
      flat = List.flatten(rows)

      cond do
        Enum.any?(flat, &(not is_binary(&1))) ->
          {:error, %{layout: "Layout blocks must be block ids."}}

        Enum.any?(flat, &(&1 not in @block_ids)) ->
          {:error, %{layout: "Unknown dashboard block."}}

        length(flat) != length(Enum.uniq(flat)) ->
          {:error, %{layout: "Each block can appear only once."}}

        true ->
          cleaned =
            rows
            |> Enum.map(&Enum.filter(&1, fn id -> id in @block_ids end))
            |> Enum.reject(&(&1 == []))

          missing = Enum.reject(@block_ids, &(&1 in flat))
          {:ok, cleaned ++ Enum.map(missing, &[&1])}
      end
    end
  end

  def parse_layout(_rows), do: {:error, %{layout: "Layout must be a list of row lists."}}

  @doc "Swap a block with its adjacent block in the flattened order."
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

  ## Parsing/decoding helpers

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
      Regex.match?(@control_regex, trimmed) ->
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

  defp decode_text(settings, key, default) do
    value = fetch(settings, key)
    {_atom, max} = Map.fetch!(@text_fields, key)

    if is_binary(value) do
      trimmed = String.trim(value)

      cond do
        Regex.match?(@control_regex, trimmed) -> default
        trimmed == "" -> default
        String.length(trimmed) > max -> default
        true -> trimmed
      end
    else
      default
    end
  end

  defp sanitize_layout(value) do
    if is_list(value) and Enum.all?(value, &is_list/1) do
      {rows, seen} =
        Enum.reduce(value, {[], MapSet.new()}, fn row, {acc, seen} ->
          {kept, seen} =
            Enum.reduce(row, {[], seen}, fn id, {row_acc, seen} ->
              if id in @block_ids and not MapSet.member?(seen, id) do
                {[id | row_acc], MapSet.put(seen, id)}
              else
                {row_acc, seen}
              end
            end)

          kept = Enum.reverse(kept)
          if kept == [], do: {acc, seen}, else: {[kept | acc], seen}
        end)

      rows = Enum.reverse(rows)
      missing = Enum.reject(@block_ids, &MapSet.member?(seen, &1))
      layout = rows ++ Enum.map(missing, &[&1])
      if layout == [], do: @default_layout, else: layout
    else
      @default_layout
    end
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

  defp blend(channel, toward, amount) do
    round(channel + (toward - channel) * amount)
  end

  defp relative_luminance(r, g, b) do
    0.2126 * channel_luminance(r) + 0.7152 * channel_luminance(g) +
      0.0722 *
        channel_luminance(b)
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

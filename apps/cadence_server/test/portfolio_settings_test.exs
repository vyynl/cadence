defmodule Cadence.Server.PortfolioSettingsTest do
  use ExUnit.Case, async: false

  alias Cadence.Server.{PortfolioSetting, PortfolioSettings, Repo}
  alias Cadence.Server.PortfolioSettings.Config

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  describe "defaults and persistence" do
    test "defaults preserve the existing dashboard" do
      defaults = PortfolioSettings.defaults()

      assert %Config{} = defaults
      assert defaults.palette == "cobalt"
      assert defaults.site_title == "Cadence"
      assert defaults.banner_title == "Projects"
      assert defaults.banner_subtitle =~ "Browse project histories"
      assert defaults.layout == [["spotlight"], ["projects"]]
      assert PortfolioSettings.theme_css(defaults) == nil
      assert PortfolioSettings.palette_color(defaults) == "#225693"
    end

    test "current/0 falls back to defaults when there is no row" do
      assert PortfolioSettings.current() == PortfolioSettings.defaults()
    end

    test "save/1 upserts the singleton row and reset/0 restores defaults" do
      assert {:ok, saved} =
               PortfolioSettings.save(%{
                 "palette" => "plum",
                 "site_title" => "Ada Lovelace",
                 "banner_title" => "Selected work",
                 "banner_subtitle" => "Experiments in source control.",
                 "layout" => [["projects", "spotlight"]]
               })

      assert Repo.aggregate(PortfolioSetting, :count) == 1
      assert Repo.get!(PortfolioSetting, 1).settings["palette"] == "plum"
      assert PortfolioSettings.current() == saved

      assert {:ok, updated} = PortfolioSettings.save(%{"palette" => "evergreen"})
      assert Repo.aggregate(PortfolioSetting, :count) == 1
      assert Repo.get!(PortfolioSetting, 1).settings["palette"] == "evergreen"
      assert updated.palette == "evergreen"

      assert {:ok, reset} = PortfolioSettings.reset()
      assert reset == PortfolioSettings.defaults()
      assert Repo.aggregate(PortfolioSetting, :count) == 1
      assert Repo.get!(PortfolioSetting, 1).settings["palette"] == "cobalt"
    end

    test "the table is a singleton and the users table has site_admin" do
      assert %{rows: [[1]]} =
               Repo.query!(
                 "SELECT count(*) FROM pg_constraint WHERE conname = 'portfolio_settings_singleton'"
               )

      assert %{rows: [[1]]} =
               Repo.query!(
                 "SELECT count(*) FROM information_schema.columns WHERE table_name = 'users' AND column_name = 'site_admin'"
               )

      assert %{rows: [[1]]} =
               Repo.query!(
                 "SELECT count(*) FROM information_schema.columns WHERE table_name = 'portfolio_settings' AND column_name = 'settings' AND data_type = 'jsonb'"
               )
    end
  end

  describe "palette and color validation" do
    test "all four curated palettes and custom are accepted" do
      for palette <- ~w(cobalt evergreen terracotta plum custom) do
        assert {:ok, %Config{palette: ^palette}} =
                 PortfolioSettings.validate(%{"palette" => palette})
      end

      assert length(PortfolioSettings.palettes()) == 4

      assert Enum.map(PortfolioSettings.palettes(), & &1.id) ==
               ~w(cobalt evergreen terracotta plum)
    end

    test "rejects unknown palettes" do
      assert {:error, %{palette: message}} =
               PortfolioSettings.validate(%{"palette" => "neon"})

      assert message =~ "available palettes"
    end

    test "normalizes valid custom hex colors and rejects malformed ones" do
      assert {:ok, config} =
               PortfolioSettings.validate(%{
                 "palette" => "custom",
                 "custom_accent" => "  #3A6EA5 "
               })

      assert config.custom_accent == "#3a6ea5"
      assert PortfolioSettings.palette_color(config) == "#3a6ea5"

      for invalid <- ["red", "#fff", "#12345g", "rgb(1,2,3)", "336699", 123_456] do
        assert {:error, %{custom_accent: message}} =
                 PortfolioSettings.validate(%{"palette" => "custom", "custom_accent" => invalid})

        assert message =~ "#RRGGBB"
      end
    end

    test "RGB helpers round-trip and contrast text stays readable" do
      assert PortfolioSettings.normalize_hex("#AABBCC") == {:ok, "#aabbcc"}
      assert PortfolioSettings.hex_to_rgb("#336699") == {51, 102, 153}
      assert PortfolioSettings.rgb_to_hex({51, 102, 153}) == "#336699"
      assert PortfolioSettings.rgb_to_hex({300, -5, 17}) == "#ff0011"
      assert PortfolioSettings.hex_to_rgb("not-a-color") == nil
      assert PortfolioSettings.contrast_text("#ffffff") == "#101318"
      assert PortfolioSettings.contrast_text("#101318") == "#ffffff"
    end

    test "theme CSS only emits for a non-default palette" do
      cobalt = PortfolioSettings.defaults() |> Map.put(:palette, "cobalt")
      assert PortfolioSettings.theme_css(cobalt) == nil

      custom = %Config{palette: "custom", custom_accent: "#336699"}

      css = PortfolioSettings.theme_css(custom)
      assert css =~ "--color-primary:#336699"
      assert css =~ "--color-accent:#336699"
      assert css =~ ":root,[data-theme=dark]{--color-primary:#89a6c4"
      assert css =~ "[data-theme=light]{--color-primary:#336699"
      refute css =~ "prefers-color-scheme"

      preview = PortfolioSettings.preview_css(custom)
      assert preview =~ "[data-studio-preview]{--color-primary:#89a6c4"
      assert preview =~ "html[data-theme=light] [data-studio-preview]{--color-primary:#336699"
      refute preview =~ "prefers-color-scheme"
    end
  end

  describe "branding validation" do
    test "trims copy, defaults blank fields, and rejects controls/overlong text" do
      assert {:ok, config} =
               PortfolioSettings.validate(%{
                 "site_title" => "  Ada Lovelace  ",
                 "banner_title" => "  Selected work  ",
                 "banner_subtitle" => "  "
               })

      assert config.site_title == "Ada Lovelace"
      assert config.banner_title == "Selected work"
      assert config.banner_subtitle == PortfolioSettings.defaults().banner_subtitle

      assert {:error, %{site_title: message}} =
               PortfolioSettings.validate(%{"site_title" => "line one\nline two"})

      assert message =~ "single line"

      assert {:error, %{banner_title: message}} =
               PortfolioSettings.validate(%{"banner_title" => String.duplicate("x", 121)})

      assert message =~ "at most 120"
    end
  end

  describe "block catalog and block instances" do
    test "the catalog exposes automated, text, and Bio blocks with variants" do
      addable = PortfolioSettings.addable_blocks()

      assert Enum.map(addable, & &1.type) == ~w(bio stats activity note)

      assert Enum.map(PortfolioSettings.block_spec("bio").variants, & &1.id) ==
               ~w(portrait compact text)

      assert Enum.map(PortfolioSettings.block_spec("stats").variants, & &1.id) ==
               ~w(cards inline)

      assert Enum.map(PortfolioSettings.block_spec("activity").variants, & &1.id) ==
               ~w(list cards)

      assert Enum.map(PortfolioSettings.block_spec("note").variants, & &1.id) ==
               ~w(card plain)

      assert PortfolioSettings.core_block?("spotlight")
      assert PortfolioSettings.core_block?("projects")
      refute PortfolioSettings.core_block?("bio")
      assert PortfolioSettings.max_blocks() == 12
    end

    test "new_block generates stable-safe optional instances with defaults" do
      assert {:ok, %{id: id, type: "bio", variant: "portrait"} = block} =
               PortfolioSettings.new_block("bio", "portrait", "Ada")

      assert String.starts_with?(id, "bio-")
      assert block.config["title"] == "Ada"
      assert block.config["photo_source"] == "account"

      assert {:error, :invalid_block} = PortfolioSettings.new_block("spotlight", "default")
      assert {:error, :invalid_block} = PortfolioSettings.new_block("unknown", "x")
      assert {:error, :invalid_block} = PortfolioSettings.new_block("bio", "nope")
    end

    test "validate accepts optional blocks, normalizes config, and appends missing layout blocks" do
      uuid = Ecto.UUID.generate()

      assert {:ok, config} =
               PortfolioSettings.validate(%{
                 "profile_user_id" => uuid,
                 "blocks" => [
                   %{
                     "id" => "spotlight",
                     "type" => "spotlight",
                     "variant" => "default",
                     "config" => %{}
                   },
                   %{
                     "id" => "projects",
                     "type" => "projects",
                     "variant" => "default",
                     "config" => %{}
                   },
                   %{
                     "id" => "bio-1234abcd",
                     "type" => "bio",
                     "variant" => "compact",
                     "config" => %{
                       "title" => "  Ada Lovelace ",
                       "subtitle" => "Engineer",
                       "body" => "Line one\nLine two",
                       "photo_source" => "url",
                       "photo_url" => "https://example.com/ada.jpg"
                     }
                   },
                   %{
                     "id" => "note-1234abcd",
                     "type" => "note",
                     "variant" => "card",
                     "config" => %{"title" => "Contact", "body" => "Email me."}
                   }
                 ],
                 "layout" => [["spotlight"], ["projects"]]
               })

      assert config.profile_user_id == uuid
      assert Enum.map(config.blocks, & &1.id) == ~w(spotlight projects bio-1234abcd note-1234abcd)

      bio = Enum.find(config.blocks, &(&1.id == "bio-1234abcd"))
      assert bio.config["title"] == "Ada Lovelace"
      assert bio.config["body"] == "Line one\nLine two"
      assert config.layout == [["spotlight"], ["projects"], ["bio-1234abcd"], ["note-1234abcd"]]
    end

    test "validate rejects invalid blocks, variants, configs, ids, and profile ids" do
      base_core = [
        %{"id" => "spotlight", "type" => "spotlight", "variant" => "default", "config" => %{}},
        %{"id" => "projects", "type" => "projects", "variant" => "default", "config" => %{}}
      ]

      assert {:error, %{blocks: message}} =
               PortfolioSettings.validate(%{
                 "blocks" =>
                   base_core ++
                     [%{"id" => "bio-x", "type" => "bio", "variant" => "nope", "config" => %{}}]
               })

      assert message =~ "valid variant"

      assert {:error, %{blocks: message}} =
               PortfolioSettings.validate(%{
                 "blocks" => [%{"id" => "mystery", "type" => "mystery", "variant" => "x"}]
               })

      assert message =~ "Unknown"

      assert {:error, %{blocks: message}} =
               PortfolioSettings.validate(%{
                 "blocks" =>
                   base_core ++
                     [%{"id" => "spotlight", "type" => "spotlight", "variant" => "default"}]
               })

      assert message =~ "unique"

      assert {:error, %{blocks: message}} =
               PortfolioSettings.validate(%{
                 "blocks" =>
                   base_core ++
                     [
                       %{
                         "id" => "bio-1",
                         "type" => "bio",
                         "variant" => "portrait",
                         "config" => %{"photo_source" => "url", "photo_url" => "http://bad"}
                       }
                     ]
               })

      assert message =~ "https://"

      assert {:error, %{blocks: message}} =
               PortfolioSettings.validate(%{
                 "blocks" =>
                   base_core ++
                     [
                       %{
                         "id" => "bio-1",
                         "type" => "bio",
                         "variant" => "portrait",
                         "config" => %{"title" => "bad\nname"}
                       }
                     ]
               })

      assert message =~ "single line"

      assert {:error, %{profile_user_id: message}} =
               PortfolioSettings.validate(%{"profile_user_id" => "not-uuid"})

      assert message =~ "Invalid profile"

      many =
        Enum.map(1..11, fn index ->
          %{"id" => "note-#{index}", "type" => "note", "variant" => "card", "config" => %{}}
        end)

      assert {:error, %{blocks: message}} =
               PortfolioSettings.validate(%{"blocks" => base_core ++ many})

      assert message =~ "at most 12"
    end

    test "decode preserves new blocks and tolerates malformed block data" do
      decoded =
        PortfolioSettings.decode(%{
          "blocks" => [
            %{"id" => "spotlight", "type" => "spotlight", "variant" => "default"},
            %{
              "id" => "bio-deadbeef",
              "type" => "bio",
              "variant" => "compact",
              "config" => %{"title" => "Hi"}
            }
          ],
          "layout" => [["bio-deadbeef"], ["spotlight"]]
        })

      assert Enum.map(decoded.blocks, & &1.type) == ~w(spotlight bio projects)
      assert decoded.layout == [["bio-deadbeef"], ["spotlight"], ["projects"]]

      malformed =
        PortfolioSettings.decode(%{
          "blocks" => [%{"id" => "bad id!", "type" => "bio"}, "nope", %{"type" => "unknown"}]
        })

      assert Enum.map(malformed.blocks, & &1.id) == ~w(spotlight projects)
      assert malformed.layout == [["spotlight"], ["projects"]]
    end
  end

  describe "dashboard layout" do
    test "validates rows and keeps every stable block id present" do
      assert {:ok, [["spotlight"], ["projects"]]} = PortfolioSettings.parse_layout(nil)

      assert {:ok, [["projects", "spotlight"]]} =
               PortfolioSettings.parse_layout([["projects", "spotlight"]])

      assert {:ok, [["projects"], ["spotlight"]]} =
               PortfolioSettings.parse_layout([["projects"]])

      assert {:error, %{layout: message}} =
               PortfolioSettings.parse_layout([["unknown"]])

      assert message =~ "Unknown"

      assert {:error, %{layout: message}} =
               PortfolioSettings.parse_layout([["spotlight"], ["spotlight"]])

      assert message =~ "only once"

      assert {:error, %{layout: message}} = PortfolioSettings.parse_layout("not a list")
      assert message =~ "row lists"
    end

    test "move_block swaps adjacent blocks within the flattened row order" do
      layout = [["spotlight"], ["projects"]]

      assert PortfolioSettings.move_block(layout, "projects", "up") == [
               ["projects"],
               ["spotlight"]
             ]

      assert PortfolioSettings.move_block(layout, "projects", "down") == layout
      assert PortfolioSettings.move_block(layout, "spotlight", "up") == layout
      assert PortfolioSettings.move_block(layout, "missing", "up") == layout
      assert PortfolioSettings.move_block(layout, "spotlight", "sideways") == layout
    end

    test "link_row merges a row into the one above and unlink_block splits it out" do
      linked = PortfolioSettings.link_row([["spotlight"], ["projects"]], 1)
      assert linked == [["spotlight", "projects"]]
      assert PortfolioSettings.link_row(linked, 0) == linked
      assert PortfolioSettings.link_row(linked, 5) == linked

      assert PortfolioSettings.unlink_block(linked, "projects") ==
               [["spotlight"], ["projects"]]

      assert PortfolioSettings.unlink_block([["spotlight"], ["projects"]], "projects") ==
               [["spotlight"], ["projects"]]

      assert PortfolioSettings.unlink_block(linked, "missing") == linked
    end

    test "stored settings tolerate malformed/duplicate layouts" do
      decoded =
        PortfolioSettings.decode(%{
          "layout" => [["spotlight", "spotlight", "bogus"], ["spotlight"]],
          "palette" => "bogus",
          "custom_accent" => "not-hex",
          "site_title" => 42
        })

      assert decoded.palette == "cobalt"
      assert decoded.custom_accent == "#225693"
      assert decoded.site_title == "Cadence"
      assert decoded.layout == [["spotlight"], ["projects"]]
    end
  end
end

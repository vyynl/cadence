defmodule Cadence.Shared.IgnoreTest do
  use ExUnit.Case, async: true

  alias Cadence.Shared.Ignore

  describe "normalize/1" do
    test "trims, drops blanks, deduplicates, and sorts patterns" do
      assert Ignore.normalize([" node_modules ", "_build", "", "  ", "_build", 123]) ==
               ["_build", "node_modules"]

      assert Ignore.normalize(nil) == []
      assert Ignore.normalize("not-a-list") == []
    end

    test "normalize_bounded drops overlong entries and caps the sorted set" do
      too_long = String.duplicate("x", Ignore.max_pattern_length() + 1)
      assert Ignore.normalize_bounded(["deps", too_long]) == ["deps"]

      patterns = Enum.map(1..(Ignore.max_patterns() + 5), &"p#{&1}")
      bounded = Ignore.normalize_bounded(patterns)
      assert length(bounded) == Ignore.max_patterns()
      assert bounded == Enum.sort(bounded)
    end
  end

  describe "matching" do
    test "matches literal and glob basenames at any depth" do
      matchers = Ignore.compile(["deps", "_build", "*.db*", "erl_crash.dump"])

      assert Ignore.ignored_name?("deps", matchers)
      assert Ignore.ignored_name?("nested/deps" |> Path.basename(), matchers)
      assert Ignore.ignored_name?("mise_dev.db", matchers)
      assert Ignore.ignored_name?("mise_dev.db-wal", matchers)
      assert Ignore.ignored_name?("erl_crash.dump", matchers)
      refute Ignore.ignored_name?("README.md", matchers)

      assert Ignore.ignored_path?("src/deps/file.ex", matchers)
      assert Ignore.ignored_path?("backups/mise.db", Ignore.compile(["*.db*"]))
      assert Ignore.ignored_path?("nested/.git/config", [])
      refute Ignore.ignored_path?("src/app.ex", matchers)
      refute Ignore.ignored_path?(nil, matchers)
    end
  end
end

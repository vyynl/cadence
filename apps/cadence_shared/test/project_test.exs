defmodule Cadence.Shared.ProjectTest do
  use ExUnit.Case, async: true

  alias Cadence.Shared.Project

  @valid_attrs %{
    name: "Cadence",
    slug: "cadence",
    owner_id: Ecto.UUID.generate()
  }

  describe "changeset/2" do
    test "accepts valid attributes and fills created_at" do
      changeset = Project.changeset(@valid_attrs)

      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :created_at)
    end

    test "requires name, slug, and owner_id" do
      changeset = Project.changeset(%{})

      refute changeset.valid?
      assert "can't be blank" in errors_on(changeset, :name)
      assert "can't be blank" in errors_on(changeset, :slug)
      assert "can't be blank" in errors_on(changeset, :owner_id)
    end

    test "rejects a non-URL-safe slug" do
      changeset = Project.changeset(Map.put(@valid_attrs, :slug, "Not URL Safe!"))

      refute changeset.valid?
      assert errors_on(changeset, :slug) != []
    end

    test "accepts a kebab-case slug" do
      assert Project.changeset(Map.put(@valid_attrs, :slug, "my-project")).valid?
    end

    test "rejects a malformed owner_id" do
      changeset = Project.changeset(Map.put(@valid_attrs, :owner_id, "nope"))

      refute changeset.valid?
      assert errors_on(changeset, :owner_id) != []
    end

    test "defaults visibility to public and validates public/private" do
      assert Project.changeset(@valid_attrs) |> Ecto.Changeset.get_field(:visibility) == :public
      assert Project.changeset(Map.put(@valid_attrs, :visibility, :private)).valid?
      assert Project.changeset(Map.put(@valid_attrs, :visibility, "public")).valid?

      invalid = Project.changeset(Map.put(@valid_attrs, :visibility, :secret))

      refute invalid.valid?
      assert errors_on(invalid, :visibility) != []
    end

    test "normalizes ignore patterns and validates their shape" do
      default = Project.changeset(@valid_attrs)
      assert Ecto.Changeset.get_field(default, :ignore_patterns) == []

      changeset =
        Project.changeset(
          Map.put(@valid_attrs, :ignore_patterns, [" *.db* ", "_build", "", "_build"])
        )

      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :ignore_patterns) == ["*.db*", "_build"]

      non_string =
        Project.changeset(Map.put(@valid_attrs, :ignore_patterns, ["ok", 123]))

      refute non_string.valid?

      too_long =
        Project.changeset(Map.put(@valid_attrs, :ignore_patterns, [String.duplicate("a", 201)]))

      refute too_long.valid?

      too_many =
        Project.changeset(Map.put(@valid_attrs, :ignore_patterns, Enum.map(1..501, &"p#{&1}")))

      refute too_many.valid?
    end

    test "normalizes the primer description and limits it to 240 characters" do
      changeset = Project.changeset(Map.put(@valid_attrs, :description, "  A short\n  primer.  "))

      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :description) == "A short primer."

      blank = Project.changeset(Map.put(@valid_attrs, :description, "   \n "))
      assert blank.valid?
      assert Ecto.Changeset.get_change(blank, :description) == nil

      too_long =
        Project.changeset(Map.put(@valid_attrs, :description, String.duplicate("a", 241)))

      refute too_long.valid?
      assert "must be at most 240 characters" in errors_on(too_long, :description)
    end
  end

  defp errors_on(changeset, field) do
    changeset.errors
    |> Keyword.get_values(field)
    |> Enum.map(fn {message, _opts} -> message end)
  end
end

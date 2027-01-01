defmodule Cadence.Server.Repo.Migrations.AddProjectIgnorePatterns do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add(:ignore_patterns, {:array, :string}, null: false, default: [])
    end
  end
end

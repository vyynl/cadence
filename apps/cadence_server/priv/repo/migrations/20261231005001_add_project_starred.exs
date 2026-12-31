defmodule Cadence.Server.Repo.Migrations.AddProjectStarred do
  use Ecto.Migration

  def up do
    alter table(:projects) do
      add(:starred, :boolean, default: false, null: false)
    end

    # Preserve the existing dashboard: every project shown in the spotlight
    # before the curated star existed starts starred; new projects opt in.
    execute("UPDATE projects SET starred = TRUE")
  end

  def down do
    alter table(:projects) do
      remove(:starred)
    end
  end
end

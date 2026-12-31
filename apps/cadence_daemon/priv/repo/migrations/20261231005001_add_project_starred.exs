defmodule Cadence.Daemon.Repo.Migrations.AddProjectStarred do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add(:starred, :boolean, default: false, null: false)
    end
  end
end

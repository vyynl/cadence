defmodule Cadence.Server.Repo.Migrations.AddProjectVisibility do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add(:visibility, :string, null: false, default: "public")
    end

    create constraint(:projects, :projects_visibility_check,
             check: "visibility IN ('public', 'private')"
           )
  end
end

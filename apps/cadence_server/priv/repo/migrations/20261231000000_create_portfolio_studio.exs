defmodule Cadence.Server.Repo.Migrations.CreatePortfolioStudio do
  @moduledoc """
  Portfolio Studio data (spec §7.8): a site-admin flag on users and the
  singleton JSONB `portfolio_settings` row.

  The earliest existing account is promoted to site admin so an upgraded
  deployment always has an administrator for `/account/portfolio`.
  """

  use Ecto.Migration

  def up do
    alter table(:users) do
      add(:site_admin, :boolean, null: false, default: false)
    end

    execute("""
    UPDATE users
    SET site_admin = TRUE
    WHERE id = (
      SELECT id FROM users ORDER BY inserted_at ASC NULLS LAST, id ASC LIMIT 1
    )
    AND NOT EXISTS (SELECT 1 FROM users WHERE site_admin = TRUE)
    """)

    create table(:portfolio_settings, primary_key: false) do
      add(:id, :integer, primary_key: true, null: false, default: 1)
      add(:settings, :map, null: false, default: %{})
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:portfolio_settings, :portfolio_settings_singleton, check: "id = 1")
  end

  def down do
    drop table(:portfolio_settings)

    alter table(:users) do
      remove(:site_admin)
    end
  end
end

defmodule Cadence.Server.PortfolioSetting do
  @moduledoc """
  The singleton `portfolio_settings` row (spec §7.8).

  `settings` is a JSONB map; reading/validation lives in
  `Cadence.Server.PortfolioSettings`. The primary key is fixed at `1` by the
  table's check constraint.
  """

  use Ecto.Schema

  @primary_key {:id, :integer, autogenerate: false}

  schema "portfolio_settings" do
    field(:settings, :map, default: %{})
    timestamps(type: :utc_datetime_usec)
  end
end

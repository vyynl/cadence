defmodule Cadence.Server.UserProfilePhoto do
  @moduledoc """
  A user's profile picture: either a validated uploaded image blob or a linked
  HTTPS image URL. Kept off the `users` row so sessions/auth queries do not load
  image bytes.
  """

  use Ecto.Schema

  @primary_key false

  schema "user_profile_photos" do
    field(:user_id, :binary_id, primary_key: true)
    field(:kind, :string)
    field(:url, :string)
    field(:data, :binary, redact: true)
    field(:content_type, :string)
    field(:sha256, :string)
    field(:crop_x, :float, default: 50.0)
    field(:crop_y, :float, default: 50.0)
    field(:crop_zoom, :float, default: 1.0)
    timestamps(type: :utc_datetime_usec)
  end
end

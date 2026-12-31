defmodule Cadence.Server.ProfilePhotos do
  @moduledoc """
  Profile picture storage and validation (spec §7.4, §7.8).

  Uploads are accepted only for PNG, JPEG, or WebP payloads identified by magic
  bytes (client filenames/content types are never trusted), capped at 2 MB, and
  served from the same-origin `/avatars/:user_id` route with `nosniff`. Linked
  pictures must be `https://` URLs so they fit the existing image CSP and cannot
  become script-bearing document URLs.
  """

  import Ecto.Query

  alias Cadence.Server.{Repo, UserProfilePhoto}
  alias Cadence.Shared.UUID

  @max_upload_bytes 2_000_000
  @max_url_length 500

  @type summary :: %{
          required(:user_id) => String.t(),
          required(:kind) => String.t(),
          required(:url) => String.t() | nil,
          required(:sha256) => String.t() | nil,
          required(:crop_x) => float(),
          required(:crop_y) => float(),
          required(:crop_zoom) => float(),
          required(:updated_at) => DateTime.t() | nil
        }

  @doc "Maximum accepted upload size in bytes."
  @spec max_upload_bytes() :: pos_integer()
  def max_upload_bytes, do: @max_upload_bytes

  @doc "The public `src` for a profile picture summary, or `nil`."
  @spec src(summary() | nil) :: String.t() | nil
  def src(nil), do: nil
  def src(%{kind: "url", url: url}) when is_binary(url) and url != "", do: url

  def src(%{kind: "upload", user_id: user_id, sha256: sha}) when is_binary(user_id) do
    version =
      case sha do
        value when is_binary(value) and byte_size(value) >= 12 -> binary_part(value, 0, 12)
        _other -> "0"
      end

    "/avatars/#{user_id}?v=#{version}"
  end

  def src(_summary), do: nil

  @doc """
  Inline CSS style applying the saved crop/focal point and zoom to an image in
  a fixed frame. Numeric values only, clamped to the validated range.
  """
  @spec crop_style(summary() | nil) :: String.t() | nil
  def crop_style(nil), do: nil

  def crop_style(%{crop_x: x, crop_y: y, crop_zoom: zoom}) do
    x = clamp_float(x, 0.0, 100.0, 50.0)
    y = clamp_float(y, 0.0, 100.0, 50.0)
    zoom = clamp_float(zoom, 1.0, 3.0, 1.0)
    _ = zoom
    tx = (x - 50.0) * (zoom - 1.0)
    ty = (y - 50.0) * (zoom - 1.0)

    "object-position: #{num(x)}% #{num(y)}%; transform: translate(#{num(tx)}%, #{num(ty)}%) scale(#{num(zoom)});"
  end

  def crop_style(_summary), do: nil

  @doc "Fetch a user's profile picture metadata (never the image bytes)."
  @spec summary(term()) :: summary() | nil
  def summary(user_id) do
    with {:ok, id} <- UUID.cast(user_id),
         %UserProfilePhoto{} = photo <-
           Repo.one(
             from(p in UserProfilePhoto,
               where: p.user_id == ^id,
               select: %UserProfilePhoto{
                 user_id: p.user_id,
                 kind: p.kind,
                 url: p.url,
                 sha256: p.sha256,
                 crop_x: p.crop_x,
                 crop_y: p.crop_y,
                 crop_zoom: p.crop_zoom,
                 updated_at: p.updated_at
               }
             )
           ) do
      %{
        user_id: photo.user_id,
        kind: photo.kind,
        url: photo.url,
        sha256: photo.sha256,
        crop_x: photo.crop_x || 50.0,
        crop_y: photo.crop_y || 50.0,
        crop_zoom: photo.crop_zoom || 1.0,
        updated_at: photo.updated_at
      }
    else
      _other -> nil
    end
  rescue
    _error -> nil
  end

  @doc """
  Save a profile picture's crop focal point (`crop_x`/`crop_y` percentages)
  and zoom (`crop_zoom` 1–3). Requires an existing picture.
  """
  @spec update_crop(term(), term(), term(), term()) ::
          {:ok, summary()} | {:error, :invalid_crop | :no_photo | :save_failed}
  def update_crop(user_id, crop_x, crop_y, crop_zoom) do
    with {:ok, x} <- parse_crop_number(crop_x, 0.0, 100.0),
         {:ok, y} <- parse_crop_number(crop_y, 0.0, 100.0),
         {:ok, zoom} <- parse_crop_number(crop_zoom, 1.0, 3.0),
         {:ok, id} <- UUID.cast(user_id) do
      now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

      case Repo.update_all(
             from(p in UserProfilePhoto, where: p.user_id == ^id),
             set: [crop_x: x, crop_y: y, crop_zoom: zoom, updated_at: now]
           ) do
        {1, _} -> {:ok, summary(id)}
        {0, _} -> {:error, :no_photo}
        _other -> {:error, :save_failed}
      end
    else
      {:error, :invalid_crop} -> {:error, :invalid_crop}
      _other -> {:error, :save_failed}
    end
  rescue
    _error -> {:error, :save_failed}
  end

  @doc "The public `src` for `user_id`, or `nil`."
  @spec avatar_src(term()) :: String.t() | nil
  def avatar_src(user_id), do: user_id |> summary() |> src()

  @doc "Store an uploaded image payload after magic-byte and size validation."
  @spec set_upload(term(), binary() | term()) :: {:ok, summary()} | {:error, atom()}
  def set_upload(user_id, bytes) when is_binary(bytes) do
    cond do
      bytes == "" -> {:error, :empty}
      byte_size(bytes) > @max_upload_bytes -> {:error, :too_large}
      true -> store_upload(user_id, bytes)
    end
  end

  def set_upload(_user_id, _bytes), do: {:error, :empty}

  @doc "Store a linked profile picture URL after HTTPS validation."
  @spec set_url(term(), term()) :: {:ok, summary()} | {:error, atom()}
  def set_url(user_id, url) do
    with {:ok, clean} <- normalize_url(url),
         attrs = %{
           kind: "url",
           url: clean,
           data: nil,
           content_type: nil,
           sha256: nil,
           crop_x: 50.0,
           crop_y: 50.0,
           crop_zoom: 1.0
         },
         {:ok, summary} <- upsert(user_id, attrs) do
      {:ok, summary}
    end
  end

  @doc "Remove a user's profile picture (idempotent)."
  @spec clear(term()) :: :ok
  def clear(user_id) do
    with {:ok, id} <- UUID.cast(user_id) do
      Repo.delete_all(from(p in UserProfilePhoto, where: p.user_id == ^id))
    end

    :ok
  end

  @doc "The uploaded image bytes and content type, for the public avatar route."
  @spec upload(term()) ::
          {:ok, %{data: binary(), content_type: String.t(), sha256: String.t()}} | :error
  def upload(user_id) do
    with {:ok, id} <- UUID.cast(user_id),
         %UserProfilePhoto{kind: "upload", data: data, content_type: type, sha256: sha} <-
           Repo.get(UserProfilePhoto, id) do
      {:ok, %{data: data, content_type: type, sha256: sha}}
    else
      _other -> :error
    end
  rescue
    _error -> :error
  end

  @doc "Normalize an accepted HTTPS profile picture URL."
  @spec normalize_url(term()) :: {:ok, String.t()} | {:error, :invalid_url}
  def normalize_url(url) when is_binary(url) do
    trimmed = String.trim(url)

    if trimmed != "" and byte_size(trimmed) <= @max_url_length and
         not Regex.match?(~r/[\x00-\x20\x7F]/, trimmed) do
      case URI.parse(trimmed) do
        %URI{scheme: "https", host: host} when is_binary(host) and host != "" -> {:ok, trimmed}
        _other -> {:error, :invalid_url}
      end
    else
      {:error, :invalid_url}
    end
  end

  def normalize_url(_url), do: {:error, :invalid_url}

  @doc "Detect an accepted image format from its magic bytes."
  @spec image_content_type(binary()) :: String.t() | nil
  def image_content_type(<<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, _rest::binary>>),
    do: "image/png"

  def image_content_type(<<0xFF, 0xD8, 0xFF, _rest::binary>>), do: "image/jpeg"

  def image_content_type(<<"RIFF", _size::binary-size(4), "WEBP", _rest::binary>>),
    do: "image/webp"

  def image_content_type(_bytes), do: nil

  defp store_upload(user_id, bytes) do
    case image_content_type(bytes) do
      nil ->
        {:error, :unsupported_type}

      content_type ->
        attrs = %{
          kind: "upload",
          url: nil,
          data: bytes,
          content_type: content_type,
          sha256: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower),
          crop_x: 50.0,
          crop_y: 50.0,
          crop_zoom: 1.0
        }

        upsert(user_id, attrs)
    end
  end

  defp upsert(user_id, attrs) do
    with {:ok, id} <- UUID.cast(user_id) do
      now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

      photo = %UserProfilePhoto{
        user_id: id,
        kind: attrs.kind,
        url: attrs.url,
        data: attrs.data,
        content_type: attrs.content_type,
        sha256: attrs.sha256,
        crop_x: attrs.crop_x,
        crop_y: attrs.crop_y,
        crop_zoom: attrs.crop_zoom,
        inserted_at: now,
        updated_at: now
      }

      try do
        Repo.insert!(photo,
          on_conflict: [
            set: [
              kind: attrs.kind,
              url: attrs.url,
              data: attrs.data,
              content_type: attrs.content_type,
              sha256: attrs.sha256,
              crop_x: attrs.crop_x,
              crop_y: attrs.crop_y,
              crop_zoom: attrs.crop_zoom,
              updated_at: now
            ]
          ],
          conflict_target: :user_id
        )

        {:ok, summary(id)}
      rescue
        _error -> {:error, :save_failed}
      end
    else
      :error -> {:error, :save_failed}
    end
  end

  defp parse_crop_number(value, min, max) do
    number =
      case value do
        value when is_float(value) ->
          value

        value when is_integer(value) ->
          value * 1.0

        value when is_binary(value) ->
          case Float.parse(String.trim(value)) do
            {parsed, ""} -> parsed
            _other -> nil
          end

        _other ->
          nil
      end

    cond do
      not is_float(number) -> {:error, :invalid_crop}
      not (number >= min and number <= max) -> {:error, :invalid_crop}
      true -> {:ok, Float.round(number, 2)}
    end
  end

  defp clamp_float(value, min, max, _default) when is_number(value) do
    value |> max(min) |> min(max) |> Float.round(2)
  end

  defp clamp_float(_value, _min, _max, default), do: default

  defp num(value) do
    value
    |> Float.round(2)
    |> :erlang.float_to_binary(decimals: 2)
    |> String.trim_trailing("0")
    |> String.trim_trailing(".")
    |> then(fn
      "" -> "0"
      "-0" -> "0"
      formatted -> formatted
    end)
  end
end

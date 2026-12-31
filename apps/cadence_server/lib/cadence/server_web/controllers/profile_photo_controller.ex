defmodule Cadence.ServerWeb.ProfilePhotoController do
  @moduledoc """
  Profile picture upload/link/remove endpoints for the signed-in account
  (spec §7.4, §7.8).

  Accepts a multipart `photo` upload or an `https://` `photo_url`; validation
  lives in `Cadence.Server.ProfilePhotos`. The optional `return_to` path is
  validated by `ReturnTo`, so the Studio link form returns to
  `/account/portfolio` while Account settings returns to `/account`.
  """

  use Cadence.ServerWeb, :controller

  alias Cadence.Server.ProfilePhotos
  alias Cadence.ServerWeb.ReturnTo

  def update(conn, params) do
    with_user(conn, params, fn conn, user, return_to ->
      result =
        case Map.get(params, "photo") do
          %Plug.Upload{} = upload -> store_upload(user, upload)
          _other -> ProfilePhotos.set_url(user.id, Map.get(params, "photo_url"))
        end

      case result do
        {:ok, _summary} ->
          conn
          |> put_flash(:info, "Profile picture updated.")
          |> redirect(to: return_to)

        {:error, reason} ->
          conn
          |> put_flash(:error, error_message(reason))
          |> redirect(to: return_to)
      end
    end)
  end

  def crop(conn, params) do
    with_user(conn, params, fn conn, user, return_to ->
      case ProfilePhotos.update_crop(
             user.id,
             Map.get(params, "crop_x"),
             Map.get(params, "crop_y"),
             Map.get(params, "crop_zoom")
           ) do
        {:ok, _summary} ->
          conn
          |> put_flash(:info, "Profile picture crop updated.")
          |> redirect(to: return_to)

        {:error, :no_photo} ->
          conn
          |> put_flash(:error, "Add a profile picture before adjusting its crop.")
          |> redirect(to: return_to)

        {:error, _reason} ->
          conn
          |> put_flash(:error, "Could not save that crop. Try again.")
          |> redirect(to: return_to)
      end
    end)
  end

  def delete(conn, params) do
    with_user(conn, params, fn conn, user, return_to ->
      :ok = ProfilePhotos.clear(user.id)

      conn
      |> put_flash(:info, "Profile picture removed.")
      |> redirect(to: return_to)
    end)
  end

  defp with_user(conn, params, fun) do
    case conn.assigns[:current_user] do
      %Cadence.Server.Accounts.User{} = user ->
        return_to = ReturnTo.safe(Map.get(params, "return_to") || "/account")
        fun.(conn, user, return_to)

      _other ->
        conn
        |> put_flash(:error, "Sign in to update your profile picture.")
        |> redirect(to: "/sign-in")
    end
  end

  defp store_upload(user, %Plug.Upload{path: path}) do
    max = ProfilePhotos.max_upload_bytes()

    with {:ok, %File.Stat{size: size}} when size > 0 and size <= max <- File.stat(path),
         {:ok, bytes} when byte_size(bytes) <= max <- :file.read_file(path) do
      ProfilePhotos.set_upload(user.id, bytes)
    else
      {:ok, %File.Stat{size: 0}} -> {:error, :empty}
      {:ok, %File.Stat{}} -> {:error, :too_large}
      {:ok, bytes} when is_binary(bytes) -> {:error, :too_large}
      _other -> {:error, :read_failed}
    end
  rescue
    _error -> {:error, :read_failed}
  end

  defp error_message(:too_large), do: "Image must be 2 MB or smaller."
  defp error_message(:unsupported_type), do: "Upload a PNG, JPEG, or WebP image."
  defp error_message(:empty), do: "Choose a non-empty image file."
  defp error_message(:invalid_url), do: "Enter a valid https:// image URL."
  defp error_message(_reason), do: "Could not save that profile picture. Try again."
end

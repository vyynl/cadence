defmodule Cadence.ServerWeb.AvatarController do
  @moduledoc """
  Serves uploaded profile pictures from `/avatars/:user_id` (spec §7.4, §7.8).

  Only the three magic-byte-validated image content types are ever stored, and
  responses carry `nosniff` plus an inline content disposition so the browser
  treats them as images, never documents. Linked image URLs are served directly
  from their HTTPS origin instead of through this route.
  """

  use Cadence.ServerWeb, :controller

  alias Cadence.Server.ProfilePhotos

  def show(conn, %{"user_id" => user_id}) do
    case ProfilePhotos.upload(user_id) do
      {:ok, %{data: data, content_type: "image/png"}} ->
        send_image(conn, data, "image/png")

      {:ok, %{data: data, content_type: "image/jpeg"}} ->
        send_image(conn, data, "image/jpeg")

      {:ok, %{data: data, content_type: "image/webp"}} ->
        send_image(conn, data, "image/webp")

      _other ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(404, "Not found")
    end
  end

  defp send_image(conn, data, "image/png") do
    conn
    |> put_resp_header("content-type", "image/png")
    |> put_resp_header("cache-control", "public, max-age=300")
    |> put_resp_header("content-disposition", "inline")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_resp(200, data)
  end

  defp send_image(conn, data, "image/jpeg") do
    conn
    |> put_resp_header("content-type", "image/jpeg")
    |> put_resp_header("cache-control", "public, max-age=300")
    |> put_resp_header("content-disposition", "inline")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_resp(200, data)
  end

  defp send_image(conn, data, "image/webp") do
    conn
    |> put_resp_header("content-type", "image/webp")
    |> put_resp_header("cache-control", "public, max-age=300")
    |> put_resp_header("content-disposition", "inline")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_resp(200, data)
  end
end

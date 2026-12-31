defmodule Cadence.ServerWeb.FaviconControllerTest do
  use Cadence.ServerWeb.ConnCase, async: false

  alias Cadence.Server.PortfolioSettings

  test "the default favicon is the cobalt Cadence mark on both routes", %{conn: conn} do
    for path <- ["/favicon.svg", "/favicon.ico"] do
      response = get(conn, path)

      assert response.status == 200
      assert get_resp_header(response, "content-type") |> hd() =~ "image/svg+xml"
      assert get_resp_header(response, "cache-control") == ["public, max-age=60"]
      assert response.resp_body =~ ~s(fill="#225693")
      assert response.resp_body =~ ~s(aria-label="Cadence")
      assert response.resp_body =~ "<svg"
    end
  end

  test "the favicon color follows a custom accent and the site title is XML-escaped", %{
    conn: conn
  } do
    assert {:ok, _settings} =
             PortfolioSettings.save(%{
               "palette" => "custom",
               "custom_accent" => "#336699",
               "site_title" => "Ada & <Co>"
             })

    for path <- ["/favicon.svg", "/favicon.ico"] do
      response = get(conn, path)

      assert response.status == 200
      assert response.resp_body =~ ~s(fill="#336699")
      refute response.resp_body =~ ~s(fill="#225693")
      assert response.resp_body =~ ~s(aria-label="Ada &amp; &lt;Co&gt;")
      refute response.resp_body =~ "<Co>"
    end
  end

  test "the favicon follows a curated palette", %{conn: conn} do
    assert {:ok, _settings} = PortfolioSettings.save(%{"palette" => "plum"})

    body = conn |> get("/favicon.svg") |> Map.fetch!(:resp_body)
    assert body =~ ~s(fill="#6d3f8c")
    refute body =~ ~s(fill="#225693")
  end
end

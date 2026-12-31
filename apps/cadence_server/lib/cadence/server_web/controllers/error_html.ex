defmodule Cadence.ServerWeb.ErrorHTML do
  @moduledoc """
  HTML error pages for browser requests.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.Core

  def render("404.html", _assigns) do
    assigns = %{}

    ~H"""
    <article class="page-reading py-8">
      <Core.section_card class="text-center">
        <p class="eyebrow">404</p>
        <h1 class="display-xl">Page not found</h1>
        <p class="muted mt-2 text-sm">There is nothing at this address.</p>
        <p class="mt-5">
          <Core.button href="/" variant={:primary}>
            <Core.icon name="arrow-left" class="size-4" /> Back to Cadence
          </Core.button>
        </p>
      </Core.section_card>
    </article>
    """
  end

  def render("500.html", _assigns) do
    assigns = %{}

    ~H"""
    <article class="page-reading py-8">
      <Core.section_card class="text-center">
        <p class="eyebrow">500</p>
        <h1 class="display-xl">Something went wrong</h1>
        <p class="muted mt-2 text-sm">The server could not complete this request.</p>
        <p class="mt-5">
          <Core.button href="/" variant={:primary}>
            <Core.icon name="arrow-left" class="size-4" /> Back to Cadence
          </Core.button>
        </p>
      </Core.section_card>
    </article>
    """
  end

  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end
end

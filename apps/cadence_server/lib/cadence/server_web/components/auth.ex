defmodule Cadence.ServerWeb.Components.Auth do
  @moduledoc """
  Shared centered card shell for sign-in, TOTP, passkey registration, token,
  and account-security forms.

  The shell stays script-free at the component level: the app layout decides
  whether theme/app scripts load, and token pages keep them off. The brand mark
  and one `h1` are rendered once so every auth surface matches.
  """

  use Phoenix.Component

  alias Cadence.ServerWeb.Components.Brand

  attr :title, :string, required: true
  attr :title_id, :string, default: "auth-title"
  attr :subtitle, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def card(assigns) do
    ~H"""
    <div class="auth-shell">
      <section class={["auth-card", @class]} aria-labelledby={@title_id}>
        <div class="auth-brand">
          <Brand.logo size={26} class="brand-logo text-primary" />
          <span>Cadence</span>
        </div>

        <header class="auth-header">
          <h1 id={@title_id} class="display-xl">{@title}</h1>
          <p :if={@subtitle} class="auth-lede">{@subtitle}</p>
        </header>

        {render_slot(@inner_block)}
      </section>
    </div>
    """
  end
end

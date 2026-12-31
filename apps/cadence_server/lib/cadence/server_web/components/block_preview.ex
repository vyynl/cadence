defmodule Cadence.ServerWeb.Components.BlockPreview do
  @moduledoc """
  Tiny purely-CSS/SVG-free wireframe previews shown on hover/focus of Portfolio
  Studio block-library buttons (spec §7.8).

  No external GIF or asset is needed: the shapes are inline markup styled by
  `app.css`, with a subtle sweep animation that is disabled under
  `prefers-reduced-motion`.
  """

  use Phoenix.Component

  attr :type, :string, required: true
  attr :variant, :string, required: true
  attr :label, :string, default: nil

  def preview(assigns) do
    ~H"""
    <div class="studio-mini-preview" data-mini-preview={"#{@type}-#{@variant}"}>
      <div class="studio-mini-caption">{@label}</div>
      <%= case {@type, @variant} do %>
        <% {"bio", "portrait"} -> %>
          <div class="mini-stage mini-bio-portrait">
            <span class="mini-avatar mini-avatar-lg"></span>
            <span class="mini-line mini-strong mini-w-3q"></span>
            <span class="mini-line mini-w-half"></span>
            <span class="mini-line mini-w-full"></span>
            <span class="mini-line mini-w-2q"></span>
          </div>
        <% {"bio", "compact"} -> %>
          <div class="mini-stage mini-bio-compact">
            <span class="mini-avatar"></span>
            <span class="mini-copy">
              <span class="mini-line mini-strong mini-w-half"></span>
              <span class="mini-line mini-w-3q"></span>
              <span class="mini-line mini-w-full"></span>
            </span>
          </div>
        <% {"bio", _text} -> %>
          <div class="mini-stage mini-bio-text">
            <span class="mini-eyebrow"></span>
            <span class="mini-line mini-strong mini-w-half"></span>
            <span class="mini-line mini-w-full"></span>
            <span class="mini-line mini-w-3q"></span>
          </div>
        <% {"stats", "cards"} -> %>
          <div class="mini-stage mini-stats-cards">
            <span class="mini-stat">
              <span class="mini-stat-value"></span>
              <span class="mini-line mini-w-2q"></span>
            </span>
            <span class="mini-stat">
              <span class="mini-stat-value"></span>
              <span class="mini-line mini-w-2q"></span>
            </span>
            <span class="mini-stat">
              <span class="mini-stat-value"></span>
              <span class="mini-line mini-w-2q"></span>
            </span>
          </div>
        <% {"stats", _inline} -> %>
          <div class="mini-stage mini-stats-inline">
            <span class="mini-pill"></span>
            <span class="mini-pill"></span>
            <span class="mini-pill"></span>
          </div>
        <% {"activity", "cards"} -> %>
          <div class="mini-stage mini-activity-cards">
            <span class="mini-card">
              <span class="mini-dot"></span>
              <span class="mini-line mini-w-3q"></span>
            </span>
            <span class="mini-card">
              <span class="mini-dot"></span>
              <span class="mini-line mini-w-half"></span>
            </span>
            <span class="mini-card">
              <span class="mini-dot"></span>
              <span class="mini-line mini-w-3q"></span>
            </span>
            <span class="mini-card">
              <span class="mini-dot"></span>
              <span class="mini-line mini-w-2q"></span>
            </span>
          </div>
        <% {"activity", _list} -> %>
          <div class="mini-stage mini-activity-list">
            <span class="mini-row">
              <span class="mini-dot"></span>
              <span class="mini-line mini-w-full"></span>
            </span>
            <span class="mini-row">
              <span class="mini-dot"></span>
              <span class="mini-line mini-w-3q"></span>
            </span>
            <span class="mini-row">
              <span class="mini-dot"></span>
              <span class="mini-line mini-w-2q"></span>
            </span>
          </div>
        <% {"note", "card"} -> %>
          <div class="mini-stage mini-note-card">
            <span class="mini-line mini-strong mini-w-half"></span>
            <span class="mini-line mini-w-full"></span>
            <span class="mini-line mini-w-3q"></span>
          </div>
        <% {"note", _plain} -> %>
          <div class="mini-stage mini-note-plain">
            <span class="mini-line mini-strong mini-w-half"></span>
            <span class="mini-line mini-w-full"></span>
            <span class="mini-line mini-w-3q"></span>
          </div>
        <% _other -> %>
          <div class="mini-stage">
            <span class="mini-line mini-strong mini-w-half"></span>
            <span class="mini-line mini-w-full"></span>
          </div>
      <% end %>
    </div>
    """
  end
end

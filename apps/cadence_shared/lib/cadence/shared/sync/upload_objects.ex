defmodule Cadence.Shared.Sync.UploadObjects do
  @moduledoc """
  Sync object-upload batch request (spec §10.2, §10.6).

  Used for a single oversized node's missing objects, split into bounded
  requests. `objects` carries the same wire shape as a pushed node's
  `git_objects`: `%{"sha", "type", "data"}`. Complete objects are validated and
  written content-addressed; an object too large for one request is sent as
  `Cadence.Shared.Sync.UploadObjectChunk` pieces instead.
  """

  @enforce_keys [:project_id, :objects]
  @derive {Jason.Encoder, only: [:project_id, :objects]}
  defstruct project_id: nil, objects: []

  @type t :: %__MODULE__{project_id: String.t(), objects: [map()]}
end

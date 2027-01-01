defmodule Cadence.Shared.Sync.UploadObjectChunk do
  @moduledoc """
  One chunk of a single oversized Git object (spec §10.2, §10.6).

  `data` is base64 of raw object payload bytes (without Git's header). Chunks
  are numbered `0..total-1` and reassembled server-side under `upload_id`; the
  completed payload is SHA-verified and stored only when every chunk arrives.
  """

  @enforce_keys [:project_id, :upload_id, :sha, :type, :index, :total, :data]
  @derive {Jason.Encoder, only: [:project_id, :upload_id, :sha, :type, :index, :total, :data]}
  defstruct project_id: nil,
            upload_id: nil,
            sha: nil,
            type: nil,
            index: 0,
            total: 1,
            data: ""

  @type t :: %__MODULE__{
          project_id: String.t(),
          upload_id: String.t(),
          sha: String.t(),
          type: String.t(),
          index: non_neg_integer(),
          total: pos_integer(),
          data: String.t()
        }
end

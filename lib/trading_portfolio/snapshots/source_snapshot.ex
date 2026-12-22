defmodule TradingPortfolio.Snapshots.SourceSnapshot do
  @moduledoc "One source's result within a run: `ok` with its payload, or `down` with the error."
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type :binary_id

  schema "source_snapshots" do
    belongs_to :run, TradingPortfolio.Snapshots.Run
    field :app, :string
    field :status, :string
    field :error, :string
    field :payload, :map
    field :term, :binary, redact: true

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

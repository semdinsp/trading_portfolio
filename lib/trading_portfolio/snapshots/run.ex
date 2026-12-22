defmodule TradingPortfolio.Snapshots.Run do
  @moduledoc "One fetch of every source. Append-only."
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type :binary_id

  schema "snapshot_runs" do
    field :taken_at, :utc_datetime_usec
    field :kind, :string
    field :rules_version, :string
    field :rules_fingerprint, :string
    field :regime_label, :string
    field :regime_session_date, :date

    has_many :sources, TradingPortfolio.Snapshots.SourceSnapshot, foreign_key: :run_id

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

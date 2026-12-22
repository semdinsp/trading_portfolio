defmodule TradingPortfolio.TrackRecord.SessionResult do
  @moduledoc """
  The measured result of one session's stored plan, written once after
  the next session's close. A trigger refuses UPDATE.
  """
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type :binary_id

  schema "session_results" do
    field :session_date, :date
    field :stored_plan_id, :binary_id
    field :run_id, :binary_id
    field :counted, :boolean
    field :risk_unit, :float
    field :plan_usd, :float
    field :actual_usd, :float
    field :equal_usd, :float
    field :plan_at_size_usd, :float
    field :actual_at_size_usd, :float
    field :target_usd, :float
    field :trades, :map
    field :strategies, {:array, :map}
    field :notes, {:array, :string}
    field :evaluated_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

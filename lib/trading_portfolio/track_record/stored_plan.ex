defmodule TradingPortfolio.TrackRecord.StoredPlan do
  @moduledoc """
  The plan for one session, stored before the open. Written once; a
  trigger refuses UPDATE. JSON columns come back with string keys.
  """
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type :binary_id

  schema "stored_plans" do
    field :session_date, :date
    field :run_id, :binary_id
    field :regime_label, :string
    field :rules_version, :string
    field :rules_fingerprint, :string
    field :live_fills, :string
    field :levels, :string
    field :live_up, :boolean
    field :now_capital, :float
    field :target_capital, :float
    # PlanJSON.render/1 of the plan.
    field :plan, :map
    # One per capital: %{"kind" => "now" | "target" | "preset", "capital",
    # "risk_unit", "set" => [%{"app", "version_id", "name", "units",
    # "cost_round_trip"}], "expected_usd_per_session", "error"}.
    field :capitals, {:array, :map}
    # Everything eligible: %{"app", "version_id", "name", "level"}.
    field :eligible, {:array, :map}
    field :stored_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

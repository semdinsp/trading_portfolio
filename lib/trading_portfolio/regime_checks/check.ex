defmodule TradingPortfolio.RegimeChecks.Check do
  @moduledoc "The after-the-open regime check for one session. Written once."
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type :binary_id

  schema "regime_checks" do
    field :session_date, :date
    # "confirmed" | "switched" | "unconfirmed"
    field :status, :string
    field :morning_label, :string
    field :label, :string
    field :evaluated_at, :utc_datetime_usec
    field :checked_at, :utc_datetime_usec
    field :run_id, :binary_id

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end

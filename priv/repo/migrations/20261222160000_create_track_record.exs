defmodule TradingPortfolio.Repo.Migrations.CreateTrackRecord do
  use Ecto.Migration

  # The track record: the plan stored before the open (one per session)
  # and the result measured after the close (one per session). Both are
  # written once and never edited: a trigger refuses UPDATE, like snapshots
  # and regime checks. Foreign keys restrict deletes rather than nilify
  # them, since nilifying would be an UPDATE.
  def up do
    create table(:stored_plans, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :session_date, :date, null: false
      add :run_id, references(:snapshot_runs, type: :binary_id, on_delete: :restrict), null: false
      add :regime_label, :string, null: false
      add :rules_version, :string, null: false
      add :rules_fingerprint, :string, null: false
      add :live_fills, :string, null: false
      add :levels, :string, null: false
      # Whether trading_live was up when the plan was built: without it
      # nothing can be sized, so the session is stored but not counted.
      add :live_up, :boolean, null: false
      add :now_capital, :float, null: false
      add :target_capital, :float, null: false
      add :plan, :map, null: false
      add :capitals, {:array, :map}, null: false
      add :eligible, {:array, :map}, null: false
      add :stored_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:stored_plans, [:session_date])

    create table(:session_results, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :session_date, :date, null: false

      add :stored_plan_id, references(:stored_plans, type: :binary_id, on_delete: :restrict),
        null: false

      add :run_id, references(:snapshot_runs, type: :binary_id, on_delete: :restrict), null: false
      add :counted, :boolean, null: false
      # Dollars with every trade at the same dollars at risk (Now capital x
      # risk per trade): the four judged figures. "Nothing on" is 0.
      add :risk_unit, :float
      add :plan_usd, :float, null: false
      add :actual_usd, :float, null: false
      add :equal_usd, :float, null: false
      # For reference, not judged.
      add :plan_at_size_usd, :float
      add :actual_at_size_usd, :float
      add :target_usd, :float
      add :trades, :map, null: false
      add :strategies, {:array, :map}, null: false
      add :notes, {:array, :string}, null: false
      add :evaluated_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:session_results, [:session_date])

    execute "CREATE TRIGGER stored_plans_append_only BEFORE UPDATE ON stored_plans FOR EACH ROW EXECUTE FUNCTION refuse_update();"

    execute "CREATE TRIGGER session_results_append_only BEFORE UPDATE ON session_results FOR EACH ROW EXECUTE FUNCTION refuse_update();"
  end

  def down do
    drop table(:session_results)
    drop table(:stored_plans)
  end
end

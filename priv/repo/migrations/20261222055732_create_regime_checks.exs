defmodule TradingPortfolio.Repo.Migrations.CreateRegimeChecks do
  use Ecto.Migration

  # The after-the-open regime check: one row per session, written once
  # (confirmed, switched or unconfirmed) and never updated, like snapshots.
  def up do
    create table(:regime_checks, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :session_date, :date, null: false
      add :status, :string, null: false
      add :morning_label, :string
      add :label, :string
      add :evaluated_at, :utc_datetime_usec
      add :checked_at, :utc_datetime_usec, null: false

      add :run_id, references(:snapshot_runs, type: :binary_id, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:regime_checks, [:session_date])

    execute "CREATE TRIGGER regime_checks_append_only BEFORE UPDATE ON regime_checks FOR EACH ROW EXECUTE FUNCTION refuse_update();"
  end

  def down do
    drop table(:regime_checks)
  end
end

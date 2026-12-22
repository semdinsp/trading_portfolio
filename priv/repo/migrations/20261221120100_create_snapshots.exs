defmodule TradingPortfolio.Repo.Migrations.CreateSnapshots do
  use Ecto.Migration

  # Snapshots are append-only: a trigger refuses UPDATE on both tables, so
  # "never reuse or rewrite old data silently" holds below the app too.
  def up do
    create table(:snapshot_runs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :taken_at, :utc_datetime_usec, null: false
      add :kind, :string, null: false
      add :rules_version, :string, null: false
      add :rules_fingerprint, :string, null: false
      add :regime_label, :string
      add :regime_session_date, :date

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:snapshot_runs, [:taken_at])

    create table(:source_snapshots, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :run_id, references(:snapshot_runs, type: :binary_id, on_delete: :delete_all),
        null: false

      add :app, :string, null: false
      add :status, :string, null: false
      add :error, :text
      # payload: JSON for people and SQL; term: the exact normalised data,
      # so a stored plan can be rebuilt bit-for-bit.
      add :payload, :map
      add :term, :binary

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:source_snapshots, [:run_id, :app])

    execute """
    CREATE FUNCTION refuse_update() RETURNS trigger AS $$
    BEGIN
      RAISE EXCEPTION '% is append-only', TG_TABLE_NAME;
    END;
    $$ LANGUAGE plpgsql;
    """

    for t <- ~w(snapshot_runs source_snapshots) do
      execute "CREATE TRIGGER #{t}_append_only BEFORE UPDATE ON #{t} FOR EACH ROW EXECUTE FUNCTION refuse_update();"
    end
  end

  def down do
    drop table(:source_snapshots)
    drop table(:snapshot_runs)
    execute "DROP FUNCTION refuse_update();"
  end
end

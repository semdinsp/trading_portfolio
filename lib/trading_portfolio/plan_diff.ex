defmodule TradingPortfolio.PlanDiff do
  @moduledoc """
  "Changes since yesterday": what differs between two plans for the same
  label, built from the previous session's snapshot and today's. Pure.

  Rows are matched by full `version_id`. A row counts as changed when its
  level or its suggestion differs. When the rules version differs between
  the two plans, `rules_changed` is set, because a difference may come
  from the rules rather than from new results.
  """

  def diff(nil, _new), do: nil

  def diff(old, new) do
    %{
      from_built_at: old.built_at,
      from_regime: old.regime,
      rules_changed:
        old.rules_version != new.rules_version &&
          %{from: old.rules_version, to: new.rules_version},
      live:
        if(old.live && new.live,
          do:
            rows(
              Enum.filter(old.live, & &1.record.live?),
              Enum.filter(new.live, & &1.record.live?)
            )
        ),
      paper: rows(old.candidates, new.candidates)
    }
  end

  @doc "True when nothing changed (ignoring a rules change note)."
  def empty?(nil), do: true

  def empty?(d) do
    Enum.all?([d.live, d.paper], fn
      nil -> true
      r -> r.added == [] and r.removed == [] and r.changed == []
    end)
  end

  defp rows(old, new) do
    old_by = Map.new(old, &{&1.record.version_id, &1})
    new_by = Map.new(new, &{&1.record.version_id, &1})

    %{
      added: for(r <- new, not Map.has_key?(old_by, r.record.version_id), do: r),
      removed: for(r <- old, not Map.has_key?(new_by, r.record.version_id), do: r),
      changed:
        for r <- new,
            o = old_by[r.record.version_id],
            o && {o.level, o.action} != {r.level, r.action} do
          %{
            row: r,
            from: %{level: o.level, action: o.action},
            to: %{level: r.level, action: r.action}
          }
        end
    }
  end
end

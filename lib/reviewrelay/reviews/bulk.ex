defmodule ReviewRelay.Reviews.Bulk do
  @moduledoc """
  Bulk actions of the /reviews work queue (`src/lib/review-bulk.ts`). Every id is access-checked individually and
  every change goes through the same per-review functions as the single-review paths (assign, Inbox Zero decisions,
  labels, priority). All writes of one request run in one transaction.
  """

  require Ash.Query

  alias ReviewRelay.Actor
  alias ReviewRelay.AI.ReviewLabel
  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{Actions, InboxZero, Review}
  alias ReviewRelay.Tenancy

  @max_ids 500
  @snooze_hours [24, 72, 168]
  @reasons [:no_access, :forbidden, :not_applicable, :conflict]

  def max_ids, do: @max_ids
  def snooze_hours, do: @snooze_hours

  @doc ~s|Form value ("assign:<id>", "label_add:<id>", "snooze:72", …) → action tuple or nil.|
  def parse_action(value) do
    {kind, arg} =
      case String.split(to_string(value || ""), ":", parts: 2) do
        [kind] -> {kind, ""}
        [kind, arg] -> {kind, arg}
      end

    cond do
      kind == "claim" and arg == "" ->
        {:claim}

      kind == "unassign" and arg == "" ->
        {:unassign}

      kind == "assign" and arg != "" ->
        {:assign, arg}

      kind == "status" and arg in ["ignored", "no_reply"] ->
        {:status, arg}

      kind == "snooze" and parse_hours(arg) in @snooze_hours ->
        {:snooze, parse_hours(arg)}

      kind in ["label_add", "label_remove"] and arg != "" ->
        {:label, arg, if(kind == "label_add", do: :add, else: :remove)}

      kind == "priority" and arg in Actions.priority_values() ->
        {:priority, arg}

      true ->
        nil
    end
  end

  defp parse_hours(arg) do
    case Integer.parse(arg) do
      {n, ""} -> n
      _ -> nil
    end
  end

  @doc "Unique, trimmed, bounded ids; nil when more than #{@max_ids} distinct ids were sent."
  def normalize_ids(values) do
    ids =
      values
      |> List.wrap()
      |> Enum.map(&(&1 |> to_string() |> String.trim()))
      |> Enum.filter(&(&1 != "" and String.length(&1) <= 200))
      |> Enum.uniq()

    if length(ids) > @max_ids, do: nil, else: ids
  end

  defp empty_result(count),
    do: %{requested: count, updated: 0, unchanged: 0, skipped: Map.new(@reasons, &{&1, 0})}

  @doc "Applies the action to every id. Returns `%{requested, updated, unchanged, skipped: %{reason => n}}`."
  def apply(tenant_id, %Actor{} = actor, ids, action, opts \\ []) do
    ids = ids |> Enum.uniq() |> Enum.take(@max_ids)
    result = empty_result(length(ids))

    cond do
      ids == [] ->
        result

      not (enabled?(actor) and Access.can_edit_reviews?(actor)) ->
        put_in(result, [:skipped, :forbidden], length(ids))

      true ->
        label = load_label(tenant_id, action)

        {:ok, result} =
          ReviewRelay.Repo.transaction(fn ->
            rows =
              Review
              |> Ash.Query.filter(id in ^ids)
              |> Ash.Query.load(:app)
              |> Ash.read!(Tenancy.system_opts(tenant_id))

            result = update_in(result, [:skipped, :no_access], &(&1 + length(ids) - length(rows)))

            Enum.reduce(rows, result, fn review, acc ->
              if review.app && Actor.can_access_app?(actor, review.app_id),
                do: tally(acc, apply_one(tenant_id, actor, review, action, label, opts)),
                else: update_in(acc, [:skipped, :no_access], &(&1 + 1))
            end)
          end)

        result
    end
  end

  defp enabled?(%Actor{user: %{enabled: enabled}}), do: enabled
  defp enabled?(_), do: true

  defp load_label(tenant_id, {:label, label_id, _mode}) do
    Ash.get!(ReviewLabel, label_id, Tenancy.system_opts(tenant_id, error?: false))
  rescue
    _ -> nil
  end

  defp load_label(_tenant_id, _action), do: nil

  defp actor_opts(opts), do: [actor_label: opts[:actor_label]] |> Enum.reject(fn {_k, v} -> is_nil(v) end)

  defp apply_one(tenant_id, actor, review, {:unassign}, _label, opts) do
    if is_nil(review.assigned_user_id),
      do: :unchanged,
      else: Actions.assign(tenant_id, actor, review, review.app, :release, [skip_unchanged: true] ++ actor_opts(opts))
  end

  defp apply_one(tenant_id, actor, review, {:claim}, _label, opts),
    do: Actions.assign(tenant_id, actor, review, review.app, :claim, [skip_unchanged: true] ++ actor_opts(opts))

  defp apply_one(tenant_id, actor, review, {:assign, user_id}, _label, opts),
    do:
      Actions.assign(
        tenant_id,
        actor,
        review,
        review.app,
        :assign,
        [assigned_user_id: user_id, skip_unchanged: true] ++ actor_opts(opts)
      )

  defp apply_one(tenant_id, actor, review, {kind, _} = action, _label, opts) when kind in [:status, :snooze] do
    inbox_action =
      case action do
        {:snooze, _} -> "snooze"
        {:status, "ignored"} -> "ignore"
        {:status, _} -> "no_reply"
      end

    cond do
      InboxZero.blocker(review, inbox_action) ->
        :not_applicable

      not InboxZero.decision_permitted?(actor, review) ->
        :forbidden

      match?({:status, status} when status == review.status, action) ->
        :unchanged

      true ->
        hours = with {:snooze, h} <- action, do: h

        case InboxZero.apply(
               tenant_id,
               actor,
               review.id,
               inbox_action,
               [snooze_hours: if(is_integer(hours), do: hours), detail: %{bulk: true}] ++ actor_opts(opts)
             ) do
          :ok -> {:ok, %{changed: true}}
          {:error, _} -> {:error, :forbidden}
        end
    end
  end

  defp apply_one(tenant_id, actor, review, {:label, _id, mode}, label, opts),
    do: Actions.set_label(tenant_id, actor, review, label, mode, actor_opts(opts))

  defp apply_one(tenant_id, actor, review, {:priority, priority}, _label, opts),
    do: Actions.set_priority(tenant_id, actor, review, priority, actor_opts(opts))

  defp tally(acc, :unchanged), do: Map.update!(acc, :unchanged, &(&1 + 1))
  defp tally(acc, reason) when reason in @reasons, do: update_in(acc, [:skipped, reason], &(&1 + 1))
  defp tally(acc, {:ok, %{changed: true}}), do: Map.update!(acc, :updated, &(&1 + 1))
  defp tally(acc, {:ok, _}), do: Map.update!(acc, :unchanged, &(&1 + 1))
  defp tally(acc, {:error, :conflict}), do: update_in(acc, [:skipped, :conflict], &(&1 + 1))

  defp tally(acc, {:error, reason}) when reason in [:invalid_assignee, :label_unavailable],
    do: update_in(acc, [:skipped, :not_applicable], &(&1 + 1))

  defp tally(acc, {:error, _}), do: update_in(acc, [:skipped, :forbidden], &(&1 + 1))

  @doc "Locale pair feedback: `%{success: {de, en}}` or `%{error: {de, en}}`, optionally `detail: {de, en}`."
  def feedback(result) do
    reasons = [
      {:no_access, "kein Zugriff", "no access"},
      {:forbidden, "keine Berechtigung", "not permitted"},
      {:not_applicable, "nicht anwendbar", "not applicable"},
      {:conflict, "zwischenzeitlich geändert", "changed meanwhile"}
    ]

    skipped =
      for {key, de, en} <- reasons, n = result.skipped[key], n > 0 do
        {"#{n} übersprungen (#{de})", "#{n} skipped (#{en})"}
      end

    updated = result.updated
    unchanged = result.unchanged
    word = fn n -> if n == 1, do: {"Review", "review"}, else: {"Reviews", "reviews"} end
    {word_de, _} = word.(updated)
    {_, word_en} = word.(updated)
    unchanged_part = if unchanged > 0, do: [{"#{unchanged} unverändert", "#{unchanged} unchanged"}], else: []
    parts = [{"#{updated} #{word_de} aktualisiert", "#{updated} #{word_en} updated"}] ++ unchanged_part ++ skipped
    de = Enum.map_join(parts, ", ", &elem(&1, 0))
    en = Enum.map_join(parts, ", ", &elem(&1, 1))

    if updated == 0 and unchanged == 0 do
      skipped_de = if skipped == [], do: "keine Auswahl", else: Enum.map_join(skipped, ", ", &elem(&1, 0))
      skipped_en = if skipped == [], do: "nothing selected", else: Enum.map_join(skipped, ", ", &elem(&1, 1))
      %{error: {"Keine Reviews aktualisiert: #{skipped_de}.", "No reviews updated: #{skipped_en}."}}
    else
      base = %{success: {de <> ".", en <> "."}}

      if result.skipped.forbidden > 0 do
        Map.put(
          base,
          :detail,
          {"Labels und Priorität ändern sowie zugewiesene Reviews erledigen oder zurückstellen dürfen nur der zugewiesene Bearbeiter oder ein Admin; fremde Zuweisungen kann nur ein Admin lösen.",
           "Only the assigned editor or an admin can change labels and priority or close/snooze an assigned review; only admins can release someone else's assignment."}
        )
      else
        base
      end
    end
  end
end

defmodule ReviewRelay.Intelligence.Triage do
  @moduledoc """
  Triage rules (port of `src/lib/feedback/triage.ts`). The first matching enabled rule (by order) sets priority,
  route, assignee, SLA and snooze of open reviews. Rules never downgrade an automatic escalation
  (`review_triage_state.rule_id IS NULL`, set by outage mode or the severity SLA).
  """

  import Ecto.Query

  alias ReviewRelay.Intelligence.{Apps, TriageRule, Util}
  alias ReviewRelay.UserError

  @closed ~w(published pending_publish ignored no_reply)

  @doc "All rules ordered by priority order and name, filtered by the actor's app access."
  def list_rules(tenant_id, actor \\ nil) do
    TriageRule
    |> Ash.Query.sort(priority_order: :asc, name: :asc)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
  end

  defp int_or_nil(value, min, max) do
    case value do
      nil -> nil
      "" -> nil
      n when is_integer(n) -> if n >= min and n <= max, do: n
      s when is_binary(s) -> s |> String.trim() |> Integer.parse() |> int_in_range(min, max)
      _ -> nil
    end
  end

  defp int_in_range({n, ""}, min, max) when n >= min and n <= max, do: n
  defp int_in_range(_, _min, _max), do: nil

  defp normalize_priority(value) when value in ["low", "high", "urgent"], do: value
  defp normalize_priority(_), do: "normal"
  defp normalize_route(value) when value in ["support", "development"], do: value
  defp normalize_route(_), do: "general"

  @doc """
  Creates or updates a rule. `input` keys: `id`, `app_id`, `name`, `enabled`, `priority_order`, `min_rating`,
  `max_rating`, `label_slug`, `territory`, `review_status`, `assign_user_id`, `priority`, `route`, `snooze_hours`,
  `sla_hours`. Returns `{:ok, id}`.
  """
  def save_rule(tenant_id, input, actor) do
    name = Util.clean(input[:name])
    min_rating = int_or_nil(input[:min_rating], 1, 5)
    max_rating = int_or_nil(input[:max_rating], 1, 5)
    app_id = Util.clean(input[:app_id])
    assign_user_id = Util.clean(input[:assign_user_id])

    with :ok <- validate_name(name),
         :ok <- validate_ratings(min_rating, max_rating),
         :ok <- validate_app(tenant_id, app_id, actor),
         :ok <- validate_assignee(tenant_id, assign_user_id, app_id) do
      attrs = %{
        app_id: app_id,
        name: name,
        enabled: input[:enabled] != false,
        priority_order: int_or_nil(input[:priority_order], 1, 10_000) || 100,
        min_rating: min_rating,
        max_rating: max_rating,
        label_slug: input[:label_slug] |> Util.clean() |> downcase(),
        territory: input[:territory] |> Util.clean() |> upcase(),
        review_status: Util.clean(input[:review_status]),
        assign_user_id: assign_user_id,
        priority: normalize_priority(input[:priority]),
        route: normalize_route(input[:route]),
        snooze_hours: int_or_nil(input[:snooze_hours], 1, 720),
        sla_hours: int_or_nil(input[:sla_hours], 1, 720)
      }

      opts = Util.ash_opts(tenant_id, actor)
      existing = existing_rule(tenant_id, input[:id])

      result =
        if existing do
          existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts)
        else
          TriageRule |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)
        end

      with {:ok, rule} <- result do
        Util.audit(tenant_id, if(existing, do: "triage_rule.updated", else: "triage_rule.created"),
          entity_type: "triage_rule",
          entity_id: rule.id,
          actor: actor
        )

        {:ok, rule.id}
      end
    end
  end

  defp downcase(nil), do: nil
  defp downcase(value), do: String.downcase(value)
  defp upcase(nil), do: nil
  defp upcase(value), do: String.upcase(value)

  defp existing_rule(tenant_id, id) when is_binary(id) and id != "" do
    case Ash.get(TriageRule, id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, rule} -> rule
      _ -> nil
    end
  end

  defp existing_rule(_tenant_id, _id), do: nil

  defp validate_name(nil), do: {:error, UserError.new("Name der Triage-Regel fehlt.", "Triage rule name is missing.")}
  defp validate_name(_), do: :ok

  defp validate_ratings(min, max) when is_integer(min) and is_integer(max) and min > max,
    do:
      {:error,
       UserError.new(
         "Minimale Bewertung darf nicht größer als maximale Bewertung sein.",
         "The minimum rating must not be greater than the maximum rating."
       )}

  defp validate_ratings(_min, _max), do: :ok

  defp validate_app(_tenant_id, nil, _actor), do: :ok

  defp validate_app(tenant_id, app_id, actor) do
    case Apps.fetch(tenant_id, app_id, actor) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp validate_assignee(_tenant_id, nil, _app_id), do: :ok

  defp validate_assignee(tenant_id, user_id, app_id) do
    user = get_user(tenant_id, user_id)

    cond do
      is_nil(user) or not user.enabled ->
        {:error, UserError.new("Der zuzuweisende Benutzer ist nicht aktiv.", "The assignee is not active.")}

      app_id && not ReviewRelay.Auth.Access.user_can_access_app?(tenant_id, user, app_id) ->
        {:error,
         UserError.new(
           "Der zuzuweisende Benutzer hat keinen Zugriff auf diese App.",
           "The assignee has no access to this app."
         )}

      true ->
        :ok
    end
  end

  defp get_user(tenant_id, user_id) do
    case Ash.get(ReviewRelay.Accounts.User, user_id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, user} -> user
      _ -> nil
    end
  end

  @doc "Deletes a rule."
  def delete_rule(tenant_id, id, actor) do
    case existing_rule(tenant_id, id) do
      nil ->
        {:error, UserError.new("Triage-Regel nicht gefunden.", "Triage rule not found.")}

      rule ->
        with :ok <- Ash.destroy(rule, Util.ash_opts(tenant_id, actor)) do
          Util.audit(tenant_id, "triage_rule.deleted", entity_type: "triage_rule", entity_id: id, actor: actor)
          :ok
        end
    end
  end

  # ---------------------------------------------------------------------------------------------------------------
  # Applying rules (worker)
  # ---------------------------------------------------------------------------------------------------------------

  @doc "Applies the enabled rules to all open reviews. Returns `%{evaluated, applied}`."
  def apply_rules(tenant_id) do
    rules = tenant_id |> list_rules() |> Enum.filter(& &1.enabled)

    if rules == [] do
      %{evaluated: 0, applied: 0}
    else
      labels = labels_by_review(tenant_id, rules |> Enum.map(& &1.label_slug) |> Enum.reject(&is_nil/1) |> Enum.uniq())

      reviews =
        Util.all(
          tenant_id,
          from(r in "reviews",
            where: r.status not in ^@closed,
            select: %{
              id: r.id,
              app_id: r.app_id,
              rating: r.rating,
              territory: r.territory,
              status: r.status,
              assigned_user_id: r.assigned_user_id
            }
          )
        )

      states =
        tenant_id
        |> Util.all(
          from(s in "review_triage_state",
            select: %{review_id: s.review_id, rule_id: s.rule_id, priority: s.priority, updated_at: s.updated_at}
          )
        )
        |> Map.new(&{&1.review_id, &1})

      {applied, _cache} =
        Enum.reduce(reviews, {0, %{}}, fn review, {applied, cache} ->
          {rule, cache} = first_match(tenant_id, rules, review, Map.get(labels, review.id, MapSet.new()), cache)

          if rule && apply?(Map.get(states, review.id), rule) do
            apply_rule(tenant_id, rule, review)
            {applied + 1, cache}
          else
            {applied, cache}
          end
        end)

      %{evaluated: length(reviews), applied: applied}
    end
  end

  defp labels_by_review(_tenant_id, []), do: %{}

  defp labels_by_review(tenant_id, slugs) do
    tenant_id
    |> Util.all(
      from(a in "review_label_assignments",
        join: l in "review_labels",
        on: l.id == a.label_id,
        where: l.enabled == true and l.slug in ^slugs,
        select: {a.review_id, l.slug}
      )
    )
    |> Enum.reduce(%{}, fn {review_id, slug}, acc ->
      Map.update(acc, review_id, MapSet.new([slug]), &MapSet.put(&1, slug))
    end)
  end

  defp first_match(_tenant_id, [], _review, _labels, cache), do: {nil, cache}

  defp first_match(tenant_id, [rule | rest], review, labels, cache) do
    {matches, cache} = matches?(tenant_id, rule, review, labels, cache)
    if matches, do: {rule, cache}, else: first_match(tenant_id, rest, review, labels, cache)
  end

  defp matches?(tenant_id, rule, review, labels, cache) do
    basic =
      (is_nil(rule.app_id) or rule.app_id == review.app_id) and
        (is_nil(rule.min_rating) or review.rating >= rule.min_rating) and
        (is_nil(rule.max_rating) or review.rating <= rule.max_rating) and
        (is_nil(rule.label_slug) or MapSet.member?(labels, rule.label_slug)) and
        (is_nil(rule.territory) or String.upcase(review.territory || "") == String.upcase(rule.territory)) and
        (is_nil(rule.review_status) or review.status == rule.review_status)

    cond do
      not basic ->
        {false, cache}

      is_nil(rule.assign_user_id) ->
        {true, cache}

      true ->
        cache = Map.put_new_lazy(cache, rule.assign_user_id, fn -> get_user(tenant_id, rule.assign_user_id) end)
        user = cache[rule.assign_user_id]

        {user != nil and user.enabled and
           ReviewRelay.Auth.Access.user_can_access_app?(tenant_id, user, review.app_id), cache}
    end
  end

  defp rank("urgent"), do: 3
  defp rank("high"), do: 2
  defp rank("normal"), do: 1
  defp rank(_), do: 0

  # rule_id NULL = automatic escalation: rules must not downgrade it (re-applying a rule every loop and the escalation
  # re-asserting itself on the next run used to ping-pong priority/route/SLA).
  defp apply?(nil, _rule), do: true

  defp apply?(state, rule) do
    cond do
      is_nil(state.rule_id) and rank(state.priority) >= rank(rule.priority) ->
        false

      (state.rule_id == rule.id and state.updated_at) &&
          NaiveDateTime.compare(state.updated_at, DateTime.to_naive(rule.updated_at)) != :lt ->
        false

      true ->
        true
    end
  end

  defp apply_rule(tenant_id, rule, review) do
    now = Util.now()
    assign? = rule.assign_user_id && rule.assign_user_id != review.assigned_user_id

    set =
      []
      |> then(fn s -> if assign?, do: s ++ [assigned_user_id: rule.assign_user_id, assigned_at: now], else: s end)
      |> then(fn s ->
        if rule.sla_hours,
          do: s ++ [sla_due_at: Util.from_now(rule.sla_hours * 3600), sla_warned_at: nil, sla_breached_at: nil],
          else: s
      end)
      |> then(fn s ->
        if rule.snooze_hours,
          do: s ++ [status: "snoozed", snoozed_until: Util.from_now(rule.snooze_hours * 3600)],
          else: s
      end)

    if set != [] do
      Util.update_all(tenant_id, from(r in "reviews", where: r.id == ^review.id), set ++ [updated_at: now])
    end

    prefix = Util.prefix(tenant_id)

    ReviewRelay.Repo.insert_all(
      "review_triage_state",
      [
        %{
          review_id: review.id,
          rule_id: rule.id,
          priority: rule.priority,
          route: rule.route,
          applied_at: now,
          updated_at: now
        }
      ],
      prefix: prefix,
      on_conflict: {:replace, [:rule_id, :priority, :route, :applied_at, :updated_at]},
      conflict_target: [:review_id]
    )

    result = %{
      priority: rule.priority,
      route: rule.route,
      assignedUserId: rule.assign_user_id,
      snoozeHours: rule.snooze_hours,
      slaHours: rule.sla_hours
    }

    ReviewRelay.Repo.insert_all(
      "triage_rule_applications",
      [%{id: Util.uuid(), rule_id: rule.id, review_id: review.id, result_json: Jason.encode!(result), applied_at: now}],
      prefix: prefix,
      on_conflict: {:replace, [:result_json, :applied_at]},
      conflict_target: [:rule_id, :review_id]
    )

    if assign?, do: notify_assignment(tenant_id, review.id, rule.assign_user_id)

    Util.audit(tenant_id, "review.triaged",
      entity_type: "review",
      entity_id: review.id,
      actor: "worker",
      detail: Map.put(result, :ruleId, rule.id)
    )
  end

  defp notify_assignment(tenant_id, review_id, user_id) do
    case Ash.get(ReviewRelay.Reviews.Review, review_id, Util.system(tenant_id, not_found_error?: false)) do
      {:ok, %{} = review} ->
        Util.contract(ReviewRelay.Notifications.Core).notify_assignment(tenant_id, review, user_id, "worker")

      _ ->
        :ok
    end
  end
end

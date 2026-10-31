defmodule ReviewRelay.Notifications.ReviewAlerts do
  @moduledoc """
  New-review and SLA notifications (`processNewReviewNotifications`, `processSlaNotifications`,
  `calculateSlaDueAt` of src/lib/notifications.ts).

  * New reviews are deduplicated by `reviews.notification_generated_at`. Imported (baseline) reviews get no
    notification and no SLA.
  * SLA due = created_at + `sla_low_hours` (rating ≤ 2) or `sla_normal_hours`. One warning in the last hour before
    the due time (`sla_warned_at`) and one breach notification (`sla_breached_at`). Recipients: the assignee, plus
    the app admins when unassigned or breached.
  """

  require Ash.Query
  alias ReviewRelay.Notifications.{Core, Data}
  alias ReviewRelay.Reviews.Review

  @open_statuses ~w(new notified draft_ready awaiting_approval snoozed error)

  @doc "SLA due time for a rating, nil when the app has no SLA."
  def sla_due_at(app, rating, base \\ DateTime.utc_now())

  def sla_due_at(%{sla_enabled: true} = app, rating, %DateTime{} = base) do
    hours = if rating <= 2, do: app.sla_low_hours, else: app.sla_normal_hours
    if is_integer(hours) and hours >= 1, do: DateTime.add(base, hours * 3600, :second), else: nil
  end

  def sla_due_at(_app, _rating, _base), do: nil

  @doc "Creates new-review notifications for reviews not processed yet. Returns the number of rows created."
  def process_new_reviews(tenant_id) do
    Review
    |> Ash.Query.filter(is_nil(notification_generated_at))
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.reduce(0, fn review, generated ->
      case Data.app(tenant_id, review.app_id) do
        nil ->
          generated

        app ->
          imported = review.status == "imported"
          created = if imported, do: 0, else: count_created(Core.notify_new_review(tenant_id, review, app))
          due = if imported, do: nil, else: sla_due_at(app, review.rating, review.created_at)
          Data.update!(tenant_id, review, %{notification_generated_at: Data.now(), sla_due_at: due})
          generated + created
      end
    end)
  end

  defp count_created(results), do: Enum.count(results, &match?({:ok, _}, &1))

  @doc "Sends SLA warnings and breaches. Returns the number of notifications created."
  def process_sla(tenant_id, now \\ DateTime.utc_now()) do
    Review
    |> Ash.Query.filter(not is_nil(sla_due_at) and is_nil(sla_breached_at) and status in ^@open_statuses)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.reduce(0, fn review, generated ->
      case Data.app(tenant_id, review.app_id) do
        %{sla_enabled: true} = app -> generated + check(tenant_id, review, app, now)
        _ -> generated
      end
    end)
  end

  defp check(tenant_id, review, app, now) do
    due = review.sla_due_at

    cond do
      DateTime.compare(now, due) != :lt ->
        Data.update!(tenant_id, review, %{sla_breached_at: Data.now()})

        notify_sla(tenant_id, review, app, true, "review.sla_breached",
          title: "SLA überschritten: #{app.name}",
          body: "#{review.rating}★ Review ist seit #{local(due)} fällig."
        )

      is_nil(review.sla_warned_at) and DateTime.compare(now, DateTime.add(due, -3600, :second)) != :lt ->
        Data.update!(tenant_id, review, %{sla_warned_at: Data.now()})

        notify_sla(tenant_id, review, app, false, "review.sla_warning",
          title: "SLA bald fällig: #{app.name}",
          body: "#{review.rating}★ Review ist spätestens um #{local(due)} zu bearbeiten."
        )

      true ->
        0
    end
  end

  defp notify_sla(tenant_id, review, app, breached, event, text) do
    type = if breached, do: "sla_breach", else: "sla_warning"

    recipient_ids =
      for user <- recipients(tenant_id, review, app, breached),
          {:ok, _} <- [
            Core.create(tenant_id, user.id, type,
              title: text[:title],
              body: text[:body],
              review_id: review.id,
              app_id: app.id,
              rating: review.rating
            )
          ],
          do: user.id

    ReviewRelay.Audit.log(tenant_id, event,
      entity_type: "review",
      entity_id: review.id,
      actor: "worker",
      detail: %{dueAt: DateTime.to_iso8601(review.sla_due_at), recipientIds: recipient_ids}
    )

    length(recipient_ids)
  end

  defp recipients(tenant_id, review, app, breached) do
    assignee =
      case Data.user(tenant_id, review.assigned_user_id) do
        %{enabled: true} = user -> [user]
        _ -> []
      end

    admins =
      if is_nil(review.assigned_user_id) or breached, do: Data.admins_for_app(tenant_id, app.id), else: []

    Enum.uniq_by(assignee ++ admins, & &1.id)
  end

  # toLocaleString("de-AT") of the Node.js container (UTC): "31.10.2026, 14:05:00"
  defp local(%DateTime{} = dt) do
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")
    "#{pad.(dt.day)}.#{pad.(dt.month)}.#{dt.year}, #{pad.(dt.hour)}:#{pad.(dt.minute)}:#{pad.(dt.second)}"
  end
end

defmodule ReviewRelay.Sales.ReportDelivery do
  @moduledoc """
  Announces generated sales reports. **Owner: notifications agent (6).** Called after `Sales.Reports.generate_due/2`
  (worker pass).

  `deliver_due/1` finds `SalesReport`s without `delivered_at` and creates `report` notifications (report toggle
  `sales`) for the recipients of the reports. A recipient gets **one notification per pass**: a single report is
  announced in full (title "Wochenbericht: <App>", link `/sales/reports/<id>`), several reports as one list without
  figures (link `/sales/reports`). Reports of muted apps are left out (`Notifications.Preferences.app_muted?/3`).
  Recipients:

  * app report → enabled users with access to the app; workspace-wide report (`app_id` nil) → users with access to all
    apps;
  * the text lists downloads, new reviews and the number of notable developments (counts, no money). **Financial
    recipients** (`Actor.financial?/1`) additionally get one line with the proceeds per currency (never converted);
    everyone else never sees an amount, and the financial part of the report is only visible after opening it as a
    financial actor.

  Delivery is claimed atomically (`UPDATE … SET delivered_at WHERE delivered_at IS NULL`), so concurrent or repeated
  passes announce a report once; if sending raises, the claims of the pass are released and the next pass retries. Reports older than
  `max_age_days` (default 31, e.g. after a long outage or a first import) are marked delivered without a notification.
  Every announced report is audited as `sales.report_delivered` (counts only). Channels, quiet hours and the daily
  e-mail digest are the existing ones (`Notifications.Core`, `EmailDelivery`); demo mode sends no e-mail. Always `:ok`;
  failures are logged without payload.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query
  require Logger

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.{Actor, Audit, Repo, Tenancy}
  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Notifications.{Core, Preferences, SalesLink, UserLocale}
  alias ReviewRelay.Reviews.App
  alias ReviewRelay.Sales.{AlertText, SalesReport}

  @max_age_days 31

  @doc """
  Delivers all undelivered reports of the tenant, oldest first. Options (tests): `:now`, `:max_age_days`, `:locale`
  (default: each recipient's language from `Notifications.UserLocale`, German when unknown). Always `:ok`.
  """
  @spec deliver_due(String.t(), keyword()) :: :ok
  def deliver_due(tenant_id, opts \\ []) when is_binary(tenant_id) do
    if ReviewRelay.Tenants.enabled(tenant_id), do: deliver(tenant_id, opts)
    :ok
  rescue
    error ->
      Logger.warning("[sales:reports:#{tenant_id}] delivery failed: #{inspect(error.__struct__)}")
      :ok
  end

  defp deliver(tenant_id, opts) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    ctx = %{tenant_id: tenant_id, now: now, locale: Keyword.get(opts, :locale)}

    reports =
      SalesReport
      |> Ash.Query.filter(is_nil(delivered_at))
      |> Ash.Query.sort(created_at: :asc)
      |> Ash.Query.limit(50)
      |> Ash.read!(Tenancy.system_opts(tenant_id))

    if reports != [] do
      recipients = recipients(tenant_id)

      apps =
        App |> Ash.Query.select([:id, :name]) |> Ash.read!(Tenancy.system_opts(tenant_id)) |> Map.new(&{&1.id, &1.name})

      cutoff = Date.add(DateTime.to_date(now), -Keyword.get(opts, :max_age_days, @max_age_days))
      claimed = Enum.filter(reports, &claim(ctx, &1))
      {stale, fresh} = Enum.split_with(claimed, &(Date.compare(&1.period_end, cutoff) == :lt))
      Enum.each(stale, &audit(&1, ctx, 0))
      deliver_fresh(fresh, ctx, recipients, apps)
    end
  end

  defp deliver_fresh([], _ctx, _recipients, _apps), do: :ok

  defp deliver_fresh(reports, ctx, recipients, apps) do
    counts = announce(reports, ctx, recipients, apps)
    Enum.each(reports, &audit(&1, ctx, Map.get(counts, &1.id, 0)))
  rescue
    error ->
      Logger.warning("[sales:reports:#{ctx.tenant_id}] announcing failed: #{inspect(error.__struct__)}")
      Enum.each(reports, &release(ctx, &1))
  end

  # Sets `delivered_at` only if nobody did before; true when this pass owns the delivery.
  defp claim(ctx, report) do
    query = from(r in "sales_reports", where: r.id == ^report.id and is_nil(r.delivered_at))
    now = DateTime.to_naive(ctx.now)
    {rows, _} = Repo.update_all(query, [set: [delivered_at: now]], prefix: Tenancy.prefix(ctx.tenant_id))
    rows == 1
  end

  defp release(ctx, report) do
    query = from(r in "sales_reports", where: r.id == ^report.id)
    Repo.update_all(query, [set: [delivered_at: nil]], prefix: Tenancy.prefix(ctx.tenant_id))
  end

  defp recipients(tenant_id) do
    tenant = %{id: tenant_id, slug: ""}

    User
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.map(&%{user: &1, actor: Access.actor_for_user(tenant, &1)})
  end

  # One notification per recipient and pass: the full announcement for a single report, a list (no figures) for
  # several. Returns `%{report_id => recipients}`.
  defp announce(reports, ctx, recipients, apps) do
    english = UserLocale.english_users(ctx.tenant_id)

    recipients
    |> Enum.reduce(%{}, fn %{user: user, actor: actor}, counts ->
      prefs = Preferences.for_user(ctx.tenant_id, user.id)

      visible =
        Enum.filter(
          reports,
          &(app_access?(&1.app_id, actor) and not Preferences.app_muted?(prefs, "report", &1.app_id))
        )

      locale = ctx.locale || UserLocale.for_user(english, user.id)

      case visible != [] and notify(visible, ctx, user, actor, apps, locale) do
        {:ok, _} -> Enum.reduce(visible, counts, &Map.update(&2, &1.id, 1, fn n -> n + 1 end))
        _ -> counts
      end
    end)
  end

  defp notify([report], ctx, user, actor, apps, locale) do
    {title, body} =
      AlertText.report(
        report,
        apps[report.app_id],
        decode(report.body_json),
        finance_for(actor, decode(report.finance_json)),
        locale
      )

    Core.create(ctx.tenant_id, user.id, "report",
      title: title,
      body: SalesLink.append(body, "/sales/reports/#{report.id}"),
      app_id: report.app_id,
      group_key: "report:sales:#{report.id}",
      report_kind: "sales"
    )
  end

  defp notify(reports, ctx, user, _actor, apps, locale) do
    {title, body} = reports |> Enum.map(&{&1, apps[&1.app_id]}) |> AlertText.report_bundle(locale)

    Core.create(ctx.tenant_id, user.id, "report",
      title: title,
      body: SalesLink.append(body, "/sales/reports"),
      group_key: "report:sales:#{reports |> Enum.map(& &1.id) |> Enum.min()}",
      report_kind: "sales"
    )
  end

  defp finance_for(actor, %{} = finance) when map_size(finance) > 0, do: if(Actor.financial?(actor), do: finance)
  defp finance_for(_actor, _finance), do: nil

  defp app_access?(nil, actor), do: actor.app_ids == :all
  defp app_access?(app_id, actor), do: Actor.can_access_app?(actor, app_id)

  defp decode(nil), do: %{}

  defp decode(json) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp audit(report, ctx, count) do
    Audit.log(ctx.tenant_id, "sales.report_delivered",
      entity_type: "sales_report",
      entity_id: report.id,
      actor: "system",
      detail: %{
        kind: report.kind,
        app_id: report.app_id,
        period_start: Date.to_iso8601(report.period_start),
        period_end: Date.to_iso8601(report.period_end),
        recipients: count
      }
    )
  end
end

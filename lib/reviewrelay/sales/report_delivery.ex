defmodule ReviewRelay.Sales.ReportDelivery do
  @moduledoc """
  Announces generated sales reports. **Owner: notifications agent (6).** Called after `Sales.Reports.generate_due/2`
  (worker pass).

  `deliver_due/1` finds `SalesReport`s without `delivered_at` and creates `sales_alert` notifications (title "Wochenbericht:
  <App>", link `/sales/reports/<id>`) for the recipients of the report:

  * app report → enabled users with access to the app; workspace-wide report (`app_id` nil) → users with access to all
    apps;
  * the text lists downloads, new reviews and the number of notable developments (counts, no money). **Financial
    recipients** (`Actor.financial?/1`) additionally get one line with the proceeds per currency (never converted);
    everyone else never sees an amount, and the financial part of the report is only visible after opening it as a
    financial actor.

  Delivery is claimed atomically (`UPDATE … SET delivered_at WHERE delivered_at IS NULL`), so concurrent or repeated
  passes announce a report once; if sending raises, the claim is released and the next pass retries. Reports older than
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
  alias ReviewRelay.Notifications.{Core, SalesLink, UserLocale}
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

      Enum.each(reports, &deliver_report(&1, ctx, recipients, apps, cutoff))
    end
  end

  defp deliver_report(report, ctx, recipients, apps, cutoff) do
    if claim(ctx, report) do
      try do
        count =
          if Date.compare(report.period_end, cutoff) == :lt,
            do: 0,
            else: announce(report, ctx, recipients, apps)

        audit(report, ctx, count)
      rescue
        error ->
          Logger.warning("[sales:reports:#{ctx.tenant_id}] announcing failed: #{inspect(error.__struct__)}")
          release(ctx, report)
      end
    end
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

  defp announce(report, ctx, recipients, apps) do
    plain = decode(report.body_json)
    finance = decode(report.finance_json)
    app_name = apps[report.app_id]
    link = "/sales/reports/#{report.id}"
    english = UserLocale.english_users(ctx.tenant_id)

    recipients
    |> Enum.filter(&app_access?(report.app_id, &1.actor))
    |> Enum.count(fn %{user: user, actor: actor} ->
      {title, body} =
        AlertText.report(
          report,
          app_name,
          plain,
          finance_for(actor, finance),
          ctx.locale || UserLocale.for_user(english, user.id)
        )

      match?(
        {:ok, _},
        Core.create(ctx.tenant_id, user.id, "sales_alert",
          title: title,
          body: SalesLink.append(body, link),
          app_id: report.app_id
        )
      )
    end)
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

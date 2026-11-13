defmodule ReviewRelay.SalesAlertFixtures do
  @moduledoc """
  Test data of the sales alert and report delivery tests (notifications area). Builds on `ReviewRelay.SalesFixtures`
  and `ReviewRelay.Fixtures.Notifications`; everything is written as the system actor.
  """

  require Ash.Query

  alias ReviewRelay.Notifications.Notification
  alias ReviewRelay.{SalesFixtures, Tenancy}

  @doc "Today (UTC) as insights see it."
  def today, do: Date.utc_today()

  @doc "A UTC time `days` days (and `hours` hours) ago."
  def ago(days, hours \\ 0), do: DateTime.add(DateTime.utc_now(), -(days * 24 + hours) * 3600, :second)

  @doc """
  A source that is past its warm-up: connected 10 days ago, first report fetched 10 days ago, 120 days of history,
  with a product of `app`. Attributes override the source columns.
  """
  def ready_source(tenant, app, attrs \\ %{}) do
    source = SalesFixtures.source_fixture(tenant, Map.merge(%{created_at: ago(10)}, Map.new(attrs)))
    SalesFixtures.product_fixture(tenant, source, app)

    SalesFixtures.import_fixture(tenant, source, %{
      period_start: Date.add(today(), -120),
      period_end: Date.add(today(), -120),
      fetched_at: ago(10)
    })

    source
  end

  @doc "A fresh, open, medium-sized non-financial `downloads_drop` (-41.7 %, warning, high confidence)."
  def insight(tenant, app, attrs \\ %{}) do
    SalesFixtures.insight_fixture(
      tenant,
      app,
      Map.merge(
        %{
          kind: "downloads_drop",
          metric: "downloads",
          severity: "warning",
          confidence: "high",
          period_start: Date.add(today(), -6),
          period_end: today(),
          observed_value: Decimal.new("70"),
          baseline_value: Decimal.new("120"),
          change_pct: Decimal.new("-0.4167"),
          sample_size: 200
        },
        Map.new(attrs)
      )
    )
  end

  @doc "A financial `sales_drop` insight (proceeds 1234.56 EUR instead of 2000.00 EUR, -38.3 %)."
  def financial_insight(tenant, app, attrs \\ %{}) do
    insight(
      tenant,
      app,
      Map.merge(
        %{
          kind: "sales_drop",
          metric: "proceeds",
          financial: true,
          currency: "EUR",
          observed_value: Decimal.new("1234.56"),
          baseline_value: Decimal.new("2000.00"),
          change_pct: Decimal.new("-0.3827")
        },
        Map.new(attrs)
      )
    )
  end

  @doc """
  All notifications of a user produced by the sales area, oldest first: `sales_alert`, `source_error` (failing
  imports) and `report` (sales report announcements).
  """
  def alerts_of(tenant, user) do
    user_id = user.id

    Notification
    |> Ash.Query.filter(user_id == ^user_id and type in ["sales_alert", "source_error", "report"])
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant.id))
  end

  @doc "Reloads a record by primary key."
  def reload(tenant, %resource{id: id}), do: Ash.get!(resource, id, Tenancy.system_opts(tenant.id))

  @doc "Marks an insight with attributes (system write)."
  def update!(tenant, record, attrs),
    do: record |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(Tenancy.system_opts(tenant.id))

  @doc "Audit entries of an event."
  def audit(tenant, event) do
    ReviewRelay.Accounts.AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant.id))
  end

  @doc "A user with a role, optionally restricted to apps; thin wrapper for readable tests."
  def user(tenant, role, opts \\ []), do: SalesFixtures.user_with_role(tenant, role, opts)
end

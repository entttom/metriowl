defmodule ReviewRelay.InsightsFixtures do
  @moduledoc "Test data of the Insights area: raw tenant rows (mirrors the SQL fixtures of review-regression-test.ts)."

  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.Repo

  @doc "Runs a SQL statement inside the tenant schema."
  def sql!(tenant, statement, params \\ []) do
    SQL.run(tenant.id, fn -> SQL.rows(Repo.query!(statement, params)) end)
  end

  @doc "Single value of a query inside the tenant schema."
  def value!(tenant, statement, params \\ []) do
    SQL.run(tenant.id, fn -> SQL.scalar(Repo.query!(statement, params)) end)
  end

  @doc "Naive UTC timestamp `days` ago (fractions allowed)."
  def ago(days), do: NaiveDateTime.add(NaiveDateTime.utc_now(), -round(days * 86_400_000), :millisecond)

  @doc "App row with a fixed id."
  def app!(tenant, id, name, attrs \\ %{}) do
    ReviewRelay.Fixtures.app_fixture(tenant, Map.merge(%{id: id, name: name}, attrs))
  end

  @doc "Review row; `at` (naive) sets apple_created_at/created_at/updated_at."
  def review!(tenant, app_id, id, attrs \\ %{}) do
    attrs = Map.new(attrs)
    at = Map.get(attrs, :at, NaiveDateTime.utc_now())

    sql!(
      tenant,
      "INSERT INTO reviews (id,app_id,apple_review_id,rating,title,body,status,app_version,platform,territory,reviewer_nickname,source,published_response_body,apple_created_at,created_at,updated_at) VALUES ($1,$2,$1,$3,$4,$5,$6,$7,$8,$9,$10,'app_store',$11,$12,$13,$14)",
      [
        id,
        app_id,
        Map.get(attrs, :rating, 3),
        Map.get(attrs, :title),
        Map.get(attrs, :body),
        Map.get(attrs, :status, "new"),
        Map.get(attrs, :app_version),
        Map.get(attrs, :platform),
        Map.get(attrs, :territory),
        Map.get(attrs, :reviewer_nickname),
        Map.get(attrs, :published_response_body),
        Map.get(attrs, :apple_created_at, at),
        Map.get(attrs, :created_at, at),
        Map.get(attrs, :updated_at, at)
      ]
    )

    id
  end

  @doc "Label (enabled) with a fixed id."
  def label!(tenant, id, name, slug) do
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO review_labels (id,name,slug,enabled,created_at,updated_at) VALUES ($1,$2,$3,true,$4,$4)",
      [
        id,
        name,
        slug,
        now
      ]
    )

    id
  end

  def assign_label!(tenant, review_id, label_id) do
    sql!(tenant, "INSERT INTO review_label_assignments (id,review_id,label_id,created_at) VALUES ($1,$2,$3,$4)", [
      Ash.UUID.generate(),
      review_id,
      label_id,
      NaiveDateTime.utc_now()
    ])
  end

  @doc "A viewer restricted to the given apps, with its actor."
  def restricted_actor(tenant, app_ids, role \\ "viewer") do
    user = ReviewRelay.Fixtures.user_fixture(tenant, role: role, access_all_apps: false)

    for app_id <- app_ids do
      ReviewRelay.Fixtures.create!(tenant, ReviewRelay.Accounts.UserAppAccess, %{user_id: user.id, app_id: app_id})
    end

    {user, ReviewRelay.Fixtures.actor(tenant, user)}
  end

  @doc "Admin actor of the tenant."
  def admin_actor(tenant) do
    ReviewRelay.Fixtures.actor(tenant, ReviewRelay.TestTenants.admin(tenant))
  end
end

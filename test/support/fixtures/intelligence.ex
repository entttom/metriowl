defmodule ReviewRelay.IntelligenceFixtures do
  @moduledoc "Test data helpers of the intelligence area (system actor writes)."

  import ReviewRelay.Fixtures

  def days_ago(days), do: DateTime.add(DateTime.utc_now(), -round(days * 86_400), :second)

  def label_fixture(tenant, attrs \\ %{}) do
    n = unique()
    attrs = Map.merge(%{name: "Label #{n}", slug: "label-#{n}", enabled: true}, Map.new(attrs))
    {enabled, create_attrs} = Map.pop(attrs, :enabled)
    label = create!(tenant, ReviewRelay.AI.ReviewLabel, create_attrs)

    if enabled == false,
      do:
        label
        |> Ash.Changeset.for_update(:update, %{enabled: false})
        |> Ash.update!(ReviewRelay.Tenancy.system_opts(tenant.id)),
      else: label
  end

  def assign_label(tenant, review, label) do
    create!(tenant, ReviewRelay.Reviews.ReviewLabelAssignment, %{review_id: review.id, label_id: label.id})
  end

  def insight_fixture(tenant, review, attrs \\ %{}) do
    create!(
      tenant,
      ReviewRelay.Insights.ReviewInsight,
      Map.merge(%{review_id: review.id, severity_score: 0, detected_at: DateTime.utc_now()}, Map.new(attrs))
    )
  end

  def incident_fixture(tenant, app, attrs \\ %{}) do
    n = unique()

    create!(
      tenant,
      ReviewRelay.Intelligence.Incident,
      Map.merge(%{app_id: app.id, incident_key: "key-#{n}", title: "Incident #{n}", status: "open"}, Map.new(attrs))
    )
  end

  def known_issue_fixture(tenant, app, attrs \\ %{}) do
    n = unique()

    create!(
      tenant,
      ReviewRelay.Intelligence.KnownIssue,
      Map.merge(
        %{app_id: app.id, title: "Known issue #{n}", status: "investigating", severity: "warning"},
        Map.new(attrs)
      )
    )
  end

  def restricted_user(tenant, app_ids, attrs \\ %{}) do
    user = user_fixture(tenant, Map.merge(%{access_all_apps: false, role: "editor"}, Map.new(attrs)))
    for app_id <- app_ids, do: create!(tenant, ReviewRelay.Accounts.UserAppAccess, %{user_id: user.id, app_id: app_id})
    user
  end

  def admin_actor(tenant), do: actor(tenant, ReviewRelay.TestTenants.admin(tenant))

  @doc "Reads one value with a schemaless query in the tenant schema."
  def sql_one(tenant, query), do: ReviewRelay.Intelligence.Util.one(tenant.id, query)
  def sql_all(tenant, query), do: ReviewRelay.Intelligence.Util.all(tenant.id, query)

  @doc "Replaces another area's contract module for the duration of a test."
  def put_contract(module, fake) do
    key = {ReviewRelay.Intelligence.Util, :contract, module}
    :persistent_term.put(key, fake)
    ExUnit.Callbacks.on_exit(fn -> :persistent_term.erase(key) end)
  end
end

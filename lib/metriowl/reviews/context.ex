defmodule MetriOwl.Reviews.Context do
  @moduledoc """
  Read-only display data of other areas shown in the review workspace tabs (escalations, tickets, translations,
  telemetry, service status, issue links, draft explanations, support hand-offs). Callers must have checked access
  to the review first (`MetriOwl.Reviews.Records.review_and_app/2`); the rows are then read in the tenant as the
  system. Every reader returns `[]`/nil instead of failing when another area changes its data.
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Tenancy

  defp sys(tenant_id), do: Tenancy.system_opts(tenant_id)

  defp safe(fun, default) do
    fun.()
  rescue
    error ->
      Logger.warning("[reviews] context read failed: #{Exception.message(error)}")
      default
  end

  def escalations(tenant_id, review_id) do
    safe(
      fn ->
        MetriOwl.Notifications.ReviewEscalation
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  def get_escalation(tenant_id, id) do
    safe(
      fn -> Ash.get!(MetriOwl.Notifications.ReviewEscalation, id, Tenancy.system_opts(tenant_id, error?: false)) end,
      nil
    )
  end

  def support_integrations(tenant_id, app_id) do
    safe(
      fn ->
        MetriOwl.Settings.SupportIntegration
        |> Ash.Query.filter(app_id == ^app_id and enabled == true)
        |> Ash.Query.sort(name: :asc)
        |> Ash.Query.select([:id, :name])
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  def tickets(tenant_id, review_id) do
    safe(
      fn ->
        MetriOwl.Reviews.ReviewExternalTicket
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.Query.load(integration: [:name])
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  def translations(tenant_id, review_id) do
    safe(
      fn ->
        MetriOwl.AI.ReviewTranslation
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  def telemetry(tenant_id, review_id) do
    safe(
      fn ->
        MetriOwl.Public.ReviewTelemetryCorrelation
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(score: :desc)
        |> Ash.Query.limit(10)
        |> Ash.Query.load(:telemetry_signal)
        |> Ash.read!(sys(tenant_id))
        |> Enum.filter(& &1.telemetry_signal)
      end,
      []
    )
  end

  def service_events(tenant_id, app_id) do
    safe(
      fn ->
        MetriOwl.Settings.ServiceStatusEvent
        |> Ash.Query.filter(
          is_nil(resolved_at) and state != "resolved" and
            exists(integration, enabled == true and (is_nil(app_id) or app_id == ^app_id))
        )
        |> Ash.Query.sort(started_at: :desc)
        |> Ash.Query.load(integration: [:name])
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  def issue_integrations(tenant_id, app_id) do
    safe(
      fn ->
        MetriOwl.Settings.IssueIntegration
        |> Ash.Query.filter(enabled == true and (is_nil(app_id) or app_id == ^app_id))
        |> Ash.Query.sort(name: :asc)
        |> Ash.Query.select([:id, :name, :provider])
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  def issue_links(tenant_id, review_id) do
    safe(
      fn ->
        MetriOwl.Settings.IssueLink
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.Query.load(integration: [:name, :provider])
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  @doc "Draft explanations as `%{draft_id => [%{kind, label, value, source}]}`."
  def explanations(tenant_id, draft_ids) do
    safe(
      fn ->
        MetriOwl.AI.AIDraftExplanation
        |> Ash.Query.filter(draft_id in ^draft_ids)
        |> Ash.read!(sys(tenant_id))
        |> Map.new(fn row -> {row.draft_id, decode_facts(row.facts_json)} end)
      end,
      %{}
    )
  end

  defp decode_facts(json) do
    case Jason.decode(json || "[]") do
      {:ok, %{"facts" => facts}} when is_list(facts) -> Enum.map(facts, &fact/1)
      {:ok, facts} when is_list(facts) -> Enum.map(facts, &fact/1)
      _ -> []
    end
  end

  defp fact(%{} = f), do: %{kind: f["kind"], label: f["label"] || f["kind"], value: f["value"], source: f["source"]}
  defp fact(other), do: %{kind: nil, label: "", value: to_string(other), source: nil}

  def handoffs(tenant_id, review_id) do
    safe(
      fn ->
        MetriOwl.Public.SupportHandoff
        |> Ash.Query.filter(review_id == ^review_id)
        |> Ash.Query.sort(created_at: :desc)
        |> Ash.read!(sys(tenant_id))
        |> Enum.map(&Map.put(&1, :submissions, submissions(tenant_id, &1.id)))
      end,
      []
    )
  end

  def submissions(tenant_id, handoff_id) do
    safe(
      fn ->
        MetriOwl.Public.SupportHandoffSubmission
        |> Ash.Query.filter(handoff_id == ^handoff_id)
        |> Ash.Query.sort(submitted_at: :desc)
        |> Ash.read!(sys(tenant_id))
      end,
      []
    )
  end

  def submission(tenant_id, id) do
    safe(
      fn ->
        MetriOwl.Public.SupportHandoffSubmission
        |> Ash.Query.filter(id == ^id)
        |> Ash.Query.load(:handoff)
        |> Ash.read_one!(sys(tenant_id))
      end,
      nil
    )
  end

  @doc """
  GitHub issue creation is possible when the app has a repository and a token (a PAT on one of its repositories or
  a GitHub App).
  """
  def github_available?(tenant_id, app) do
    repositories = MetriOwl.Reviews.Repositories.list(tenant_id, app.id)

    repositories != [] and
      (Enum.any?(repositories, &(&1.token_encrypted not in [nil, ""])) or
         safe(fn -> Ash.count!(MetriOwl.Settings.GithubAppConfig, sys(tenant_id)) > 0 end, false))
  end

  @doc "GitHub repositories of an app for a target choice: `[%{repo, role, label, is_default}]`, default first."
  def github_repositories(tenant_id, app) do
    tenant_id
    |> MetriOwl.Reviews.Repositories.list(app.id)
    |> Enum.map(&%{repo: &1.repo, role: &1.role, label: &1.label, is_default: &1.is_default})
  end
end

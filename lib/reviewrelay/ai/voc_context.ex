defmodule ReviewRelay.AI.VocContext do
  @moduledoc """
  Voice-of-customer prompt context for drafts (port of `src/lib/voc-context.ts`).

  Known issues, the active outage mode and policy guardrails come from the Intelligence contract
  `ReviewRelay.Intelligence.Context.for_app/2`; the metadata expectations, the review insight and the knowledge-fact
  provenance register are read here (read-only, system actor).

  Expected shape of `for_app/2` (documented in the AI section of PORTING.md):

    * `known_issues` – maps with `title, description, status, severity, affected_versions, fixed_version,
      response_guidance, app_id` and `shared: true` for issues linked to the app via `known_issue_app_links`
      (ordered investigating → in_progress → fixed, then `updated_at` desc)
    * `outage` – `%{title, guidance, sla_hours}` or `nil`
    * `guardrails` – `%{medical_claims, refund_promises, guarantee_promises, liability_admissions,
      pii_publication, custom_rules}` or `nil`
  """

  require Ash.Query

  alias ReviewRelay.Tenancy

  @doc "Full VoC context for a review (empty string when nothing applies)."
  def for_review(tenant_id, review) do
    opts = Tenancy.system_opts(tenant_id)
    context = ReviewRelay.Intelligence.Context.for_app(tenant_id, review.app_id)

    format(%{
      context: context,
      metadata: metadata(review.app_id, opts),
      insight: insight(review.id, opts),
      provenance: provenance(review.app_id, opts)
    })
  end

  @doc """
  Builds the prompt text from already loaded parts: `%{context, metadata, insight, provenance}` (pure function).
  """
  def format(%{context: context} = parts) do
    [
      shared_issues(shared_known_issues(context)),
      outage(get(context, :outage)),
      guardrails(get(context, :guardrails)),
      metadata_text(parts[:metadata]),
      insight_text(parts[:insight]),
      provenance_text(parts[:provenance])
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  # Intelligence delivers the linked issues of other apps as `shared_known_issues`; issues flagged `shared: true`
  # inside `known_issues` are accepted as well.
  defp shared_known_issues(context) do
    Enum.map(get(context, :shared_known_issues) || [], &Map.put(&1, :shared, true)) ++
      (get(context, :known_issues) || [])
  end

  defp shared_issues(issues) do
    case issues |> Enum.filter(&(get(&1, :shared) == true)) |> Enum.take(12) do
      [] ->
        nil

      shared ->
        "Shared known issues (authoritative across linked apps):\n" <>
          Enum.map_join(shared, "\n", fn k ->
            "- #{get(k, :title)}; status=#{get(k, :status)}; severity=#{get(k, :severity)}" <>
              opt("; affected=", get(k, :affected_versions)) <>
              opt("; fixed in=", get(k, :fixed_version)) <>
              opt("; facts=", get(k, :description)) <>
              opt("; guidance=", get(k, :response_guidance))
          end)
    end
  end

  defp outage(nil), do: nil

  defp outage(outage) do
    guidance = present(get(outage, :guidance)) || "Acknowledge the incident without inventing an ETA."

    "Active outage mode (authoritative): #{get(outage, :title)}. #{guidance} Internal SLA #{get(outage, :sla_hours)}h; do not expose internal SLA unless explicitly instructed."
  end

  defp guardrails(nil), do: nil

  defp guardrails(guard) do
    rules =
      [
        truthy(get(guard, :medical_claims)) &&
          "No medical/clinical efficacy or diagnostic claims without explicit authoritative facts.",
        truthy(get(guard, :refund_promises)) && "Do not promise refunds or reimbursements.",
        truthy(get(guard, :guarantee_promises)) && "Do not make guarantee or warranty promises.",
        truthy(get(guard, :liability_admissions)) && "Do not admit legal liability or fault.",
        truthy(get(guard, :pii_publication)) && "Do not publish personal identifiers."
      ]
      |> Enum.filter(&is_binary/1)
      |> Kernel.++(custom_rules(get(guard, :custom_rules)))

    if rules == [], do: nil, else: "Policy guardrails:\n- " <> Enum.join(rules, "\n- ")
  end

  defp custom_rules(nil), do: []

  defp custom_rules(text) do
    text
    |> String.split("\n")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&String.replace(&1, ~r/^forbid:\s*/i, "Forbidden wording: "))
  end

  defp metadata_text(nil), do: nil

  defp metadata_text(meta) do
    [
      present(get(meta, :store_claims)) && "Store claims: #{get(meta, :store_claims)}",
      present(get(meta, :expected_capabilities)) && "Expected capabilities: #{get(meta, :expected_capabilities)}",
      present(get(meta, :unsupported_capabilities)) &&
        "Unsupported capabilities: #{get(meta, :unsupported_capabilities)}"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n")
  end

  defp insight_text(nil), do: nil

  defp insight_text(insight) do
    signals = parse_list(get(insight, :expectation_gap_json)) ++ parse_list(get(insight, :metadata_feedback_json))
    signal_text = if signals == [], do: "", else: ", expectation/metadata signals=#{Enum.join(signals, ", ")}"

    "Review intelligence (signals, not facts): severity=#{get(insight, :severity_score)}/100, churn-risk=#{get(insight, :churn_risk)}/100, billing-sensitive=#{truthy(get(insight, :billing_sensitive))}#{signal_text}. Treat these as routing hints, not product facts."
  end

  defp provenance_text(nil), do: nil
  defp provenance_text(""), do: nil

  defp provenance_text(register) do
    "#{register}\nConfidence policy: facts below 80/100 confidence are supporting context only; do not state them as certain. Stale facts may only be described historically. If the answer depends on uncertain context, explicitly use cautious wording instead of inventing certainty."
  end

  defp metadata(app_id, opts) do
    ReviewRelay.Intelligence.AppMetadataExpectation
    |> Ash.Query.filter(app_id == ^app_id)
    |> Ash.read_one!(opts)
  end

  defp insight(review_id, opts) do
    ReviewRelay.Insights.ReviewInsight
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.read_one!(opts)
  end

  @doc """
  Fact provenance register of an app (`provenanceContextForApp`): up to 40 current/stale knowledge facts of the app
  or global, current first, then confidence and recency. Facts past `expires_at` are listed as stale.
  """
  def provenance(app_id, opts) do
    now = DateTime.utc_now()

    facts =
      ReviewRelay.Insights.KnowledgeFact
      |> Ash.Query.filter((app_id == ^app_id or is_nil(app_id)) and status in ["current", "stale"])
      |> Ash.read!(opts)
      |> Enum.map(fn fact ->
        expired = fact.expires_at && DateTime.compare(fact.expires_at, now) == :lt
        if fact.status == "current" and expired, do: %{fact | status: "stale"}, else: fact
      end)
      |> Enum.sort_by(fn f ->
        {if(f.status == "current", do: 0, else: 1), -(f.confidence || 0), -DateTime.to_unix(f.updated_at, :microsecond)}
      end)
      |> Enum.take(40)

    if facts == [] do
      nil
    else
      "Fact provenance register. Facts marked stale must not be stated as current without qualification:\n" <>
        Enum.map_join(facts, "\n", fn f ->
          source = if present(f.source_id), do: "#{f.source_type}:#{f.source_id}", else: f.source_type
          expires = if f.expires_at, do: "; expires=#{DateTime.to_iso8601(f.expires_at)}", else: ""
          "- [#{f.status}; confidence #{f.confidence}/100; source=#{source}] #{f.fact_key}: #{f.value}#{expires}"
        end)
    end
  end

  @doc """
  Known-issue register of the app itself for drafts (`knownIssueContextForApp`): issues of the app; fixed issues
  only when they list the review's version (or no version information exists). At most 12.
  """
  def known_issue_register(tenant_id, app_id, app_version) do
    tenant_id
    |> ReviewRelay.Intelligence.Context.for_app(app_id)
    |> get(:known_issues)
    |> Kernel.||([])
    |> format_register(app_id, app_version)
  end

  @doc false
  def format_register(issues, app_id, app_version) do
    issues
    |> Enum.filter(fn issue ->
      affected = get(issue, :affected_versions)

      get(issue, :app_id) == app_id and
        (get(issue, :status) != "fixed" or affected in [nil, ""] or app_version in [nil, ""] or
           String.contains?(String.downcase(affected), String.downcase(app_version)))
    end)
    |> Enum.take(12)
    |> case do
      [] ->
        ""

      list ->
        rows =
          Enum.map_join(list, "\n", fn issue ->
            [
              "- #{get(issue, :title)}",
              "status=#{get(issue, :status)}",
              "severity=#{get(issue, :severity)}",
              present(get(issue, :affected_versions)) && "affected versions=#{get(issue, :affected_versions)}",
              present(get(issue, :fixed_version)) && "fixed in=#{get(issue, :fixed_version)}",
              present(get(issue, :description)) && "facts=#{get(issue, :description)}",
              present(get(issue, :response_guidance)) && "response guidance=#{get(issue, :response_guidance)}"
            ]
            |> Enum.filter(&is_binary/1)
            |> Enum.join("; ")
          end)

        "ReviewRelay known-issue register (authoritative factual context; do not infer anything beyond these entries):\n" <>
          rows
    end
  end

  defp get(nil, _key), do: nil
  defp get(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, to_string(key)))

  defp opt(_prefix, value) when value in [nil, ""], do: ""
  defp opt(prefix, value), do: prefix <> to_string(value)

  defp present(value) when value in [nil, "", false], do: nil
  defp present(value), do: value

  defp truthy(value), do: value in [true, 1]

  defp parse_list(nil), do: []

  defp parse_list(raw) do
    case Jason.decode(raw) do
      {:ok, list} when is_list(list) -> Enum.map(list, &to_string/1)
      _ -> []
    end
  end
end

defmodule ReviewRelay.Intelligence.Context do
  @moduledoc """
  Prompt and gate context from product intelligence (owner: Intelligence). Used by AI drafts and the quality gate.

  `for_app/2` returns the documented keys `known_issues`, `outage` and `guardrails` plus ready-made prompt texts
  (`known_issue_context`, `shared_known_issues`, `outage_context`, `guardrail_context`, `voc_guardrail_rules`,
  `metadata_context`) as written by `knownIssueContextForApp`, `activeOutageContext`, `policyGuardrailContext` and
  `vocContextForReview` of the Node.js version.
  """

  import Ecto.Query
  alias ReviewRelay.Intelligence.{ProductIntelligence, Util}

  @doc """
  Known-issue, outage and guardrail context for an app. Option `:app_version` limits fixed known issues to those
  affecting that version.
  """
  def for_app(tenant_id, app_id, opts \\ []) do
    version = opts[:app_version]

    known_issues =
      tenant_id
      |> ProductIntelligence.list_known_issues()
      |> Enum.filter(&(&1.app_id == app_id))
      |> Enum.map(
        &Map.take(&1, [
          :id,
          :title,
          :description,
          :status,
          :severity,
          :affected_versions,
          :fixed_version,
          :response_guidance
        ])
      )

    outage =
      Util.one(
        tenant_id,
        from(o in "outage_modes",
          where: o.app_id == ^app_id and o.status == "active",
          limit: 1,
          select: %{id: o.id, title: o.title, guidance: o.guidance, sla_hours: o.sla_hours, started_at: o.started_at}
        )
      )

    guardrails =
      Util.one(
        tenant_id,
        from(g in "policy_guardrails",
          where: g.app_id == ^app_id,
          select: %{
            medical_claims: g.medical_claims,
            refund_promises: g.refund_promises,
            guarantee_promises: g.guarantee_promises,
            liability_admissions: g.liability_admissions,
            pii_publication: g.pii_publication,
            custom_rules: g.custom_rules
          }
        )
      )

    metadata =
      Util.one(
        tenant_id,
        from(m in "app_metadata_expectations",
          where: m.app_id == ^app_id,
          select: %{
            store_claims: m.store_claims,
            expected_capabilities: m.expected_capabilities,
            unsupported_capabilities: m.unsupported_capabilities
          }
        )
      )

    shared = shared_known_issues(tenant_id, app_id)

    %{
      known_issues: known_issues,
      outage: outage,
      guardrails: guardrails,
      metadata: metadata,
      shared_known_issues: shared,
      known_issue_context: ProductIntelligence.known_issue_context(tenant_id, app_id, version),
      outage_context: outage_context(outage),
      guardrail_context: guardrail_context(guardrails),
      voc_context: voc_context(shared, outage, guardrails, metadata)
    }
  end

  defp shared_known_issues(tenant_id, app_id) do
    Util.all(
      tenant_id,
      from(x in "known_issue_app_links",
        join: k in "known_issues",
        on: k.id == x.known_issue_id,
        where: x.app_id == ^app_id,
        order_by: [
          asc: fragment("CASE ? WHEN 'investigating' THEN 0 WHEN 'in_progress' THEN 1 ELSE 2 END", k.status),
          desc: k.updated_at
        ],
        limit: 12,
        select: %{
          title: k.title,
          description: k.description,
          status: k.status,
          severity: k.severity,
          affected_versions: k.affected_versions,
          fixed_version: k.fixed_version,
          response_guidance: k.response_guidance
        }
      )
    )
  end

  @doc "`Active outage mode: …` prompt line (\"\" without an active outage)."
  def outage_context(nil), do: ""

  def outage_context(outage) do
    "Active outage mode: #{outage.title}. #{outage.guidance || "Acknowledge the incident without inventing ETAs."} SLA #{outage.sla_hours}h."
  end

  @doc "Authoritative guardrail rules for the quality gate (\"\" without saved guardrails)."
  def guardrail_context(nil), do: ""

  def guardrail_context(row) do
    rules =
      [
        row.medical_claims &&
          "Do not make medical or clinical efficacy claims unless explicitly provided as authoritative facts.",
        row.refund_promises && "Do not promise refunds or reimbursement.",
        row.guarantee_promises && "Do not make guarantee or warranty promises.",
        row.liability_admissions && "Do not admit legal liability or fault.",
        row.pii_publication && "Never publish personal identifiers."
      ]
      |> Enum.filter(&is_binary/1)
      |> Kernel.++(custom_lines(row.custom_rules))

    if rules == [], do: "", else: "ReviewRelay policy guardrails (authoritative):\n- " <> Enum.join(rules, "\n- ")
  end

  defp custom_lines(nil), do: []
  defp custom_lines(text), do: text |> String.split("\n") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  # vocContextForReview: shared known issues, outage, guardrails and store metadata as one prompt block.
  defp voc_context(shared, outage, guardrails, metadata) do
    [
      shared_block(shared),
      outage &&
        "Active outage mode (authoritative): #{outage.title}. #{outage.guidance || "Acknowledge the incident without inventing an ETA."} Internal SLA #{outage.sla_hours}h; do not expose internal SLA unless explicitly instructed.",
      guardrail_block(guardrails),
      metadata_block(metadata)
    ]
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.join("\n\n")
  end

  defp shared_block([]), do: nil

  defp shared_block(shared) do
    lines =
      Enum.map(shared, fn k ->
        "- #{k.title}; status=#{k.status}; severity=#{k.severity}" <>
          opt("; affected=", k.affected_versions) <>
          opt("; fixed in=", k.fixed_version) <>
          opt("; facts=", k.description) <> opt("; guidance=", k.response_guidance)
      end)

    "Shared known issues (authoritative across linked apps):\n" <> Enum.join(lines, "\n")
  end

  defp opt(_prefix, value) when value in [nil, ""], do: ""
  defp opt(prefix, value), do: prefix <> value

  defp guardrail_block(nil), do: nil

  defp guardrail_block(g) do
    rules =
      [
        g.medical_claims && "No medical/clinical efficacy or diagnostic claims without explicit authoritative facts.",
        g.refund_promises && "Do not promise refunds or reimbursements.",
        g.guarantee_promises && "Do not make guarantee or warranty promises.",
        g.liability_admissions && "Do not admit legal liability or fault.",
        g.pii_publication && "Do not publish personal identifiers."
      ]
      |> Enum.filter(&is_binary/1)
      |> Kernel.++(Enum.map(custom_lines(g.custom_rules), &String.replace(&1, ~r/^forbid:\s*/i, "Forbidden wording: ")))

    if rules == [], do: nil, else: "Policy guardrails:\n- " <> Enum.join(rules, "\n- ")
  end

  defp metadata_block(nil), do: nil

  defp metadata_block(m) do
    [
      opt("Store claims: ", m.store_claims),
      opt("Expected capabilities: ", m.expected_capabilities),
      opt("Unsupported capabilities: ", m.unsupported_capabilities)
    ]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end
end

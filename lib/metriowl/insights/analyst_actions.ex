defmodule MetriOwl.Insights.AnalystActions do
  @moduledoc """
  Admin actions of the analyst page (former `POST /api/intelligence/analyst`): refresh, facts, simulations and evidence
  share links. Authorisation goes through the Ash policies of the touched resources (admins only); every function
  returns `{:ok, value}` or `{:error, %MetriOwl.UserError{} | :forbidden}`.
  """

  require Ash.Query
  alias MetriOwl.Insights.{EvidenceShares, Governance, KnowledgeFact, KnowledgeGraph, Predictive, ProductAnalyst}

  @doc "Recalculates knowledge graph, predictive intelligence and governance (`intelligence.analyst_refresh`)."
  def refresh(actor) do
    with :ok <- admin(actor) do
      graph = KnowledgeGraph.sync(actor.tenant_id)
      intel = Predictive.run(actor.tenant_id)
      governance = Governance.run(actor.tenant_id)

      MetriOwl.Audit.log(actor.tenant_id, "intelligence.analyst_refresh",
        entity_type: "system",
        entity_id: "analyst",
        actor: actor,
        detail: %{graph: graph, intel: intel, governance: governance}
      )

      {:ok, %{graph: graph, intel: intel, governance: governance}}
    end
  end

  @doc """
  Recalculates insights and reports (`InsightEngine.run/1`, the `insights_run` action of `/analytics`; admins only).
  Returns `{:ok, summary}`.
  """
  def run_insights(actor) do
    with :ok <- admin(actor), do: {:ok, MetriOwl.Insights.InsightEngine.run(actor.tenant_id)}
  end

  @doc "Saves a manual fact with provenance (`knowledge.fact_saved`)."
  def save_fact(actor, params) do
    opts = MetriOwl.Tenancy.opts(actor)

    cond do
      not Ash.can?({KnowledgeFact, :create}, actor, opts) ->
        {:error, :forbidden}

      text(params, "factKey") == "" or text(params, "value") == "" ->
        {:error,
         MetriOwl.UserError.new(
           "Bitte Schlüssel und Wert des Fakts angeben.",
           "Please enter the fact's key and value."
         )}

      true ->
        do_save_fact(actor, params)
    end
  end

  defp do_save_fact(actor, params) do
    raw_confidence = text(params, "confidence")

    confidence =
      case {raw_confidence, Float.parse(raw_confidence)} do
        {"", _} -> 100
        {_, {n, ""}} -> n |> MetriOwl.Insights.SQL.js_round() |> max(0) |> min(100)
        _ -> 100
      end

    id =
      KnowledgeGraph.upsert_fact(actor.tenant_id, %{
        app_id: blank_nil(text(params, "appId")),
        fact_key: text(params, "factKey"),
        value: text(params, "value"),
        source_type: "manual",
        source_id: blank_nil(text(params, "sourceId")) || "manual:#{actor.user_id}",
        confidence: confidence,
        expires_at: blank_nil(text(params, "expiresAt"))
      })

    MetriOwl.Audit.log(actor.tenant_id, "knowledge.fact_saved", entity_type: "fact", entity_id: id, actor: actor)
    {:ok, id}
  end

  @doc "Rejects a fact (policy: tenant admin)."
  def reject_fact(actor, id) do
    opts = MetriOwl.Tenancy.opts(actor)

    case KnowledgeFact |> Ash.Query.filter(id == ^to_string(id || "")) |> Ash.read_one(opts) do
      {:ok, nil} ->
        {:ok, :not_found}

      {:ok, fact} ->
        case fact |> Ash.Changeset.for_update(:reject, %{}) |> Ash.update(opts) do
          {:ok, _} -> {:ok, :rejected}
          {:error, _} -> {:error, :forbidden}
        end

      {:error, _} ->
        {:error, :forbidden}
    end
  end

  @doc "Historical approval-policy simulation from the form fields."
  def policy_simulation(actor, params) do
    with :ok <- admin(actor) do
      input = %{
        app_id: blank_nil(text(params, "appId")),
        min_rating: positive(text(params, "minRating")),
        max_rating: positive(text(params, "maxRating")),
        billing: if(Map.has_key?(params, "billing"), do: yes?(params, "billing"), else: nil),
        churn_min: positive(text(params, "churnMin")),
        severity_min: positive(text(params, "severityMin")),
        require_admin: yes?(params, "requireAdmin"),
        days: positive(text(params, "days")) || 90
      }

      {:ok, ProductAnalyst.simulate_approval_policy(actor, input)}
    end
  end

  @doc "SLA what-if from the form fields."
  def sla_simulation(actor, params) do
    with :ok <- admin(actor) do
      input = %{
        app_id: text(params, "appId"),
        hours: positive(text(params, "hours")) || 24,
        billing_only: yes?(params, "billingOnly"),
        churn_min: positive(text(params, "churnMin")),
        severity_min: positive(text(params, "severityMin")),
        days: positive(text(params, "days")) || 90
      }

      {:ok, ProductAnalyst.simulate_sla(actor, input)}
    end
  end

  @doc "Creates an evidence share link; returns `{:ok, url}`."
  def create_share(actor, params) do
    with :ok <- admin(actor),
         {:ok, share} <-
           EvidenceShares.create(actor, %{
             evidence_pack_id: text(params, "evidencePackId"),
             password: text(params, "password"),
             expires_at: blank_nil(text(params, "expiresAt"))
           }) do
      {:ok, share.url}
    end
  end

  @doc "Revokes all share links of a pack; returns `{:ok, count}`."
  def revoke_shares(actor, params) do
    with :ok <- admin(actor), do: {:ok, EvidenceShares.revoke(actor, text(params, "evidencePackId"))}
  end

  defp admin(actor), do: if(MetriOwl.Actor.admin?(actor), do: :ok, else: {:error, :forbidden})

  defp text(params, key), do: params |> Map.get(key, "") |> to_string() |> String.trim()

  defp yes?(params, key), do: to_string(Map.get(params, key, "")) in ["1", "on", "true"]

  # `Number(text) || null`: 0, empty and invalid values count as "not set".
  defp positive(""), do: nil

  defp positive(value) do
    case Float.parse(value) do
      {n, ""} when n != 0 -> if n == trunc(n), do: trunc(n), else: n
      _ -> nil
    end
  end

  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value
end

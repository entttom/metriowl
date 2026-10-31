defmodule Revadra.Insights.Analyst do
  @moduledoc """
  Product analyst and natural-language review search (owner: Insights). Used by the analyst page and MCP.

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Answers a question. Returns `{:ok, %{answer, evidence, caveats}}`."
  def ask(_tenant_id, _actor, _question), do: {:error, :not_implemented}

  @doc "Natural-language review search. Returns `{:ok, %{plan, reviews}}`."
  def search_reviews(_tenant_id, _actor, _query, _limit \\ 50), do: {:error, :not_implemented}

  @doc "Knowledge graph around an entity, filtered for the actor. Returns `{:ok, graph}` or `{:error, :not_found}`."
  def graph(_tenant_id, _actor, _type, _id, _depth \\ 2), do: {:error, :not_found}

  @doc "Draft quality score used by the quality gate (0–100)."
  def score_draft_quality(_tenant_id, _review, _body), do: nil
end

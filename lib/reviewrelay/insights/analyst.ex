defmodule ReviewRelay.Insights.Analyst do
  @moduledoc """
  Product analyst and natural-language review search (owner: Insights). Used by the analyst page and MCP.

  Every function works on the apps the actor may access (`:all` = every app of the tenant). The actor must belong to
  `tenant_id`; otherwise `{:error, :forbidden}` is returned.
  """

  alias ReviewRelay.Insights.{Advanced, KnowledgeGraph, ProductAnalyst, SQL}

  @doc "Answers a question. Returns `{:ok, %{answer, evidence, caveats}}`."
  def ask(tenant_id, actor, question) do
    with :ok <- same_tenant(tenant_id, actor),
         {:ok, question} <- present(question) do
      result = ProductAnalyst.ask(tenant_id, question, allowed_app_ids(tenant_id, actor), locale(actor), ai_opts(actor))
      {:ok, Map.take(result, [:answer, :evidence, :caveats])}
    end
  end

  @doc "Natural-language review search. Returns `{:ok, %{plan, reviews}}`."
  def search_reviews(tenant_id, actor, query, limit \\ 50) do
    with :ok <- same_tenant(tenant_id, actor),
         {:ok, query} <- present(query) do
      limit = if is_integer(limit), do: limit |> max(1) |> min(500), else: 50
      {:ok, ProductAnalyst.search_reviews(tenant_id, query, allowed_app_ids(tenant_id, actor), limit, ai_opts(actor))}
    end
  end

  @doc """
  Knowledge graph around an entity, filtered for the actor. Returns `{:ok, graph}`, `{:error, :not_found}` or
  `{:error, :forbidden}` (root belongs to an app the actor cannot access). Nodes of inaccessible apps are never
  returned or walked through; `ReviewRelay.Auth.Access.filter_graph_for_actor/2` is applied on top.
  """
  def graph(tenant_id, actor, type, id, depth \\ 2) do
    with :ok <- same_tenant(tenant_id, actor) do
      depth = if is_integer(depth), do: depth, else: 2

      case KnowledgeGraph.graph_for_entity(tenant_id, to_string(type), to_string(id), depth, nil) do
        nil ->
          {:error, :not_found}

        %{root: root} ->
          if root.app_id && not ReviewRelay.Actor.can_access_app?(actor, root.app_id) do
            {:error, :forbidden}
          else
            allowed = if actor.app_ids == :all, do: nil, else: allowed_app_ids(tenant_id, actor)

            tenant_id
            |> KnowledgeGraph.graph_for_entity(to_string(type), to_string(id), depth, allowed)
            |> ReviewRelay.Auth.Access.filter_graph_for_actor(actor)
            |> case do
              nil -> {:error, :not_found}
              graph -> {:ok, graph}
            end
          end
      end
    end
  end

  @doc """
  Draft quality score used by the quality gate (0–100): the brand-voice score of `body` for the review. `body` may be a
  reply text or a draft (`%{id: …, body: …}`); a draft's score is also stored in `draft_quality_scores`. Returns nil
  when the review's app does not exist. Diversity and warnings: `draft_quality/3`.
  """
  def score_draft_quality(tenant_id, review, body) do
    case draft_quality(tenant_id, review, body) do
      %{brand_voice_score: score} -> score
      _ -> nil
    end
  end

  @doc "Full draft quality: `%{brand_voice_score, diversity_score, warnings}` (warnings in German, see `ReviewRelayWeb.IntelI18n`)."
  def draft_quality(tenant_id, review, %{id: draft_id} = draft) when is_binary(draft_id) do
    Advanced.score_draft(tenant_id, draft_id) || Advanced.draft_quality(tenant_id, review, Map.get(draft, :body))
  end

  def draft_quality(tenant_id, review, body) when is_binary(body) or is_nil(body),
    do: Advanced.draft_quality(tenant_id, review, body)

  @doc "Ids of all apps of the tenant the actor may access (`userCanAccessApp` over every app)."
  def allowed_app_ids(tenant_id, actor) do
    import ReviewRelay.Insights.SQL, only: [column: 1]

    ids = SQL.run(tenant_id, fn -> column(ReviewRelay.Repo.query!("SELECT id FROM apps ORDER BY name,id", [])) end)

    case actor.app_ids do
      :all -> if ReviewRelay.Actor.tenant_member?(actor), do: ids, else: []
      list when is_list(list) -> Enum.filter(ids, &(&1 in list))
      _ -> []
    end
  end

  defp same_tenant(tenant_id, %ReviewRelay.Actor{tenant_id: tenant_id} = actor) when is_binary(tenant_id) do
    if ReviewRelay.Actor.tenant_member?(actor), do: :ok, else: {:error, :forbidden}
  end

  defp same_tenant(_tenant_id, _actor), do: {:error, :forbidden}

  defp present(text) when is_binary(text) do
    case String.trim(text) do
      "" -> {:error, :empty}
      trimmed -> {:ok, trimmed}
    end
  end

  defp present(_), do: {:error, :empty}

  defp locale(%ReviewRelay.Actor{user: %{locale: locale}}) when locale in ["de", "en"], do: locale
  defp locale(_), do: "de"

  defp ai_opts(actor), do: [user_id: actor.user_id]
end

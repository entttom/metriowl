defmodule MetriOwl.Intelligence.FeatureRequests do
  @moduledoc """
  Feature requests (port of `src/lib/feedback/feature-requests.ts`): reviews labelled `feature-request` are clustered
  per app by Jaccard similarity (≥0.24) of their word tokens; GitHub issue creation and state sync.
  """

  import Ecto.Query
  require Ash.Query
  require MetriOwl.Intelligence.Util

  alias MetriOwl.Intelligence.{Apps, FeatureRequest, GitHub, ProductIntelligence, Stopwords, Util}
  alias MetriOwl.UserError

  @statuses ~w(requested planned in_progress shipped)

  @doc "Unlinked feature-request reviews clustered per worker cycle (oldest first)."
  def detection_per_run, do: 500

  defp stopwords, do: Stopwords.with(["wäre", "könnte", "kann", "please", "would", "could"])

  @doc "Token set of a text (first 40 tokens, ≥3 characters, without stopwords)."
  def text_tokens(text), do: text |> Util.words(stopwords()) |> Enum.take(40) |> MapSet.new()

  defp request_key(tokens) do
    case tokens |> Enum.sort() |> Enum.take(7) |> Enum.join("-") |> String.slice(0, 140) do
      "" -> Util.uuid()
      key -> key
    end
  end

  defp request_title(title, body) do
    value = (Util.clean(title) || Util.clean(body) || "Feature-Wunsch") |> String.replace(~r/\s+/u, " ")

    case value |> String.trim() |> String.slice(0, 140) do
      "" -> "Feature-Wunsch"
      title -> title
    end
  end

  @doc "Feature requests (requested, planned, in progress, shipped; by review count), filtered by app access."
  def list(tenant_id, actor \\ nil) do
    FeatureRequest
    |> Ash.Query.sort(review_count: :desc, updated_at: :desc)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
    |> Enum.sort_by(&status_rank(&1.status))
  end

  defp status_rank("requested"), do: 0
  defp status_rank("planned"), do: 1
  defp status_rank("in_progress"), do: 2
  defp status_rank(_), do: 3

  @doc "Clusters unlinked feature-request reviews. Returns `%{created, linked}`."
  def detect(tenant_id) do
    reviews =
      Util.all(
        tenant_id,
        from(r in "reviews",
          join: a in "review_label_assignments",
          on: a.review_id == r.id,
          join: l in "review_labels",
          on: l.id == a.label_id,
          left_join: frr in "feature_request_reviews",
          on: frr.review_id == r.id,
          where: l.slug == "feature-request" and l.enabled == true and is_nil(frr.review_id),
          order_by: [asc: Util.effective_at(r)],
          limit: ^detection_per_run(),
          select: %{id: r.id, app_id: r.app_id, title: r.title, body: r.body}
        )
      )

    open =
      tenant_id
      |> list()
      |> Enum.reject(&(&1.status == "shipped"))
      |> Enum.map(&{&1, text_tokens("#{&1.title} #{&1.summary || ""}")})

    {_open, result} =
      Enum.reduce(reviews, {open, %{created: 0, linked: 0}}, fn review, {open, acc} ->
        {request_id, open, created?} = link_target(tenant_id, review, open)
        link(tenant_id, request_id, review.id)
        {open, %{acc | created: acc.created + if(created?, do: 1, else: 0), linked: acc.linked + 1}}
      end)

    result
  end

  defp link_target(tenant_id, review, open) do
    source = String.trim("#{review.title || ""} #{review.body || ""}")
    tokens = text_tokens(source)

    {best, score} =
      open
      |> Enum.filter(fn {item, _} -> item.app_id == review.app_id end)
      |> Enum.reduce({nil, 0.0}, fn {item, item_tokens}, {best, best_score} ->
        score = Util.jaccard(tokens, item_tokens)
        if score > best_score, do: {item, score}, else: {best, best_score}
      end)

    if best && score >= 0.24 do
      {best.id, open, false}
    else
      key = request_key(tokens)

      existing =
        FeatureRequest
        |> Ash.Query.filter(app_id == ^review.app_id and request_key == ^key and status != "shipped")
        |> Ash.Query.limit(1)
        |> Ash.read_one!(Util.system(tenant_id))

      if existing do
        {existing.id, open, false}
      else
        title = request_title(review.title, review.body)
        summary = source |> Util.clean() |> then(&(&1 && String.slice(&1, 0, 1200)))

        request =
          FeatureRequest
          |> Ash.Changeset.for_create(:create, %{
            app_id: review.app_id,
            request_key: key,
            title: title,
            summary: summary,
            status: "requested",
            review_count: 0
          })
          |> Ash.create!(Util.system(tenant_id))

        Util.audit(tenant_id, "feature_request.detected",
          entity_type: "feature_request",
          entity_id: request.id,
          actor: "worker",
          detail: %{appId: review.app_id}
        )

        {request.id, open ++ [{request, text_tokens("#{title} #{summary || ""}")}], true}
      end
    end
  end

  defp link(tenant_id, request_id, review_id) do
    now = Util.now()

    Util.insert_ignore(tenant_id, "feature_request_reviews", [
      %{id: Util.uuid(), feature_request_id: request_id, review_id: review_id, created_at: now}
    ])

    count =
      Util.one(
        tenant_id,
        from(x in "feature_request_reviews", where: x.feature_request_id == ^request_id, select: count())
      )

    Util.update_all(tenant_id, from(f in "feature_requests", where: f.id == ^request_id),
      review_count: count,
      updated_at: now
    )
  end

  @doc "Feature request by id if visible to the actor."
  def get(tenant_id, id, actor \\ nil) do
    case is_binary(id) && Ash.get(FeatureRequest, id, Util.ash_opts(tenant_id, actor) ++ [not_found_error?: false]) do
      {:ok, %FeatureRequest{} = row} -> {:ok, row}
      _ -> {:error, UserError.new("Feature-Wunsch nicht gefunden.", "Feature request not found.")}
    end
  end

  @doc "Updates title/summary/status. Missing keys keep their value. Returns `:ok`."
  def update(tenant_id, id, attrs, actor) do
    with {:ok, row} <- get(tenant_id, id, actor) do
      status = if attrs[:status] in @statuses, do: attrs[:status], else: row.status
      now = Util.now()

      changes = %{
        title: Util.clean(attrs[:title]) || row.title,
        summary: if(Map.has_key?(attrs, :summary), do: Util.clean(attrs[:summary]), else: row.summary),
        status: status,
        shipped_at: if(status == "shipped", do: row.shipped_at || now)
      }

      with {:ok, _} <- row |> Ash.Changeset.for_update(:update, changes) |> Ash.update(Util.ash_opts(tenant_id, actor)) do
        Util.audit(tenant_id, "feature_request.updated",
          entity_type: "feature_request",
          entity_id: row.id,
          actor: actor,
          detail: %{status: status}
        )

        :ok
      end
    end
  end

  @doc """
  Creates (once) a GitHub issue for a feature request in `repository` (one of the app's repositories; nil means the
  app's default). Returns `{:ok, %{number, html_url, repo}}`.
  """
  def create_github_issue(tenant_id, id, actor, repository \\ nil) do
    with {:ok, item} <- get(tenant_id, id, actor) do
      if item.github_issue_number do
        {:ok, %{number: item.github_issue_number, html_url: item.github_issue_url, repo: item.github_repo}}
      else
        do_create_github_issue(tenant_id, item, actor, repository)
      end
    end
  end

  defp do_create_github_issue(tenant_id, item, actor, repository) do
    with {:ok, app} <- Apps.fetch(tenant_id, item.app_id),
         {:ok, repo} <- GitHub.target(tenant_id, app, repository),
         {:ok, %{"number" => number, "html_url" => url} = result} <-
           GitHub.request(tenant_id, app, repo, :post, "/issues", issue_payload(tenant_id, item, app), "2022-11-28") do
      item
      |> Ash.Changeset.for_update(:update, %{
        github_repo: repo,
        github_issue_number: number,
        github_issue_url: url,
        github_state: result["state"] || "open"
      })
      |> Ash.update!(Util.ash_opts(tenant_id, actor))

      Util.audit(tenant_id, "feature_request.github_issue_created",
        entity_type: "feature_request",
        entity_id: item.id,
        actor: actor,
        detail: %{issueNumber: number, repo: repo}
      )

      {:ok, %{number: number, html_url: url, repo: repo}}
    else
      {:ok, _} -> {:error, UserError.new("GitHub-Antwort unvollständig.", "Incomplete GitHub response.")}
      error -> error
    end
  end

  defp issue_payload(tenant_id, item, app) do
    reviews =
      Util.all(
        tenant_id,
        from(frr in "feature_request_reviews",
          join: r in "reviews",
          on: r.id == frr.review_id,
          where: frr.feature_request_id == ^item.id,
          order_by: [desc: Util.effective_at(r)],
          limit: 20,
          select: %{rating: r.rating, title: r.title, body: r.body, territory: r.territory}
        )
      )

    body =
      [
        "App: #{app.name}",
        "Review count: #{item.review_count}",
        item.summary || "",
        "Representative reviews:"
        | Enum.map(reviews, &ProductIntelligence.review_line/1)
      ]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n\n")

    %{title: String.slice("[MetriOwl Feature] #{item.title}", 0, 220), body: body}
  end

  @doc """
  Syncs the GitHub state of linked feature requests: active ones every 5 minutes (by `updated_at`), closed issues of
  shipped requests every 6 hours and not at all 30 days after shipping. Returns `%{checked, changed, failed}`.
  """
  def sync_github_states(tenant_id) do
    now_ms = System.system_time(:millisecond)

    tenant_id
    |> list()
    |> Enum.filter(&due?(&1, now_ms))
    |> Enum.reduce(%{checked: 0, changed: 0, failed: 0}, fn item, acc -> sync_one(tenant_id, item, acc) end)
  end

  defp due?(%{github_issue_number: nil}, _now), do: false

  defp due?(item, now) do
    terminal = item.github_state == "closed" and item.status == "shipped"
    shipped_ms = item.shipped_at && DateTime.to_unix(item.shipped_at, :millisecond)

    if (terminal and shipped_ms) && now - shipped_ms > 30 * 86_400_000 do
      false
    else
      DateTime.to_unix(item.updated_at, :millisecond) <= if(terminal, do: now - 6 * 3_600_000, else: now - 300_000)
    end
  end

  defp sync_one(tenant_id, item, acc) do
    with app when not is_nil(app) <- Apps.get(tenant_id, item.app_id),
         {:ok, repo} <- GitHub.stored_target(tenant_id, app, item),
         {:ok, %{"state" => state} = issue} when state in ["open", "closed"] <-
           GitHub.request(tenant_id, app, repo, :get, "/issues/#{item.github_issue_number}", nil, "2022-11-28") do
      changed? = item.github_state != nil and item.github_state != state

      if changed? do
        Util.audit(tenant_id, "feature_request.github_state_changed",
          entity_type: "feature_request",
          entity_id: item.id,
          actor: "worker",
          detail: %{from: item.github_state, to: state}
        )
      end

      item
      |> Ash.Changeset.for_update(:update, %{
        github_repo: repo,
        github_state: state,
        github_issue_url: issue["html_url"] || item.github_issue_url
      })
      |> Ash.update!(Util.system(tenant_id))

      %{acc | checked: acc.checked + 1, changed: acc.changed + if(changed?, do: 1, else: 0)}
    else
      nil ->
        mark_github_checked(tenant_id, item)
        acc

      _ ->
        mark_github_checked(tenant_id, item)
        %{acc | failed: acc.failed + 1}
    end
  end

  # `updated_at` is the sync cadence (a successful check touches it too): a failing check waits for the next slot
  # instead of calling GitHub again on every worker pass.
  defp mark_github_checked(tenant_id, item),
    do: Util.update_all(tenant_id, from(f in "feature_requests", where: f.id == ^item.id), updated_at: Util.now())
end

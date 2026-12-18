defmodule MetriOwl.Notifications.Escalations do
  @moduledoc """
  Review escalations (owner: Notifications, port of src/lib/escalations.ts).

  Creating an escalation stores it (`kind` support|development), optionally mails the app's support address and
  creates a GitHub issue in one of the app's repositories (REST API 2026-03-10 with the token from
  `MetriOwl.Settings.Integrations.github_token/4`; the repository from `MetriOwl.Reviews.Repositories.resolve/3`),
  records the delivery results on the row, notifies the other admins of the app and writes `review.escalated`.
  Delivery problems do not fail the escalation; they are returned in `delivery_errors` (German, as in the TS app).
  """

  import Ecto.Query, only: [from: 2]

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Notifications.{Core, Data, Ext, Mailer, ReviewEscalation}

  @doc """
  Creates an escalation. `review` is a review struct or id, `kind` "support" | "development", `note` text or nil.
  Options (keyword list as 6th argument): `send_support_email: true`, `create_github_issue: true`,
  `github_repository: "owner/name"` (one of the app's repositories; default: the app's default repository).
  Returns `{:ok, %{escalation, support_email_sent_at, github_issue_number, github_issue_url, github_repo,
  delivery_errors}}`.
  """
  def create(tenant_id, actor, review, kind, note, opts \\ [])

  def create(tenant_id, %Actor{} = actor, review, kind, note, opts) when kind in ["support", "development"] do
    review = if is_binary(review), do: Data.review(tenant_id, review), else: review
    app = review && Data.app(tenant_id, review.app_id)
    creator = actor.user || Data.user(tenant_id, actor.user_id)
    note = note |> to_string() |> String.trim() |> then(&if(&1 == "", do: nil, else: &1))

    cond do
      is_nil(review) ->
        {:error, UserError.new("Review nicht gefunden.", "Review not found.")}

      is_nil(app) ->
        {:error, UserError.new("App nicht gefunden.", "App not found.")}

      true ->
        with {:ok, escalation} <-
               ReviewEscalation
               |> Ash.Changeset.for_create(:open, %{
                 review_id: review.id,
                 kind: kind,
                 note: note,
                 created_by_user_id: actor.user_id
               })
               |> Ash.create(Tenancy.opts(actor)) do
          {mail_at, errors} = maybe_mail(tenant_id, opts, app, review, note, creator)
          {issue, errors} = maybe_issue(tenant_id, opts, app, review, note, creator, errors)

          escalation =
            Data.update!(tenant_id, escalation, %{
              support_email_sent_at: mail_at,
              github_repo: issue && issue["repo"],
              github_issue_number: issue && issue["number"],
              github_issue_url: issue && issue["html_url"]
            })

          notify_admins(tenant_id, app, review, kind, note, creator)

          MetriOwl.Audit.log(tenant_id, "review.escalated",
            entity_type: "review",
            entity_id: review.id,
            actor: actor,
            detail: %{
              escalationId: escalation.id,
              kind: kind,
              supportEmailSent: mail_at != nil,
              githubIssueNumber: escalation.github_issue_number,
              githubRepo: escalation.github_repo,
              deliveryErrors: errors
            }
          )

          {:ok,
           %{
             escalation: escalation,
             id: escalation.id,
             support_email_sent_at: mail_at,
             github_issue_number: escalation.github_issue_number,
             github_issue_url: escalation.github_issue_url,
             github_repo: escalation.github_repo,
             delivery_errors: errors
           }}
        end
    end
  end

  def create(_tenant_id, _actor, _review, _kind, _note, _opts),
    do: {:error, UserError.new("Ungültige Eskalationsart.", "Invalid escalation kind.")}

  defp maybe_mail(tenant_id, opts, app, review, note, creator) do
    cond do
      not Keyword.get(opts, :send_support_email, false) ->
        {nil, []}

      app.support_email in [nil, ""] ->
        {nil, ["Keine Support-E-Mail für diese App konfiguriert."]}

      true ->
        case Mailer.deliver(tenant_id, %{
               to: app.support_email,
               subject: "[MetriOwl] #{review.rating}★ Review eskaliert – #{app.name}",
               text: text(tenant_id, review, app, note, creator)
             }) do
          :ok -> {Data.now(), []}
          {:error, error} -> {nil, ["Support-Mail: " <> Mailer.error_text(error)]}
        end
    end
  end

  defp maybe_issue(tenant_id, opts, app, review, note, creator, errors) do
    if Keyword.get(opts, :create_github_issue, false) do
      case github_issue(tenant_id, app, Keyword.get(opts, :github_repository), review, note, creator) do
        {:ok, issue} -> {issue, errors}
        {:error, message} -> {nil, errors ++ ["GitHub-Issue: " <> message]}
      end
    else
      {nil, errors}
    end
  end

  defp github_issue(tenant_id, app, requested, review, note, creator) do
    with {:ok, repo} <- MetriOwl.Reviews.Repositories.resolve(tenant_id, app.id, requested),
         [owner, name] = String.split(repo, "/"),
         {:ok, token} <- Ext.call(MetriOwl.Settings.Integrations, :github_token, [tenant_id, owner, name, app.id]) do
      title =
        "[MetriOwl] #{review.rating}★ #{review.title || review.body || "App Store Review"}" |> String.slice(0, 220)

      case MetriOwl.ExternalHTTP.vendor_request(:post, "https://api.github.com/repos/#{repo}/issues",
             headers: [
               {"authorization", "Bearer #{token}"},
               {"accept", "application/vnd.github+json"},
               {"x-github-api-version", "2026-03-10"},
               {"user-agent", "MetriOwl"}
             ],
             json: %{title: title, body: text(tenant_id, review, app, note, creator)},
             label: "GitHub"
           ) do
        {:ok, %{status: status, body: body}} when status in 200..299 ->
          case Jason.decode(body) do
            {:ok, %{"number" => _} = issue} -> {:ok, Map.put(issue, "repo", repo)}
            _ -> {:error, "GitHub #{status}: ungültige Antwort"}
          end

        {:ok, %{status: status} = response} ->
          {:error, "GitHub #{status}: " <> MetriOwl.ExternalHTTP.upstream_error_detail(response)}

        {:error, error} ->
          {:error, UserError.localized(error, "de")}
      end
    else
      {:error, %UserError{} = error} -> {:error, UserError.localized(error, "de")}
      {:error, _} -> {:error, "Für dieses Repository ist kein GitHub-Zugang eingerichtet."}
    end
  end

  defp notify_admins(tenant_id, app, review, kind, note, creator) do
    label = if kind == "support", do: "Support", else: "Entwicklung"
    suffix = if note, do: " #{note}", else: ""

    for admin <- Data.admins_for_app(tenant_id, app.id), admin.id != creator.id do
      Core.notify_user(tenant_id, admin.id, "escalation",
        title: "#{label}-Eskalation: #{app.name}",
        body: "#{creator.display_name} hat einen #{review.rating}★ Review eskaliert.#{suffix}",
        review_id: review.id,
        app_id: app.id,
        rating: review.rating
      )
    end
  end

  @doc "Plain-text escalation body (support mail and GitHub issue)."
  def text(tenant_id, review, app, note, creator) do
    labels = labels(tenant_id, review.id)
    url = Mailer.review_url(tenant_id, review.id)

    [
      "App: #{app.name}",
      present(app.bundle_id, &"Bundle ID: #{&1}"),
      present(review.app_version, fn v ->
        "App-Version: #{v}" <> if(present?(review.platform), do: " (#{review.platform})", else: "")
      end),
      "Bewertung: #{review.rating}/5",
      present(review.territory, &"Land/Region: #{&1}"),
      present(review.reviewer_nickname, &"Reviewer: #{&1}"),
      present(review.title, &"Titel: #{&1}"),
      "Review: #{if present?(review.body), do: review.body, else: "(kein Bewertungstext)"}",
      if(labels != [], do: "Labels: #{Enum.join(labels, ", ")}"),
      "Eskaliert von: #{creator.display_name}",
      note && "Interne Notiz:\n#{note}",
      url && "MetriOwl: #{url}"
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n\n")
  end

  defp labels(tenant_id, review_id) do
    MetriOwl.Repo.all(
      from(a in "review_label_assignments",
        join: l in "review_labels",
        on: l.id == a.label_id,
        where: a.review_id == ^review_id,
        select: l.name
      ),
      prefix: Tenancy.prefix(tenant_id)
    )
  end

  defp present(value, fun), do: if(present?(value), do: fun.(value))
  defp present?(value), do: is_binary(value) and value != ""

  @doc "Resolves an escalation (idempotent). Returns `{:ok, escalation}`."
  def resolve(tenant_id, %Actor{} = actor, escalation_id) do
    case Data.get(ReviewEscalation, tenant_id, escalation_id) do
      nil ->
        {:error, UserError.new("Eskalation nicht gefunden.", "Escalation not found.")}

      %{status: "resolved"} = escalation ->
        {:ok, escalation}

      escalation ->
        with {:ok, resolved} <-
               escalation
               |> Ash.Changeset.for_update(:resolve, %{resolved_by_user_id: actor.user_id})
               |> Ash.update(Tenancy.opts(actor)) do
          MetriOwl.Audit.log(tenant_id, "review.escalation_resolved",
            entity_type: "review",
            entity_id: escalation.review_id,
            actor: actor,
            detail: %{escalationId: escalation.id}
          )

          {:ok, resolved}
        end
    end
  end
end

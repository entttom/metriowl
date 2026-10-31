defmodule ReviewRelay.Reviews.DetailRequests do
  @moduledoc """
  Follow-up questions for missing details (`src/lib/detail-requests.ts`): a heuristic picks the most useful missing
  field and writes the question (German for de/AT/DE/CH reviews, otherwise English) as a draft plus a
  `review_detail_requests` row; the review becomes `draft_ready`.
  """

  require Ash.Query

  alias ReviewRelay.Reviews.{Collaboration, Records, ReviewDetailRequest, ReviewDraft}
  alias ReviewRelay.Tenancy

  @doc "Field and question for a review (`%{field, question}`)."
  def choose_question(review) do
    text = String.downcase("#{review.title || ""} #{review.body || ""}")
    lang = String.downcase(to_string(review.detected_language || review.source_locale || ""))
    de = String.starts_with?(lang, "de") or String.upcase(to_string(review.territory || "")) in ["AT", "DE", "CH"]
    pick = fn german, english -> if de, do: german, else: english end

    cond do
      review.app_version in [nil, ""] ->
        %{
          field: "app_version",
          question:
            pick.(
              "Danke für dein Feedback. Welche App-Version verwendest du aktuell?",
              "Thanks for your feedback. Which app version are you currently using?"
            )
        }

      Regex.match?(~r/absturz|crash|stürzt|friert|freeze/u, text) ->
        %{
          field: "device_os",
          question:
            pick.(
              "Danke für den Hinweis. Auf welchem Gerät und mit welcher Betriebssystem-Version tritt der Absturz auf?",
              "Thanks for the report. Which device and operating-system version does the crash occur on?"
            )
        }

      Regex.match?(~r/login|anmeld|sign.?in|account|konto/u, text) ->
        %{
          field: "error_message",
          question:
            pick.(
              "Danke für den Hinweis. Welche genaue Fehlermeldung wird bei der Anmeldung angezeigt? Bitte keine Zugangsdaten mitsenden.",
              "Thanks for the report. What exact error message appears when you sign in? Please do not send credentials."
            )
        }

      Regex.match?(~r/langsam|slow|performance|ruckel|lag/u, text) ->
        %{
          field: "device_os",
          question:
            pick.(
              "Danke für dein Feedback. Auf welchem Gerät und mit welcher Betriebssystem-Version bemerkst du das Verhalten?",
              "Thanks for your feedback. Which device and operating-system version are you using when this happens?"
            )
        }

      String.length(String.trim(review.body || "")) < 50 ->
        %{
          field: "steps",
          question:
            pick.(
              "Danke für dein Feedback. Welche Schritte führst du unmittelbar vor dem Problem aus, und was passiert dann genau?",
              "Thanks for your feedback. What steps do you take immediately before the problem, and what happens next?"
            )
        }

      true ->
        %{
          field: "reproduction",
          question:
            pick.(
              "Danke für die Rückmeldung. Kannst du uns kurz beschreiben, wie sich das Problem zuverlässig nachstellen lässt?",
              "Thanks for the feedback. Could you briefly describe how we can reliably reproduce the problem?"
            )
        }
    end
  end

  @doc "Creates the follow-up draft and request in one transaction."
  def create(tenant_id, review, user_id) do
    suggestion = choose_question(review)
    version = Collaboration.next_draft_version(tenant_id, review.id)

    {:ok, {draft, request}} =
      ReviewRelay.Repo.transaction(fn ->
        draft =
          Records.create!(tenant_id, ReviewDraft, %{
            review_id: review.id,
            body: suggestion.question,
            status: "draft",
            version_number: version,
            source: "manual_web",
            created_by_user_id: user_id
          })

        request =
          Records.create!(tenant_id, ReviewDetailRequest, %{
            review_id: review.id,
            draft_id: draft.id,
            question: suggestion.question,
            missing_field: suggestion.field,
            state: "drafted",
            created_by_user_id: user_id
          })

        {:ok, _} = Records.bump_version(tenant_id, review.id, %{status: "draft_ready"})
        {draft, request}
      end)

    %{
      request_id: request.id,
      draft_id: draft.id,
      question: suggestion.question,
      missing_field: suggestion.field,
      version_number: version
    }
  end

  def for_review(tenant_id, review_id) do
    ReviewDetailRequest
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc "Marks the latest open request (drafted/published) as answered."
  def mark_answered(tenant_id, review_id) do
    ReviewDetailRequest
    |> Ash.Query.filter(review_id == ^review_id and state in ["drafted", "published"])
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
    |> case do
      nil -> :ok
      request -> Records.update!(tenant_id, request, %{state: "answered"}) && :ok
    end
  end
end

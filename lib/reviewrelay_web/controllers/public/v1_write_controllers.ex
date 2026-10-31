defmodule ReviewRelayWeb.API.V1.NotesController do
  @moduledoc """
  `POST /api/v1/reviews/:id/notes` (scope `notes:write`). JSON `{body}` (≤ 10 000 characters, request ≤ 20 000
  bytes). Viewers get 403 "Viewer accounts cannot add notes."; success is 201 `{data: {id, reviewId, body,
  createdAt}}` with the audit event `review.note_added` (actor `api:<tokenId>`).
  """
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  alias ReviewRelay.Actor
  alias ReviewRelay.Public.API

  @scope "notes:write"

  def create(conn, %{"id" => id}) do
    with {:auth, {:ok, actor}} <- {:auth, authenticate(conn, @scope)},
         {:review, %{} = review} <- {:review, API.find_review(actor, id)},
         {:access, true} <- {:access, Actor.can_access_app?(actor, review.app_id)},
         {:editor, true} <- {:editor, Actor.editor?(actor)},
         {:type, true} <- {:type, String.contains?(content_type(conn), "application/json")},
         {:length, true} <- {:length, content_length(conn) <= 20_000},
         {:json, {:ok, input, conn}} <- {:json, json_body(conn, 20_000)},
         text = input |> body_field() |> String.trim(),
         {:body, true} <- {:body, text != ""},
         {:long, true} <- {:long, String.length(text) <= 10_000} do
      note = API.add_note!(actor, review, text, "api:#{actor.token_id}")

      json_resp(conn, 201, %{
        data: %{id: note.id, reviewId: review.id, body: text, createdAt: DateTime.to_iso8601(note.created_at)}
      })
    else
      {:auth, _} -> unauthorized(conn, @scope)
      {:review, _} -> json_resp(conn, 404, %{error: "not_found"})
      {:access, _} -> json_resp(conn, 403, %{error: "forbidden"})
      {:editor, _} -> json_resp(conn, 403, %{error: "forbidden", detail: "Viewer accounts cannot add notes."})
      {:type, _} -> json_resp(conn, 415, %{error: "content_type_required"})
      {:length, _} -> json_resp(conn, 413, %{error: "payload_too_large"})
      {:json, {:error, :too_large, conn}} -> json_resp(conn, 413, %{error: "payload_too_large"})
      {:json, {:error, _, conn}} -> json_resp(conn, 400, %{error: "invalid_json"})
      {:body, _} -> json_resp(conn, 400, %{error: "body_required"})
      {:long, _} -> json_resp(conn, 400, %{error: "body_too_long"})
    end
  end

  @doc false
  def body_field(%{"body" => body}) when is_binary(body), do: body
  def body_field(%{"body" => body}) when body in [nil, false, 0, ""], do: ""
  def body_field(%{"body" => body}) when is_number(body) or is_boolean(body), do: to_string(body)
  def body_field(%{"body" => body}) when is_map(body) or is_list(body), do: Jason.encode!(body)
  def body_field(_), do: ""
end

defmodule ReviewRelayWeb.API.V1.ResponsesController do
  @moduledoc """
  `POST /api/v1/reviews/:id/responses` (scope `reviews:publish`, token user must be an admin). JSON
  `{body, acknowledgeWarning?, overrideBlock?, overrideReason?}`; request ≤ 32 000 bytes, body ≤
  `app.response_max_chars || 5970`.

  The quality gate runs before a draft is stored: 409 `quality_gate_warning` (repeat with `acknowledgeWarning`)
  or `quality_gate_blocked` (needs `overrideBlock` and a reason of ≥ 8 characters). Then a draft (source "api",
  instruction "public-api") is created and published; 201 with the result, 502 `publish_failed` when the store
  rejects it. Audit: `review.quality_gate_overridden`, `review.api_published`, `review.api_publish_failed`.
  """
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  require Ash.Query
  alias ReviewRelay.Actor
  alias ReviewRelay.Public.{API, Contracts}
  alias ReviewRelay.Reviews.{QualityGateResult, Review, ReviewDraft}
  alias ReviewRelay.Tenancy

  @scope "reviews:publish"

  def create(conn, %{"id" => id}) do
    with {:auth, {:ok, actor}} <- {:auth, authenticate(conn, @scope)},
         {:admin, true} <- {:admin, Actor.admin?(actor)},
         {:review, %Review{} = review} <- {:review, API.find_review(actor, id)},
         app = API.find_app(actor, review.app_id),
         {:access, true} <- {:access, not is_nil(app) and Actor.can_access_app?(actor, app.id)},
         {:type, true} <- {:type, String.contains?(content_type(conn), "application/json")},
         {:length, true} <- {:length, content_length(conn) <= 32_000},
         {:json, {:ok, input, conn}} <- {:json, json_body(conn, 32_000)},
         input = if(is_map(input), do: input, else: %{}),
         body = input |> ReviewRelayWeb.API.V1.NotesController.body_field() |> String.trim(),
         max_chars = app.response_max_chars || 5970,
         {:body, true} <- {:body, body != ""},
         {:long, true, _} <- {:long, String.length(body) <= max_chars, max_chars} do
      publish(conn, actor, review, body, input)
    else
      {:auth, _} -> unauthorized(conn, @scope)
      {:admin, _} -> json_resp(conn, 403, %{error: "forbidden", detail: "Publish tokens must belong to an admin user."})
      {:review, _} -> json_resp(conn, 404, %{error: "not_found"})
      {:access, _} -> json_resp(conn, 403, %{error: "forbidden"})
      {:type, _} -> json_resp(conn, 415, %{error: "content_type_required"})
      {:length, _} -> json_resp(conn, 413, %{error: "payload_too_large"})
      {:json, {:error, :too_large, conn}} -> json_resp(conn, 413, %{error: "payload_too_large"})
      {:json, {:error, _, conn}} -> json_resp(conn, 400, %{error: "invalid_json"})
      {:body, _} -> json_resp(conn, 400, %{error: "body_required"})
      {:long, false, max_chars} -> json_resp(conn, 400, %{error: "body_too_long", maxChars: max_chars})
    end
  end

  defp publish(conn, actor, review, body, input) do
    tenant_id = actor.tenant_id
    label = "api:#{actor.token_id}"

    {:ok, gate} =
      Contracts.quality_gate().run(tenant_id, review, %{id: nil, review_id: review.id, body: body}, actor: label)

    gate_status = gate_value(gate, :status) || "pass"
    reason = input["overrideReason"] |> to_string() |> String.trim()

    cond do
      gate_status == "warning" and not truthy?(input["acknowledgeWarning"]) ->
        json_resp(conn, 409, %{
          error: "quality_gate_warning",
          qualityGate: gate,
          detail: "Repeat with acknowledgeWarning=true after human review."
        })

      gate_status == "block" and (not truthy?(input["overrideBlock"]) or String.length(reason) < 8) ->
        json_resp(conn, 409, %{
          error: "quality_gate_blocked",
          qualityGate: gate,
          detail: "Admin override requires overrideBlock=true and an overrideReason of at least 8 characters."
        })

      true ->
        if gate_status == "block", do: override_gate(actor, review, gate_value(gate, :id), reason, label)
        create_and_publish(conn, actor, review, body, gate, gate_status, label)
    end
  end

  defp create_and_publish(conn, actor, review, body, gate, gate_status, label) do
    tenant_id = actor.tenant_id
    opts = Tenancy.system_opts(tenant_id)
    version = ReviewRelay.Reviews.Collaboration.next_draft_version(tenant_id, review.id)

    draft =
      ReviewDraft
      |> Ash.Changeset.for_create(:create, %{
        review_id: review.id,
        body: body,
        human_instruction: "public-api",
        status: "draft",
        version_number: version,
        source: "api",
        created_by_user_id: actor.user_id
      })
      |> Ash.create!(opts)

    gate_id = gate_value(gate, :id)
    link_gate(tenant_id, gate_id, review.id, draft.id)
    approval = approval_json(Contracts.approval_policies().decide(tenant_id, review, draft, "admin"))

    case Contracts.publishing().publish_draft(tenant_id, actor, review.id, draft.id,
           skip_quality_gate: true,
           source: "api",
           actor_label: label
         ) do
      {:ok, result} ->
        state = result[:state] || "PENDING_PUBLISH"
        response_id = result[:response_id]
        now = DateTime.utc_now()

        draft
        |> Ash.Changeset.for_update(:update, %{
          status: "submitted",
          approved_by_user_id: actor.user_id,
          approved_at: now
        })
        |> Ash.update!(opts)

        review
        |> Ash.Changeset.for_update(:update, %{
          status: if(state == "PUBLISHED", do: "published", else: "pending_publish"),
          published_response_id: response_id,
          published_response_body: body,
          published_response_state: state,
          error: nil
        })
        |> Ash.update!(opts)

        ReviewRelay.Audit.log(tenant_id, "review.api_published",
          entity_type: "review",
          entity_id: review.id,
          user_id: actor.user_id,
          actor: label,
          detail: %{
            draftId: draft.id,
            versionNumber: version,
            responseId: response_id,
            state: state,
            approval: approval,
            qualityGateId: gate_id
          }
        )

        json_resp(conn, 201, %{
          data: %{
            reviewId: review.id,
            draftId: draft.id,
            versionNumber: version,
            responseId: response_id,
            state: state,
            qualityGate: %{id: gate_id, status: gate_status},
            approval: approval
          }
        })

      {:error, error} ->
        draft |> Ash.Changeset.for_update(:update, %{updated_at: DateTime.utc_now()}) |> Ash.update!(opts)
        message = error_message(error)

        ReviewRelay.Audit.log(tenant_id, "review.api_publish_failed",
          entity_type: "review",
          entity_id: review.id,
          user_id: actor.user_id,
          actor: label,
          detail: %{draftId: draft.id, versionNumber: version, error: String.slice(message, 0, 1000)}
        )

        # Security review finding 12: only user-safe texts reach the client; raw errors stay in the audit entry.
        json_resp(conn, 502, %{
          error: "publish_failed",
          detail: public_error_message(error),
          draftId: draft.id,
          versionNumber: version
        })
    end
  end

  defp override_gate(_actor, _review, nil, _reason, _label), do: :ok

  defp override_gate(actor, review, gate_id, reason, label) do
    opts = Tenancy.system_opts(actor.tenant_id)

    case Ash.get(QualityGateResult, gate_id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %QualityGateResult{status: "block"} = result} ->
        result
        |> Ash.Changeset.for_update(:update, %{
          overridden_by_user_id: actor.user_id,
          override_reason: reason,
          overridden_at: DateTime.utc_now()
        })
        |> Ash.update!(opts)

        ReviewRelay.Audit.log(actor.tenant_id, "review.quality_gate_overridden",
          entity_type: "review",
          entity_id: review.id,
          user_id: actor.user_id,
          actor: label,
          detail: %{resultId: gate_id, reason: reason}
        )

      _ ->
        :ok
    end
  end

  defp link_gate(_tenant_id, nil, _review_id, _draft_id), do: :ok

  defp link_gate(tenant_id, gate_id, review_id, draft_id) do
    opts = Tenancy.system_opts(tenant_id)

    QualityGateResult
    |> Ash.Query.filter(id == ^gate_id and review_id == ^review_id and is_nil(draft_id))
    |> Ash.read!(opts)
    |> Enum.each(&(&1 |> Ash.Changeset.for_update(:update, %{draft_id: draft_id}) |> Ash.update!(opts)))
  end

  defp approval_json(decision) when is_map(decision) do
    policy_id = decision[:policy_id]

    %{
      requireAdmin: decision[:required] == true,
      policyId: policy_id,
      policyName: decision[:policy_name],
      source: decision[:source] || if(policy_id, do: "policy", else: "app_default")
    }
  end

  defp gate_value(gate, key) when is_map(gate), do: Map.get(gate, key, Map.get(gate, to_string(key)))

  # JavaScript truthiness, as in the Node.js route (`!input?.acknowledgeWarning`).
  defp truthy?(value), do: value not in [nil, false, 0, ""]

  defp public_error_message(%ReviewRelay.UserError{} = error), do: ReviewRelay.UserError.localized(error, "en")
  defp public_error_message(_error), do: "The response could not be published."

  defp error_message(%ReviewRelay.UserError{} = error), do: ReviewRelay.UserError.localized(error, "en")
  defp error_message(error) when is_binary(error), do: error
  defp error_message(error) when is_atom(error), do: to_string(error)
  defp error_message(error) when is_exception(error), do: Exception.message(error)
  defp error_message(error), do: inspect(error)
end

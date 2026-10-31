defmodule ReviewRelay.Notifications.Collaboration do
  @moduledoc """
  Slack / Microsoft Teams collaboration (port of src/lib/collaboration.ts and `processCollaborationNotifications`).

  * New reviews are posted to the enabled channels of their app (or global channels): Slack Block Kit with buttons,
    Teams Adaptive Card with `Action.OpenUrl` links to `/api/collaboration/action`.
  * Every button carries a **single-use action token** (`rrca_` + 24 random bytes, base64url). Only
    `sha256(token|action)` is stored, valid for 7 days. A click looks the token up without consuming it, checks the
    user's permission and the action's preconditions (`authorize/4`, no writes), then claims the token atomically
    and performs the action. A failure before anything was written releases the token again.
  * Slack interactions are verified with the channel's signing secret (`v0=HMAC-SHA256(secret, "v0:ts:body")`,
    timestamp within 5 minutes, timing-safe comparison) and the Slack user must be linked to a ReviewRelay user.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query
  require Logger

  alias ReviewRelay.{Actor, Tenancy, UserError}

  alias ReviewRelay.Notifications.{
    CollaborationAction,
    CollaborationChannel,
    CollaborationUserLink,
    Data,
    Ext,
    InvalidInput
  }

  alias ReviewRelay.Reviews.ReviewDraft

  @token_ttl_seconds 7 * 86_400
  @actions ~w(ai_draft assign escalate_support approve)

  def actions, do: @actions

  # ------------------------------------------------------------------------------------------- channels

  @doc """
  Creates or updates a channel from form params (`id`, `app_id`, `kind`, `name`, `webhook`, `signing_secret`,
  `enabled`) as an admin. Returns `{:ok, id}` or `{:error, %ReviewRelay.UserError{}}`.
  """
  def save_channel(%Actor{tenant_id: tenant_id} = actor, params) do
    params = Map.new(params, fn {k, v} -> {to_string(k), v} end)

    input = %{
      app_id: params["app_id"],
      kind: params["kind"],
      name: to_string(params["name"] || ""),
      enabled: params["enabled"] != false,
      webhook: to_string(params["webhook"] || ""),
      signing_secret: params["signing_secret"]
    }

    existing = params["id"] not in [nil, ""] && Data.get(CollaborationChannel, tenant_id, params["id"])

    result =
      if existing,
        do: existing |> Ash.Changeset.for_update(:edit, input, Tenancy.opts(actor)) |> Ash.update(),
        else: CollaborationChannel |> Ash.Changeset.for_create(:save, input, Tenancy.opts(actor)) |> Ash.create()

    case result do
      {:ok, channel} -> {:ok, channel.id}
      {:error, error} -> {:error, InvalidInput.to_user_error(error)}
    end
  end

  @doc "Links an external Slack/Teams user id to a user (admin)."
  def link_user(%Actor{tenant_id: tenant_id} = actor, channel_id, external_user_id, user_id) do
    external = external_user_id |> to_string() |> String.trim()

    cond do
      not match?(%{enabled: true}, Data.user(tenant_id, user_id)) ->
        {:error, UserError.new("Benutzer nicht gefunden.", "User not found.")}

      external == "" or String.length(external) > 200 ->
        {:error, UserError.new("Externe Benutzer-ID ist ungültig.", "External user ID is invalid.")}

      true ->
        CollaborationUserLink
        |> Ash.Changeset.for_create(:link, %{channel_id: channel_id, external_user_id: external, user_id: user_id})
        |> Ash.create(Tenancy.opts(actor))
        |> case do
          {:ok, link} -> {:ok, link}
          {:error, error} -> {:error, InvalidInput.to_user_error(error)}
        end
    end
  end

  @doc "Channels with app name and number of linked users (admin list)."
  def list_channels(%Actor{} = actor) do
    channels = CollaborationChannel |> Ash.Query.sort(kind: :asc, name: :asc) |> Ash.read!(Tenancy.opts(actor))
    links = CollaborationUserLink |> Ash.read!(Tenancy.opts(actor)) |> Enum.frequencies_by(& &1.channel_id)
    apps = actor.tenant_id |> apps() |> Map.new(&{&1.id, &1.name})

    Enum.map(channels, fn channel ->
      %{channel: channel, app_name: apps[channel.app_id], user_links: Map.get(links, channel.id, 0)}
    end)
  end

  defp apps(tenant_id), do: Ash.read!(ReviewRelay.Reviews.App, Data.opts(tenant_id))

  # ------------------------------------------------------------------------------------------- sending

  @doc "Base URL for links: REVIEWRELAY_BASE_URL, else the SMTP base URL, else http://localhost:4000."
  def base_url(tenant_id) do
    env = ReviewRelay.Env.app_env("BASE_URL")

    smtp =
      case ReviewRelay.Notifications.Mailer.settings(tenant_id) do
        %{base_url: url} when is_binary(url) and url != "" -> url
        _ -> nil
      end

    String.replace(env || smtp || "http://localhost:4000", ~r/\/$/, "")
  end

  @doc "Posts a review to every enabled channel of its app. Returns `%{sent, failed}`."
  def send_review(tenant_id, review_id) do
    review = Data.review(tenant_id, review_id)
    app = review && Data.app(tenant_id, review.app_id)

    if is_nil(review) or is_nil(app) do
      {:error, UserError.new("Review nicht gefunden.", "Review not found.")}
    else
      channels =
        CollaborationChannel
        |> Ash.Query.filter(enabled == true and (is_nil(app_id) or app_id == ^app.id))
        |> Ash.read!(Data.opts(tenant_id))

      result =
        Enum.reduce(channels, %{sent: 0, failed: 0}, fn channel, acc ->
          case post_review(tenant_id, channel, review, app) do
            :ok ->
              %{acc | sent: acc.sent + 1}

            {:error, reason} ->
              Logger.warning("[collaboration] delivery failed: #{reason}")
              %{acc | failed: acc.failed + 1}
          end
        end)

      {:ok, result}
    end
  end

  defp post_review(tenant_id, channel, review, app) do
    url = base_url(tenant_id)
    open = "#{url}/reviews/#{review.id}"
    token_for = fn action -> issue_token(tenant_id, channel.id, review.id, action) end

    action_url = fn action ->
      "#{url}/api/collaboration/action?token=#{URI.encode_www_form(token_for.(action))}&action=#{URI.encode_www_form(action)}"
    end

    headline = "#{app.name} · #{review.rating}★ · #{review.title || "Review"}"
    body = review.body || "(kein Text)"
    label = if channel.kind == "slack", do: "Slack Webhook", else: "Teams Webhook"

    payload =
      if channel.kind == "slack" do
        title = if present?(review.title), do: "*#{review.title}*\n", else: ""

        %{
          text: headline,
          blocks: [
            %{
              type: "section",
              text: %{type: "mrkdwn", text: "*#{app.name} · #{review.rating}★*\n#{title}#{String.slice(body, 0, 1600)}"}
            },
            %{
              type: "actions",
              elements: [
                slack_button("AI Draft", "ai_draft", review.id, token_for),
                slack_button("Assign", "assign", review.id, token_for),
                slack_button("Support", "escalate_support", review.id, token_for),
                slack_button("Approve", "approve", review.id, token_for),
                %{type: "button", text: %{type: "plain_text", text: "Open"}, url: open}
              ]
            }
          ]
        }
      else
        %{
          type: "message",
          attachments: [
            %{
              contentType: "application/vnd.microsoft.card.adaptive",
              content: %{
                type: "AdaptiveCard",
                version: "1.4",
                body: [
                  %{type: "TextBlock", weight: "Bolder", text: headline},
                  %{type: "TextBlock", wrap: true, text: String.slice(body, 0, 1800)}
                ],
                actions: [
                  %{type: "Action.OpenUrl", title: "AI Draft", url: action_url.("ai_draft")},
                  %{type: "Action.OpenUrl", title: "Assign", url: action_url.("assign")},
                  %{type: "Action.OpenUrl", title: "Support", url: action_url.("escalate_support")},
                  %{type: "Action.OpenUrl", title: "Approve", url: action_url.("approve")},
                  %{type: "Action.OpenUrl", title: "Open", url: open}
                ]
              }
            }
          ]
        }
      end

    with {:ok, webhook} <- ReviewRelay.Crypto.decrypt_secret(tenant_id, channel.webhook_encrypted) |> decrypt_error(),
         {:ok, response} <-
           ReviewRelay.ExternalHTTP.request(:post, webhook, json: payload, label: label) |> http_error() do
      if response.status in 200..299,
        do: :ok,
        else: {:error, "#{response.status} #{ReviewRelay.ExternalHTTP.sanitize_upstream_text(response.body, 500)}"}
    end
  end

  defp decrypt_error({:ok, _} = ok), do: ok
  defp decrypt_error(_), do: {:error, "webhook cannot be decrypted"}
  defp http_error({:ok, _} = ok), do: ok
  defp http_error({:error, error}), do: {:error, UserError.localized(error, "de")}

  defp slack_button(text, action, review_id, token_for),
    do: %{
      type: "button",
      text: %{type: "plain_text", text: text},
      action_id: action,
      value: "#{review_id}|#{token_for.(action)}"
    }

  @doc "Creates a single-use action token and returns the raw value."
  def issue_token(tenant_id, channel_id, review_id, action) do
    raw = "rrca_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

    Data.create!(tenant_id, CollaborationAction, %{
      channel_id: channel_id,
      review_id: review_id,
      action_token_hash: token_hash(raw, action),
      expires_at: DateTime.add(DateTime.utc_now(), @token_ttl_seconds, :second)
    })

    raw
  end

  def token_hash(raw, action), do: ReviewRelay.Crypto.sha256_hex("#{raw}|#{action}")

  @doc """
  Collaboration notifications (every 5 minutes): reviews of the last 7 days (not imported) with at least one enabled
  channel that were not posted yet (`review.collaboration_notified` audit marker), at most `limit` per run.
  """
  def process_notifications(tenant_id, limit \\ 20) do
    limit = limit |> max(1) |> min(100)
    since = NaiveDateTime.add(NaiveDateTime.utc_now(), -7 * 86_400, :second)
    prefix = Tenancy.prefix(tenant_id)

    channels = CollaborationChannel |> Ash.Query.filter(enabled == true) |> Ash.read!(Data.opts(tenant_id))
    app_ids = channels |> Enum.map(& &1.app_id) |> Enum.reject(&is_nil/1)
    global = Enum.any?(channels, &is_nil(&1.app_id))

    ids =
      if channels == [] do
        []
      else
        notified =
          from(a in "audit_logs",
            where:
              a.event == "review.collaboration_notified" and a.entity_type == "review" and
                not is_nil(a.entity_id),
            select: a.entity_id
          )

        query =
          from(r in "reviews",
            where:
              r.status != "imported" and coalesce(r.apple_created_at, r.created_at) >= ^since and
                r.id not in subquery(notified),
            order_by: [asc: r.created_at],
            limit: ^limit,
            select: r.id
          )

        query = if global, do: query, else: from(r in query, where: r.app_id in ^app_ids)
        ReviewRelay.Repo.all(query, prefix: prefix)
      end

    Enum.reduce(ids, %{reviews: length(ids), sent: 0, failed: 0}, fn id, acc ->
      case send_review(tenant_id, id) do
        {:ok, %{sent: sent, failed: failed} = result} ->
          if sent > 0 do
            ReviewRelay.Audit.log(tenant_id, "review.collaboration_notified",
              entity_type: "review",
              entity_id: id,
              actor: "worker",
              detail: result
            )
          end

          %{acc | sent: acc.sent + sent, failed: acc.failed + failed}

        _ ->
          %{acc | failed: acc.failed + 1}
      end
    end)
  end

  # ------------------------------------------------------------------------------------------- actions

  defp invalid_token,
    do:
      UserError.new(
        "Aktionstoken ungültig, abgelaufen oder bereits verwendet.",
        "Action token invalid, expired or already used."
      )

  @doc "Looks a token up without consuming it (optionally bound to review and channel)."
  def find_token(tenant_id, raw, action, expected \\ %{}) do
    if not is_binary(raw) or raw == "" or String.length(raw) > 200 do
      nil
    else
      now = DateTime.utc_now()
      hash = token_hash(raw, action)

      CollaborationAction
      |> Ash.Query.filter(action_token_hash == ^hash and is_nil(used_at) and expires_at > ^now)
      |> Ash.read_one!(Data.opts(tenant_id))
      |> case do
        nil -> nil
        row -> if bound?(row, expected), do: row
      end
    end
  end

  defp bound?(row, expected) do
    (is_nil(expected[:review_id]) or row.review_id == expected[:review_id]) and
      (is_nil(expected[:channel_id]) or row.channel_id == expected[:channel_id])
  end

  # Atomic claim: only one click can set used_at (UPDATE … WHERE used_at IS NULL AND expires_at > now).
  defp claim(tenant_id, row) do
    now = NaiveDateTime.utc_now()

    {count, _} =
      ReviewRelay.Repo.update_all(
        from(a in "collaboration_actions",
          where: a.id == ^row.id and is_nil(a.used_at) and a.expires_at > ^now,
          update: [set: [used_at: ^now]]
        ),
        [],
        prefix: Tenancy.prefix(tenant_id)
      )

    if count == 1, do: now
  end

  defp release(tenant_id, row, used_at) do
    ReviewRelay.Repo.update_all(
      from(a in "collaboration_actions",
        where: a.id == ^row.id and a.used_at == ^used_at,
        update: [set: [used_at: nil]]
      ),
      [],
      prefix: Tenancy.prefix(tenant_id)
    )

    :ok
  end

  @doc "Performs a token action for a signed-in user (Teams links). Returns `{:ok, message}` or `{:error, UserError}`."
  def perform_token_action(tenant_id, raw, action, user) do
    case find_token(tenant_id, raw, action) do
      nil -> {:error, invalid_token()}
      row -> run_token_action(tenant_id, row, action, user, "collaboration:#{row.channel_id}")
    end
  end

  defp run_token_action(tenant_id, row, action, user, actor_label) do
    with {:ok, authorized} <- authorize(tenant_id, row.review_id, action, user),
         used_at when not is_nil(used_at) <- claim(tenant_id, row) || {:error, invalid_token()} do
      state = %{committed: false}

      case perform(tenant_id, action, user, actor_label, authorized, state) do
        {:ok, message, _state} ->
          {:ok, message}

        {:error, error, %{committed: committed}} ->
          unless committed, do: release(tenant_id, row, used_at)
          {:error, error}
      end
    end
  end

  @doc "Permission and side-effect-free preconditions of an action; never writes."
  def authorize(tenant_id, review_id, action, user) do
    review = Data.review(tenant_id, review_id)

    cond do
      is_nil(review) or not match?(%{enabled: true}, user) or
          not ReviewRelay.Auth.Access.user_can_access_app?(tenant_id, user, review.app_id) ->
        {:error, UserError.new("Review nicht gefunden oder nicht berechtigt.", "Review not found or not permitted.")}

      action in ["assign", "ai_draft", "escalate_support"] ->
        if ReviewRelay.Auth.Access.can_edit_reviews?(user),
          do: {:ok, %{review: review}},
          else: {:error, UserError.new("Bearbeitungsrecht erforderlich.", "Edit permission required.")}

      action == "approve" ->
        authorize_approve(tenant_id, review, user)

      true ->
        {:error, UserError.new("Unbekannte Aktion.", "Unknown action.")}
    end
  end

  defp authorize_approve(tenant_id, review, user) do
    if user.role != "admin" or not ReviewRelay.Auth.Access.can_publish_reviews?(user) do
      {:error, UserError.new("Admin-Recht erforderlich.", "Admin permission required.")}
    else
      draft =
        ReviewDraft
        |> Ash.Query.filter(review_id == ^review.id and status in ["draft", "awaiting_approval"])
        |> Ash.read!(Data.opts(tenant_id))
        |> Enum.filter(&(String.trim(&1.body || "") != ""))
        |> Enum.sort_by(&{&1.version_number || 0, DateTime.to_unix(&1.created_at, :microsecond)}, :desc)
        |> List.first()

      cond do
        is_nil(draft) ->
          {:error, UserError.new("Kein offener Draft vorhanden.", "There is no open draft.")}

        stale = Ext.call(ReviewRelay.Reviews.Collaboration, :draft_stale_reason, [tenant_id, review, draft]) ->
          {:error, stale_error(stale)}

        true ->
          {:ok, %{review: review, draft: draft}}
      end
    end
  end

  defp stale_error(reason) when reason in [:review_edited, :review_changed, "review_changed"],
    do:
      UserError.new(
        "Der Review wurde nach diesem Entwurf vom Verfasser geändert. Bitte in ReviewRelay einen neuen Entwurf erstellen und prüfen.",
        "The review was changed by its author after this draft. Please create and review a new draft in ReviewRelay."
      )

  defp stale_error(_),
    do:
      UserError.new(
        "Für diesen Review wurde inzwischen eine andere Antwort gesendet. Bitte in ReviewRelay prüfen.",
        "Another response has been sent for this review in the meantime. Please check in ReviewRelay."
      )

  # state.committed flips once something was written/published – after that a failure must not release the token.
  defp perform(tenant_id, "assign", user, actor_label, %{review: review}, state) do
    Data.update!(tenant_id, review, %{assigned_user_id: user.id, assigned_at: Data.now()})

    ReviewRelay.Audit.log(tenant_id, "review.assigned",
      entity_type: "review",
      entity_id: review.id,
      user_id: user.id,
      actor: actor_label
    )

    {:ok, "Review wurde dir zugewiesen.", %{state | committed: true}}
  end

  defp perform(tenant_id, "ai_draft", user, actor_label, %{review: review}, state) do
    case Ext.call(ReviewRelay.AI.Drafts, :generate, [tenant_id, review, [actor: actor_label]]) do
      {:ok, %{body: body}} when is_binary(body) and body != "" ->
        version = Ext.call(ReviewRelay.Reviews.Collaboration, :next_draft_version, [tenant_id, review.id])

        draft =
          Data.create!(tenant_id, ReviewDraft, %{
            review_id: review.id,
            body: body,
            status: "draft",
            source: "ai_collaboration",
            version_number: version,
            created_by_user_id: user.id
          })

        state = %{state | committed: true}
        Ext.call(ReviewRelay.AI.Drafts, :store_draft_explanation, [tenant_id, draft])
        Data.update!(tenant_id, Data.reload(tenant_id, review), %{status: "draft_ready"})

        ReviewRelay.Audit.log(tenant_id, "review.collaboration_ai_draft",
          entity_type: "review",
          entity_id: review.id,
          user_id: user.id,
          actor: actor_label,
          detail: %{draftId: draft.id, versionNumber: version}
        )

        {:ok, "AI-Draft Version #{version} erstellt. Öffne ReviewRelay zur Prüfung.", state}

      {:error, %UserError{} = error} ->
        {:error, error, state}

      _ ->
        {:error, UserError.new("Der KI-Entwurf konnte nicht erstellt werden.", "The AI draft could not be created."),
         state}
    end
  end

  defp perform(tenant_id, "escalate_support", user, actor_label, %{review: review}, state) do
    Data.create!(tenant_id, ReviewRelay.Notifications.ReviewEscalation, %{
      review_id: review.id,
      kind: "support",
      note: "Via Collaboration button",
      status: "open",
      created_by_user_id: user.id
    })

    ReviewRelay.Audit.log(tenant_id, "review.escalated",
      entity_type: "review",
      entity_id: review.id,
      user_id: user.id,
      actor: actor_label
    )

    {:ok, "Review an Support eskaliert.", %{state | committed: true}}
  end

  defp perform(tenant_id, "approve", user, actor_label, %{review: review, draft: draft}, state) do
    case Ext.call(ReviewRelay.Reviews.Publishing, :publish_draft, [
           tenant_id,
           nil,
           review.id,
           draft.id,
           [actor_label: actor_label, source: "collaboration"]
         ]) do
      {:ok, result} ->
        store_state = result[:state] || "PENDING_PUBLISH"
        now = Data.now()

        Data.update!(tenant_id, Data.reload(tenant_id, draft), %{
          status: "submitted",
          approved_by_user_id: user.id,
          approved_at: now
        })

        Data.update!(tenant_id, Data.reload(tenant_id, review), %{
          status: if(store_state == "PUBLISHED", do: "published", else: "pending_publish"),
          snoozed_until: nil,
          published_response_id: result[:response_id],
          published_response_body: draft.body,
          published_response_state: store_state,
          error: nil
        })

        ReviewRelay.Audit.log(tenant_id, "review.collaboration_published",
          entity_type: "review",
          entity_id: review.id,
          user_id: user.id,
          actor: actor_label,
          detail: %{
            draftId: draft.id,
            versionNumber: draft.version_number,
            responseId: result[:response_id],
            storeState: store_state
          }
        )

        {:ok,
         "Antwort wurde über den normalen Quality-Gate-Publish-Pfad veröffentlicht bzw. zur Store-Veröffentlichung übergeben.",
         %{state | committed: true}}

      {:error, %UserError{} = error} ->
        {:error, error, state}

      {:error, _} ->
        {:error,
         UserError.new("Die Antwort konnte nicht veröffentlicht werden.", "The response could not be published."),
         state}
    end
  end

  defp perform(_tenant_id, _action, _user, _label, _authorized, state),
    do: {:error, UserError.new("Unbekannte Aktion.", "Unknown action."), state}

  # ------------------------------------------------------------------------------------------- Slack

  @doc """
  Handles a Slack interaction for a channel. `headers` is a map/list of lower-case request headers. Returns
  `{:ok, %{response_type: "ephemeral", text: message}}` or `{:error, reason}` (the caller answers 403).
  """
  def handle_slack(tenant_id, channel_id, raw_body, headers) do
    header = fn name -> header_value(headers, name) end
    ts = header.("x-slack-request-timestamp") || ""
    signature = header.("x-slack-signature") || ""

    with %CollaborationChannel{kind: "slack", enabled: true, signing_secret_encrypted: enc} when is_binary(enc) <-
           Data.get(CollaborationChannel, tenant_id, channel_id) || {:error, :secret_missing},
         :ok <- check_timestamp(ts),
         :ok <- check_signature(tenant_id, enc, ts, raw_body, signature),
         {:ok, payload} <- decode_payload(raw_body),
         external = payload |> get_in(["user", "id"]) |> to_string() |> String.slice(0, 200),
         %{} = user <- linked_user(tenant_id, channel_id, external) || {:error, :not_linked},
         item = payload |> Map.get("actions", []) |> List.wrap() |> List.first() || %{},
         action = item |> Map.get("action_id", "") |> to_string() |> String.slice(0, 80),
         [review_id, token | _] <-
           String.split(item |> Map.get("value", "") |> to_string() |> String.slice(0, 1000), "|") ++ ["", ""],
         %{} = row <-
           find_token(tenant_id, token, action, %{review_id: review_id, channel_id: channel_id}) || {:error, :token},
         {:ok, message} <- run_token_action(tenant_id, row, action, user, "slack:#{external}") do
      {:ok, %{response_type: "ephemeral", text: message}}
    else
      %CollaborationChannel{} -> {:error, :secret_missing}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid}
    end
  end

  defp header_value(headers, name) do
    Enum.find_value(headers, fn {k, v} -> if String.downcase(to_string(k)) == name, do: v end)
  end

  defp check_timestamp(ts) do
    with true <- Regex.match?(~r/^\d{9,13}$/, ts),
         {seconds, ""} <- Integer.parse(ts),
         true <- abs(System.os_time(:second) - seconds) <= 300 do
      :ok
    else
      _ -> {:error, :expired}
    end
  end

  @doc "Expected Slack signature `v0=<hex>` for a timestamp and body."
  def slack_signature(secret, ts, body),
    do: "v0=" <> (:crypto.mac(:hmac, :sha256, secret, "v0:#{ts}:#{body}") |> Base.encode16(case: :lower))

  defp check_signature(tenant_id, encrypted, ts, body, signature) do
    with true <- Regex.match?(~r/^v0=[0-9a-f]{64}$/i, signature),
         {:ok, secret} <- ReviewRelay.Crypto.decrypt_secret(tenant_id, encrypted),
         true <- ReviewRelay.Crypto.secure_compare(slack_signature(secret, ts, body), signature) do
      :ok
    else
      _ -> {:error, :invalid_signature}
    end
  end

  defp decode_payload(raw_body) do
    with %{"payload" => json} <- URI.decode_query(raw_body),
         {:ok, %{} = payload} <- Jason.decode(json) do
      {:ok, payload}
    else
      _ -> {:ok, %{}}
    end
  end

  defp linked_user(_tenant_id, _channel_id, ""), do: nil

  defp linked_user(tenant_id, channel_id, external) do
    with %{user_id: user_id} <-
           CollaborationUserLink
           |> Ash.Query.filter(channel_id == ^channel_id and external_user_id == ^external)
           |> Ash.read_one!(Data.opts(tenant_id)),
         %{enabled: true} = user <- Data.user(tenant_id, user_id) do
      user
    else
      _ -> nil
    end
  end

  defp present?(value), do: is_binary(value) and value != ""
end

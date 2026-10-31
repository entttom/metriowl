defmodule Revadra.Auth.Integrations do
  @moduledoc """
  Write side of the webhook and Slack/Teams sections on the API settings page (`saveWebhookEndpoint`,
  `deleteWebhookEndpoint` of `src/lib/webhooks.ts`, `saveCollaborationChannel`, `linkCollaborationUser` of
  `src/lib/collaboration.ts`). The resources belong to Notifications; delivery stays there.

  URLs and webhooks are validated with `Revadra.ExternalHTTP.validate_external_http_url/2` (HTTPS, no private
  targets) and stored encrypted with the tenant key; secrets are never shown again after creation.
  """

  require Ash.Query
  alias Revadra.Accounts.User
  alias Revadra.{Actor, Crypto, Tenancy, UserError}
  alias Revadra.Notifications.{CollaborationChannel, CollaborationUserLink, WebhookEndpoint}

  @events [
    "review.created",
    "review.rating_changed",
    "incident.created",
    "known_issue.fixed",
    "feature_request.threshold_reached",
    "quality_gate.blocked"
  ]

  def webhook_events, do: @events

  # ------------------------------------------------------------------------------------------- webhooks

  def list_webhooks(%Actor{} = actor) do
    WebhookEndpoint |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))
  end

  @doc "Creates or updates a webhook endpoint. Returns `{:ok, %{id, secret}}` (secret only for new endpoints)."
  def save_webhook(%Actor{tenant_id: tenant_id} = actor, input) do
    opts = Tenancy.opts(actor)
    name = input[:name] |> to_string() |> String.trim()
    url = input[:url] |> to_string() |> String.trim()

    events =
      input[:events]
      |> List.wrap()
      |> Enum.map(&to_string/1)
      |> Enum.filter(&(&1 in @events or &1 == "*"))
      |> Enum.uniq()

    existing =
      case input[:id] do
        id when is_binary(id) and id != "" ->
          case Ash.get(WebhookEndpoint, id, Keyword.put(opts, :not_found_error?, false)) do
            {:ok, row} -> row
            _ -> nil
          end

        _ ->
          nil
      end

    cond do
      name == "" or url == "" ->
        {:error, UserError.new("Name und Webhook-URL sind erforderlich.", "Name and webhook URL are required.")}

      match?({:error, _}, Revadra.ExternalHTTP.validate_external_http_url(url, "Webhook-URL")) ->
        Revadra.ExternalHTTP.validate_external_http_url(url, "Webhook-URL")

      events == [] ->
        {:error, UserError.new("Bitte mindestens ein Ereignis auswählen.", "Please select at least one event.")}

      true ->
        secret =
          case input[:secret] |> to_string() |> String.trim() do
            "" -> if existing, do: nil, else: Crypto.random_webhook_secret()
            value -> value
          end

        attrs = %{
          app_id: blank_to_nil(input[:app_id]),
          name: name,
          url_encrypted: Crypto.encrypt_secret(tenant_id, url),
          events_json: Jason.encode!(events),
          enabled: input[:enabled] != false
        }

        attrs = if secret, do: Map.put(attrs, :secret_encrypted, Crypto.encrypt_secret(tenant_id, secret)), else: attrs

        result =
          if existing,
            do: existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts),
            else: WebhookEndpoint |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)

        with {:ok, row} <- result do
          Revadra.Audit.log(tenant_id, if(existing, do: "webhook.updated", else: "webhook.created"),
            entity_type: "webhook",
            entity_id: row.id,
            actor: actor
          )

          {:ok, %{id: row.id, secret: secret}}
        end
    end
  end

  def delete_webhook(%Actor{tenant_id: tenant_id} = actor, id) do
    id = to_string(id || "")

    WebhookEndpoint
    |> Ash.Query.filter(id == ^id)
    |> Ash.bulk_destroy!(:destroy, %{}, Tenancy.opts(actor, strategy: [:atomic, :stream], return_errors?: true))

    Revadra.Audit.log(tenant_id, "webhook.deleted", entity_type: "webhook", entity_id: id, actor: actor)
    :ok
  end

  # ------------------------------------------------------------------------------------------- collaboration

  @doc "Channels with app name and number of user mappings (ordered by kind, name)."
  def list_channels(%Actor{} = actor) do
    opts = Tenancy.opts(actor)
    channels = CollaborationChannel |> Ash.Query.sort(kind: :asc, name: :asc) |> Ash.read!(opts)
    links = CollaborationUserLink |> Ash.read!(opts) |> Enum.frequencies_by(& &1.channel_id)
    apps = Revadra.Reviews.App |> Ash.read!(Tenancy.system_opts(actor.tenant_id)) |> Map.new(&{&1.id, &1.name})

    Enum.map(channels, fn channel ->
      %{channel: channel, app_name: channel.app_id && apps[channel.app_id], user_links: Map.get(links, channel.id, 0)}
    end)
  end

  def save_channel(%Actor{tenant_id: tenant_id} = actor, input) do
    opts = Tenancy.opts(actor)
    kind = if input[:kind] == "teams", do: "teams", else: "slack"
    name = input[:name] |> to_string() |> String.trim()
    webhook = input[:webhook] |> to_string() |> String.trim()
    label = if kind == "slack", do: "Slack Webhook", else: "Teams Webhook"

    existing =
      case input[:id] do
        id when is_binary(id) and id != "" ->
          case Ash.get(CollaborationChannel, id, Keyword.put(opts, :not_found_error?, false)) do
            {:ok, row} -> row
            _ -> nil
          end

        _ ->
          nil
      end

    with :ok <- required(name, webhook),
         {:ok, _} <- Revadra.ExternalHTTP.validate_external_http_url(webhook, label) do
      signing = input[:signing_secret] |> to_string() |> String.trim()

      attrs =
        %{
          app_id: blank_to_nil(input[:app_id]),
          kind: kind,
          name: name,
          webhook_encrypted: Crypto.encrypt_secret(tenant_id, webhook),
          enabled: input[:enabled] != false
        }
        |> then(
          &if(signing != "",
            do: Map.put(&1, :signing_secret_encrypted, Crypto.encrypt_secret(tenant_id, signing)),
            else: &1
          )
        )

      result =
        if existing,
          do: existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts),
          else: CollaborationChannel |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)

      with {:ok, row} <- result do
        Revadra.Audit.log(tenant_id, "collaboration.channel_saved",
          entity_type: "collaboration_channel",
          entity_id: row.id,
          actor: actor
        )

        {:ok, row.id}
      end
    end
  end

  defp required(name, webhook) do
    if name == "" or webhook == "",
      do: {:error, UserError.new("Name und Webhook sind erforderlich.", "Name and webhook are required.")},
      else: :ok
  end

  def link_user(%Actor{} = actor, channel_id, external_user_id, user_id) do
    opts = Tenancy.opts(actor)
    external = external_user_id |> to_string() |> String.trim()

    cond do
      not match?(
        {:ok, %User{enabled: true}},
        Ash.get(User, to_string(user_id), Keyword.put(opts, :not_found_error?, false))
      ) ->
        {:error, UserError.new("Benutzer nicht gefunden.", "User not found.")}

      external == "" or String.length(external) > 200 ->
        {:error, UserError.new("Externe Benutzer-ID ist ungültig.", "External user ID is invalid.")}

      true ->
        CollaborationUserLink
        |> Ash.Changeset.for_create(:create, %{
          channel_id: to_string(channel_id),
          external_user_id: external,
          user_id: to_string(user_id)
        })
        |> Ash.create(
          Keyword.merge(opts,
            upsert?: true,
            upsert_identity: :collaboration_user_links_unique,
            upsert_fields: [:user_id]
          )
        )
        |> case do
          {:ok, _} -> :ok
          error -> error
        end
    end
  end

  def delete_channel(%Actor{} = actor, id) do
    id = to_string(id || "")

    CollaborationChannel
    |> Ash.Query.filter(id == ^id)
    |> Ash.bulk_destroy!(:destroy, %{}, Tenancy.opts(actor, strategy: [:atomic, :stream], return_errors?: true))

    :ok
  end

  defp blank_to_nil(value) do
    case value |> to_string() |> String.trim() do
      "" -> nil
      v -> v
    end
  end
end

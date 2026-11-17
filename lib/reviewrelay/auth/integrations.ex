defmodule ReviewRelay.Auth.Integrations do
  @moduledoc """
  Webhook and Slack/Teams sections of the API settings pages (`/settings/api/webhooks`, `/settings/api/channels`).

  The resources and their write logic belong to Notifications: `ReviewRelay.Notifications.Webhooks.save_endpoint/2`
  and `delete_endpoint/2` (named actions `WebhookEndpoint :save/:edit/:remove` validate the URL, encrypt URL and
  secret, generate a secret for new endpoints and write the `webhook.*` audit events). The channel forms were
  served by the former `/api/intelligence/analyst` route and go through `ReviewRelay.Insights.CollaborationChannels`
  (which calls `ReviewRelay.Notifications.Collaboration` and audits `collaboration.channel_saved`). This module only
  keeps the page-facing names.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Insights.CollaborationChannels
  alias ReviewRelay.Notifications.{Collaboration, Webhooks}

  @doc "Events an endpoint can subscribe to."
  def webhook_events, do: Webhooks.events()

  # ------------------------------------------------------------------------------------------- webhooks

  def list_webhooks(%Actor{} = actor), do: Webhooks.list_endpoints(actor)

  @doc "Creates or updates a webhook endpoint. Returns `{:ok, %{id, secret}}` (secret only when new or changed)."
  def save_webhook(%Actor{} = actor, input), do: Webhooks.save_endpoint(actor, input)

  @doc "Deletes a webhook endpoint. `:ok` (also when it no longer exists) or `{:error, reason}` when the delete failed."
  def delete_webhook(%Actor{} = actor, id) do
    case Webhooks.delete_endpoint(actor, to_string(id || "")) do
      :ok -> :ok
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end

  # ------------------------------------------------------------------------------------------- collaboration

  @doc "Channels with app name and number of user mappings (ordered by kind, name)."
  def list_channels(%Actor{} = actor), do: Collaboration.list_channels(actor)

  def save_channel(%Actor{} = actor, input), do: CollaborationChannels.save(actor, input)

  def link_user(%Actor{} = actor, channel_id, external_user_id, user_id),
    do: CollaborationChannels.link_user(actor, channel_id, external_user_id, user_id)

  def delete_channel(%Actor{} = actor, id), do: CollaborationChannels.delete(actor, id)

  @doc "\"Send test review\" (`sendReviewToCollaboration`): `{:ok, %{sent, failed}}` or `{:error, %UserError{}}`."
  def send_test_review(%Actor{} = actor, review_id), do: CollaborationChannels.send_test(actor, review_id)
end

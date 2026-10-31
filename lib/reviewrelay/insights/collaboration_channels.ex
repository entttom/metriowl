defmodule ReviewRelay.Insights.CollaborationChannels do
  @moduledoc """
  Slack/Teams channel actions of the former `/api/intelligence/analyst` route (`collab_save`, `collab_link`,
  `collab_delete`, `collab_test`). The forms live on `/settings/api#channels` (`ReviewRelayWeb.SettingsLive.Api`).

  Validation, encryption and the policies live in the Notifications resources (`CollaborationChannel :save/:edit/
  :remove`, `CollaborationUserLink :link`), reached through `ReviewRelay.Notifications.Collaboration`. This module only
  adds what the TS route did on top: the kind defaults to Slack and a saved channel is audited
  (`collaboration.channel_saved`). Linking a user (`collaboration.user_linked`) and deleting a channel
  (`collaboration.channel_deleted`) are audited as well (security review finding 8; the TS app did not). There is
  no unlink action: a mapping is replaced by linking the external id again and removed with its channel.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Notifications.{Collaboration, CollaborationChannel, Data}

  @doc "Creates or updates a channel. Returns `{:ok, id}` or `{:error, %UserError{}}`. Audits `collaboration.channel_saved`."
  def save(%Actor{} = actor, input) do
    params =
      input
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.update("kind", "slack", &if(&1 == "teams", do: "teams", else: "slack"))
      |> Map.update("signing_secret", nil, &blank_nil/1)

    with {:ok, id} <- Collaboration.save_channel(actor, params) do
      ReviewRelay.Audit.log(actor.tenant_id, "collaboration.channel_saved",
        entity_type: "collaboration_channel",
        entity_id: id,
        actor: actor
      )

      {:ok, id}
    end
  end

  @doc "Deletes a channel (no-op when it does not exist). The resource policy (admin) applies."
  def delete(%Actor{} = actor, id) do
    case blank_nil(id) && Data.get(CollaborationChannel, actor.tenant_id, id) do
      nil ->
        :ok

      channel ->
        Ash.destroy!(channel, ReviewRelay.Tenancy.opts(actor, action: :remove))

        ReviewRelay.Audit.log(actor.tenant_id, "collaboration.channel_deleted",
          entity_type: "collaboration_channel",
          entity_id: channel.id,
          actor: actor,
          detail: %{kind: channel.kind, name: channel.name}
        )
    end

    :ok
  end

  @doc "Links an external Slack/Teams user id to an enabled user (upsert per channel + external id)."
  def link_user(%Actor{} = actor, channel_id, external_user_id, user_id) do
    case Collaboration.link_user(actor, to_string(channel_id || ""), external_user_id, to_string(user_id || "")) do
      {:ok, link} ->
        ReviewRelay.Audit.log(actor.tenant_id, "collaboration.user_linked",
          entity_type: "collaboration_channel",
          entity_id: link.channel_id,
          actor: actor,
          detail: %{externalUserId: link.external_user_id, userId: link.user_id}
        )

        :ok

      {:error, _} = error ->
        error
    end
  end

  @doc "Sends a review to the matching channels (`sendReviewToCollaboration`). `{:ok, %{sent, failed}}`."
  def send_test(%Actor{} = actor, review_id), do: Collaboration.send_review(actor.tenant_id, to_string(review_id || ""))

  defp blank_nil(nil), do: nil
  defp blank_nil(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: value)
  defp blank_nil(value), do: value
end

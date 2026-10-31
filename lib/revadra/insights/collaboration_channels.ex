defmodule Revadra.Insights.CollaborationChannels do
  @moduledoc """
  Slack/Teams channel CRUD of the former `/api/intelligence/analyst` route (`collab_save`, `collab_link`,
  `collab_delete`; port of `saveCollaborationChannel`/`linkCollaborationUser` in `src/lib/collaboration.ts`). The
  forms live on `/settings/api#channels`; that page's events call these functions. Rows are written through the
  `Revadra.Notifications.CollaborationChannel` / `CollaborationUserLink` resources with the actor, so their policies
  apply. Webhook URL and signing secret are stored encrypted (`Revadra.Crypto.encrypt_secret/2`).
  """

  require Ash.Query
  alias Revadra.Notifications.{CollaborationChannel, CollaborationUserLink}
  alias Revadra.UserError

  @doc "Creates or updates a channel. Returns `{:ok, id}` or `{:error, %UserError{}}`. Audits `collaboration.channel_saved`."
  def save(actor, input) do
    opts = Revadra.Tenancy.opts(actor)
    kind = if input[:kind] == "teams", do: "teams", else: "slack"
    name = String.trim(input[:name] || "")
    webhook = String.trim(input[:webhook] || "")
    secret = String.trim(input[:signing_secret] || "")
    label = if kind == "slack", do: "Slack Webhook", else: "Teams Webhook"

    with :ok <- required(name, webhook),
         {:ok, _uri} <- Revadra.ExternalHTTP.validate_external_http_url(webhook, label) do
      attrs = %{
        app_id: blank_nil(input[:app_id]),
        kind: kind,
        name: name,
        webhook_encrypted: Revadra.Crypto.encrypt_secret(actor.tenant_id, webhook),
        enabled: input[:enabled] != false
      }

      attrs =
        if secret == "",
          do: attrs,
          else: Map.put(attrs, :signing_secret_encrypted, Revadra.Crypto.encrypt_secret(actor.tenant_id, secret))

      channel =
        case existing(blank_nil(input[:id]), opts) do
          nil ->
            attrs = Map.put_new(attrs, :signing_secret_encrypted, nil)
            attrs = if blank_nil(input[:id]), do: Map.put(attrs, :id, input[:id]), else: attrs
            CollaborationChannel |> Ash.Changeset.for_create(:create, attrs) |> Ash.create!(opts)

          channel ->
            channel |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(opts)
        end

      Revadra.Audit.log(actor.tenant_id, "collaboration.channel_saved",
        entity_type: "collaboration_channel",
        entity_id: channel.id,
        actor: actor
      )

      {:ok, channel.id}
    end
  end

  @doc "Deletes a channel (no-op when it does not exist)."
  def delete(actor, id) do
    opts = Revadra.Tenancy.opts(actor)

    case existing(blank_nil(id), opts) do
      nil -> :ok
      channel -> Ash.destroy!(channel, opts)
    end

    :ok
  end

  @doc "Links an external Slack/Teams user id to an enabled user (upsert per channel + external id)."
  def link_user(actor, channel_id, external_user_id, user_id) do
    opts = Revadra.Tenancy.opts(actor)
    external = String.trim(external_user_id || "")

    user =
      Revadra.Accounts.User
      |> Ash.Query.filter(id == ^to_string(user_id || ""))
      |> Ash.read_one!(opts)

    cond do
      is_nil(user) or not user.enabled ->
        {:error, UserError.new("Benutzer nicht gefunden.", "User not found.")}

      external == "" or String.length(external) > 200 ->
        {:error, UserError.new("Externe Benutzer-ID ist ungültig.", "External user ID is invalid.")}

      true ->
        link =
          CollaborationUserLink
          |> Ash.Query.filter(channel_id == ^channel_id and external_user_id == ^external)
          |> Ash.read_one!(opts)

        case link do
          nil ->
            CollaborationUserLink
            |> Ash.Changeset.for_create(:create, %{channel_id: channel_id, external_user_id: external, user_id: user.id})
            |> Ash.create!(opts)

          link ->
            link |> Ash.Changeset.for_update(:update, %{user_id: user.id}) |> Ash.update!(opts)
        end

        :ok
    end
  end

  defp required("", _webhook),
    do: {:error, UserError.new("Name und Webhook sind erforderlich.", "Name and webhook are required.")}

  defp required(_name, ""),
    do: {:error, UserError.new("Name und Webhook sind erforderlich.", "Name and webhook are required.")}

  defp required(_name, _webhook), do: :ok

  defp existing(nil, _opts), do: nil
  defp existing(id, opts), do: CollaborationChannel |> Ash.Query.filter(id == ^id) |> Ash.read_one!(opts)

  defp blank_nil(nil), do: nil
  defp blank_nil(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: value)
  defp blank_nil(value), do: value
end

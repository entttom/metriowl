defmodule Revadra.Notifications.Changes.CollaborationChannelFields do
  @moduledoc """
  Validation of a Slack/Teams channel (`saveCollaborationChannel` in src/lib/collaboration.ts): name and webhook are
  required, the webhook must pass the external-URL guard ("Slack Webhook" / "Teams Webhook"). The webhook is
  encrypted; a given signing secret is encrypted, a blank one keeps the stored secret.
  """
  use Ash.Resource.Change

  alias Revadra.Notifications.InvalidInput
  alias Revadra.UserError

  @impl true
  def change(changeset, _opts, _context) do
    name = changeset |> Ash.Changeset.get_attribute(:name) |> to_string() |> String.trim()
    webhook = changeset |> Ash.Changeset.get_argument(:webhook) |> to_string() |> String.trim()
    secret = changeset |> Ash.Changeset.get_argument(:signing_secret) |> to_string() |> String.trim()
    kind = Ash.Changeset.get_attribute(changeset, :kind)
    label = if kind == "slack", do: "Slack Webhook", else: "Teams Webhook"
    tenant_id = Revadra.Tenancy.tenant_id_from_prefix(changeset.tenant)

    cond do
      kind not in ["slack", "teams"] ->
        error(changeset, :kind, UserError.new("Unbekannter Kanal-Typ.", "Unknown channel type."))

      name == "" or webhook == "" ->
        error(changeset, :name, UserError.new("Name und Webhook sind erforderlich.", "Name and webhook are required."))

      true ->
        case Revadra.ExternalHTTP.validate_external_http_url(webhook, label) do
          {:error, user_error} ->
            error(changeset, :webhook, user_error)

          {:ok, _} ->
            changeset
            |> Ash.Changeset.force_change_attribute(:name, name)
            |> Ash.Changeset.force_change_attribute(
              :webhook_encrypted,
              Revadra.Crypto.encrypt_secret(tenant_id, webhook)
            )
            |> put_secret(tenant_id, secret)
            |> blank_app_to_nil()
        end
    end
  end

  defp put_secret(changeset, _tenant_id, ""), do: changeset

  defp put_secret(changeset, tenant_id, secret),
    do:
      Ash.Changeset.force_change_attribute(
        changeset,
        :signing_secret_encrypted,
        Revadra.Crypto.encrypt_secret(tenant_id, secret)
      )

  defp error(changeset, field, user_error), do: Ash.Changeset.add_error(changeset, InvalidInput.new(field, user_error))

  defp blank_app_to_nil(changeset) do
    if Ash.Changeset.get_attribute(changeset, :app_id) in ["", nil],
      do: Ash.Changeset.force_change_attribute(changeset, :app_id, nil),
      else: changeset
  end
end

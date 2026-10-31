defmodule Revadra.Notifications.Changes.WebhookFields do
  @moduledoc """
  Validation of a webhook endpoint (`saveWebhookEndpoint` in src/lib/webhooks.ts): name and URL are required, the
  URL must pass the external-URL guard, at least one known event (or `*`) must be selected. The URL is encrypted;
  the events are stored as JSON.
  """
  use Ash.Resource.Change

  alias Revadra.Notifications.{InvalidInput, Webhooks}
  alias Revadra.UserError

  @impl true
  def change(changeset, _opts, _context) do
    name = changeset |> Ash.Changeset.get_attribute(:name) |> to_string() |> String.trim()
    url = changeset |> Ash.Changeset.get_argument(:url) |> to_string() |> String.trim()
    events = changeset |> Ash.Changeset.get_argument(:events) |> List.wrap() |> Enum.map(&to_string/1)
    events = events |> Enum.filter(&(&1 in Webhooks.events() or &1 == "*")) |> Enum.uniq()

    cond do
      name == "" or url == "" ->
        error(
          changeset,
          :name,
          UserError.new("Name und Webhook-URL sind erforderlich.", "Name and webhook URL are required.")
        )

      url_error = url_error(url) ->
        error(changeset, :url, url_error)

      events == [] ->
        error(
          changeset,
          :events,
          UserError.new("Bitte mindestens ein Ereignis auswählen.", "Please select at least one event.")
        )

      true ->
        tenant_id = Revadra.Tenancy.tenant_id_from_prefix(changeset.tenant)

        changeset
        |> Ash.Changeset.force_change_attribute(:name, name)
        |> Ash.Changeset.force_change_attribute(:url_encrypted, Revadra.Crypto.encrypt_secret(tenant_id, url))
        |> Ash.Changeset.force_change_attribute(:events_json, Jason.encode!(events))
        |> blank_app_to_nil()
    end
  end

  defp url_error(url) do
    case Revadra.ExternalHTTP.validate_external_http_url(url, "Webhook-URL") do
      {:ok, _} -> nil
      {:error, error} -> error
    end
  end

  defp error(changeset, field, user_error), do: Ash.Changeset.add_error(changeset, InvalidInput.new(field, user_error))

  defp blank_app_to_nil(changeset) do
    if Ash.Changeset.get_attribute(changeset, :app_id) in ["", nil],
      do: Ash.Changeset.force_change_attribute(changeset, :app_id, nil),
      else: changeset
  end
end

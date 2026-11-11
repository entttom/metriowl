defmodule ReviewRelayWeb.AuditLabels do
  @moduledoc """
  Human-readable de/en labels for audit-log events and entity types. One table for the whole app lives in
  `ReviewRelay.Auth.EventLabels`; this module is the name the intelligence pages use for it.
  """

  alias ReviewRelay.Auth.EventLabels

  @doc ~s|Label for an audit event; unknown events fall back to "Entity · humanized action".|
  defdelegate event_label(event, locale), to: EventLabels

  @doc ~s|Label for an audit entity type (e.g. "known_issue" → "Bekanntes Problem").|
  defdelegate entity_label(entity_type, locale), to: EventLabels

  @doc "Coarse category used for filtering the activity log."
  defdelegate event_category(event), to: EventLabels, as: :category
end

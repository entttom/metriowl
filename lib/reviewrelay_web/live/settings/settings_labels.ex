defmodule ReviewRelayWeb.SettingsLabels do
  @moduledoc "Labels shared by the settings pages (port of `src/app/settings/_components/labels.ts`)."
  use Gettext, backend: ReviewRelayWeb.Gettext

  def role_label("admin"), do: "Admin"
  def role_label("editor"), do: dgettext("settings", "Editor")
  def role_label(_), do: dgettext("settings", "Viewer")

  def drill_label("passed"), do: dgettext("settings", "Passed")
  def drill_label("failed"), do: dgettext("settings", "Failed")

  def drill_label(status),
    do: ReviewRelayWeb.UILabels.workflow_state_label(status, Gettext.get_locale(ReviewRelayWeb.Gettext))

  def drill_tone("passed"), do: "good"
  def drill_tone("failed"), do: "bad"
  def drill_tone(_), do: "warn"

  @doc "JSON list stored as text → list of strings (invalid → [])."
  def safe_list(value) do
    case Jason.decode(to_string(value || "[]")) do
      {:ok, list} when is_list(list) -> Enum.map(list, &to_string/1)
      _ -> []
    end
  end

  def event_label("review.created"), do: dgettext("settings", "New review")
  def event_label("review.rating_changed"), do: dgettext("settings", "Rating changed")
  def event_label("incident.created"), do: dgettext("settings", "Incident created")
  def event_label("known_issue.fixed"), do: dgettext("settings", "Known issue fixed")
  def event_label("feature_request.threshold_reached"), do: dgettext("settings", "Feature request threshold reached")
  def event_label("quality_gate.blocked"), do: dgettext("settings", "Quality gate blocked")
  def event_label(event), do: event

  def scope_label("reviews:read"), do: dgettext("settings", "Read reviews")
  def scope_label("analytics:read"), do: dgettext("settings", "Read analytics")
  def scope_label("incidents:read"), do: dgettext("settings", "Read incidents")
  def scope_label("usage:read"), do: dgettext("settings", "Read product analytics")
  def scope_label("notes:write"), do: dgettext("settings", "Write notes")
  def scope_label("responses:write"), do: dgettext("settings", "Write and send responses")
  def scope_label("reviews:publish"), do: dgettext("settings", "Publish responses (admin tokens only)")
  def scope_label(scope), do: scope

  def provider_label("sentry"), do: "Sentry"
  def provider_label("crashlytics"), do: "Firebase Crashlytics"
  def provider_label("generic"), do: dgettext("settings", "Compatible source")
  def provider_label("github"), do: "GitHub"
  def provider_label("jira"), do: "Jira"
  def provider_label("linear"), do: "Linear"
  def provider_label("statuspage"), do: "Statuspage.io"
  def provider_label("apple"), do: "Apple"
  def provider_label("google"), do: "Google"
  def provider_label("webdav"), do: "WebDAV"
  def provider_label("s3"), do: "S3"
  def provider_label(provider), do: provider
end

defmodule ReviewRelayWeb.OnboardingCopy do
  @moduledoc "Shared onboarding copy (onboarding page, dashboard setup card, navigation) – port of `src/components/onboarding/copy.ts`."
  use Gettext, backend: ReviewRelayWeb.Gettext

  @doc "`%{title, why}` per step id."
  def step_copy do
    %{
      "store" => %{
        title: dgettext("settings", "Connect a store"),
        why:
          dgettext(
            "settings",
            "ReviewRelay reads reviews straight from App Store Connect or Google Play and publishes your responses there."
          )
      },
      "apps" => %{
        title: dgettext("settings", "Import your apps"),
        why: dgettext("settings", "For each app you can later define tone, approvals and ownership.")
      },
      "reviews" => %{
        title: dgettext("settings", "Fetch the first reviews"),
        why: dgettext("settings", "From then on the work queue fills up on its own – nothing else to trigger.")
      },
      "ai" => %{
        title: dgettext("settings", "Set up AI responses"),
        why:
          dgettext(
            "settings",
            "With an OpenAI key you get response drafts, classification and translations at the click of a button."
          )
      },
      "team" => %{
        title: dgettext("settings", "Invite your team"),
        why: dgettext("settings", "Share the workload, work with approvals and keep ownership clear.")
      },
      "notifications" => %{
        title: dgettext("settings", "Set up notifications"),
        why: dgettext("settings", "Hear about critical reviews and overdue responses without checking all the time.")
      },
      "security" => %{
        title: dgettext("settings", "Secure your account"),
        why:
          dgettext(
            "settings",
            "As an administrator you manage keys and customer data – protect the account with 2FA or a passkey."
          )
      },
      "style" => %{
        title: dgettext("settings", "Define your response style"),
        why:
          dgettext(
            "settings",
            "Tone, form of address, support contact and templates keep responses consistent – with or without AI."
          )
      }
    }
  end

  @doc "Label of a step status."
  def status_label(%{status: status}), do: status_label(status)
  def status_label("done"), do: dgettext("settings", "Done")
  def status_label("next"), do: dgettext("settings", "Up next")
  def status_label("todo"), do: dgettext("settings", "To do")
  def status_label("optional"), do: dgettext("settings", "Optional")
  def status_label("recommended"), do: dgettext("settings", "Recommended")
  def status_label("skipped"), do: dgettext("settings", "Skipped")

  @doc "\"every 5 minutes\" style label of the poll interval."
  def poll_interval_label(seconds) when rem(seconds, 3600) == 0 do
    hours = div(seconds, 3600)
    dngettext("settings", "every hour", "every %{count} hours", hours)
  end

  def poll_interval_label(seconds) when rem(seconds, 60) == 0 do
    minutes = div(seconds, 60)
    dngettext("settings", "every minute", "every %{count} minutes", minutes)
  end

  def poll_interval_label(seconds), do: dgettext("settings", "every %{count} seconds", count: seconds)
end

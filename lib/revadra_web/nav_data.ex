defmodule RevadraWeb.NavData do
  @moduledoc """
  Badge counts for the navigation. Each count is provided by the owning area through an optional function; a
  missing implementation counts as zero so the shell works while areas are being ported:

    * `Revadra.Notifications.Inbox.unread_count(actor)` – unread notifications (web channel)
    * `Revadra.Reviews.Approvals.pending_count(actor)` – drafts awaiting approval (admins)
    * `Revadra.Onboarding.nav_summary(actor)` – `%{settled, total, visible}` for the setup entry
  """

  def counts(nil), do: %{unread: 0, approvals: 0, setup: nil}

  def counts(actor) do
    %{
      unread: call(Revadra.Notifications.Inbox, :unread_count, [actor], 0),
      approvals:
        if(Revadra.Actor.admin?(actor),
          do: call(Revadra.Reviews.Approvals, :pending_count, [actor], 0),
          else: 0
        ),
      setup: call(Revadra.Onboarding, :nav_summary, [actor], nil)
    }
  end

  defp call(module, fun, args, default) do
    if Code.ensure_loaded?(module) and function_exported?(module, fun, length(args)) do
      apply(module, fun, args)
    else
      default
    end
  rescue
    _ -> default
  end
end

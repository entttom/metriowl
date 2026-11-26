defmodule MetriOwlWeb.NavData do
  @moduledoc """
  Badge counts for the navigation, provided by the owning areas:

    * `MetriOwl.Notifications.Inbox.unread_count/1` – unread notifications (web channel)
    * `MetriOwl.Reviews.Approvals.pending_count/1` – drafts awaiting approval (admins)
    * `MetriOwl.Onboarding.nav_summary/1` – `%{settled, total, visible}` for the setup entry (admins)

  `MetriOwlWeb.LiveHooks` keeps the result in the `nav_counts` assign and refreshes it on `:notifications_changed`.
  """

  alias MetriOwl.Actor

  def counts(%Actor{kind: :user} = actor) do
    %{
      unread: MetriOwl.Notifications.Inbox.unread_count(actor),
      approvals: if(Actor.admin?(actor), do: MetriOwl.Reviews.Approvals.pending_count(actor), else: 0),
      setup: MetriOwl.Onboarding.nav_summary(actor)
    }
  end

  def counts(_actor), do: %{unread: 0, approvals: 0, setup: nil}
end

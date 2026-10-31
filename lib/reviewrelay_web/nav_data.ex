defmodule ReviewRelayWeb.NavData do
  @moduledoc """
  Badge counts for the navigation, provided by the owning areas:

    * `ReviewRelay.Notifications.Inbox.unread_count/1` – unread notifications (web channel)
    * `ReviewRelay.Reviews.Approvals.pending_count/1` – drafts awaiting approval (admins)
    * `ReviewRelay.Onboarding.nav_summary/1` – `%{settled, total, visible}` for the setup entry (admins)

  `ReviewRelayWeb.LiveHooks` keeps the result in the `nav_counts` assign and refreshes it on `:notifications_changed`.
  """

  alias ReviewRelay.Actor

  def counts(%Actor{kind: :user} = actor) do
    %{
      unread: ReviewRelay.Notifications.Inbox.unread_count(actor),
      approvals: if(Actor.admin?(actor), do: ReviewRelay.Reviews.Approvals.pending_count(actor), else: 0),
      setup: ReviewRelay.Onboarding.nav_summary(actor)
    }
  end

  def counts(_actor), do: %{unread: 0, approvals: 0, setup: nil}
end

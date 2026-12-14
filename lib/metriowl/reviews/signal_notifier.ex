defmodule MetriOwl.Reviews.SignalNotifier do
  @moduledoc """
  Refresh signals of the reviews area for the MetriOwl apps (`MetriOwl.Notifications.Signals`, change
  `add-mobile-app-foundation`, task 8.3).

  As an Ash notifier of `Review` and `ReviewDraft` it signals

    * `reviews` when the status of a review changes,
    * `approvals` when a draft starts or stops waiting for approval.

  New and changed store reviews are signalled once per app and poll (`reviews` and `rating`) by
  `MetriOwl.Reviews.Poller`; status changes written with a bulk update (`Records.claim_version/4`,
  `Records.bump_version/3`, expired snoozes) call `touch/3` directly, because bulk updates send no notifications.

  The module that receives the calls is configurable (`config :metriowl, :signals_module`), so tests can watch them.
  """
  use Ash.Notifier

  require Ash.Query

  alias MetriOwl.Reviews.{Review, ReviewDraft}
  alias MetriOwl.Tenancy

  @impl true
  def notify(%Ash.Notifier.Notification{resource: Review, action: %{type: :update}} = notification) do
    %{data: review, changeset: changeset} = notification

    if changeset && changeset.data.status != review.status,
      do: touch(tenant_id(changeset), "reviews", app_id: review.app_id)

    :ok
  end

  def notify(%Ash.Notifier.Notification{resource: ReviewDraft, action: %{type: type}} = notification)
      when type in [:create, :update] do
    %{data: draft, changeset: changeset} = notification
    before = if type == :update and changeset, do: changeset.data.status

    if (changeset && before != draft.status) and "awaiting_approval" in [before, draft.status] do
      tenant_id = tenant_id(changeset)
      touch(tenant_id, "approvals", app_id: app_id(tenant_id, draft.review_id))
    end

    :ok
  end

  def notify(_notification), do: :ok

  @doc "Sends one refresh signal through the configured signals module. Never raises."
  def touch(nil, _topic, _opts), do: :ok

  def touch(tenant_id, topic, opts) do
    Application.get_env(:metriowl, :signals_module, MetriOwl.Notifications.Signals).touch(tenant_id, topic, opts)
  end

  defp tenant_id(%{tenant: "tenant_" <> _ = prefix}), do: Tenancy.tenant_id_from_prefix(prefix)
  defp tenant_id(_changeset), do: nil

  defp app_id(nil, _review_id), do: nil

  defp app_id(tenant_id, review_id) do
    Review
    |> Ash.Query.filter(id == ^review_id)
    |> Ash.Query.select([:app_id])
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
    |> case do
      %{app_id: app_id} -> app_id
      _ -> nil
    end
  end
end

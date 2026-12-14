defmodule MetriOwl.Reviews.Poller do
  @moduledoc """
  Store polling per tenant (owner: Reviews; polling part of `src/lib/review-service.ts`, `pollAllGooglePlayReviews`,
  `mapReviewVersions`, `syncAllReleaseNotes`). Called by the scheduler when the poll interval is due and by the
  "Fetch reviews" button. One pass: due snoozes → publish reconciliation → pending_publish refresh → App Store →
  Google Play → version mapping. The first poll of an app imports as `imported` without notifications; new reviews
  call `MetriOwl.Notifications.Delivery.notify_new_review/2`.
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Reviews.SignalNotifier

  alias MetriOwl.Reviews.{
    App,
    AppStore,
    AppStoreConnection,
    Deps,
    GooglePlay,
    GooglePlayConnection,
    Publishing,
    Records,
    ReleaseNotes,
    Review
  }

  alias MetriOwl.Tenancy

  @doc """
  One poll pass. Runs under an advisory lock per tenant (no overlapping polls). Returns `{:ok, summary}` with
  `%{snoozes, reconciled, refreshed, app_store: %{created, failed}, google_play: %{created, updated, failed},
  versions_mapped}` or `{:ok, %{skipped: :locked}}`.
  """
  def poll_tenant(tenant_id, opts \\ []) do
    key = "reviews-poll:" <> tenant_id

    case :global.trans({key, self()}, fn -> run(tenant_id, opts) end, [node()], 0) do
      :aborted -> {:ok, %{skipped: :locked}}
      result -> result
    end
  end

  @doc """
  "Fetch reviews" outside the dashboard (REST, MCP): queues a poll pass of the actor's tenant, followed by the
  processing pass (`MetriOwl.Workers.StorePoll`), tenant admins only. Returns `{:ok, %{queued: true, already_queued:
  boolean}}` (a pass that is already queued or running is not queued twice) or `{:error, %UserError{}}`.
  """
  def request_poll(%MetriOwl.Actor{} = actor) do
    if MetriOwl.Actor.admin?(actor) do
      case MetriOwl.Workers.StorePoll.enqueue_now(actor.tenant_id) do
        {:ok, job} ->
          MetriOwl.Audit.log(actor.tenant_id, "reviews.poll_requested",
            entity_type: "reviews",
            user_id: actor.user_id,
            actor: Records.actor_label(actor),
            detail: %{alreadyQueued: job.conflict?}
          )

          {:ok, %{queued: true, already_queued: job.conflict?}}

        {:error, _reason} ->
          {:error,
           MetriOwl.UserError.new(
             "Der Abruf konnte nicht gestartet werden. Bitte erneut versuchen.",
             "The fetch could not be started. Please try again."
           )}
      end
    else
      {:error, MetriOwl.UserError.new("Nur Admins dürfen Reviews abrufen.", "Only admins may fetch reviews.")}
    end
  end

  defp run(tenant_id, _opts) do
    snoozes = process_due_snoozes(tenant_id)
    reconciled = safe(fn -> Publishing.reconcile_attempts(tenant_id) end, 0)
    refreshed = refresh_pending(tenant_id)
    app_store = poll_app_store(tenant_id)
    google = poll_google_play(tenant_id)
    mapped = map_versions(tenant_id)

    {:ok,
     %{
       snoozes: snoozes,
       reconciled: reconciled,
       refreshed: refreshed,
       app_store: app_store,
       google_play: google,
       versions_mapped: mapped
     }}
  end

  defp safe(fun, default) do
    fun.()
  rescue
    error ->
      Logger.error("[worker] review poll step failed: #{Exception.message(error)}")
      default
  end

  @doc "Release-notes sync (every 6 h, right after a poll)."
  def sync_release_notes(tenant_id), do: ReleaseNotes.sync_all(tenant_id)

  defp sys(tenant_id), do: Tenancy.system_opts(tenant_id)

  @doc false
  def process_due_snoozes(tenant_id) do
    now = Records.now()

    Review
    |> Ash.Query.filter(status == "snoozed" and not is_nil(snoozed_until) and snoozed_until <= ^now)
    |> Ash.read!(sys(tenant_id))
    |> Enum.count(fn review ->
      # Claim atomically: an overlapping poll must not notify the same review twice.
      claimed =
        Review
        |> Ash.Query.filter(id == ^review.id and status == "snoozed")
        |> Ash.bulk_update(
          :update,
          %{status: "new", snoozed_until: nil},
          Tenancy.system_opts(tenant_id, strategy: [:atomic], return_records?: true)
        )

      case claimed do
        %Ash.BulkResult{records: [claimed_review]} ->
          notify(tenant_id, claimed_review)
          SignalNotifier.touch(tenant_id, "reviews", app_id: claimed_review.app_id)

          MetriOwl.Audit.log(tenant_id, "review.snooze_expired",
            entity_type: "review",
            entity_id: review.id,
            actor: "worker"
          )

          true

        _ ->
          false
      end
    end)
  end

  defp notify(tenant_id, review) do
    case Deps.delivery().notify_new_review(tenant_id, review) do
      {:error, reason} -> mark_error(tenant_id, review, reason)
      _ -> :ok
    end
  rescue
    error -> mark_error(tenant_id, review, Exception.message(error))
  end

  defp mark_error(tenant_id, review, reason) do
    current = Records.get_review(tenant_id, review.id)
    if current, do: Records.update_review!(tenant_id, current, %{status: "error", error: AppStore.error_text(reason)})
    :error
  end

  defp refresh_pending(tenant_id) do
    Review
    |> Ash.Query.filter(status == "pending_publish")
    |> Ash.read!(sys(tenant_id))
    |> Enum.count(fn review ->
      case AppStore.get_review_response(tenant_id, review) do
        {:ok, data} ->
          state = get_in(data, ["attributes", "state"])
          body = get_in(data, ["attributes", "responseBody"]) || review.published_response_body

          Records.update_review!(tenant_id, review, %{
            status: if(state == "PUBLISHED", do: "published", else: "pending_publish"),
            published_response_id: data["id"],
            published_response_body: body,
            published_response_state: state,
            error: nil
          })

          true

        {:error, reason} ->
          Records.update_review!(tenant_id, review, %{error: AppStore.error_text(reason)})
          false
      end
    end)
  end

  # Ids of the disabled store accounts of a kind: their apps are paused (nothing is fetched, no error is written).
  defp disabled_ids(tenant_id, resource) do
    resource
    |> Ash.Query.filter(enabled == false)
    |> Ash.read!(sys(tenant_id))
    |> MapSet.new(& &1.id)
  end

  defp poll_app_store(tenant_id) do
    disabled = disabled_ids(tenant_id, AppStoreConnection)

    App
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(sys(tenant_id))
    |> Enum.filter(&(AppStore.app_store_app?(&1) and not MapSet.member?(disabled, &1.connection_id)))
    |> Enum.reduce(%{created: 0, failed: 0}, fn app, acc ->
      case poll_app_store_app(tenant_id, app) do
        {:ok, created} -> %{acc | created: acc.created + created}
        {:error, _} -> %{acc | failed: acc.failed + 1}
      end
    end)
  end

  @doc "Polls one App Store app (baseline: 1 page, imported; afterwards up to 20 pages)."
  def poll_app_store_app(tenant_id, app) do
    baseline = is_nil(app.last_polled_at)

    case AppStore.list_latest_reviews(tenant_id, app, if(baseline, do: 1, else: 20)) do
      {:ok, remote} ->
        created = Enum.count(remote, &insert_app_store_review(tenant_id, app, &1, baseline))
        Records.update!(tenant_id, app, %{last_polled_at: Records.now(), last_error: nil})
        signal_reviews(tenant_id, app, created, 0)
        {:ok, created}

      {:error, reason} ->
        message = AppStore.error_text(reason)
        Logger.error("[worker] App Store polling failed for #{app.name}: #{message}")
        Records.update!(tenant_id, app, %{last_error: message})
        {:error, message}
    end
  end

  defp insert_app_store_review(tenant_id, app, item, baseline) do
    apple_id = item["id"]
    attrs = item["attributes"] || %{}

    exists? = Review |> Ash.Query.filter(apple_review_id == ^apple_id) |> Ash.exists?(sys(tenant_id))

    if exists? do
      false
    else
      rating = if is_integer(attrs["rating"]), do: attrs["rating"] |> max(1) |> min(5), else: 1

      result =
        Review
        |> Ash.Changeset.for_create(:create, %{
          app_id: app.id,
          apple_review_id: apple_id,
          rating: rating,
          title: blank(attrs["title"]),
          body: blank(attrs["body"]),
          reviewer_nickname: blank(attrs["reviewerNickname"]),
          territory: blank(attrs["territory"]),
          apple_created_at: MetriOwl.Reviews.Display.utc_datetime_or_nil(attrs["createdDate"]),
          status: if(baseline, do: "imported", else: "new"),
          source: "app_store"
        })
        |> Ash.create(sys(tenant_id))

      case result do
        {:ok, review} ->
          unless baseline, do: notify(tenant_id, review)
          true

        # A concurrent poll inserted the same review meanwhile (unique index).
        {:error, _} ->
          false
      end
    end
  end

  defp blank(nil), do: nil
  defp blank(""), do: nil
  defp blank(value), do: value

  defp poll_google_play(tenant_id) do
    disabled = disabled_ids(tenant_id, GooglePlayConnection)

    App
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(sys(tenant_id))
    # Like the App Store: the apps of a disabled account are paused instead of failing with "disabled" every poll.
    |> Enum.reject(&MapSet.member?(disabled, &1.google_play_connection_id))
    |> Enum.reduce(%{created: 0, updated: 0, failed: 0}, fn app, acc ->
      # Like the Node.js version, Google Play reviews are not sent to Telegram here; the delivery pass creates the
      # in-app/email notifications for reviews without notification_generated_at.
      case GooglePlay.poll_app(tenant_id, app) do
        {:ok, result} ->
          signal_reviews(tenant_id, app, result.created, result.updated)
          %{acc | created: acc.created + result.created, updated: acc.updated + result.updated}

        {:error, message} ->
          Logger.warning("[worker] Google Play polling failed for #{app.name}: #{message}")
          %{acc | failed: acc.failed + 1}
      end
    end)
  end

  # One refresh signal per app and poll for the MetriOwl apps: new reviews change the list and the daily rating,
  # changed reviews only the list. A poll without changes signals nothing.
  defp signal_reviews(tenant_id, app, created, updated) do
    if created + updated > 0, do: SignalNotifier.touch(tenant_id, "reviews", app_id: app.id)
    if created > 0, do: SignalNotifier.touch(tenant_id, "rating", app_id: app.id)
    :ok
  end

  defp map_versions(tenant_id) do
    disabled = disabled_ids(tenant_id, AppStoreConnection)

    App
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(sys(tenant_id))
    |> Enum.filter(&(AppStore.app_store_app?(&1) and not MapSet.member?(disabled, &1.connection_id)))
    |> Enum.reduce(0, fn app, mapped ->
      case AppStore.map_review_versions(tenant_id, app) do
        {:ok, %{mapped: n}} ->
          mapped + n

        {:error, reason} ->
          Logger.warning("[worker] version mapping failed for #{app.name}: #{AppStore.error_text(reason)}")
          mapped
      end
    end)
  end
end

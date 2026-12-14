defmodule MetriOwl.Reviews.SignalsTest do
  @moduledoc """
  Refresh signals of the reviews area for the MetriOwl apps (`add-mobile-app-foundation`, task 8.3): new store reviews
  signal `reviews` and `rating` once per app and poll, a status change `reviews`, a draft that starts or stops waiting
  for approval `approvals`; writes without such a change signal nothing.
  """
  use MetriOwl.DataCase, async: false

  import MetriOwl.ReviewsFixtures

  alias MetriOwl.Reviews.{Poller, Records, Review, ReviewDraft}
  alias MetriOwl.SignalProbe

  setup do
    tenant = TestTenants.a()
    SignalProbe.install()
    %{tenant: tenant, tenant_id: String.downcase(tenant.id)}
  end

  defp json(conn, body) do
    conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(200, Jason.encode!(body))
  end

  defp item(id, rating) do
    %{"id" => id, "attributes" => %{"rating" => rating, "body" => "Text", "createdDate" => "2026-03-01T09:00:00-08:00"}}
  end

  test "a poll with new reviews signals reviews and rating once per app, a poll without changes nothing",
       %{tenant: tenant, tenant_id: tenant_id} do
    conn = asc_connection_fixture(tenant)
    app = app_fixture(tenant, %{connection_id: conn.id, apple_id: "app-sig"})

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      case conn.request_path do
        "/v1/apps/app-sig/customerReviews" -> json(conn, %{data: :persistent_term.get({__MODULE__, :apple}, [])})
        _ -> json(conn, %{data: []})
      end
    end)

    on_exit(fn -> :persistent_term.erase({__MODULE__, :apple}) end)
    :persistent_term.put({__MODULE__, :apple}, [item("s-1", 4), item("s-2", 2), item("s-3", 5)])
    assert {:ok, 3} = Poller.poll_app_store_app(tenant.id, app)

    app_id = app.id

    assert [{^tenant_id, "reviews", [app_id: ^app_id]}, {^tenant_id, "rating", [app_id: ^app_id]}] =
             SignalProbe.take()

    assert {:ok, 0} = Poller.poll_app_store_app(tenant.id, Ash.get!(MetriOwl.Reviews.App, app.id, sys(tenant)))
    assert SignalProbe.take() == []
  end

  test "a status change signals reviews once, other changes nothing", %{tenant: tenant, tenant_id: tenant_id} do
    app = app_fixture(tenant)
    review = review_fixture(tenant, app, %{status: "new"})
    SignalProbe.take()
    app_id = app.id

    review = Records.update_review!(tenant.id, review, %{status: "ignored"})
    assert [{^tenant_id, "reviews", [app_id: ^app_id]}] = SignalProbe.take()

    Records.update_review!(tenant.id, review, %{detected_language: "de"})
    assert SignalProbe.take() == []

    # The database trigger bumped edit_version: read the current row before the optimistic lock.
    review = Ash.get!(Review, review.id, sys(tenant))

    # Written with a bulk update (optimistic lock): also one signal.
    {:ok, _} = Records.claim_version(tenant.id, review.id, review.edit_version, %{status: "new"})
    assert [{^tenant_id, "reviews", [app_id: ^app_id]}] = SignalProbe.take()

    # A direct Ash update (not through Records) is seen by the notifier too.
    Review
    |> Ash.get!(review.id, sys(tenant))
    |> Ash.Changeset.for_update(:update, %{status: "answered"})
    |> Ash.update!(sys(tenant))

    assert [{^tenant_id, "reviews", _}] = SignalProbe.take()
  end

  test "a draft that starts or stops waiting for approval signals approvals", %{tenant: tenant, tenant_id: tenant_id} do
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)
    SignalProbe.take()
    app_id = app.id

    draft = Records.create!(tenant.id, ReviewDraft, %{review_id: review.id, body: "Danke", status: "draft"})
    assert SignalProbe.take() == []

    draft = Records.update!(tenant.id, draft, %{status: "awaiting_approval"})
    assert [{^tenant_id, "approvals", [app_id: ^app_id]}] = SignalProbe.take()

    draft = Records.update!(tenant.id, draft, %{body: "Vielen Dank"})
    assert SignalProbe.take() == []

    Records.update!(tenant.id, draft, %{status: "approved"})
    assert [{^tenant_id, "approvals", [app_id: ^app_id]}] = SignalProbe.take()
  end
end

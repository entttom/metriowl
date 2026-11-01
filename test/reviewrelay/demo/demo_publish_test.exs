defmodule ReviewRelay.DemoPublishTest do
  # Simulated publishing in demo mode (ReviewRelay.DemoMode.simulated_store_response/1): the full publish flow runs
  # without an App Store or Google Play connection and without any HTTP request.
  use ReviewRelay.DataCase, async: false

  import Phoenix.LiveViewTest, only: [render_component: 2]
  import ReviewRelay.ReviewsFixtures, only: [draft_fixture: 3]

  alias ReviewRelay.DemoMode
  alias ReviewRelay.Reviews.{Publishing, Records, ReviewDraft, ReviewPublishAttempt}
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    admin = user_fixture(tenant, %{role: "admin", access_all_apps: true})
    app = app_fixture(tenant, %{name: "Pulse"})

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn _conn -> flunk("no HTTP request may leave the demo") end)
    Application.put_env(:reviewrelay, :demo_mode, true)
    on_exit(fn -> Application.put_env(:reviewrelay, :demo_mode, false) end)

    %{tenant: tenant, admin: admin, app: app}
  end

  for source <- ["app_store", "google_play"] do
    test "a #{source} response is published without a store connection", %{tenant: tenant, admin: admin, app: app} do
      review = review_fixture(tenant, app, %{rating: 4, body: "Gute App, danke!", source: unquote(source)})
      draft = draft_fixture(tenant, review, %{body: "Danke für dein Feedback!"})

      assert {:ok, %{data: %{state: "published", store_state: "PUBLISHED", response_id: "demo-" <> _}} = feedback} =
               Publishing.publish(tenant.id, ReviewRelay.Fixtures.actor(tenant, admin), review.id, draft.id)

      {_de, en} = feedback.detail
      assert en =~ "Demo: simulated, nothing was sent to"

      published = Records.get_review(tenant.id, review.id)
      assert published.status == "published"
      assert published.published_response_body == "Danke für dein Feedback!"
      assert DemoMode.simulated_response?(published.published_response_id)
      assert Ash.get!(ReviewDraft, draft.id, Tenancy.system_opts(tenant.id)).status == "submitted"

      # No reconciliation marker: there is no store to compare with later.
      assert ReviewPublishAttempt |> Ash.read!(Tenancy.system_opts(tenant.id)) == []
    end
  end

  test "the review detail shows a store-style preview of a simulated response", %{tenant: tenant, app: app} do
    review =
      review_fixture(tenant, app, %{
        rating: 4,
        title: "Fast perfekt",
        body: "Gute App",
        published_response_body: "Danke dir!",
        published_response_id: "demo-0011223344556677",
        published_response_state: "PUBLISHED"
      })

    html = render_component(&ReviewRelayWeb.DemoComponents.store_preview/1, review: review, store: "App Store")

    assert html =~ "Antwort des Entwicklers"
    assert html =~ "Danke dir!"
    assert html =~ "★★★★☆"
    assert html =~ "nur simuliert"
  end

  test "only demo response ids count as simulated" do
    assert DemoMode.simulated_response?("demo-00aa")
    refute DemoMode.simulated_response?("1234567")
    refute DemoMode.simulated_response?(nil)
  end
end

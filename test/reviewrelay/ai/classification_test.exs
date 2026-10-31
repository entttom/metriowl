defmodule ReviewRelay.AI.ClassificationTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  require Ash.Query

  alias ReviewRelay.AI.{Classification, ReviewClassificationState}
  alias ReviewRelay.Reviews.ReviewLabelAssignment
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, opts: Tenancy.system_opts(tenant.id)}
  end

  defp state(opts, review_id),
    do: Ash.get!(ReviewClassificationState, review_id, Keyword.put(opts, :not_found_error?, false))

  test "auto classification stores labels once, marks done and audits", %{tenant: tenant, opts: opts} do
    configure_openai(tenant)
    auto = app_fixture(tenant, %{auto_classify_reviews: true})
    manual = app_fixture(tenant, %{auto_classify_reviews: false})
    review = review_fixture(tenant, auto)
    other = review_fixture(tenant, manual)
    imported = review_fixture(tenant, auto, %{status: "imported"})
    stub_openai(~s(["bug","crash"]))

    assert %{completed: 1, failed: 0} = Classification.process_automatic(tenant.id)
    assert %{status: "done", error: nil} = state(opts, review.id)
    assert state(opts, other.id) == nil
    assert state(opts, imported.id) == nil

    assignments = ReviewLabelAssignment |> Ash.Query.filter(review_id == ^review.id) |> Ash.read!(opts)
    assert Enum.map(assignments, & &1.source) == ["ai_auto", "ai_auto"]
    assert [%{detail: detail}] = audit_events(tenant, "review.labels_auto_classified")
    assert Enum.sort(Jason.decode!(detail)["labels"]) == ["bug", "crash"]

    # one attempt per review
    assert %{completed: 0, failed: 0} = Classification.process_automatic(tenant.id)

    # manual re-classification does not duplicate assignments
    assert {:ok, _} = Classification.classify_and_store(tenant.id, review.id)
    assert length(ReviewLabelAssignment |> Ash.Query.filter(review_id == ^review.id) |> Ash.read!(opts)) == 2
  end

  test "failures are recorded as error state and audited", %{tenant: tenant, opts: opts} do
    configure_openai(tenant)
    review = review_fixture(tenant, app_fixture(tenant, %{auto_classify_reviews: true}))
    stub_openai("no json here")

    assert %{completed: 0, failed: 1} = Classification.process_automatic(tenant.id)
    assert %{status: "error", error: "OpenAI returned an invalid label classification."} = state(opts, review.id)
    assert [_] = audit_events(tenant, "review.labels_auto_classification_failed")

    assert :ok = Classification.reset(tenant.id, review.id)
    assert state(opts, review.id) == nil
  end
end

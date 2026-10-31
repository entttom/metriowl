defmodule ReviewRelay.AI.PoliciesTest do
  # Cross-tenant and role checks for every AI resource (tenant A actor against tenant B data and schema).
  use ReviewRelay.DataCase, async: true

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI
  alias ReviewRelay.Tenancy

  @resources [
    AI.AIDraftExplanation,
    AI.AIModelPrice,
    AI.AIPrivacySetting,
    AI.AIUsage,
    AI.BrandRule,
    AI.OpenaiSetting,
    AI.ResponseStyleSuggestion,
    AI.ReviewClassificationState,
    AI.ReviewLabel,
    AI.ReviewTranslation
  ]

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    %{a: a, b: b, admin_a: actor(a, TestTenants.admin(a))}
  end

  test "an admin of tenant A can never read or write AI data in tenant B's schema", %{b: b, admin_a: admin_a} do
    configure_openai(b)
    app_b = app_fixture(b)
    create!(b, AI.BrandRule, %{app_id: app_b.id, kind: "tone_rule", instruction: "B only"})
    foreign = [actor: admin_a, tenant: Tenancy.prefix(b.id)]

    # Admin-only/member resources raise (strict policies); app-filtered ones return no rows.
    for resource <- @resources do
      result = Ash.read(resource, foreign)

      assert match?({:error, %Ash.Error.Forbidden{}}, result) or result == {:ok, []},
             "#{inspect(resource)} readable across tenants: #{inspect(result)}"
    end

    assert {:error, %Ash.Error.Forbidden{}} = Ash.read(AI.OpenaiSetting, foreign)
    assert {:error, %Ash.Error.Forbidden{}} = Ash.read(AI.ReviewLabel, foreign)
    assert {:ok, []} = Ash.read(AI.BrandRule, foreign)

    assert {:error, %Ash.Error.Forbidden{}} =
             AI.ReviewLabel
             |> Ash.Changeset.for_create(:create, %{name: "X", slug: "cross-x"}, foreign)
             |> Ash.create(foreign)

    assert {:error, %Ash.Error.Forbidden{}} =
             AI.BrandRule
             |> Ash.Changeset.for_create(:create, %{app_id: app_b.id, kind: "tone_rule", instruction: "x"}, foreign)
             |> Ash.create(foreign)
  end

  test "tenant data stays in its own schema", %{a: a, b: b, admin_a: admin_a} do
    configure_openai(b)
    assert Ash.read!(AI.OpenaiSetting, Tenancy.opts(admin_a)) == []
    assert ReviewRelay.AI.OpenAI.configured?(b.id)
    refute ReviewRelay.AI.OpenAI.configured?(a.id)
  end

  test "settings, prices, usage, privacy and style suggestions are admin-only", %{a: a, admin_a: admin_a} do
    configure_openai(a)
    editor = actor(a, user_fixture(a, %{role: "editor"}))

    for resource <- [
          AI.OpenaiSetting,
          AI.AIModelPrice,
          AI.AIUsage,
          AI.AIPrivacySetting,
          AI.ResponseStyleSuggestion,
          AI.ReviewClassificationState
        ] do
      assert {:error, %Ash.Error.Forbidden{}} = Ash.read(resource, Tenancy.opts(editor)),
             "#{inspect(resource)} readable by editor"

      assert {:ok, _} = Ash.read(resource, Tenancy.opts(admin_a))
    end

    # labels are readable by every member, writable by admins only
    assert [_ | _] = Ash.read!(AI.ReviewLabel, Tenancy.opts(editor))

    assert {:error, %Ash.Error.Forbidden{}} =
             AI.ReviewLabel
             |> Ash.Changeset.for_create(:create, %{name: "X", slug: "x-label"}, Tenancy.opts(editor))
             |> Ash.create()

    # usage rows are written by the system only
    assert {:error, %Ash.Error.Forbidden{}} =
             AI.AIUsage
             |> Ash.Changeset.for_create(:create, %{operation: "x", model: "m"}, Tenancy.opts(admin_a))
             |> Ash.create()
  end

  test "app-restricted users only see brand rules, translations and explanations of their apps", %{a: a} do
    mine = app_fixture(a)
    other = app_fixture(a)
    user = user_fixture(a, %{role: "editor", access_all_apps: false})
    create!(a, ReviewRelay.Accounts.UserAppAccess, %{user_id: user.id, app_id: mine.id})
    restricted = Tenancy.opts(actor(a, user))

    create!(a, AI.BrandRule, %{app_id: mine.id, kind: "tone_rule", instruction: "mine"})
    create!(a, AI.BrandRule, %{app_id: other.id, kind: "tone_rule", instruction: "other"})
    assert [%{instruction: "mine"}] = Ash.read!(AI.BrandRule, restricted)

    my_review = review_fixture(a, mine)
    other_review = review_fixture(a, other)

    for review <- [my_review, other_review] do
      create!(a, AI.ReviewTranslation, %{
        review_id: review.id,
        kind: "review_translation",
        target_language: "German",
        body: review.id
      })

      draft = create!(a, ReviewRelay.Reviews.ReviewDraft, %{review_id: review.id, body: "x", source: "ai_web"})
      create!(a, AI.AIDraftExplanation, %{draft_id: draft.id, review_id: review.id, facts_json: "[]"})
    end

    assert [%{body: body}] = Ash.read!(AI.ReviewTranslation, restricted)
    assert body == my_review.id
    assert [%{review_id: review_id}] = Ash.read!(AI.AIDraftExplanation, restricted)
    assert review_id == my_review.id
  end

  test "cost dashboard requires an admin", %{a: a, admin_a: admin_a} do
    editor = actor(a, user_fixture(a, %{role: "editor"}))
    assert %{month: %{calls: 0}, prices: [_ | _]} = ReviewRelay.AI.Usage.cost_dashboard(admin_a)
    assert_raise Ash.Error.Forbidden, fn -> ReviewRelay.AI.Usage.cost_dashboard(editor) end
  end
end

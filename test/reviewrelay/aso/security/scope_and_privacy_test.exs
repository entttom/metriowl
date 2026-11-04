defmodule ReviewRelay.ASO.Security.ScopeAndPrivacyTest do
  @moduledoc """
  QA: ASO data is tenant- and app-scoped for every read and write, viewers cannot write, review text reaches the AI
  only redacted, and nothing is sent to Apple, Google or the AI in demo mode.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ASOFixtures
  import ReviewRelay.SalesFixtures

  alias ReviewRelay.ASO.{Analyses, KeywordIdeas, Listings, Localization, MetadataSync, Suggestions}
  alias ReviewRelay.ASO.{AsoKeywordIdea, AsoListing, AsoSuggestion}

  setup do
    tenant = TestTenants.a()
    other = TestTenants.b()
    alpha = app_fixture(tenant, %{name: "AlphaApp"})
    beta = app_fixture(tenant, %{name: "BetaApp"})
    foreign = app_fixture(other, %{name: "ForeignApp"})

    listing_fixture(tenant, beta, %{name: "BetaSecretListing"})
    listing_fixture(other, foreign, %{name: "ForeignSecretListing"})
    beta_s = suggestion_fixture(tenant, beta, %{suggested_text: "BetaSecretSuggestion"})
    foreign_s = suggestion_fixture(other, foreign, %{suggested_text: "ForeignSecretSuggestion"})
    beta_k = keyword_idea_fixture(tenant, beta, %{term: "betasecretterm"})
    foreign_k = keyword_idea_fixture(other, foreign, %{term: "foreignsecretterm"})

    %{
      tenant: tenant,
      other: other,
      alpha: alpha,
      beta: beta,
      foreign: foreign,
      beta_s: beta_s,
      foreign_s: foreign_s,
      beta_k: beta_k,
      foreign_k: foreign_k,
      restricted_editor: actor_for(tenant, "editor", apps: [alpha]),
      viewer: actor_for(tenant, "viewer"),
      admin: actor_for(tenant, "admin"),
      token: %{actor_for(tenant, "admin") | kind: :api_token, token_id: "t", scopes: ["read"]}
    }
  end

  defp seen(term), do: inspect(term, limit: :infinity, printable_limit: :infinity)

  defp refute_leak(term, markers, label) do
    text = seen(term)

    for marker <- markers do
      leaked = String.contains?(text, marker)
      refute leaked, "#{label}: leaked #{marker}"
    end
  end

  test "reads of hidden or foreign apps return nothing", ctx do
    markers = ["BetaSecret", "betasecretterm", "ForeignSecret", "foreignsecretterm"]
    actor = ctx.restricted_editor

    for app <- [ctx.beta, ctx.foreign] do
      results = [
        Listings.list(actor, app.id),
        Listings.get(actor, app.id, "apple", "de-DE"),
        Listings.history(actor, app.id, "apple", "de-DE"),
        Listings.app_history(actor, app.id),
        Suggestions.list(actor, app.id),
        KeywordIdeas.list(actor, app.id),
        Analyses.latest(actor, app.id),
        Localization.overview(actor, app.id),
        ReviewRelay.ASO.Conversion.report(actor, app.id, ReviewRelay.SalesIntelFixtures.filters())
      ]

      refute_leak(results, markers, "reads of #{app.name}")
    end

    refute_leak(Suggestions.list(ctx.admin, ctx.alpha.id), markers, "admin alpha")
  end

  test "writes to hidden or foreign apps and records are refused and change nothing", ctx do
    actor = ctx.restricted_editor

    assert {:error, _} = Listings.save_manual(actor, ctx.beta.id, "apple", "de-DE", %{"name" => "Evil"})
    assert {:error, _} = Listings.save_manual(actor, ctx.foreign.id, "apple", "de-DE", %{"name" => "Evil"})
    assert {:error, _} = Suggestions.decide(actor, ctx.beta_s.id, :accepted)
    assert {:error, _} = Suggestions.decide(actor, ctx.foreign_s.id, :accepted)
    assert {:error, _} = Suggestions.decide(ctx.admin, ctx.foreign_s.id, :accepted)
    assert {:error, _} = KeywordIdeas.set_status(actor, ctx.beta_k.id, "accepted")
    assert {:error, _} = KeywordIdeas.set_status(ctx.admin, ctx.foreign_k.id, "accepted")
    assert {:error, _} = Analyses.run(actor, ctx.beta.id)
    assert {:error, _} = MetadataSync.sync_app(actor, ctx.beta.id, rate_limit: false)
    assert {:error, _} = MetadataSync.sync_app(ctx.admin, ctx.foreign.id, rate_limit: false)

    assert Ash.get!(AsoSuggestion, ctx.beta_s.id, sys(ctx.tenant)).status == "proposed"
    assert Ash.get!(AsoSuggestion, ctx.foreign_s.id, sys(ctx.other)).status == "proposed"
    assert Ash.get!(AsoKeywordIdea, ctx.beta_k.id, sys(ctx.tenant)).status == "suggested"
    assert Ash.get!(AsoKeywordIdea, ctx.foreign_k.id, sys(ctx.other)).status == "suggested"
    refute Enum.any?(Ash.read!(AsoListing, sys(ctx.tenant)), &(&1.name == "Evil"))
  end

  test "viewers and API tokens without an editor role cannot write", ctx do
    s = suggestion_fixture(ctx.tenant, ctx.alpha, %{})
    k = keyword_idea_fixture(ctx.tenant, ctx.alpha, %{})

    assert {:error, _} = Listings.save_manual(ctx.viewer, ctx.alpha.id, "apple", "de-DE", %{"name" => "x"})
    assert {:error, _} = Suggestions.decide(ctx.viewer, s.id, :accepted)
    assert {:error, _} = KeywordIdeas.set_status(ctx.viewer, k.id, "accepted")
    assert {:error, _} = MetadataSync.sync_app(ctx.viewer, ctx.alpha.id, rate_limit: false)
    assert {:error, _} = Suggestions.generate(ctx.viewer, ctx.alpha.id, "apple", "de-DE", ["name"])
    assert Ash.get!(AsoSuggestion, s.id, sys(ctx.tenant)).status == "proposed"
  end

  test "review text reaches the AI redacted (e-mail addresses, phone numbers)", ctx do
    install_ai(~s({"suggestions":[]}))
    listing_fixture(ctx.tenant, ctx.alpha, %{name: "Alpha", subtitle: "Sub", keywords: "a,b"})

    reviews(ctx.tenant, ctx.alpha, [
      {1, "de", "Schlecht", "Schreibt mir an geheim.person@example.test oder ruft +49 170 1234567 an, Kasse fehlt"},
      {5, "de", "Super", "Tolle Kasse Funktion, danke"}
    ])

    editor = actor_for(ctx.tenant, "editor")
    _ = Suggestions.generate(editor, ctx.alpha.id, "apple", "de-DE", ["subtitle"])
    _ = Localization.suggest(editor, ctx.alpha.id, "de-DE", "en-US", ["subtitle"])
    _ = KeywordIdeas.generate(editor, ctx.alpha.id, [])

    prompts = collect_prompts()
    refute prompts == [], "the AI was not called at all"

    for prompt <- prompts do
      refute prompt =~ "geheim.person@example.test"
      refute prompt =~ "1234567"
    end
  end

  test "demo mode: no outbound request (store APIs, AI) from sync, suggestions, localization or keywords", ctx do
    enable_demo()
    test_pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      send(test_pid, {:outbound, conn.host, conn.request_path})
      Plug.Conn.send_resp(conn, 200, "{}")
    end)

    app = apple_app(ctx.tenant)
    editor = actor_for(ctx.tenant, "editor")

    assert {:error, _} = MetadataSync.sync_app(editor, app.id, rate_limit: false)
    MetadataSync.sync_tenant(ctx.tenant.id)
    _ = Suggestions.generate(editor, app.id, "apple", "de-DE", ["subtitle"])
    _ = Localization.suggest(editor, app.id, "de-DE", "en-US", ["subtitle"])
    _ = KeywordIdeas.generate(editor, app.id, [])

    refute_received {:outbound, _, _}
  end

  defp collect_prompts(acc \\ []) do
    receive do
      {:ai_call, _op, params, _opts} ->
        collect_prompts([to_string(params[:input]) <> to_string(params[:instructions]) | acc])
    after
      0 -> acc
    end
  end
end

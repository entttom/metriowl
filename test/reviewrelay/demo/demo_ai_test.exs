defmodule ReviewRelay.DemoAITest do
  # Demo AI (ReviewRelay.AI.DemoResponder): in demo mode every AI feature answers without a provider, without a
  # budget reservation and without any HTTP request – even when the tenant has an own provider key configured.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{AIUsage, DemoResponder, Drafts, Enrichment, OpenAI, ServerAccess, Settings, Transport}
  alias ReviewRelay.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    configure_openai(tenant)
    app = app_fixture(tenant, %{name: "Pulse", response_max_chars: 400})

    review =
      review_fixture(tenant, app, %{
        rating: 1,
        title: "Absturz",
        body: "Die App stürzt ab, seit dem Update funktioniert nicht mal der Login.",
        source: "app_store"
      })

    # Any HTTP request in these tests is a failure: the demo AI must answer before a request is built.
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn _conn -> flunk("no HTTP request may leave the demo") end)
    Application.put_env(:reviewrelay, :demo_mode, true)
    on_exit(fn -> Application.put_env(:reviewrelay, :demo_mode, false) end)

    %{tenant: tenant, app: app, review: review}
  end

  defp usage_rows(tenant), do: AIUsage |> Ash.read!(Tenancy.system_opts(tenant.id)) |> length()

  test "drafts, revisions, translations and classification come from the demo AI at no cost", ctx do
    %{tenant: tenant, review: review} = ctx
    before = usage_rows(tenant)

    assert OpenAI.configured?(tenant.id)
    assert OpenAI.default_model(tenant.id) == "demo-ki"

    assert {:ok, %{body: body, model: "demo-ki"}} = Drafts.generate(tenant.id, review)
    assert body =~ "Danke für deine Rückmeldung"
    assert String.length(body) <= 400

    assert {:ok, %{body: revised}} = Drafts.generate(tenant.id, review, previous_draft: body)
    assert revised =~ "Hallo und danke"

    assert {:ok, %{body: translated, language: "en"}} = Drafts.translate_review(tenant.id, review, "en")
    assert translated =~ "[Demo AI: simulated translation into English]"

    assert {:ok, slugs} = Drafts.classify(tenant.id, review)
    assert "crash" in slugs and "login" in slugs

    assert usage_rows(tenant) == before
  end

  test "enrichment, quality gate and product analyst parse the demo answers", %{tenant: tenant, review: review} do
    assert {:ok, %{state: "clean", language: "de"}} = Enrichment.enrich_review(tenant.id, review.id)

    {:ok, %{status: "pass"}} = ReviewRelay.Reviews.QualityGate.run(tenant.id, review, "Danke für dein Feedback!")

    {:ok, %{status: status, issues: issues}} =
      ReviewRelay.Reviews.QualityGate.run(tenant.id, review, "Wir erstatten dir den Kaufpreis bis morgen.")

    assert status in ["warning", "block"]
    assert Enum.any?(issues, &(&1.code == "unverified_promise"))

    assert {:ok, %{text: json}} = OpenAI.respond(tenant.id, "product_analyst", %{instructions: "in German"})
    assert %{"answer" => "Demo-KI" <> _, "evidence" => []} = Jason.decode!(json)
  end

  test "the connection test answers, transcription is refused", %{tenant: tenant} do
    assert {:ok, %{model: "demo-ki", text: "Demo-KI aktiv" <> _}} = OpenAI.test_connection(tenant.id)

    assert {:error, %UserError{en: "External connections are disabled in demo mode" <> _}} =
             OpenAI.transcribe(tenant.id, "audio")
  end

  test "the transport refuses before building a request, even with a resolved provider key" do
    conn = %{provider: "openai", base_url: "https://api.openai.com/v1", api_style: "responses", api_key: "sk-x"}

    assert {:error, %UserError{en: "External connections are disabled in demo mode" <> _}} =
             Transport.complete(conn, %{model: "m", instructions: "", input: "x", max_output_tokens: 10})
  end

  test "own providers and server keys cannot be saved in demo mode", %{tenant: tenant} do
    admin = user_fixture(tenant, %{role: "admin", access_all_apps: true})
    actor = ReviewRelay.Fixtures.actor(tenant, admin)

    assert {:error, %UserError{en: "Not available in demo mode: own AI providers" <> _}} =
             Settings.save_openai(actor, %{"accessMode" => "own", "apiKey" => "sk-real", "model" => "gpt-5"})

    server = ReviewRelay.Fixtures.Auth.server_admin_fixture()
    {server_actor, _session} = ReviewRelay.Fixtures.Auth.server_actor(server)

    assert {:error, %UserError{en: "Not available in demo mode: own AI providers" <> _}} =
             ServerAccess.save(server_actor, %{"provider" => "openai", "apiKey" => "sk-real", "model" => "gpt-5"})

    refute ServerAccess.configured?()
  end

  test "outside demo mode the tenant's provider is used again", %{tenant: tenant} do
    Application.put_env(:reviewrelay, :demo_mode, false)
    refute OpenAI.default_model(tenant.id) == "demo-ki"
  end

  describe "DemoResponder" do
    test "guesses the language from stop words" do
      assert DemoResponder.language("The app is great but it crashes") == "en"
      assert DemoResponder.language("La aplicación no funciona con mi teléfono") == "es"
      assert DemoResponder.language("Je ne peux pas me connecter avec mon compte") == "fr"
      assert DemoResponder.language("Die App ist nicht schlecht") == "de"
      assert DemoResponder.language("") == "de"
    end

    test "answers in the review language and only with supplied label slugs" do
      input = "App: Pulse\n\nRating: 5/5\n\nReview body: The app is great and I love it"

      assert {:ok, %{text: "Th" <> _ = text}} = DemoResponder.respond("draft", %{input: input})
      assert text =~ "Pulse"

      classify = "Rating: 2/5\n\nReview: It is too expensive\n\nAvailable labels:\nbug: Bug\nother: Other"
      assert {:ok, %{text: ~s(["other"])}} = DemoResponder.respond("classification", %{input: classify})
    end

    test "is deterministic" do
      params = %{input: "Rating: 1/5\n\nReview body: Absturz beim Start"}
      assert DemoResponder.respond("draft", params) == DemoResponder.respond("draft", params)
    end
  end
end

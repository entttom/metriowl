defmodule ReviewRelay.AI.ProcessingTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{OpenaiSetting, Processing, Settings}
  alias ReviewRelay.{Tenancy, UserError}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, admin: actor(tenant, TestTenants.admin(tenant))}
  end

  test "without OpenAI only the deterministic steps run", %{tenant: tenant} do
    app = app_fixture(tenant, %{auto_classify_reviews: true})
    review = review_fixture(tenant, app)
    create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{review_id: review.id, body: "x", source: "ai_web"})
    stub_openai("never")

    assert {:ok, result} = Processing.run_tenant(tenant.id, %{})
    assert result.enrichment == %{completed: 0, failed: 0}
    assert result.classifications == %{completed: 0, failed: 0}
    assert result.draft_explanations == %{created: 1, checked: 1}
    assert result.style_learning == %{processed: 0, suggestions: 0}
    refute_received {:openai_request, _}
  end

  test "with OpenAI: enrichment, classification and style learning on its clock", %{tenant: tenant} do
    configure_openai(tenant)
    app = app_fixture(tenant, %{auto_classify_reviews: true})
    review_fixture(tenant, app, %{body: "Die App stürzt beim Start ab"})
    published = review_fixture(tenant, app, %{published_response_body: "Danke."})

    create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{
      review_id: published.id,
      body: "Sorry, danke für alles!",
      source: "ai_web"
    })

    stub_openai(fn
      %{"instructions" => "Analyze" <> _} -> ~s({"language":"de","state":"clean","score":0.1,"reason":"ok"})
      %{"instructions" => "Classify" <> _} -> ~s(["crash"])
    end)

    assert {:ok, result} = Processing.run_tenant(tenant.id, %{style_learning: true})
    assert result.enrichment.completed == 2
    assert result.classifications.completed == 2
    assert result.style_learning.processed == 1
  end

  test "save_openai: first save needs a key ≥ 20 chars, validates model and budget, audits", %{
    tenant: tenant,
    admin: admin
  } do
    base = %{"model" => "gpt-5.6-luna", "budgetWarningPercent" => "80", "monthlyBudgetUsd" => "", "systemPrompt" => ""}

    assert {:error, %UserError{en: "An OpenAI API key is required for the initial setup."}} =
             Settings.save_openai(admin, base)

    assert {:error, %{message: %UserError{en: "The OpenAI API key entered is unusually short."}}} =
             Settings.save_openai(admin, Map.put(base, "apiKey", "sk-short"))

    assert {:error, %UserError{en: "Please specify an OpenAI model."}} =
             Settings.save_openai(admin, %{base | "model" => " "})

    assert {:error, %{message: %UserError{en: "The model name is invalid."}}} =
             Settings.save_openai(admin, %{base | "model" => String.duplicate("m", 121)})

    assert {:error, %{message: %UserError{en: "The monthly cost limit is invalid."}}} =
             Settings.save_openai(admin, %{base | "monthlyBudgetUsd" => "0.001"})

    assert {:error, %{message: %UserError{}}} = Settings.save_openai(admin, %{base | "monthlyBudgetUsd" => "abc"})

    assert {:error, %UserError{en: "The warning threshold must be between 1 and 100 percent."}} =
             Settings.save_openai(admin, %{base | "budgetWarningPercent" => "101"})

    assert {:ok, %{message: %UserError{en: "OpenAI settings were saved. The cost limit is disabled."}}} =
             Settings.save_openai(admin, Map.put(base, "apiKey", api_key()))

    settings = Ash.get!(OpenaiSetting, 1, Tenancy.system_opts(tenant.id))
    assert settings.system_prompt == ReviewRelay.AI.OpenAI.default_system_prompt()
    refute settings.api_key_encrypted =~ api_key()
    assert {:ok, api_key()} == ReviewRelay.Crypto.decrypt_secret(tenant.id, settings.api_key_encrypted)

    # later saves keep the key when the field is blank and set the budget
    assert {:ok,
            %{message: %UserError{de: "OpenAI-Einstellungen wurden gespeichert. Monatliches Kostenlimit: $12.50."}}} =
             Settings.save_openai(admin, %{base | "monthlyBudgetUsd" => "12.5", "systemPrompt" => " Custom "})

    settings = Ash.get!(OpenaiSetting, 1, Tenancy.system_opts(tenant.id))
    assert settings.system_prompt == "Custom"
    assert {:ok, api_key()} == ReviewRelay.Crypto.decrypt_secret(tenant.id, settings.api_key_encrypted)
    assert %{limit: 12.5, warning_percent: 80} = ReviewRelay.AI.Budget.config(tenant.id)

    assert [_, %{detail: detail}] = audit_events(tenant, "openai.settings_updated")
    assert detail == ~s({"model":"gpt-5.6-luna","monthlyBudgetUsd":12.5,"warningPercent":80})

    editor = actor(tenant, user_fixture(tenant, %{role: "editor"}))
    assert {:error, %UserError{}} = Settings.save_openai(editor, Map.put(base, "apiKey", api_key()))
  end
end

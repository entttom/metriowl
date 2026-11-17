defmodule ReviewRelayWeb.AILive.SettingsTest do
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{BrandRule, Budget, OpenaiSetting, Privacy, ResponseStyleSuggestion}
  alias ReviewRelay.Tenancy

  @subpages ~w(/openai/access /openai/privacy /openai/pricing /openai/brand /openai/style)

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{tenant: tenant, admin: admin, conn: conn |> log_in_user(tenant, admin) |> with_step_up()}
  end

  test "editors are redirected away from /openai", %{conn: conn, tenant: tenant} do
    editor = user_fixture(tenant, %{role: "editor"})
    conn = log_in_user(conn, tenant, editor)
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/openai")
  end

  test "editors are redirected away from every AI subpage", %{conn: conn, tenant: tenant} do
    editor = user_fixture(tenant, %{role: "editor"})
    conn = log_in_user(conn, tenant, editor)

    for path <- @subpages do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
    end
  end

  test "renders the overview, model suggestions and seeded prices", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/openai")
    assert html =~ "KI &amp; OpenAI"
    assert html =~ "Nicht eingerichtet"
    assert html =~ "Kein Kostenlimit gesetzt"
    assert html =~ "Input $0.2 · Output $1.2"

    {:ok, view, html} = live(conn, ~p"/openai/access")
    assert has_element?(view, "#openai-model-suggestions option[value='gpt-5.6-luna']")
    assert html =~ "Stand 2026-08-26"
    # The key field label is translated like every other label of the page.
    assert html =~ "API-Key"
    refute html =~ "API Key"

    {:ok, view, _html} = live(conn, ~p"/openai/pricing")
    assert has_element?(view, "#openai-model-suggestions option[value='gpt-5.6-luna']")
    assert has_element?(view, "#ai-cost td", "gpt-5.6-terra")
  end

  test "the overview links every topic to its own page (forward), each page links back", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/openai")

    # The sections are no longer collapsible cards on one page.
    refute has_element?(view, "details.uiSection")
    refute has_element?(view, "#openai-form")

    for {id, path} <- [
          {"topic-access", "/openai/access"},
          {"topic-privacy", "/openai/privacy"},
          {"topic-pricing", "/openai/pricing"},
          {"topic-brand", "/openai/brand"},
          {"topic-style", "/openai/style"}
        ] do
      assert has_element?(view, ~s(#ai-topics a##{id}[href="#{path}"][data-nav-transition="forward"]))
    end

    for path <- @subpages do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, ~s(a.pageBack[href="/openai"][data-nav-transition="back"]))
      refute has_element?(view, "details.uiSection")
    end
  end

  test "overview rows summarize each topic", %{conn: conn, tenant: tenant} do
    :ok =
      Privacy.save(actor(tenant, TestTenants.admin(tenant)), %{
        "enabled" => "1",
        "redactEmail" => "1",
        "customPatterns" => "a\nb"
      })

    {:ok, view, _html} = live(conn, ~p"/openai")
    assert has_element?(view, "#topic-access", "Standard-System-Prompt")
    assert has_element?(view, "#topic-privacy", "Maskiert: E-Mail-Adressen · 2 eigene Muster")
    assert has_element?(view, "#topic-privacy", "Aktiv")
    assert has_element?(view, "#topic-brand", "Keine Regeln")
    assert has_element?(view, "#topic-style", "Keine Vorschläge")
  end

  test "save_openai stores the settings and shows the flash", %{conn: conn, tenant: tenant} do
    {:ok, view, _} = live(conn, ~p"/openai/access")

    view
    |> form("#openai-form", %{
      "apiKey" => api_key(),
      "model" => "gpt-5.4",
      "monthlyBudgetUsd" => "20",
      "budgetWarningPercent" => "75",
      "systemPrompt" => "Be kind"
    })
    |> render_submit()

    {path, flash} = assert_redirect(view)
    # saving stays on the subpage
    assert path == "/openai/access"
    assert flash["info"] == "OpenAI-Einstellungen wurden gespeichert. Monatliches Kostenlimit: $20.00."
    assert %{model: "gpt-5.4", system_prompt: "Be kind"} = Ash.get!(OpenaiSetting, 1, Tenancy.system_opts(tenant.id))
    assert %{limit: 20.0, warning_percent: 75} = Budget.config(tenant.id)

    {:ok, view, html} = live(conn, ~p"/openai")
    assert html =~ "Verbunden"
    assert html =~ "von $20.00 verwendet"
    assert has_element?(view, "#topic-access", "gpt-5.4 · Limit $20.00 · Eigener System-Prompt")
    # gpt-5.4 has a seeded price, so calls are not blocked
    refute html =~ "KI-Aufrufe werden blockiert"

    {:ok, _view, html} = live(conn, ~p"/openai/access")
    assert html =~ "Angepasst"
  end

  test "validation errors stay on the page as error flash", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/openai/access")

    html =
      view
      |> form("#openai-form", %{"model" => "gpt-5.4", "budgetWarningPercent" => "80", "systemPrompt" => "x"})
      |> render_submit()

    assert html =~ "Für die erste Einrichtung ist ein OpenAI-API-Key erforderlich."

    html =
      view
      |> form("#openai-form", %{
        "apiKey" => api_key(),
        "model" => "gpt-5.4",
        "monthlyBudgetUsd" => "5000000",
        "budgetWarningPercent" => "80",
        "systemPrompt" => "x"
      })
      |> render_submit()

    assert html =~ "Das monatliche Kostenlimit ist ungültig."
    assert html =~ "Erlaubt sind $0,01 bis $1.000.000"
  end

  test "privacy filter, model price, brand rules and style decisions", %{conn: conn, tenant: tenant} do
    app = app_fixture(tenant, %{name: "Pulse"})
    {:ok, view, _} = live(conn, ~p"/openai/privacy")

    view
    |> form("#privacy-form", %{"enabled" => "1", "redactPhone" => "1", "customPatterns" => "geheim"})
    |> render_submit()

    assert {"/openai/privacy", %{"info" => "KI-Datenschutzfilter gespeichert."}} = assert_redirect(view)

    assert %{enabled: true, redact_phone: true, redact_email: false, custom_patterns: "geheim"} =
             Privacy.settings(tenant.id)

    {:ok, view, _} = live(conn, ~p"/openai/pricing")

    view
    |> form("#price-form", %{"model" => "my-model", "inputPrice" => "1.5", "outputPrice" => "3"})
    |> render_submit()

    assert {"/openai/pricing", %{"info" => "AI-Modellpreis gespeichert."}} = assert_redirect(view)
    assert model_price(tenant, "my-model").output_per_million_usd == 3.0

    {:ok, view, html} = live(conn, ~p"/openai/brand")
    assert html =~ "Noch keine Markenregeln"

    view
    |> form("#brand-form", %{
      "appId" => app.id,
      "kind" => "preferred_term",
      "sourceText" => "Subscription",
      "replacementText" => "Abo",
      "enabled" => "1"
    })
    |> render_submit()

    assert {"/openai/brand", %{"info" => "Brand Rule gespeichert."}} = assert_redirect(view)
    [rule] = Ash.read!(BrandRule, Tenancy.system_opts(tenant.id))

    {:ok, view, html} = live(conn, ~p"/openai/brand")
    assert html =~ "Pulse · Subscription → Abo"
    view |> element("#brand-#{rule.id} button") |> render_click()
    assert {"/openai/brand", %{"info" => "Brand Rule gelöscht."}} = assert_redirect(view)

    suggestion =
      create!(tenant, ResponseStyleSuggestion, %{
        app_id: app.id,
        key: "prefer_concise",
        suggestion: "Be brief",
        evidence_count: 2
      })

    {:ok, view, html} = live(conn, ~p"/openai")
    assert html =~ "1 offener Vorschlag"
    assert has_element?(view, "#topic-style", "Angenommen: 0 von 1")

    {:ok, view, html} = live(conn, ~p"/openai/style")
    assert html =~ "1 offener Vorschlag"
    assert html =~ "Pulse · 2 Belege"
    view |> element("#style-#{suggestion.id} button", "Übernehmen") |> render_click()
    assert {"/openai/style", %{"info" => "Stilregel übernommen."}} = assert_redirect(view)
    {:ok, _view, html} = live(conn, ~p"/openai/style")
    assert html =~ "Alles entschieden"
    assert html =~ "Angenommen"
  end

  test "a tenant-B admin's save on the subpage does not touch tenant A", %{tenant: tenant} do
    other = TestTenants.b()
    conn = build_conn() |> log_in_user(other, TestTenants.admin(other)) |> with_step_up()
    before = Privacy.settings(tenant.id)

    {:ok, view, _} = live(conn, ~p"/openai/privacy")

    view
    |> form("#privacy-form", %{"enabled" => "1", "redactEmail" => "1", "customPatterns" => "b-only"})
    |> render_submit()

    assert {"/openai/privacy", _} = assert_redirect(view)
    assert %{enabled: true, custom_patterns: "b-only"} = Privacy.settings(other.id)
    assert Privacy.settings(tenant.id) == before
  end

  test "English locale uses the msgids", %{conn: conn} do
    conn = put_req_cookie(conn, "reviewrelay_locale", "en")
    {:ok, _view, html} = live(conn, ~p"/openai")
    assert html =~ "AI &amp; OpenAI"
    assert html =~ "Not configured"
    assert html =~ "Access, cost limit &amp; system prompt"
    {:ok, _view, html} = live(conn, ~p"/openai/access")
    assert html =~ "Default prices for suggested models: 2026-08-26"
  end

  test "every msgid of the page has a German translation in ai.po" do
    po = File.read!(Path.join(:code.priv_dir(:reviewrelay), "gettext/de/LC_MESSAGES/ai.po"))
    source = File.read!("lib/reviewrelay_web/live/ai/settings_live.ex")

    missing =
      ~r/dgettext\(\s*"ai",\s*"((?:[^"\\]|\\.)*)"/s
      |> Regex.scan(source, capture: :all_but_first)
      |> List.flatten()
      |> Enum.uniq()
      |> Enum.reject(&String.contains?(po, "msgid \"#{&1}\""))

    assert missing == []
  end
end

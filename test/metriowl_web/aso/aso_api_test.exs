defmodule MetriOwlWeb.ASO.APITest do
  @moduledoc """
  ASO over REST and MCP (`MetriOwl.ASO.APIOperations`): reads with `aso:read`, every change with `aso:write` and the
  editor role, app access and tenant isolation as in the web, the AI through the fake client.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.ASOFixtures

  alias MetriOwl.ASO.{AsoAnalysis, AsoKeywordIdea, AsoSuggestion, Listings}
  alias MetriOwl.{SalesFixtures, Tenancy}

  @read ["aso:read"]
  @write ["aso:read", "aso:write"]

  # The machine endpoints are rate limited per IP (config/test.exs lifts the limits). A test elsewhere that deletes
  # that configuration instead of restoring it would let the requests of this module count against the defaults, so
  # the test values are in place during and after every test here.
  @test_limits [ip: 1_000_000, credential: 1_000_000, slack: 1_000_000]

  setup do
    previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit) || @test_limits
    Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, @test_limits)
    on_exit(fn -> Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous) end)
  end

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Kochbuch API", primary_locale: "de-DE"})
    editor = SalesFixtures.user_with_role(tenant, "editor")
    viewer = SalesFixtures.user_with_role(tenant, "viewer")

    {:ok, _} =
      Listings.save_manual(actor(tenant, editor), app.id, "apple", "de-DE", %{
        name: "Kochbuch API",
        subtitle: "Rezepte und Wochenplan",
        keywords: "rezepte,planer",
        description: "Plane deine Woche in wenigen Minuten."
      })

    %{tenant: tenant, app: app, editor: editor, viewer: viewer}
  end

  defp call(tenant, token, method, path, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp mcp(tenant, token, name, arguments) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  defp sys(tenant), do: Tenancy.system_opts(tenant.id)

  describe "reads (aso:read)" do
    test "a viewer reads overview, listings, history, analyses, suggestions, keywords, localization, conversion", %{
      tenant: t,
      app: app,
      editor: editor,
      viewer: viewer
    } do
      {:ok, _} = MetriOwl.ASO.Analyses.run(actor(t, editor), app.id)
      SalesFixtures.suggestion_fixture(t, app, %{suggested_text: "Rezepte, Planer"})
      SalesFixtures.keyword_idea_fixture(t, app, %{term: "wochenplan", category: "use_case"})
      token = api_token(t, viewer, @read)

      assert %{"data" => apps} = call(t, token, :get, "/v1/aso/apps") |> json_response(200)
      row = Enum.find(apps, &(&1["appId"] == app.id))
      assert %{"name" => "Kochbuch API", "listings" => 1, "locales" => 1, "openSuggestions" => 1} = row
      assert [%{"store" => "apple", "score" => score}] = row["scores"]
      assert is_integer(score)

      assert %{"data" => [listing]} = call(t, token, :get, "/v1/aso/apps/#{app.id}/listings") |> json_response(200)
      assert %{"store" => "apple", "locale" => "de-DE", "subtitle" => "Rezepte und Wochenplan"} = listing

      assert %{"data" => [snapshot]} =
               call(t, token, :get, "/v1/aso/apps/#{app.id}/listings/apple/de-DE/history") |> json_response(200)

      assert snapshot["fields"]["name"] == "Kochbuch API"

      assert %{"data" => analyses} = call(t, token, :get, "/v1/aso/apps/#{app.id}/analyses") |> json_response(200)
      assert Enum.any?(analyses, &(&1["locale"] == "de-DE" and is_list(&1["findings"])))

      assert %{"data" => [%{"suggestedText" => "Rezepte, Planer", "status" => "proposed"}]} =
               call(t, token, :get, "/v1/aso/apps/#{app.id}/suggestions?status=proposed") |> json_response(200)

      assert %{"data" => []} =
               call(t, token, :get, "/v1/aso/apps/#{app.id}/suggestions?status=accepted") |> json_response(200)

      assert %{"data" => [%{"term" => "wochenplan"}]} =
               call(t, token, :get, "/v1/aso/apps/#{app.id}/keywords?category=use_case") |> json_response(200)

      assert %{"data" => %{"locales" => [%{"locale" => "de-DE"}], "limits" => %{"apple" => _}}} =
               call(t, token, :get, "/v1/aso/apps/#{app.id}/localization") |> json_response(200)

      assert %{"data" => %{"beforeAfter" => _, "availability" => _}} =
               call(t, token, :get, "/v1/aso/apps/#{app.id}/conversion?period=30") |> json_response(200)
    end

    test "without aso:read 403; apps of another tenant or without access are 404 and never listed", %{
      tenant: t,
      app: app,
      viewer: viewer
    } do
      none = api_token(t, viewer, ["usage:read"])

      assert %{"error" => "missing_permission", "missingPermissions" => ["aso:read"]} =
               call(t, none, :get, "/v1/aso/apps/#{app.id}/listings") |> json_response(403)

      b = TestTenants.b()
      b_token = api_token(b, TestTenants.admin(b), @write)

      for path <- ~w(listings analyses suggestions keywords localization conversion) do
        conn = call(b, b_token, :get, "/v1/aso/apps/#{app.id}/#{path}")
        assert conn.status == 404, "#{path} answered #{conn.status}"
        refute conn.resp_body =~ "Kochbuch"
      end

      refute call(b, b_token, :get, "/v1/aso/apps") |> response(200) =~ app.id

      restricted = SalesFixtures.user_with_role(t, "editor", apps: [app_fixture(t)])
      r_token = api_token(t, restricted, @write)
      assert call(t, r_token, :get, "/v1/aso/apps/#{app.id}/listings") |> json_response(404)
      refute call(t, r_token, :get, "/v1/aso/apps") |> response(200) =~ app.id

      assert call(t, r_token, :put, "/v1/aso/apps/#{app.id}/listings/apple/de-DE", %{name: "Evil"})
             |> json_response(404)

      assert Listings.get(actor(t, restricted), app.id, "apple", "de-DE") == nil
      refute Enum.any?(Ash.read!(MetriOwl.ASO.AsoListing, sys(t)), &(&1.name == "Evil"))
    end
  end

  describe "writes (aso:write, editor)" do
    test "viewers never write, even with the scope stored; editors need aso:write", %{
      tenant: t,
      app: app,
      editor: editor,
      viewer: viewer
    } do
      viewer_token = api_token(t, viewer, @write)
      editor_read = api_token(t, editor, @read)

      for token <- [viewer_token, editor_read] do
        assert %{"error" => "missing_permission"} =
                 call(t, token, :post, "/v1/aso/apps/#{app.id}/analyses", %{}) |> json_response(403)

        assert call(t, token, :put, "/v1/aso/apps/#{app.id}/listings/apple/de-DE", %{name: "x"})
               |> json_response(403)
      end

      assert Ash.read!(AsoAnalysis, sys(t)) == []
      assert Listings.get(actor(t, editor), app.id, "apple", "de-DE").name == "Kochbuch API"
    end

    test "save a listing by hand, validation as in the web", %{tenant: t, app: app, editor: editor} do
      token = api_token(t, editor, @write)

      assert %{"data" => %{"locale" => "en-US", "name" => "Cookbook API", "source" => "manual"}} =
               call(t, token, :put, "/v1/aso/apps/#{app.id}/listings/apple/en-US", %{
                 name: "Cookbook API",
                 subtitle: "Recipes and planner",
                 version_label: "5.0"
               })
               |> json_response(200)

      assert %{name: "Cookbook API", subtitle: "Recipes and planner", version_label: "5.0"} =
               Listings.get(actor(t, editor), app.id, "apple", "en-US")

      assert %{"error" => "unprocessable"} =
               call(t, token, :put, "/v1/aso/apps/#{app.id}/listings/apple/not a locale", %{name: "x"})
               |> json_response(422)

      assert %{"error" => "validation_failed"} =
               call(t, token, :put, "/v1/aso/apps/#{app.id}/listings/amazon/de-DE", %{name: "x"})
               |> json_response(422)

      assert %{"error" => "unprocessable"} =
               call(t, token, :put, "/v1/aso/apps/#{app.id}/listings/apple/fr-FR", %{}) |> json_response(422)
    end

    test "run the analysis", %{tenant: t, app: app, editor: editor} do
      token = api_token(t, editor, @write)

      assert %{"data" => [_ | _] = analyses} =
               call(t, token, :post, "/v1/aso/apps/#{app.id}/analyses", %{}) |> json_response(200)

      assert Enum.all?(analyses, &(&1["store"] == "apple"))
      assert [_ | _] = Ash.read!(AsoAnalysis, sys(t))
    end

    test "generate suggestions with the AI and decide on them", %{tenant: t, app: app, editor: editor} do
      install_ai(
        Jason.encode!(%{suggestions: [%{field: "subtitle", text: "Rezepte, Planer, Einkauf", rationale: "r"}]})
      )

      token = api_token(t, editor, @write)

      assert %{"data" => [%{"id" => id, "field" => "subtitle", "status" => "proposed"}]} =
               call(t, token, :post, "/v1/aso/apps/#{app.id}/suggestions", %{
                 store: "apple",
                 locale: "de-DE",
                 fields: ["subtitle"],
                 variants: 1
               })
               |> json_response(201)

      assert_received {:ai_call, "aso_suggest", _params, _opts}

      assert %{"data" => %{"status" => "accepted", "decidedBy" => decided_by}} =
               call(t, token, :post, "/v1/aso/suggestions/#{id}/decision", %{decision: "accepted"})
               |> json_response(200)

      assert decided_by == editor.id
      assert Ash.get!(AsoSuggestion, id, sys(t)).status == "accepted"

      assert %{"error" => "validation_failed"} =
               call(t, token, :post, "/v1/aso/suggestions/#{id}/decision", %{decision: "maybe"}) |> json_response(422)

      assert %{"error" => "not_found"} =
               call(t, token, :post, "/v1/aso/suggestions/#{Ecto.UUID.generate()}/decision", %{decision: "dismissed"})
               |> json_response(404)

      Process.put(:aso_ai_configured, false)

      assert %{"error" => "unprocessable", "detail" => detail} =
               call(t, token, :post, "/v1/aso/apps/#{app.id}/suggestions", %{
                 store: "apple",
                 locale: "de-DE",
                 fields: ["subtitle"]
               })
               |> json_response(422)

      assert detail =~ "AI is not configured"
    end

    test "a suggestion of another tenant cannot be decided", %{tenant: t, editor: editor} do
      b = TestTenants.b()
      foreign = SalesFixtures.suggestion_fixture(b, app_fixture(b))
      token = api_token(t, editor, @write)

      assert call(t, token, :post, "/v1/aso/suggestions/#{foreign.id}/decision", %{decision: "accepted"})
             |> json_response(404)

      assert Ash.get!(AsoSuggestion, foreign.id, sys(b)).status == "proposed"
    end

    test "keyword ideas: generate from reviews and set the status", %{tenant: t, app: app, editor: editor} do
      reviews(t, app, [
        {5, "de", "Super", "Der Wochenplan ist super, Wochenplan spart Zeit"},
        {4, "de", "Gut", "Wochenplan und Einkaufsliste helfen sehr"},
        {5, "de", "Toll", "Mit dem Wochenplan koche ich entspannt"}
      ])

      token = api_token(t, editor, @write)

      assert %{"data" => ideas} = call(t, token, :post, "/v1/aso/apps/#{app.id}/keywords", %{}) |> json_response(200)
      assert is_list(ideas)

      idea = SalesFixtures.keyword_idea_fixture(t, app, %{term: "einkaufsliste"})

      assert %{"data" => %{"status" => "accepted"}} =
               call(t, token, :post, "/v1/aso/keywords/#{idea.id}/status", %{status: "accepted"}) |> json_response(200)

      assert Ash.get!(AsoKeywordIdea, idea.id, sys(t)).status == "accepted"
    end

    test "localization suggestions with the AI", %{tenant: t, app: app, editor: editor} do
      install_ai(Jason.encode!(%{suggestions: [%{field: "subtitle", text: "Recipes and meal plan", rationale: "r"}]}))
      token = api_token(t, editor, @write)

      assert %{"data" => [%{"locale" => "en-US", "field" => "subtitle"}]} =
               call(t, token, :post, "/v1/aso/apps/#{app.id}/localization/suggestions", %{
                 from_locale: "de-DE",
                 to_locale: "en-US",
                 fields: ["subtitle"]
               })
               |> json_response(201)

      assert_received {:ai_call, "aso_localize", _params, _opts}

      assert %{"error" => "unprocessable"} =
               call(t, token, :post, "/v1/aso/apps/#{app.id}/localization/suggestions", %{
                 from_locale: "de-DE",
                 to_locale: "de-DE",
                 fields: ["subtitle"]
               })
               |> json_response(422)
    end

    test "sync reads the store listings (read only) and reports missing connections", %{
      tenant: t,
      app: app,
      editor: editor
    } do
      token = api_token(t, editor, @write)

      assert %{"error" => "unprocessable"} =
               call(t, token, :post, "/v1/aso/apps/#{app.id}/sync", %{}) |> json_response(422)

      apple = apple_app(t)

      stub_apple(apple.apple_id, %{
        infos: [info("info-live", "READY_FOR_SALE", ["il-de"])],
        info_localizations: [info_localization("il-de", "de-DE", "Kochbuch Store", "Rezepte")],
        versions: [version("v-live", "5.2.0", "READY_FOR_SALE", "2026-09-01T10:00:00Z")],
        version_localizations: %{
          "v-live" => [version_localization("vl-de", "de-DE", %{"description" => "Plane deine Woche."})]
        }
      })

      assert %{"data" => %{"listingsUpdated" => 1, "errors" => []}} =
               call(t, token, :post, "/v1/aso/apps/#{apple.id}/sync", %{}) |> json_response(200)

      assert Listings.get(actor(t, editor), apple.id, "apple", "de-DE").name == "Kochbuch Store"
      assert Enum.all?(requests(), fn {method, _path} -> method == "GET" end)
    end
  end

  describe "MCP" do
    test "tools read and decide with the same rules", %{tenant: t, app: app, editor: editor, viewer: viewer} do
      suggestion = SalesFixtures.suggestion_fixture(t, app, %{suggested_text: "Rezepte, Planer"})
      token = api_token(t, editor, ["analytics:read" | @write])

      listed = mcp(t, token, "aso_listings_list", %{app_id: app.id})
      assert [%{"locale" => "de-DE"}] = listed["result"]["structuredContent"]["data"]

      decided = mcp(t, token, "aso_suggestion_decide", %{id: suggestion.id, decision: "dismissed"})
      assert %{"status" => "dismissed"} = decided["result"]["structuredContent"]["data"]
      assert Ash.get!(AsoSuggestion, suggestion.id, sys(t)).status == "dismissed"

      viewer_token = api_token(t, viewer, ["analytics:read" | @write])
      denied = mcp(t, viewer_token, "aso_analysis_run", %{app_id: app.id})
      assert denied["error"]["code"] == -32_001
    end
  end
end

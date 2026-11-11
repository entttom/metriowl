defmodule ReviewRelay.Reviews.GooglePlayDiscoveryTest do
  @moduledoc """
  Google Play app discovery: `GooglePlay.list_apps/2` (Play Developer Reporting API `apps:search`, own token scope)
  and `AndroidApps.import_discovered/3` (create, map by bundle id, skip, tenant isolation, admins only).
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.Reviews.{AndroidApps, App, GooglePlay}
  alias ReviewRelay.UserError

  @publisher "https://www.googleapis.com/auth/androidpublisher"
  @reporting "https://www.googleapis.com/auth/playdeveloperreporting"

  setup do
    tenant = TestTenants.a()
    {:ok, tenant: tenant, admin: TestTenants.admin(tenant), gp: google_connection_fixture(tenant)}
  end

  defp one_page(apps), do: fn _token -> {200, %{apps: apps}} end

  defp tenant_apps(tenant), do: tenant |> all(App) |> Enum.sort_by(& &1.name)

  defp error_body(reason, message) do
    %{
      error: %{
        code: 403,
        status: "PERMISSION_DENIED",
        message: message,
        details: [%{"@type" => "type.googleapis.com/google.rpc.ErrorInfo", reason: reason}]
      }
    }
  end

  describe "GooglePlay.list_apps/2" do
    test "lists the apps with the Reporting scope, sorted, without touching the Publisher token", %{
      tenant: tenant,
      gp: gp
    } do
      stub_google_discovery(
        one_page([
          play_app("com.example.zeta", "Zeta"),
          play_app("com.example.alpha", "Alpha"),
          %{name: "apps/com.example.noname", packageName: "com.example.noname"},
          play_app("not a package", "Broken"),
          play_app("COM.example.alpha", "Alpha duplicate")
        ])
      )

      assert {:ok, apps} = GooglePlay.list_apps(tenant.id, gp.id)

      assert apps == [
               %{package_name: "com.example.alpha", display_name: "Alpha"},
               %{package_name: "com.example.noname", display_name: "com.example.noname"},
               %{package_name: "com.example.zeta", display_name: "Zeta"}
             ]

      assert_received {:google_token_scope, @reporting}
      assert_received {:apps_search, %{"pageSize" => "1000"} = query, ["Bearer tok-" <> _]}
      refute Map.has_key?(query, "pageToken")

      # The cached Reporting token is reused; the Android Publisher path gets its own token.
      assert {:ok, _} = GooglePlay.list_apps(tenant.id, gp.id)
      refute_received {:google_token_scope, _}
      GooglePlay.request(tenant.id, gp.id, "/androidpublisher/v3/applications/com.example.alpha/reviews")
      assert_received {:google_token_scope, @publisher}
    end

    test "follows nextPageToken", %{tenant: tenant, gp: gp} do
      stub_google_discovery(fn
        nil -> {200, %{apps: [play_app("com.example.one", "One")], nextPageToken: "p2"}}
        "p2" -> {200, %{apps: [play_app("com.example.two", "Two")], nextPageToken: "p3"}}
        "p3" -> {200, %{apps: [play_app("com.example.three", "Three")]}}
      end)

      assert {:ok, apps} = GooglePlay.list_apps(tenant.id, gp.id)
      assert Enum.map(apps, & &1.package_name) == ~w(com.example.one com.example.three com.example.two)
      assert_received {:apps_search, %{"pageToken" => "p2"}, _}
      assert_received {:apps_search, %{"pageToken" => "p3"}, _}
    end

    test "stops after the page limit", %{tenant: tenant, gp: gp} do
      stub_google_discovery(fn token ->
        n = if token, do: String.to_integer(token), else: 0
        {200, %{apps: [play_app("com.example.p#{n}", "P#{n}")], nextPageToken: "#{n + 1}"}}
      end)

      assert {:ok, apps} = GooglePlay.list_apps(tenant.id, gp.id)
      assert length(apps) == 20
    end

    test "a displayName that is not a string falls back to the package name", %{tenant: tenant, gp: gp} do
      stub_google_discovery(
        one_page([
          %{packageName: "com.example.odd", displayName: %{text: "x"}},
          %{packageName: "com.example.list", displayName: [1]}
        ])
      )

      assert {:ok, apps} = GooglePlay.list_apps(tenant.id, gp.id)
      assert Enum.map(apps, & &1.display_name) == ["com.example.list", "com.example.odd"]
    end

    test "an empty account is an empty list", %{tenant: tenant, gp: gp} do
      stub_google_discovery(fn _ -> {200, %{}} end)
      assert {:ok, []} = GooglePlay.list_apps(tenant.id, gp.id)
    end

    test "403 SERVICE_DISABLED asks to enable the Reporting API, without upstream text", %{tenant: tenant, gp: gp} do
      stub_google_discovery(fn _ ->
        {403,
         error_body(
           "SERVICE_DISABLED",
           "Google Play Developer Reporting API has not been used in project 123456 before or it is disabled. SECRET-UPSTREAM"
         )}
      end)

      assert {:error, %UserError{de: de, en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
      assert de =~ "Google Play Developer Reporting API" and de =~ "aktiv"
      assert en =~ "Google Play Developer Reporting API" and en =~ "Enable"
      refute de =~ "SECRET-UPSTREAM" or en =~ "SECRET-UPSTREAM" or en =~ "123456"
    end

    test "403 without SERVICE_DISABLED is a permission problem", %{tenant: tenant, gp: gp} do
      stub_google_discovery(fn _ ->
        {403, error_body("IAM_PERMISSION_DENIED", "The caller does not have permission SECRET-UPSTREAM")}
      end)

      assert {:error, %UserError{de: de, en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
      assert de =~ "Nutzer und Berechtigungen" and en =~ "Users and permissions"
      refute en =~ "SECRET-UPSTREAM"
      refute en =~ "Reporting API"
    end

    test "only a disabled API counts as \"API not enabled\": reasons first, then Google's exact sentence", %{
      tenant: tenant,
      gp: gp
    } do
      api_disabled? = fn body ->
        stub_google_discovery(fn _ -> {403, body} end)
        assert {:error, %UserError{en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
        en =~ "Reporting API” is not enabled"
      end

      sentence = "Google Play Developer Reporting API has not been used in project 42 before or it is disabled."

      # ErrorInfo reason (current format), legacy `errors[].reason`, and the sentence without any reason.
      assert api_disabled?.(error_body("ACCESS_NOT_CONFIGURED", "x"))
      assert api_disabled?.(%{error: %{code: 403, message: "x", errors: [%{reason: "accessNotConfigured"}]}})
      assert api_disabled?.(%{error: %{code: 403, status: "PERMISSION_DENIED", message: sentence}})

      # Merely "disabled" somewhere in the text is not enough: a disabled service account or app is a permission
      # problem, and so is a 403 whose reason says so even if the text looks like the sentence.
      refute api_disabled?.(%{error: %{code: 403, status: "PERMISSION_DENIED", message: "The account is disabled."}})
      refute api_disabled?.(%{error: %{code: 403, message: "Access for this app is disabled by the developer."}})
      refute api_disabled?.(error_body("IAM_PERMISSION_DENIED", sentence))
      refute api_disabled?.(%{error: %{code: 403, message: "has not been used in project"}})

      assert {:error, %UserError{en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
      assert en =~ "Users and permissions"
    end

    test "401 is a failed sign-in, not a permission problem, and drops the cached Reporting token", %{
      tenant: tenant,
      gp: gp
    } do
      stub_google_discovery(fn _ -> {200, %{apps: [play_app("com.example.one", "One")]}} end)
      assert {:ok, [_]} = GooglePlay.list_apps(tenant.id, gp.id)
      assert_received {:google_token_scope, @reporting}
      assert_received {:apps_search, _, ["Bearer " <> first_token]}

      # Cached: no new token for the second call.
      assert {:ok, [_]} = GooglePlay.list_apps(tenant.id, gp.id)
      refute_received {:google_token_scope, _}
      assert_received {:apps_search, _, ["Bearer " <> ^first_token]}

      stub_google_discovery(fn _ ->
        {401, %{error: %{code: 401, status: "UNAUTHENTICATED", message: "Request had invalid credentials SECRET"}}}
      end)

      # The stub hands out new tokens, but the cached (now rejected) one is used once more.
      assert {:error, %UserError{de: de, en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
      refute_received {:google_token_scope, _}
      assert_received {:apps_search, _, ["Bearer " <> ^first_token]}
      assert de =~ "Anmeldung bei Google ist fehlgeschlagen" and de =~ "erneut versuchen"
      assert en =~ "Signing in to Google failed" and en =~ "check the service account"
      refute en =~ "Users and permissions" or en =~ "SECRET"

      # The rejected token is gone from the cache: the next call signs in again.
      stub_google_discovery(fn _ -> {200, %{apps: []}} end)
      assert {:ok, []} = GooglePlay.list_apps(tenant.id, gp.id)
      assert_received {:google_token_scope, @reporting}
      assert_received {:apps_search, _, ["Bearer " <> second_token]}
      refute second_token == first_token
    end

    test "429 and 5xx get their own hints", %{tenant: tenant, gp: gp} do
      stub_google_discovery(fn _ -> {429, %{error: %{code: 429, message: "quota"}}} end)
      assert {:error, %UserError{en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
      assert en =~ "rate-limiting"

      stub_google_discovery(fn _ -> {503, %{error: %{code: 503, message: "backend"}}} end)
      assert {:error, %UserError{en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
      assert en =~ "unavailable"
    end

    test "network errors and failed sign-ins are user errors", %{tenant: tenant, gp: gp} do
      Req.Test.stub(ReviewRelay.ExternalHTTP, &Req.Test.transport_error(&1, :econnrefused))
      assert {:error, %UserError{}} = GooglePlay.list_apps(tenant.id, gp.id)

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(400, Jason.encode!(%{error: "invalid_grant", error_description: "SECRET-UPSTREAM"}))
      end)

      assert {:error, %UserError{en: en}} = GooglePlay.list_apps(tenant.id, gp.id)
      assert en =~ "service account JSON"
      refute en =~ "SECRET-UPSTREAM"
    end

    test "a disabled, missing or foreign connection is not queried", %{tenant: tenant} do
      stub_google_discovery(one_page([play_app("com.example.x", "X")]))
      disabled = google_connection_fixture(tenant, %{enabled: false})
      other = google_connection_fixture(TestTenants.b())

      for id <- [disabled.id, "missing", other.id] do
        assert {:error, %UserError{en: en}} = GooglePlay.list_apps(tenant.id, id)
        assert en =~ "does not exist or is disabled"
      end

      refute_received {:apps_search, _, _}
    end
  end

  describe "AndroidApps.import_discovered/3" do
    test "creates new apps, maps an app by bundle id, skips taken and unlisted packages; audited", %{
      tenant: tenant,
      admin: admin,
      gp: gp
    } do
      ios = app_fixture(tenant, %{name: "iOS Twin", bundle_id: "COM.Example.Twin"})

      taken =
        app_fixture(tenant, %{
          name: "Already",
          google_package_name: "com.example.taken",
          google_play_connection_id: gp.id,
          google_play_enabled: true
        })

      stub_google_discovery(
        one_page([
          play_app("com.example.new", "New App"),
          play_app("com.example.twin", "Twin on Play"),
          play_app("com.example.taken", "Taken"),
          play_app("com.example.later", "Not selected")
        ])
      )

      assert AndroidApps.plan_discovered(tenant.id, [
               %{package_name: "com.example.new", display_name: "New App"},
               %{package_name: "com.example.twin", display_name: "Twin"},
               %{package_name: "com.example.taken", display_name: "Taken"}
             ])
             |> Enum.map(fn
               %{status: {kind, app}} -> {kind, app.id}
               %{status: status} -> status
             end) == [:new, {:map, ios.id}, {:taken, taken.id}]

      actor = actor(tenant, admin)

      assert {:ok, %{created: 1, mapped: 1, skipped: 2}} =
               AndroidApps.import_discovered(actor, gp.id, [
                 "com.example.new",
                 "com.example.twin",
                 "com.example.taken",
                 "com.example.forged",
                 "COM.EXAMPLE.NEW"
               ])

      created = Enum.find(tenant_apps(tenant), &(&1.google_package_name == "com.example.new"))
      assert created.name == "New App"
      assert is_nil(created.connection_id) and is_nil(created.apple_id) and is_nil(created.bundle_id)
      assert created.google_play_connection_id == gp.id and created.google_play_enabled and created.enabled

      mapped = reload(tenant, ios)
      assert mapped.google_package_name == "com.example.twin"
      assert mapped.google_play_connection_id == gp.id and mapped.google_play_enabled
      assert mapped.name == "iOS Twin"

      assert reload(tenant, taken).name == "Already"
      refute Enum.any?(tenant_apps(tenant), &(&1.google_package_name in ["com.example.forged", "com.example.later"]))

      assert audit_exists?(tenant, "app.android_imported", created.id, user_id: admin.id)
      assert audit_exists?(tenant, "app.google_play_mapped", ios.id, user_id: admin.id)

      # A second run changes nothing.
      assert {:ok, %{created: 0, mapped: 0, skipped: 2}} =
               AndroidApps.import_discovered(actor, gp.id, ["com.example.new", "com.example.twin"])
    end

    test "an app with an empty package name (imported data) is mapped by bundle id, not duplicated", %{
      tenant: tenant,
      admin: admin,
      gp: gp
    } do
      ios = app_fixture(tenant, %{name: "iOS Blank", bundle_id: "com.example.blank", google_package_name: ""})
      stub_google_discovery(one_page([play_app("com.example.blank", "Blank")]))

      assert {:ok, %{created: 0, mapped: 1, skipped: 0}} =
               AndroidApps.import_discovered(actor(tenant, admin), gp.id, ["com.example.blank"])

      assert reload(tenant, ios).google_package_name == "com.example.blank"
    end

    test "nothing selected or a failing search is an error and writes nothing", %{
      tenant: tenant,
      admin: admin,
      gp: gp
    } do
      actor = actor(tenant, admin)
      before = length(tenant_apps(tenant))

      assert {:error, %UserError{en: "Please select at least one app."}} =
               AndroidApps.import_discovered(actor, gp.id, [])

      stub_google_discovery(fn _ -> {403, error_body("SERVICE_DISABLED", "disabled")} end)

      assert {:error, %UserError{en: en}} = AndroidApps.import_discovered(actor, gp.id, ["com.example.new"])
      assert en =~ "Reporting API"
      assert length(tenant_apps(tenant)) == before
    end

    test "non-admins are rejected before any request", %{tenant: tenant, gp: gp} do
      stub_google_discovery(one_page([play_app("com.example.new", "New")]))

      for role <- ["editor", "viewer"] do
        user = user_fixture(tenant, %{role: role})

        assert {:error, %UserError{en: "Only admins may add apps from Google Play."}} =
                 AndroidApps.import_discovered(actor(tenant, user), gp.id, ["com.example.new"])
      end

      refute_received {:apps_search, _, _}
      refute Enum.any?(tenant_apps(tenant), &(&1.google_package_name == "com.example.new"))
    end

    test "tenants are isolated: no import through another tenant's connection", %{
      tenant: a,
      admin: admin_a,
      gp: gp_a
    } do
      b = TestTenants.b()
      admin_b = TestTenants.admin(b)
      gp_b = google_connection_fixture(b)
      b_twin = app_fixture(b, %{name: "B twin", bundle_id: "com.example.shared"})
      stub_google_discovery(one_page([play_app("com.example.shared", "Shared")]))

      # Admin of A with B's connection: the connection does not exist in A.
      assert {:error, %UserError{en: en}} =
               AndroidApps.import_discovered(actor(a, admin_a), gp_b.id, ["com.example.shared"])

      assert en =~ "no longer exists"
      refute_received {:apps_search, _, _}

      # Import in A creates A's app only; B's app with the same bundle id stays untouched.
      assert {:ok, %{created: 1, mapped: 0}} =
               AndroidApps.import_discovered(actor(a, admin_a), gp_a.id, ["com.example.shared"])

      assert is_nil(reload(b, b_twin).google_package_name)

      # The package name taken in A does not block B; there it maps B's own app.
      assert {:ok, %{created: 0, mapped: 1, skipped: 0}} =
               AndroidApps.import_discovered(actor(b, admin_b), gp_b.id, ["com.example.shared"])

      assert reload(b, b_twin).google_package_name == "com.example.shared"
      assert Enum.count(tenant_apps(a), &(&1.google_package_name == "com.example.shared")) == 1
    end
  end
end

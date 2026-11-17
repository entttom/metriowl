defmodule ReviewRelayWeb.Integration.OnboardingFormsTest do
  @moduledoc "Settings wish 5: the inline forms of /onboarding reach the owning areas' functions."
  use ReviewRelayWeb.ConnCase, async: false

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{conn: log_in_user(conn, tenant, admin), tenant: tenant}
  end

  test "OpenAI and App Store Connect forms validate and save through AI/Reviews", %{conn: conn, tenant: tenant} do
    {:ok, view, _html} = live(conn, "/onboarding")

    # Credentials need the step-up (security review finding 4); the first confirmation opens the window.
    html =
      view
      |> element("#onb-ai")
      |> render_submit(%{"apiKey" => "short", "model" => "gpt-5-mini", "stepUpPassword" => TestTenants.password()})

    assert html =~ "API"
    assert ReviewRelay.AI.OpenAI.settings(tenant.id) == nil

    view |> element("#onb-ai") |> render_submit(%{"apiKey" => String.duplicate("k", 40), "model" => "gpt-5-mini"})
    assert %{model: "gpt-5-mini"} = ReviewRelay.AI.OpenAI.settings(tenant.id)

    html = view |> element("#onb-asc") |> render_submit(%{"name" => "ASC", "keyType" => "team", "keyId" => ""})
    assert html =~ "Die Key ID fehlt."
  end
end

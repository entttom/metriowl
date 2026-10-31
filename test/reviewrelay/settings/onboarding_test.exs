defmodule ReviewRelay.Settings.OnboardingTest do
  # Port of the onboarding block of src/scripts/review-regression-test.ts ("Guided onboarding: step detection from
  # real data, skip/dismiss/welcome persistence (+ audit) and the returnTo whitelist").
  use ReviewRelay.DataCase, async: false

  require Ash.Query
  import ReviewRelay.SettingsFixtures
  alias ReviewRelay.Onboarding

  defp step(summary, id), do: Enum.find(summary.steps, &(&1.id == id))

  test "review-regression: onboarding step detection, skip/resume/dismiss/restore, redirect, welcome, returnTo" do
    t = TestTenants.a()
    admin = TestTenants.admin(t)
    actor = admin_actor(t)
    tid = t.id

    summary = Onboarding.summary(tid, admin.id)
    assert summary.required_done == 0 and summary.required_total == 3
    assert summary.next.id == "store"
    assert summary.settled == 0
    refute summary.dismissed
    assert Onboarding.visible?(summary)

    # First-login onboarding redirect must happen exactly once per user.
    assert Onboarding.claim_redirect(tid, admin.id, summary)
    refute Onboarding.claim_redirect(tid, admin.id, summary)

    # A saved App Store connection whose test failed does not complete the store step.
    asc = app_store_connection_fixture(t, %{last_error: "401 unauthorized"})
    refute step(Onboarding.summary(tid, admin.id), "store").done
    asc |> Ash.Changeset.for_update(:update, %{enabled: false}) |> Ash.update!(opts(t))

    gp = google_play_connection_fixture(t)
    summary = Onboarding.summary(tid, admin.id)
    assert step(summary, "store").done and step(summary, "store").status == "done"
    assert summary.next.id == "apps"

    app =
      app_fixture(t, %{
        name: "Onb App",
        bundle_id: nil,
        connection_id: nil,
        google_play_connection_id: gp.id,
        google_package_name: "com.example.onb",
        google_play_enabled: true
      })

    summary = Onboarding.summary(tid, admin.id)
    assert step(summary, "apps").done
    refute step(summary, "reviews").done
    assert summary.next.id == "reviews"
    assert summary.facts.android_apps == 1

    # A failed poll keeps the reviews step open and surfaces the error.
    app = app |> Ash.Changeset.for_update(:update, %{google_last_error: "403 forbidden"}) |> Ash.update!(opts(t))
    summary = Onboarding.summary(tid, admin.id)
    refute step(summary, "reviews").done
    assert summary.facts.app_errors == 1
    assert summary.facts.last_app_error == "403 forbidden"

    app =
      app
      |> Ash.Changeset.for_update(:update, %{google_last_error: nil, google_last_polled_at: DateTime.utc_now()})
      |> Ash.update!(opts(t))

    summary = Onboarding.summary(tid, admin.id)
    assert step(summary, "reviews").done
    assert summary.required_complete
    assert summary.next.id == "ai"
    other = user_fixture(t, %{role: "admin"})
    refute Onboarding.claim_redirect(tid, other.id, summary)

    # Optional steps detect real configuration.
    ReviewRelay.Fixtures.create!(t, ReviewRelay.AI.OpenaiSetting, %{
      id: 1,
      api_key_encrypted: "enc",
      model: "gpt",
      system_prompt: "prompt"
    })

    editor = user_fixture(t, %{role: "editor"})
    ReviewRelay.Fixtures.create!(t, ReviewRelay.Notifications.NotificationPreference, %{user_id: admin.id})
    admin |> Ash.Changeset.for_update(:update, %{totp_enabled: true}) |> Ash.update!(opts(t))
    app |> Ash.Changeset.for_update(:update, %{tone: "friendly"}) |> Ash.update!(opts(t))

    summary = Onboarding.summary(tid, admin.id)
    for id <- ~w(ai team notifications security style), do: assert(step(summary, id).done, id)
    assert summary.all_settled
    refute Onboarding.visible?(summary)
    assert summary.next == nil
    refute step(Onboarding.summary(tid, editor.id), "security").done

    # Skip/resume/dismiss persistence (tenant-wide) + audit; required steps cannot be skipped.
    Ash.bulk_destroy!(ReviewRelay.AI.OpenaiSetting, :destroy, %{}, Keyword.put(opts(t), :strategy, [:stream]))
    :ok = Onboarding.skip_step(tid, actor, "ai")
    :ok = Onboarding.skip_step(tid, actor, "ai")
    summary = Onboarding.summary(tid, admin.id)
    assert step(summary, "ai").status == "skipped"
    assert summary.all_settled
    assert {:error, :not_skippable} = Onboarding.skip_step(tid, actor, "store")
    :ok = Onboarding.resume_step(tid, actor, "ai")
    assert step(Onboarding.summary(tid, admin.id), "ai").status == "next"
    :ok = Onboarding.dismiss(tid, actor)
    summary = Onboarding.summary(tid, admin.id)
    assert summary.dismissed
    refute Onboarding.visible?(summary)
    :ok = Onboarding.restore(tid, actor)
    refute Onboarding.summary(tid, admin.id).dismissed

    audited =
      ReviewRelay.Accounts.AuditLog
      |> Ash.Query.filter(contains(event, "onboarding."))
      |> Ash.read!(opts(t))
      |> Enum.frequencies_by(& &1.event)

    assert audited == %{
             "onboarding.dismissed" => 1,
             "onboarding.restored" => 1,
             "onboarding.step_resumed" => 1,
             "onboarding.step_skipped" => 1
           }

    # Dismissing the setup never redirects; welcome dismissal is per user.
    :ok = Onboarding.dismiss(tid, actor)

    ReviewRelay.Settings.OnboardingFlag
    |> Ash.Query.filter(flag == "redirected")
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.put(opts(t), :strategy, [:stream]))

    refute Onboarding.claim_redirect(tid, admin.id, Onboarding.summary(tid, admin.id))
    refute Onboarding.welcome_dismissed?(tid, editor.id)
    Onboarding.dismiss_welcome(tid, editor.id)
    Onboarding.dismiss_welcome(tid, editor.id)
    assert Onboarding.welcome_dismissed?(tid, editor.id)
    refute Onboarding.welcome_dismissed?(tid, admin.id)
    refute Onboarding.user_account_secured?(tid, editor.id)
    assert Onboarding.user_account_secured?(tid, admin.id)
  end

  test "review-regression: returnTo whitelist accepts exact internal paths only" do
    fallback = "/connections"
    for ok <- ["/onboarding", "/onboarding#next"], do: assert(Onboarding.safe_return_to(ok, fallback) == ok)

    for bad <-
          [
            "//evil.example",
            "https://evil.example/onboarding",
            "/onboarding/../admin",
            "/onboardingx",
            "/onboarding?x=1"
          ] ++
            ["/onboarding#elsewhere", " /onboarding", "/", "", nil, 42] do
      assert Onboarding.safe_return_to(bad, fallback) == fallback
    end

    assert Onboarding.safe_return_to("/", fallback, ["/", "/onboarding"]) == "/"
  end

  test "nav_summary contract: admins get settled/total/visible, others nil" do
    t = TestTenants.a()
    assert %{settled: 0, total: 8, visible: true} = Onboarding.nav_summary(admin_actor(t))
    editor = user_fixture(t, %{role: "editor"})
    assert Onboarding.nav_summary(actor(t, editor)) == nil
    assert Onboarding.nav_summary(nil) == nil
  end

  test "policies: personal flags only for oneself, tenant flags only for admins, no cross-tenant access" do
    a = TestTenants.a()
    b = TestTenants.b()
    editor = user_fixture(a, %{role: "editor"})
    editor_actor = actor(a, editor)
    flag = ReviewRelay.Settings.OnboardingFlag

    assert {:ok, _} =
             flag
             |> Ash.Changeset.for_create(:create, %{user_id: editor.id, flag: "welcome_dismissed"})
             |> Ash.create(as(a, editor))

    assert {:error, %Ash.Error.Forbidden{}} =
             flag |> Ash.Changeset.for_create(:create, %{user_id: nil, flag: "dismissed"}) |> Ash.create(as(a, editor))

    admin_b = ReviewRelay.Auth.Access.actor_for_user(b, TestTenants.admin(b))

    assert {:error, %Ash.Error.Forbidden{}} =
             flag
             |> Ash.Changeset.for_create(:create, %{user_id: nil, flag: "dismissed"})
             |> Ash.create(actor: admin_b, tenant: ReviewRelay.Tenancy.prefix(a.id))

    assert {:ok, []} = Ash.read(flag, actor: admin_b, tenant: ReviewRelay.Tenancy.prefix(a.id)) |> rows()
    assert [_] = Ash.read!(flag, ReviewRelay.Tenancy.opts(editor_actor))
  end

  defp rows({:ok, list}), do: {:ok, list}
  defp rows({:error, %Ash.Error.Forbidden{}}), do: {:ok, []}
end

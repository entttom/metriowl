defmodule MetriOwl.Onboarding do
  @moduledoc """
  Guided tenant onboarding (owner: Settings, port of `src/lib/onboarding.ts`).

  Step completion is never stored: it is derived from real tenant data (`facts/2`), so it stays correct when
  something is configured outside the onboarding page. Only user decisions are persisted in `onboarding_flags`:
  tenant-wide `dismissed` / `skipped:<step>` (user_id nil) and per user `welcome_dismissed` and `redirected`.
  """

  require Ash.Query
  alias MetriOwl.Accounts.{User, WebauthnCredential}
  alias MetriOwl.AI.BrandRule

  alias MetriOwl.Notifications.{
    NotificationPreference,
    PushSubscription,
    SmtpSetting,
    TelegramBot,
    TelegramTarget,
    WebPushSetting
  }

  alias MetriOwl.Reviews.{App, AppStoreConnection, GooglePlayConnection, ResponseTemplate, Review}
  alias MetriOwl.Settings.OnboardingFlag
  alias MetriOwl.Tenancy

  @steps ~w(store apps reviews ai team notifications security style)
  @kinds %{
    "store" => "required",
    "apps" => "required",
    "reviews" => "required",
    "ai" => "optional",
    "team" => "optional",
    "notifications" => "optional",
    "security" => "recommended",
    "style" => "optional"
  }
  @skippable ~w(ai team notifications security style)
  @return_paths ["/onboarding", "/onboarding#next"]

  def steps, do: @steps
  def step_kind(step), do: Map.fetch!(@kinds, step)
  def parse_step(value) when value in @steps, do: value
  def parse_step(_), do: nil
  def skippable?(step), do: step in @skippable

  @doc "`%{settled, total, visible}` for the navigation entry of tenant admins, or nil."
  def nav_summary(%MetriOwl.Actor{kind: :user, role: "admin", tenant_id: tenant_id, user_id: user_id})
      when is_binary(tenant_id) and is_binary(user_id) do
    summary = summary(tenant_id, user_id)
    %{settled: summary.settled, total: summary.total, visible: visible?(summary)}
  rescue
    _ -> nil
  end

  def nav_summary(_actor), do: nil

  # ------------------------------------------------------------------------------------------------- facts

  @doc "All facts the step detection needs (counts over small configuration tables + existence probes)."
  def facts(tenant_id, user_id) do
    opts = Tenancy.system_opts(tenant_id)
    count = fn query -> Ash.count!(query, opts) end
    exists = fn query -> Ash.exists?(query, opts) end
    apps = App |> Ash.read!(opts)
    enabled_apps = Enum.filter(apps, & &1.enabled)

    app_errors =
      Enum.filter(enabled_apps, fn a ->
        a.last_error != nil or (a.google_play_enabled and a.google_last_error != nil)
      end)

    last_polled =
      apps
      |> Enum.flat_map(&[&1.last_polled_at, &1.google_last_polled_at])
      |> Enum.reject(&is_nil/1)
      |> Enum.max(DateTime, fn -> nil end)

    last_app_error =
      app_errors
      |> Enum.sort_by(& &1.updated_at, {:desc, DateTime})
      |> List.first()
      |> then(&(&1 && (&1.last_error || &1.google_last_error)))

    user = Ash.get!(User, user_id, Keyword.put(opts, :not_found_error?, false))
    bots = TelegramBot |> Ash.Query.filter(enabled == true) |> Ash.read!(opts) |> Enum.map(& &1.id)

    %{
      app_store_connections: count.(AppStoreConnection |> Ash.Query.filter(enabled == true)),
      app_store_connections_ok: count.(AppStoreConnection |> Ash.Query.filter(enabled == true and is_nil(last_error))),
      google_play_connections: count.(GooglePlayConnection |> Ash.Query.filter(enabled == true)),
      apps: length(apps),
      android_apps: Enum.count(apps, &is_nil(&1.connection_id)),
      app_store_apps: Enum.count(apps, &(not is_nil(&1.connection_id))),
      reviews: if(exists.(Review), do: 1, else: 0),
      polled_apps: Enum.count(apps, &(&1.last_polled_at != nil or &1.google_last_polled_at != nil)),
      app_errors: length(app_errors),
      last_polled_at: last_polled,
      last_app_error: last_app_error,
      open_ai: MetriOwl.AI.OpenAI.configured?(tenant_id),
      enabled_users: count.(User |> Ash.Query.filter(enabled == true)),
      telegram: exists.(TelegramTarget |> Ash.Query.filter(enabled == true and bot_id in ^bots)),
      smtp: exists.(SmtpSetting |> Ash.Query.filter(enabled == true)),
      web_push: exists.(WebPushSetting |> Ash.Query.filter(enabled == true)) or exists.(PushSubscription),
      own_preferences: exists.(NotificationPreference |> Ash.Query.filter(user_id == ^user_id)),
      totp: (user && user.totp_enabled) == true,
      passkeys: count.(WebauthnCredential |> Ash.Query.filter(user_id == ^user_id)),
      style_apps: Enum.count(apps, &style_configured?/1),
      brand_rules: count.(BrandRule |> Ash.Query.filter(enabled == true)),
      templates: count.(ResponseTemplate |> Ash.Query.filter(enabled == true))
    }
  end

  defp style_configured?(app) do
    [
      app.tone,
      app.addressing,
      app.support_email,
      app.support_url,
      app.known_issues,
      app.allowed_claims,
      app.forbidden_claims,
      app.ai_prompt
    ]
    |> Enum.map_join(&(&1 || ""))
    |> String.trim()
    |> Kernel.!=("")
  end

  @doc "Pure step evaluation: which steps are done, skipped, and which one is next."
  def evaluate(facts, flags, poll_interval_seconds \\ 300) do
    done = %{
      "store" => facts.app_store_connections_ok + facts.google_play_connections > 0,
      "apps" => facts.apps > 0,
      "reviews" => facts.reviews > 0 or facts.polled_apps > 0,
      "ai" => facts.open_ai,
      "team" => facts.enabled_users > 1,
      "notifications" => facts.telegram or facts.smtp or facts.web_push or facts.own_preferences,
      "security" => facts.totp or facts.passkeys > 0,
      "style" => facts.style_apps + facts.brand_rules + facts.templates > 0
    }

    base =
      Enum.map(@steps, fn id ->
        %{
          id: id,
          kind: @kinds[id],
          done: done[id],
          skipped: not done[id] and id in @skippable and MapSet.member?(flags.skipped, id)
        }
      end)

    next_id =
      (Enum.find(base, &(&1.kind == "required" and not &1.done)) || Enum.find(base, &(not &1.done and not &1.skipped)))
      |> then(&(&1 && &1.id))

    steps = Enum.map(base, &Map.put(&1, :status, status(&1, next_id)))
    required = Enum.filter(steps, &(&1.kind == "required"))
    required_done = Enum.count(required, & &1.done)
    settled = Enum.count(steps, &(&1.done or &1.skipped))

    %{
      steps: steps,
      facts: facts,
      dismissed: flags.dismissed,
      required_done: required_done,
      required_total: length(required),
      required_complete: required_done == length(required),
      settled: settled,
      total: length(steps),
      all_settled: settled == length(steps),
      next: Enum.find(steps, &(&1.id == next_id)),
      poll_interval_seconds: poll_interval_seconds
    }
  end

  defp status(%{done: true}, _), do: "done"
  defp status(%{skipped: true}, _), do: "skipped"
  defp status(%{id: id}, id), do: "next"
  defp status(%{kind: "required"}, _), do: "todo"
  defp status(%{kind: "recommended"}, _), do: "recommended"
  defp status(_, _), do: "optional"

  @doc "Summary for the given (admin) user: facts + persisted decisions."
  def summary(tenant_id, user_id) do
    evaluate(facts(tenant_id, user_id), tenant_flags(tenant_id), MetriOwl.RuntimeConfig.poll_interval_seconds())
  end

  @doc "Navigation/dashboard visibility: until every step is done or skipped, or the admin hides the setup."
  def visible?(summary), do: not summary.dismissed and not summary.all_settled

  # ------------------------------------------------------------------------------------------------- flags

  defp flag_rows(tenant_id, user_id) do
    OnboardingFlag
    |> then(fn q ->
      if user_id, do: Ash.Query.filter(q, user_id == ^user_id), else: Ash.Query.filter(q, is_nil(user_id))
    end)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  def tenant_flags(tenant_id) do
    flags = tenant_id |> flag_rows(nil) |> MapSet.new(& &1.flag)

    %{
      dismissed: MapSet.member?(flags, "dismissed"),
      skipped:
        flags
        |> Enum.filter(&String.starts_with?(&1, "skipped:"))
        |> MapSet.new(&String.replace_prefix(&1, "skipped:", ""))
    }
  end

  def user_flags(tenant_id, user_id), do: tenant_id |> flag_rows(user_id) |> MapSet.new(& &1.flag)

  # INSERT OR IGNORE: returns true when the flag was newly set.
  defp set_flag(tenant_id, user_id, flag, actor_user_id) do
    MetriOwl.KeyLock.with_lock("onboarding:#{tenant_id}:#{user_id}:#{flag}", fn ->
      if Enum.any?(flag_rows(tenant_id, user_id), &(&1.flag == flag)) do
        false
      else
        OnboardingFlag
        |> Ash.Changeset.for_create(:create, %{user_id: user_id, flag: flag, actor_user_id: actor_user_id})
        |> Ash.create!(Tenancy.system_opts(tenant_id))

        true
      end
    end)
  end

  defp clear_flag(tenant_id, user_id, flag) do
    rows = tenant_id |> flag_rows(user_id) |> Enum.filter(&(&1.flag == flag))
    Enum.each(rows, &Ash.destroy!(&1, Tenancy.system_opts(tenant_id)))
    rows != []
  end

  @doc """
  Tenant-wide decisions, only for admins of the tenant (web session or API credential; `{:error, :forbidden}`
  otherwise); audit-logged only when something actually changed.
  """
  def skip_step(tenant_id, actor, step) do
    cond do
      not admin_of?(actor, tenant_id) ->
        {:error, :forbidden}

      step in @skippable ->
        if set_flag(tenant_id, nil, "skipped:" <> step, actor.user_id),
          do: audit(tenant_id, actor, "onboarding.step_skipped", step)

        :ok

      true ->
        {:error, :not_skippable}
    end
  end

  def resume_step(tenant_id, actor, step) do
    with :ok <- admin(actor, tenant_id) do
      if clear_flag(tenant_id, nil, "skipped:" <> step), do: audit(tenant_id, actor, "onboarding.step_resumed", step)
      :ok
    end
  end

  def dismiss(tenant_id, actor) do
    with :ok <- admin(actor, tenant_id) do
      if set_flag(tenant_id, nil, "dismissed", actor.user_id),
        do: audit(tenant_id, actor, "onboarding.dismissed", "tenant")

      :ok
    end
  end

  def restore(tenant_id, actor) do
    with :ok <- admin(actor, tenant_id) do
      if clear_flag(tenant_id, nil, "dismissed"), do: audit(tenant_id, actor, "onboarding.restored", "tenant")
      :ok
    end
  end

  defp admin(actor, tenant_id), do: if(admin_of?(actor, tenant_id), do: :ok, else: {:error, :forbidden})

  defp admin_of?(%MetriOwl.Actor{tenant_id: tenant_id} = actor, tenant_id), do: MetriOwl.Actor.admin?(actor)
  defp admin_of?(_actor, _tenant_id), do: false

  defp audit(tenant_id, actor, event, entity_id),
    do: MetriOwl.Audit.log(tenant_id, event, entity_type: "onboarding", entity_id: entity_id, actor: actor)

  @doc "2FA or passkey configured for this user (welcome card)."
  def user_account_secured?(tenant_id, user_id) do
    opts = Tenancy.system_opts(tenant_id)

    case Ash.get(User, user_id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %User{totp_enabled: true}} -> true
      _ -> Ash.exists?(WebauthnCredential |> Ash.Query.filter(user_id == ^user_id), opts)
    end
  end

  @doc "Personal welcome card (editors/viewers): shown until the user dismisses it."
  def welcome_dismissed?(tenant_id, user_id), do: MapSet.member?(user_flags(tenant_id, user_id), "welcome_dismissed")
  def dismiss_welcome(tenant_id, user_id), do: set_flag(tenant_id, user_id, "welcome_dismissed", user_id)

  @doc """
  One-time redirect of an admin from / to /onboarding while required steps are open. Never when the setup is
  hidden, and only once per user (the flag is set as the redirect happens).
  """
  def claim_redirect(tenant_id, user_id, summary) do
    if summary.dismissed or summary.required_complete,
      do: false,
      else: set_flag(tenant_id, user_id, "redirected", user_id)
  end

  @doc "returnTo whitelist for forms on the onboarding page: exact matches only, else `fallback`."
  def safe_return_to(value, fallback, allowed \\ @return_paths) do
    if is_binary(value) and value != "" and value in allowed, do: value, else: fallback
  end
end

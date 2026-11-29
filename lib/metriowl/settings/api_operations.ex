defmodule MetriOwl.Settings.APIOperations do
  @moduledoc """
  API operations of the Settings area for setup and diagnostics (REST `/api/v1/…` and MCP, see
  `MetriOwl.Public.Operations`), all with `settings:manage`: the onboarding state with skipping, resuming, hiding and
  showing it, the configuration warnings, and the tests of the diagnostics page (Telegram, AI, App Store Connect,
  test email, review poll, release-notes sync, processing). Integrations are `MetriOwl.Settings.IntegrationAPIOperations`.

  The tests call the owning areas through `MetriOwl.Settings.Contracts` like the diagnostics page; errors of other
  services come back as the page's friendly texts (`MetriOwlWeb.Feedback.friendly_error/3`), never as raw answers.
  The review poll is queued as the regular store-poll job (202); the audio transcription test is not offered.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Onboarding, Tenancy, UserError}
  alias MetriOwl.AI.OpenAI
  alias MetriOwl.Notifications.{SmtpSetting, TelegramBot, TelegramTarget}
  alias MetriOwl.Public.Operation
  alias MetriOwl.Reviews.AppStoreConnection
  alias MetriOwl.Settings.{ConfigStatus, Contracts, DbStatus}

  @perm ["settings:manage"]
  @locale %{type: "string", enum: ["de", "en"], description: "Language of the texts (default en)"}

  def operations do
    onboarding_operations() ++ diagnostics_operations()
  end

  # ------------------------------------------------------------------------------------------------ onboarding

  defp onboarding_operations do
    step = %{type: "string", enum: Onboarding.steps()}

    [
      op(
        name: "settings_onboarding_get",
        method: :get,
        path: "/v1/onboarding",
        summary: "Setup state: steps with status (done, skipped, next …), progress and whether the setup is hidden",
        run: &__MODULE__.get_onboarding/2
      ),
      op(
        name: "settings_onboarding_step_skip",
        method: :post,
        path: "/v1/onboarding/steps/:step/skip",
        read_only?: false,
        idempotent?: true,
        summary: "Skip an optional setup step (required steps cannot be skipped)",
        input: %{type: "object", properties: %{step: step}, required: ["step"]},
        run: &__MODULE__.skip_step/2
      ),
      op(
        name: "settings_onboarding_step_resume",
        method: :post,
        path: "/v1/onboarding/steps/:step/resume",
        read_only?: false,
        idempotent?: true,
        summary: "Pick a skipped setup step up again",
        input: %{type: "object", properties: %{step: step}, required: ["step"]},
        run: &__MODULE__.resume_step/2
      ),
      op(
        name: "settings_onboarding_hide",
        method: :post,
        path: "/v1/onboarding/hide",
        read_only?: false,
        idempotent?: true,
        summary: "Hide the setup for the workspace",
        run: &__MODULE__.hide/2
      ),
      op(
        name: "settings_onboarding_show",
        method: :post,
        path: "/v1/onboarding/show",
        read_only?: false,
        idempotent?: true,
        summary: "Show the hidden setup again",
        run: &__MODULE__.show/2
      ),
      op(
        name: "settings_config_warning_list",
        method: :get,
        path: "/v1/config-warnings",
        summary: "Configuration warnings of the diagnostics page",
        input: %{type: "object", properties: %{locale: @locale}},
        run: &__MODULE__.config_warnings/2
      )
    ]
  end

  @doc false
  def get_onboarding(%Actor{} = actor, _input), do: {:ok, onboarding_json(actor)}

  @doc false
  def skip_step(%Actor{tenant_id: tenant_id} = actor, %{"step" => step}) do
    case Onboarding.skip_step(tenant_id, actor, step) do
      :ok ->
        {:ok, onboarding_json(actor)}

      {:error, :not_skippable} ->
        {:error,
         UserError.new("Pflichtschritte können nicht übersprungen werden.", "Required steps cannot be skipped.")}

      {:error, :forbidden} ->
        {:error, :forbidden}
    end
  end

  @doc false
  def resume_step(%Actor{tenant_id: tenant_id} = actor, %{"step" => step}),
    do: decision(actor, Onboarding.resume_step(tenant_id, actor, step))

  @doc false
  def hide(%Actor{tenant_id: tenant_id} = actor, _input), do: decision(actor, Onboarding.dismiss(tenant_id, actor))

  @doc false
  def show(%Actor{tenant_id: tenant_id} = actor, _input), do: decision(actor, Onboarding.restore(tenant_id, actor))

  defp decision(actor, :ok), do: {:ok, onboarding_json(actor)}
  defp decision(_actor, {:error, reason}), do: {:error, reason}

  defp onboarding_json(%Actor{tenant_id: tenant_id, user_id: user_id}) do
    summary = Onboarding.summary(tenant_id, user_id)

    %{
      steps: Enum.map(summary.steps, &Map.take(&1, [:id, :kind, :done, :skipped, :status])),
      next: summary.next && summary.next.id,
      hidden: summary.dismissed,
      visible: Onboarding.visible?(summary),
      required_done: summary.required_done,
      required_total: summary.required_total,
      required_complete: summary.required_complete,
      settled: summary.settled,
      total: summary.total,
      all_settled: summary.all_settled,
      poll_interval_seconds: summary.poll_interval_seconds,
      # Counts only; stored error texts of the stores stay on the web page.
      facts: Map.delete(summary.facts, :last_app_error)
    }
  end

  @doc false
  def config_warnings(%Actor{tenant_id: tenant_id}, input),
    do: {:ok, ConfigStatus.warnings(tenant_id, input["locale"] || "en")}

  # ------------------------------------------------------------------------------------------------ diagnostics

  defp diagnostics_operations do
    [
      op(
        name: "settings_diagnostics_get",
        method: :get,
        path: "/v1/diagnostics",
        summary: "Diagnostics overview: warnings, database status, polling interval and what the tests can use",
        input: %{type: "object", properties: %{locale: @locale}},
        run: &__MODULE__.get_diagnostics/2
      ),
      op(
        name: "settings_diagnostics_telegram_test",
        method: :post,
        path: "/v1/diagnostics/telegram",
        read_only?: false,
        summary: "Send a Telegram test message (a demo review) to a target",
        input: %{
          type: "object",
          properties: %{targetId: %{type: "string"}},
          required: ["targetId"],
          additionalProperties: false
        },
        run: &__MODULE__.telegram_test/2
      ),
      op(
        name: "settings_diagnostics_ai_test",
        method: :post,
        path: "/v1/diagnostics/ai",
        read_only?: false,
        summary: "Test the AI access with a short request",
        run: &__MODULE__.ai_test/2
      ),
      op(
        name: "settings_diagnostics_app_store_test",
        method: :post,
        path: "/v1/diagnostics/app-store",
        read_only?: false,
        summary: "Read test of an App Store Connect connection",
        input: %{
          type: "object",
          properties: %{connectionId: %{type: "string"}},
          required: ["connectionId"],
          additionalProperties: false
        },
        run: &__MODULE__.app_store_test/2
      ),
      op(
        name: "settings_diagnostics_email_test",
        method: :post,
        path: "/v1/diagnostics/email",
        read_only?: false,
        summary: "Send a test email with the workspace's SMTP settings (default recipient: the calling user)",
        input: %{
          type: "object",
          properties: %{to: %{type: "string", format: "email", maxLength: 254}},
          additionalProperties: false
        },
        run: &__MODULE__.email_test/2
      ),
      op(
        name: "settings_diagnostics_poll",
        method: :post,
        path: "/v1/diagnostics/poll",
        read_only?: false,
        summary: "Start the review poll of the workspace now (queued, answers 202)",
        run: &__MODULE__.poll/2
      ),
      op(
        name: "settings_diagnostics_release_notes_sync",
        method: :post,
        path: "/v1/diagnostics/release-notes",
        read_only?: false,
        summary: "Sync the release notes from App Store Connect and Google Play now",
        run: &__MODULE__.release_sync/2
      ),
      op(
        name: "settings_diagnostics_processing_run",
        method: :post,
        path: "/v1/diagnostics/processing",
        read_only?: false,
        summary: "Recalculate insights and reports now",
        run: &__MODULE__.processing_run/2
      )
    ]
  end

  @doc false
  def get_diagnostics(%Actor{tenant_id: tenant_id} = actor, input) do
    opts = Tenancy.opts(actor)
    bots = TelegramBot |> Ash.read!(opts) |> Map.new(&{&1.id, if(&1.username, do: "@#{&1.username}", else: &1.name)})
    smtp = SmtpSetting |> Ash.Query.limit(1) |> Ash.read_one!(opts)

    {:ok,
     %{
       warnings: ConfigStatus.warnings(tenant_id, input["locale"] || "en"),
       database: DbStatus.report(tenant_id),
       poll_interval_seconds: MetriOwl.RuntimeConfig.poll_interval_seconds(),
       ai: %{
         configured: OpenAI.configured?(tenant_id),
         model: if(OpenAI.configured?(tenant_id), do: OpenAI.default_model(tenant_id))
       },
       smtp: %{configured: smtp != nil, enabled: smtp != nil and smtp.enabled == true},
       telegram_targets:
         TelegramTarget
         |> Ash.Query.sort(name: :asc)
         |> Ash.read!(opts)
         |> Enum.map(&%{id: &1.id, name: &1.name, enabled: &1.enabled, bot: bots[&1.bot_id]}),
       app_store_connections:
         AppStoreConnection
         |> Ash.Query.sort(created_at: :asc)
         |> Ash.read!(opts)
         |> Enum.map(&%{id: &1.id, name: &1.name, enabled: &1.enabled})
     }}
  end

  @doc false
  def telegram_test(%Actor{tenant_id: tenant_id} = actor, %{"targetId" => target_id}) do
    target =
      TelegramTarget
      |> Ash.Query.filter(id == ^target_id)
      |> Ash.read_one(Tenancy.opts(actor))

    case target do
      {:ok, %TelegramTarget{enabled: true}} ->
        case Contracts.call(:telegram_test, [tenant_id, target_id]) do
          {:error, error} ->
            {:error, friendly(error, :telegram)}

          _ ->
            audit(actor, "debug.telegram_test_sent", entity_type: "telegram_target", entity_id: target_id)
            {:ok, %{sent: true, target_id: target_id}}
        end

      {:ok, %TelegramTarget{}} ->
        {:error,
         UserError.new(
           "Das ausgewählte Telegram-Ziel ist deaktiviert.",
           "The selected Telegram target is disabled."
         )}

      _ ->
        {:error, :not_found}
    end
  end

  @doc false
  def ai_test(%Actor{tenant_id: tenant_id} = actor, _input) do
    case Contracts.call(:openai_test, [tenant_id]) do
      {:ok, %{model: model, text: text}} ->
        audit(actor, "debug.openai_test_completed", entity_type: "openai", detail: %{model: model})
        {:ok, %{ok: true, model: model, response: String.slice(to_string(text), 0, 240)}}

      {:error, error} ->
        {:error, friendly(error, :openai)}
    end
  end

  @doc false
  def app_store_test(%Actor{tenant_id: tenant_id} = actor, %{"connectionId" => connection_id}) do
    exists? =
      AppStoreConnection
      |> Ash.Query.filter(id == ^connection_id)
      |> Ash.exists?(Tenancy.opts(actor))

    if exists? do
      case Contracts.call(:appstore_test, [tenant_id, connection_id]) do
        {:ok, result} ->
          audit(actor, "debug.appstore_test_completed", entity_type: "app_store_connection", entity_id: connection_id)
          {:ok, %{ok: true, connection_id: connection_id, app_name: is_map(result) && result[:name]}}

        {:error, error} ->
          {:error, friendly(error, :appstore)}
      end
    else
      {:error, :not_found}
    end
  end

  @doc false
  def email_test(%Actor{tenant_id: tenant_id} = actor, input) do
    case Contracts.call(:test_email, [tenant_id, actor, input["to"] || ""]) do
      {:ok, _message, _detail} -> {:ok, %{sent: true, to: recipient(actor, input["to"])}}
      {:error, %UserError{} = message, detail} -> {:error, with_detail(message, detail)}
      {:error, error, _detail} -> {:error, friendly(error, :smtp)}
      {:error, error} -> {:error, friendly(error, :smtp)}
    end
  end

  defp recipient(%Actor{user: user}, to) when to in [nil, ""],
    do: user && user.email && String.downcase(user.email)

  defp recipient(_actor, to), do: to |> String.trim() |> String.downcase()

  @doc false
  def poll(%Actor{tenant_id: tenant_id} = actor, _input) do
    case MetriOwl.Workers.StorePoll.enqueue_now(tenant_id) do
      {:ok, %Oban.Job{conflict?: true}} ->
        {:accepted, %{status: "already_queued"}}

      {:ok, %Oban.Job{}} ->
        audit(actor, "debug.review_poll_queued", entity_type: "reviews")
        {:accepted, %{status: "queued"}}

      {:error, _} ->
        {:error,
         UserError.new("Der Review-Abruf konnte nicht gestartet werden.", "The review poll could not be started.")}
    end
  end

  @doc false
  def release_sync(%Actor{tenant_id: tenant_id} = actor, _input) do
    case Contracts.release_sync(tenant_id) do
      {:ok, result} ->
        counts = %{
          app_store: result[:app_store] || 0,
          google_play: result[:google_play] || 0,
          failed: result[:failed] || 0
        }

        audit(actor, "debug.release_notes_synced", entity_type: "releases", detail: counts)
        {:ok, counts}

      {:error, error} ->
        {:error, friendly(error, :appstore)}
    end
  end

  @doc false
  def processing_run(%Actor{tenant_id: tenant_id} = actor, _input) do
    _ = Contracts.insights_run(tenant_id)
    audit(actor, "debug.processing_run", entity_type: "insights")
    {:ok, %{ok: true}}
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp op(opts), do: Operation.new(Keyword.merge([permissions: @perm, min_role: "admin"], opts))

  defp audit(%Actor{tenant_id: tenant_id} = actor, event, opts),
    do: MetriOwl.Audit.log(tenant_id, event, Keyword.put(opts, :actor, actor))

  # The diagnostics page's friendly text in both languages (message and detail in one line).
  defp friendly(%UserError{} = error, _context), do: error

  defp friendly(error, context) do
    de = MetriOwlWeb.Feedback.friendly_error(error, context, "de")
    en = MetriOwlWeb.Feedback.friendly_error(error, context, "en")
    UserError.new(join(de), join(en))
  end

  defp join(%{message: message, detail: nil}), do: message
  defp join(%{message: message, detail: detail}), do: message <> " " <> detail

  defp with_detail(%UserError{} = message, %UserError{} = detail),
    do: UserError.new(message.de <> " " <> detail.de, message.en <> " " <> detail.en)

  defp with_detail(%UserError{} = message, _detail), do: message
end

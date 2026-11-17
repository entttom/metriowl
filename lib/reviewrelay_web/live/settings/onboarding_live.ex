defmodule ReviewRelayWeb.OnboardingLive do
  @moduledoc """
  Guided setup (port of `src/app/onboarding/page.tsx` and `src/app/api/onboarding/route.ts`): 8 steps derived from
  real data (`ReviewRelay.Onboarding`), skip/resume of optional steps, hide/show of the setup (tenant-wide, audited).
  The inline step forms call the owning areas through `ReviewRelay.Settings.Contracts` (store connections, app
  import, Android app, poll, OpenAI). After an action focus stays with the step the user worked on, or moves to the new
  next step when the finished step was the current one (`HashFocus` hook, scrolls only when the target is off-screen).
  Disclosures keep their open state across re-renders (`JS.ignore_attributes("open")`); leaving through a step's link
  and coming back returns to that step.
  """
  use ReviewRelayWeb, :live_view

  alias Phoenix.LiveView.JS
  alias ReviewRelay.Onboarding
  alias ReviewRelay.Reviews.{AppStoreConnection, GooglePlayConnection}
  alias ReviewRelay.Settings.Contracts
  alias ReviewRelayWeb.{Feedback, OnboardingCopy, SetupGuide}
  alias ReviewRelayWeb.SettingsLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: dgettext("settings", "Setup"))
     |> allow_upload(:private_key_file, accept: :any, max_entries: 1, max_file_size: 64 * 1024)
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    opts = ReviewRelay.Tenancy.opts(actor)
    summary = Onboarding.summary(actor.tenant_id, actor.user_id)
    asc = AppStoreConnection |> Ash.Query.sort(created_at: :asc) |> Ash.read!(opts)
    gp = GooglePlayConnection |> Ash.Query.sort(name: :asc) |> Ash.read!(opts)

    assign(socket,
      summary: summary,
      facts: summary.facts,
      asc_ok: Enum.filter(asc, &(&1.enabled and is_nil(&1.last_error))),
      asc_failed: Enum.filter(asc, &(&1.enabled and &1.last_error != nil)),
      gp: gp,
      copy: OnboardingCopy.step_copy(),
      interval: OnboardingCopy.poll_interval_label(summary.poll_interval_seconds)
    )
  end

  # Focus after an action on `step`: the new next step when `step` was the current one, otherwise `step` itself – so
  # finishing or skipping an optional step does not throw the page back to the top. `nil`: focus stays where it is.
  defp after_action(socket, step) do
    was_next = step != nil and match?(%{id: ^step}, socket.assigns.summary.next)
    socket = load(socket)

    cond do
      step == nil -> socket
      was_next -> push_event(socket, "onb:focus", %{target: "[data-onb-focus]"})
      true -> push_event(socket, "onb:focus", %{target: "#step-#{step}-title"})
    end
  end

  # ------------------------------------------------------------------------------------------------- decisions

  @impl true
  def handle_event("skip", %{"step" => step}, socket) do
    actor = socket.assigns.current_actor

    case Onboarding.parse_step(step) do
      nil ->
        {:noreply, Feedback.put_error_text(socket, {"Unbekannter Einrichtungsschritt.", "Unknown setup step."})}

      step ->
        case Onboarding.skip_step(actor.tenant_id, actor, step) do
          :ok ->
            {:noreply,
             socket
             |> Feedback.put_success(
               {"Schritt übersprungen. Du kannst ihn jederzeit wieder aufnehmen.",
                "Step skipped. You can pick it up again at any time."}
             )
             |> after_action(to_string(step))}

          {:error, :not_skippable} ->
            {:noreply,
             Feedback.put_error_text(
               socket,
               {"Pflichtschritte können nicht übersprungen werden.", "Required steps cannot be skipped."}
             )}
        end
    end
  end

  def handle_event("resume", %{"step" => step}, socket) do
    actor = socket.assigns.current_actor

    case Onboarding.parse_step(step) do
      nil ->
        {:noreply, Feedback.put_error_text(socket, {"Unbekannter Einrichtungsschritt.", "Unknown setup step."})}

      step ->
        :ok = Onboarding.resume_step(actor.tenant_id, actor, step)
        {:noreply, after_action(socket, to_string(step))}
    end
  end

  def handle_event("dismiss", _params, socket) do
    actor = socket.assigns.current_actor
    :ok = Onboarding.dismiss(actor.tenant_id, actor)

    {:noreply,
     socket
     |> Feedback.put_success(
       {"Einrichtung ausgeblendet. Du findest sie jederzeit wieder unter Einstellungen › Einrichtung.",
        "Setup hidden. You can always find it again under Settings › Setup."}
     )
     |> after_action(nil)}
  end

  def handle_event("restore", _params, socket) do
    actor = socket.assigns.current_actor
    :ok = Onboarding.restore(actor.tenant_id, actor)

    {:noreply,
     socket |> Feedback.put_success({"Einrichtung wieder eingeblendet.", "Setup shown again."}) |> after_action(nil)}
  end

  # ------------------------------------------------------------------------------------------------- inline steps

  def handle_event("validate", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_key_file", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :private_key_file, ref)}

  # Store credentials and the OpenAI key need the step-up here as well as on their own pages (security review
  # finding 4); the inline forms of the setup must not be a way around it. The step-up is checked before the key file
  # is consumed, so a refused attempt keeps the selected file.
  def handle_event("connection_create", params, socket),
    do: ReviewRelayWeb.StepUpGuard.run(socket, params, &connection_create(&1, params))

  def handle_event("google_connection_save", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      contract(socket, :google_connection_save, Map.put(params, "enabled", "1"), :generic, "store")
    end)
  end

  def handle_event("connection_sync", %{"id" => id}, socket) do
    actor = socket.assigns.current_actor
    run_contract(socket, Contracts.call(:connection_sync, [actor.tenant_id, actor, id]), :appstore, "apps")
  end

  def handle_event("android_app_create", params, socket),
    do: contract(socket, :android_app_create, params, :generic, "apps")

  def handle_event("openai_save", params, socket) do
    save = &contract(&1, :openai_save, Map.put(params, "budgetWarningPercent", "80"), :openai, "ai")

    # Like `/openai/access`: only a new key needs the confirmation.
    if String.trim(to_string(params["apiKey"] || "")) == "",
      do: save.(socket),
      else: ReviewRelayWeb.StepUpGuard.run(socket, params, save)
  end

  def handle_event("reviews_poll", _params, socket) do
    case Contracts.poll(socket.assigns.current_actor.tenant_id) do
      {:error, error} -> {:noreply, socket |> Feedback.put_error(error, :appstore) |> load()}
      _ -> {:noreply, after_action(socket, "reviews")}
    end
  end

  defp connection_create(socket, params) do
    # A rejected file (over 64 KB) never finishes uploading; consuming it would raise. Its error is shown at the field.
    case uploaded_entries(socket, :private_key_file) do
      {_done, []} ->
        key_file =
          consume_uploaded_entries(socket, :private_key_file, fn %{path: path}, _entry ->
            {:ok, Helpers.read_upload(path)}
          end)
          |> List.first()

        params = if key_file, do: Map.put(params, "privateKey", key_file), else: params
        contract(socket, :connection_create, params, :appstore, "store")

      {_done, _rejected} ->
        {:noreply,
         Feedback.put_error_text(
           socket,
           {"Die ausgewählte Datei ist keine gültige .p8-Schlüsseldatei.",
            "The selected file is not a valid .p8 key file."}
         )}
    end
  end

  defp contract(socket, key, params, context, step) do
    actor = socket.assigns.current_actor
    run_contract(socket, Contracts.call(key, [actor.tenant_id, actor, params]), context, step)
  end

  # The owning area's success message (as the TS route's redirect feedback), then focus moves on (`after_action/2`).
  defp run_contract(socket, result, context, step) do
    case result do
      {:error, error} -> {:noreply, socket |> Feedback.put_error(error, context) |> load()}
      {:ok, {de, en}} -> {:noreply, socket |> Feedback.put_success({de, en}) |> after_action(step)}
      _ -> {:noreply, after_action(socket, step)}
    end
  end

  # ------------------------------------------------------------------------------------------------- render

  defp names(rows, "en"), do: Enum.map_join(rows, ", ", &"“#{&1.name}”")
  defp names(rows, _), do: Enum.map_join(rows, ", ", &"„#{&1.name}“")

  defp first_name(user) do
    (user.display_name || to_string(user.username)) |> String.split(~r/\s+/, trim: true) |> List.first() || ""
  end

  defp done_fact("store", assigns) do
    [
      assigns.asc_ok != [] && "App Store Connect #{names(assigns.asc_ok, assigns.locale)}",
      assigns.gp != [] && "Google Play #{names(assigns.gp, assigns.locale)}"
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp done_fact("apps", %{facts: f}) do
    base = dngettext("settings", "1 app", "%{count} apps", f.apps)

    cond do
      f.app_store_apps > 0 and f.android_apps > 0 ->
        base <> " (#{f.app_store_apps} App Store, #{f.android_apps} Android)"

      f.android_apps > 0 ->
        base <> " · Google Play"

      true ->
        base <> " · App Store"
    end
  end

  defp done_fact("ai", _), do: dgettext("settings", "OpenAI is connected.")
  defp done_fact("team", %{facts: f}), do: dgettext("settings", "%{count} active users", count: f.enabled_users)

  defp done_fact("notifications", %{facts: f}) do
    [
      f.telegram && "Telegram",
      f.smtp && dgettext("settings", "Email (SMTP)"),
      f.web_push && "Web Push",
      f.own_preferences && dgettext("settings", "Personal preferences saved")
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp done_fact("security", %{facts: f}) do
    [
      f.totp && dgettext("settings", "2FA enabled"),
      f.passkeys > 0 && dngettext("settings", "1 passkey", "%{count} passkeys", f.passkeys)
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp done_fact("style", %{facts: f}) do
    [
      f.style_apps > 0 && dngettext("settings", "Knowledge for 1 app", "Knowledge for %{count} apps", f.style_apps),
      f.brand_rules > 0 && dgettext("settings", "%{count} brand rules", count: f.brand_rules),
      f.templates > 0 && dgettext("settings", "%{count} templates", count: f.templates)
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" · ")
  end

  defp done_fact(_, _), do: nil

  defp manage_href("store", _assigns), do: "/stores"
  defp manage_href("apps", _), do: "/apps"
  defp manage_href("reviews", _), do: "/reviews"
  defp manage_href("ai", _), do: "/openai/access"
  defp manage_href("team", _), do: "/users"
  defp manage_href("notifications", _), do: "/notification-settings"
  defp manage_href("security", _), do: "/security"
  defp manage_href("style", _), do: "/apps"

  defp badge_tone("done"), do: "good"
  defp badge_tone("next"), do: "accent"
  defp badge_tone("recommended"), do: "info"
  defp badge_tone(_), do: nil

  @impl true
  def render(assigns) do
    s = assigns.summary

    assigns =
      assign(assigns,
        pct: round(s.required_done / max(s.required_total, 1) * 100),
        remaining_optional: Enum.count(s.steps, &(not &1.done and not &1.skipped and &1.kind != "required")),
        first_name: first_name(assigns.current_user)
      )

    assigns = assign(assigns, :step_assigns, assigns_for_step(assigns))

    # Once the required steps are done, finished and skipped steps fold away; open optional steps stay in view.
    {settled, open} = s.steps |> Enum.with_index(1) |> Enum.split_with(fn {step, _} -> step.done or step.skipped end)

    assigns =
      assign(assigns,
        open_steps: open,
        settled_steps: settled,
        ctx: %{
          copy: assigns.copy,
          facts: assigns.facts,
          asc_ok: assigns.asc_ok,
          gp: assigns.gp,
          locale: assigns.locale,
          step_assigns: assigns.step_assigns
        }
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="onbMain"
    >
      <div
        id="onb-focus"
        phx-hook="HashFocus"
        data-hash="#next"
        data-selector="[data-onb-focus]"
        data-return-scope=".onbStep"
        hidden
      >
      </div>
      <header class={["onbHead", @summary.required_complete && "isComplete"]}>
        <div class="onbHeadText">
          <span class="admEyebrow">{dgettext("settings", "Setup")}</span>
          <h1>
            {if @summary.required_complete,
              do: dgettext("settings", "Setup complete."),
              else: dgettext("settings", "Welcome to ReviewRelay, %{name}", name: @first_name)}
          </h1>
          <p>
            <%= cond do %>
              <% @summary.all_settled -> %>
                {dgettext(
                  "settings",
                  "Every step is done or skipped. You can change any of them at any time with “Manage”."
                )}
              <% @summary.required_complete -> %>
                {dngettext(
                  "settings",
                  "The required steps are done and ReviewRelay is running. One optional step is left – do it whenever it suits you.",
                  "The required steps are done and ReviewRelay is running. %{count} optional steps are left – do them whenever it suits you.",
                  @remaining_optional
                )}
              <% true -> %>
                {dgettext(
                  "settings",
                  "Three required steps to your first reviews. Everything else is optional and can be done any time."
                )}
            <% end %>
          </p>
        </div>
        <div :if={@summary.required_complete} class="onbComplete" role="status">
          <span class="onbCompleteMark" aria-hidden="true"><.icon name="check" size={22} /></span>
          <div class="onbCompleteText">
            <strong>{dgettext("settings", "All required steps done")}</strong>
            <small>
              {dgettext("settings", "%{done} of %{total} steps done or skipped overall",
                done: @summary.settled,
                total: @summary.total
              )}
            </small>
          </div>
        </div>
        <div :if={!@summary.required_complete} class="onbProgress">
          <p class="onbProgressText" role="status" aria-live="polite">
            <strong>
              {dgettext("settings", "%{done} of %{total}", done: @summary.required_done, total: @summary.required_total)}
            </strong>
            {dgettext("settings", "required steps done")}
          </p>
          <div
            class="progress onbBar"
            role="progressbar"
            aria-label={dgettext("settings", "Required steps done")}
            aria-valuemin="0"
            aria-valuemax={@summary.required_total}
            aria-valuenow={@summary.required_done}
            aria-valuetext={
              dgettext("settings", "%{done} of %{total}", done: @summary.required_done, total: @summary.required_total)
            }
          >
            <span style={"width: #{@pct}%"}></span>
          </div>
          <small>
            {dgettext("settings", "%{done} of %{total} steps done or skipped overall",
              done: @summary.settled,
              total: @summary.total
            )}
          </small>
        </div>
      </header>

      <section :if={@summary.required_complete} class="card onbDone" aria-labelledby="onb-done-title">
        <span class="onbSuccessMark" aria-hidden="true"><.icon name="check" size={18} /></span>
        <div class="onbDoneText">
          <h2 id="onb-done-title" tabindex="-1" data-onb-focus={if !@summary.next, do: ""}>
            {dgettext("settings", "ReviewRelay is up and running.")}
          </h2>
          <p>
            {dgettext("settings", "New reviews now arrive automatically – %{interval}. Where to go from here:",
              interval: @interval
            )}
          </p>
          <ul class="onbSuggest">
            <li>
              <.link navigate="/reviews/inbox-zero">
                <.icon name="inboxZero" />
                <span>
                  <strong>{dgettext("settings", "Focus mode")}</strong>
                  <small>{dgettext("settings", "Work through open reviews one by one – with keyboard shortcuts.")}</small>
                </span>
              </.link>
            </li>
            <li :if={@facts.enabled_users <= 1}>
              <.link navigate="/users#new-user">
                <.icon name="tenants" />
                <span>
                  <strong>{dgettext("settings", "Invite your team")}</strong>
                  <small>{dgettext("settings", "Add editors and viewers and assign apps.")}</small>
                </span>
              </.link>
            </li>
            <li :if={@facts.enabled_users > 1}>
              <.link navigate="/reviews">
                <.icon name="reviews" />
                <span>
                  <strong>{dgettext("settings", "Work queue")}</strong>
                  <small>{dgettext("settings", "Assign, respond, approve.")}</small>
                </span>
              </.link>
            </li>
            <li>
              <.link navigate="/analytics">
                <.icon name="analytics" />
                <span>
                  <strong>{dgettext("settings", "Analytics")}</strong>
                  <small>{dgettext("settings", "Rating trend, response rate and topics at a glance.")}</small>
                </span>
              </.link>
            </li>
          </ul>
        </div>
      </section>

      <div :if={@summary.dismissed} class="notice onbNotice" role="note">
        <.icon name="setup" />
        <p>
          {dgettext(
            "settings",
            "Setup is hidden: the dashboard and navigation no longer show hints. Progress and steps stay available here."
          )}
        </p>
        <button class="button secondary sm" type="button" phx-click="restore">{dgettext("settings", "Show again")}</button>
      </div>

      <section aria-labelledby="onb-steps-title" class="onbStepsWrap">
        <%= if @summary.required_complete do %>
          <h2 :if={@open_steps != []} id="onb-steps-title" class="onbStepsTitle">
            {dngettext(
              "settings",
              "Still open · 1 optional step",
              "Still open · %{count} optional steps",
              length(@open_steps)
            )}
          </h2>
          <ol :if={@open_steps != []} class="onbSteps">
            <.step_item :for={{step, index} <- @open_steps} step={step} index={index} ctx={@ctx} />
          </ol>
          <details
            id="onb-done-steps"
            class="onbDoneSteps"
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary id={if @open_steps == [], do: "onb-steps-title"}>
              <span class="onbDoneStepsMark" aria-hidden="true"><.icon name="check" size={14} /></span>
              <span class="onbDoneStepsText">
                <strong>{dgettext("settings", "Done and skipped steps")}</strong>
                <small>{dgettext("settings", "Show details, manage or resume")}</small>
              </span>
              <span class="badge good">{length(@settled_steps)}</span>
              <span class="admChevron" aria-hidden="true"></span>
            </summary>
            <ol class="onbSteps">
              <.step_item :for={{step, index} <- @settled_steps} step={step} index={index} ctx={@ctx} />
            </ol>
          </details>
        <% else %>
          <h2 id="onb-steps-title" class="onbStepsTitle">{dgettext("settings", "All steps")}</h2>
          <ol class="onbSteps">
            <.step_item :for={{step, index} <- Enum.with_index(@summary.steps, 1)} step={step} index={index} ctx={@ctx} />
          </ol>
        <% end %>
      </section>

      <footer :if={!@summary.dismissed} class="onbFooter">
        <p>
          {dgettext(
            "settings",
            "Don’t need the hints? Hide the setup – you can always find it under Settings › Setup."
          )}
        </p>
        <button class="button ghost sm" type="button" phx-click="dismiss">{dgettext("settings", "Hide setup")}</button>
      </footer>
    </Layouts.app>
    """
  end

  attr :step, :map, required: true
  attr :index, :integer, required: true
  attr :ctx, :map, required: true, doc: "copy, facts, asc_ok, gp, locale and step_assigns of the page"

  defp step_item(assigns) do
    ~H"""
    <li
      id={"step-#{@step.id}"}
      class="onbStep"
      data-status={@step.status}
      aria-current={if @step.status == "next", do: "step"}
    >
      <div class="onbStepHead">
        <span class="onbMark" aria-hidden="true">
          <%= cond do %>
            <% @step.done -> %>
              <.icon name="check" size={14} />
            <% @step.skipped -> %>
              –
            <% true -> %>
              {@index}
          <% end %>
        </span>
        <div class="onbStepText">
          <h3 id={"step-#{@step.id}-title"} tabindex="-1" data-onb-focus={if @step.status == "next", do: ""}>
            {@ctx.copy[@step.id].title}<span class="srOnly"> – {OnboardingCopy.status_label(@step)}{if @step.kind ==
                                                                                                         "required" and
                                                                                                         !@step.done,
                                                                                                       do:
                                                                                                         dgettext(
                                                                                                           "settings",
                                                                                                           ", required"
                                                                                                         )}</span>
          </h3>
          <p>{@ctx.copy[@step.id].why}</p>
          <p :if={@step.done and done_fact(@step.id, @ctx) not in [nil, ""]} class="onbStepFact">
            <.icon name="check" size={12} />{done_fact(@step.id, @ctx)}
          </p>
          <p :if={@step.done and @step.id == "reviews"} class="onbStepFact">
            <.icon name="check" size={12} />{if @ctx.facts.reviews > 0,
              do: dgettext("settings", "Reviews are being imported"),
              else: dgettext("settings", "Fetch succeeded – no new reviews yet")}<span :if={@ctx.facts.last_polled_at}> · {dgettext(
              "settings",
              "last"
            )}
            <time
              datetime={DateTime.to_iso8601(@ctx.facts.last_polled_at)}
              title={ReviewRelayWeb.Format.date_time(@ctx.facts.last_polled_at, @ctx.locale)}
            >{ReviewRelayWeb.Format.relative(@ctx.facts.last_polled_at, @ctx.locale)}</time></span>
          </p>
        </div>
        <div class="onbStepSide">
          <span class={["badge", badge_tone(@step.status)]} aria-hidden="true">{OnboardingCopy.status_label(@step)}</span>
          <.link :if={@step.done} class="onbManage" navigate={manage_href(@step.id, @ctx)}>{dgettext(
            "settings",
            "Manage"
          )}</.link>
          <button :if={@step.skipped} class="button ghost sm" type="button" phx-click="resume" phx-value-step={@step.id}>
            {dgettext("settings", "Resume")}
          </button>
          <button
            :if={!@step.done and !@step.skipped and @step.status != "next" and Onboarding.skippable?(@step.id)}
            class="button ghost sm"
            type="button"
            phx-click="skip"
            phx-value-step={@step.id}
          >
            {dgettext("settings", "Skip")}
          </button>
        </div>
      </div>
      <div :if={!@step.done and !@step.skipped and @step.status == "next"} class="onbStepBody">
        <.step_content step={@step.id} {@ctx.step_assigns} />
        <div :if={Onboarding.skippable?(@step.id)} class="onbStepFoot">
          <button class="button ghost sm" type="button" phx-click="skip" phx-value-step={@step.id}>
            {dgettext("settings", "Skip")}
          </button>
        </div>
      </div>
      <details
        :if={!@step.done and !@step.skipped and @step.status != "next"}
        id={"step-#{@step.id}-more"}
        class="onbMore"
        phx-mounted={JS.ignore_attributes("open")}
      >
        <summary>
          {if @step.kind == "required", do: dgettext("settings", "Show"), else: dgettext("settings", "Set up now")}<span
            class="admChevron"
            aria-hidden="true"
          ></span>
        </summary>
        <div class="onbStepBody"><.step_content step={@step.id} {@ctx.step_assigns} /></div>
      </details>
    </li>
    """
  end

  defp assigns_for_step(assigns) do
    %{
      facts: assigns.facts,
      asc_ok: assigns.asc_ok,
      asc_failed: assigns.asc_failed,
      gp: assigns.gp,
      interval: assigns.interval,
      locale: assigns.locale,
      uploads: assigns.uploads,
      actor: assigns.current_actor,
      step_up_active: assigns.step_up_active
    }
  end

  attr :step, :string, required: true
  attr :facts, :map, required: true
  attr :asc_ok, :list, required: true
  attr :asc_failed, :list, required: true
  attr :gp, :list, required: true
  attr :interval, :string, required: true
  attr :locale, :string, required: true
  attr :uploads, :map, required: true
  attr :actor, :any, required: true
  attr :step_up_active, :boolean, required: true

  defp step_content(%{step: "store"} = assigns) do
    ~H"""
    <div :if={@asc_failed != []} class="notice bad" role="alert">
      <strong>{dgettext("settings", "The connection %{names} could not be tested.", names: names(@asc_failed, @locale))}</strong>
      <p>{hd(@asc_failed).last_error}</p>
      <p><.link navigate="/stores">{dgettext("settings", "Fix the connection in settings")}</.link></p>
    </div>
    <p class="onbLead">{dgettext("settings", "Choose your app’s store. You can add more connections at any time.")}</p>
    <div class="onbChoices">
      <details id="onb-asc-choice" class="onbChoice" phx-mounted={JS.ignore_attributes("open")}>
        <summary>
          <span class="onbChoiceText">
            <strong>App Store Connect</strong>
            <small>{dgettext("settings", "API key (.p8) from “Users and Access › Integrations”")}</small>
          </span>
          <span class="admChevron" aria-hidden="true"></span>
        </summary>
        <form id="onb-asc" phx-submit="connection_create" phx-change="validate" class="admForm onbChoiceBody">
          <SetupGuide.app_store id="onb-asc-guide" />
          <div class="admGrid2">
            <.field label={dgettext("settings", "Name")} hint={dgettext("settings", "Only used to tell connections apart.")}>
              <input name="name" required maxlength="100" value="App Store Connect" autocomplete="off" />
            </.field>
            <.field label={dgettext("settings", "Key type")}>
              <select name="keyType">
                <option value="team" selected>Team API Key</option>
                <option value="individual">Individual API Key</option>
              </select>
            </.field>
            <.field
              label="Key ID"
              hint={dgettext("settings", "10 characters – also part of the file name AuthKey_<Key ID>.p8.")}
              error={dgettext("settings", "Please enter the Key ID.")}
            >
              <input name="keyId" required placeholder="2X9R4HXF34" autocomplete="off" spellcheck="false" class="admMono" />
            </.field>
            <.field label="Issuer ID" hint={dgettext("settings", "Required for Team Keys only.")}>
              <input name="issuerId" placeholder="a1b2c3d4-…" autocomplete="off" spellcheck="false" class="admMono" />
            </.field>
          </div>
          <.field
            label={dgettext("settings", "Private key (.p8 file)")}
            hint={dgettext("settings", "Stored encrypted and never shown again.")}
          >
            <.live_file_input upload={@uploads.private_key_file} />
            <p
              :for={entry <- @uploads.private_key_file.entries}
              :if={upload_errors(@uploads.private_key_file, entry) != []}
              class="fieldError"
            >
              {dgettext("settings", "This file is too large for a .p8 key (at most 64 KB). Please pick the key file.")}
              <button type="button" class="link" phx-click="cancel_key_file" phx-value-ref={entry.ref}>
                {dgettext("settings", "Remove file")}
              </button>
            </p>
          </.field>
          <details id="onb-asc-paste" class="helpDisclosure" phx-mounted={JS.ignore_attributes("open")}>
            <summary>{dgettext("settings", "Paste the key text instead")}</summary>
            <div class="helpDisclosureBody">
              <.field label={dgettext("settings", "Contents of the .p8 file")}>
                <textarea
                  name="privateKey"
                  placeholder="-----BEGIN PRIVATE KEY-----"
                  autocomplete="off"
                  spellcheck="false"
                  class="admMono"
                ></textarea>
              </.field>
            </div>
          </details>
          <ReviewRelayWeb.SecurityComponents.step_up_fields actor={@actor} locale={@locale} active={@step_up_active} />
          <div class="onbFormFoot">
            <button class="button" type="submit" phx-disable-with="…">{dgettext("settings", "Connect and test")}</button>
            <span class="admHint">{dgettext("settings", "The connection is tested with Apple right away.")}</span>
          </div>
        </form>
      </details>
      <details id="onb-gp-choice" class="onbChoice" phx-mounted={JS.ignore_attributes("open")}>
        <summary>
          <span class="onbChoiceText">
            <strong>Google Play</strong>
            <small>{dgettext("settings", "Service account JSON from the Google Cloud Console")}</small>
          </span>
          <span class="admChevron" aria-hidden="true"></span>
        </summary>
        <form id="onb-gp" phx-submit="google_connection_save" class="admForm onbChoiceBody">
          <SetupGuide.google_play id="onb-gp-guide" />
          <.field label={dgettext("settings", "Name")}>
            <input name="name" required maxlength="100" value="Google Play" autocomplete="off" />
          </.field>
          <.field
            label={dgettext("settings", "Service account JSON")}
            hint={
              dgettext(
                "settings",
                "Must contain client_email and private_key. The service account needs permission to reply to reviews in the Play Console."
              )
            }
            error={dgettext("settings", "Please paste the JSON contents.")}
          >
            <textarea
              name="serviceAccountJson"
              required
              placeholder={~s({"client_email":"…","private_key":"…"})}
              autocomplete="off"
              spellcheck="false"
              class="admMono"
            ></textarea>
          </.field>
          <ReviewRelayWeb.SecurityComponents.step_up_fields actor={@actor} locale={@locale} active={@step_up_active} />
          <div class="onbFormFoot">
            <button class="button" type="submit" phx-disable-with="…">{dgettext("settings", "Save connection")}</button>
            <span class="admHint">{dgettext("settings", "In the next step you add your Android app.")}</span>
          </div>
        </form>
      </details>
    </div>
    """
  end

  defp step_content(%{step: "apps"} = assigns) do
    ~H"""
    <p :if={@asc_ok == [] and @gp == []} class="onbLead">
      {dgettext("settings", "Connect a store first – then you can import your apps here.")}
    </p>
    <div :if={@asc_ok != []} class="onbAction">
      <div>
        <strong>App Store</strong>
        <p>{dgettext("settings", "Imports every app of the connected App Store Connect account.")}</p>
      </div>
      <div class="onbActionButtons">
        <button
          :for={c <- @asc_ok}
          class="button"
          type="button"
          phx-click="connection_sync"
          phx-value-id={c.id}
          phx-disable-with="…"
        >
          {if length(@asc_ok) > 1,
            do: dgettext("settings", "Import apps from “%{name}”", name: c.name),
            else: dgettext("settings", "Import apps")}
        </button>
      </div>
    </div>
    <form :if={@gp != []} id="onb-android" phx-submit="android_app_create" class="admForm onbSubCard">
      <div>
        <strong>{dgettext("settings", "Add Android app")}</strong>
        <p class="admHint">
          {dgettext(
            "settings",
            "For apps listed only on Google Play. If the app is also on the App Store, map its package name under Google Play after the App Store import."
          )}
        </p>
      </div>
      <div class="admGrid2">
        <.field label={dgettext("settings", "App name")} error={dgettext("settings", "Please enter a name.")}>
          <input name="name" required maxlength="100" autocomplete="off" />
        </.field>
        <.field
          label={dgettext("settings", "Package name")}
          hint={dgettext("settings", "As in the Play Console, e.g. com.example.app")}
          error={dgettext("settings", "Format: com.example.app")}
        >
          <input
            name="packageName"
            required
            maxlength="150"
            pattern="[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+"
            placeholder="com.example.app"
            autocapitalize="none"
            autocomplete="off"
            spellcheck="false"
            class="admMono"
          />
        </.field>
      </div>
      <.field :if={length(@gp) > 1} label={dgettext("settings", "Google Play connection")}>
        <select name="googleConnectionId" required>
          <option value="" disabled selected>{dgettext("settings", "Select connection")}</option>
          <option :for={c <- @gp} value={c.id}>{c.name}</option>
        </select>
      </.field>
      <input :if={length(@gp) == 1} type="hidden" name="googleConnectionId" value={hd(@gp).id} />
      <div class="onbFormFoot">
        <button class="button" type="submit" phx-disable-with="…">{dgettext("settings", "Add Android app")}</button>
      </div>
    </form>
    """
  end

  defp step_content(%{step: "reviews"} = assigns) do
    ~H"""
    <div :if={@facts.app_errors > 0 and @facts.last_app_error} class="notice bad" role="alert">
      <strong>{dgettext("settings", "The last fetch failed.")}</strong>
      <p>{@facts.last_app_error}</p>
      <p>
        <.link navigate="/apps">{dgettext("settings", "Check app settings")}</.link>
        <span :if={@gp != []}>
          · <.link navigate="/stores?store=google">{dgettext("settings", "Check the Google Play connection")}</.link>
        </span>
      </p>
    </div>
    <div class="onbAction">
      <div>
        <strong>{dgettext("settings", "Automatic fetching")}</strong>
        <p>
          {dgettext(
            "settings",
            "The background worker checks for new reviews %{interval}. On the very first fetch ReviewRelay records the current state – from then on every new review lands in the work queue.",
            interval: @interval
          )}
        </p>
      </div>
      <div class="onbActionButtons">
        <button class="button" type="button" phx-click="reviews_poll" disabled={@facts.apps == 0} phx-disable-with="…">
          {dgettext("settings", "Fetch now")}
        </button>
      </div>
    </div>
    <p :if={@facts.apps == 0} class="admHint">{dgettext("settings", "Add at least one app first.")}</p>
    """
  end

  defp step_content(%{step: "ai"} = assigns) do
    assigns =
      assign(assigns, models: ReviewRelay.AI.Models.suggestions(), default_model: ReviewRelay.AI.Models.default_model())

    ~H"""
    <form id="onb-ai" phx-submit="openai_save" class="admForm">
      <datalist id="onb-openai-models">
        <option :for={model <- @models} value={model_id(model)}>{model_label(model)}</option>
      </datalist>
      <div class="admGrid2">
        <.field
          label="OpenAI API Key"
          hint={dgettext("settings", "Stored encrypted and never shown again.")}
          error={dgettext("settings", "Please paste the API key.")}
        >
          <input
            name="apiKey"
            type="password"
            required
            minlength="20"
            placeholder="sk-…"
            autocomplete="new-password"
            spellcheck="false"
          />
        </.field>
        <.field label={dgettext("settings", "Model")}>
          <input
            name="model"
            list="onb-openai-models"
            value={@default_model}
            required
            maxlength="120"
            autocomplete="off"
            spellcheck="false"
            class="admMono"
          />
        </.field>
      </div>
      <.field
        label={dgettext("settings", "Monthly cost limit in USD")}
        optional={dgettext("settings", "recommended")}
        hint={
          dgettext("settings", "When reached, ReviewRelay pauses AI calls until the end of the month. Blank = no limit.")
        }
      >
        <input
          name="monthlyBudgetUsd"
          type="number"
          inputmode="decimal"
          min="0.01"
          max="1000000"
          step="0.01"
          placeholder="20"
        />
      </.field>
      <ReviewRelayWeb.SecurityComponents.step_up_fields actor={@actor} locale={@locale} active={@step_up_active} />
      <div class="onbFormFoot">
        <button class="button" type="submit" phx-disable-with="…">{dgettext("settings", "Enable AI")}</button>
        <span class="admHint">{dgettext("settings", "Without AI you keep writing responses yourself.")}</span>
      </div>
    </form>
    """
  end

  defp step_content(%{step: "team"} = assigns) do
    ~H"""
    <div class="onbAction">
      <div>
        <p>
          {dgettext(
            "settings",
            "Editors respond to and publish reviews, viewers can only look. ReviewRelay sends no invitation emails – you set an initial password and share it securely."
          )}
        </p>
      </div>
      <div class="onbActionButtons">
        <.link class="button" navigate="/users#new-user">{dgettext("settings", "Add user")}</.link>
      </div>
    </div>
    """
  end

  defp step_content(%{step: "notifications"} = assigns) do
    ~H"""
    <div class="onbAction">
      <div>
        <p>
          {dgettext("settings", "Choose what you hear about – in the inbox, by email, push or Telegram, with quiet hours.")}
        </p>
      </div>
      <div class="onbActionButtons">
        <.link class="button" navigate="/notification-settings">{dgettext("settings", "My notifications")}</.link>
        <.link class="button secondary" navigate="/settings/delivery">{dgettext("settings", "Set up email & push")}</.link>
        <.link class="button secondary" navigate="/telegram">{dgettext("settings", "Connect Telegram")}</.link>
      </div>
    </div>
    """
  end

  defp step_content(%{step: "security"} = assigns) do
    ~H"""
    <div class="onbAction">
      <div>
        <p>
          {dgettext(
            "settings",
            "Two-factor authentication with an authenticator app or a passkey (Face ID, Touch ID, security key) – either takes under a minute."
          )}
        </p>
      </div>
      <div class="onbActionButtons">
        <.link class="button" navigate="/security">{dgettext("settings", "Secure account")}</.link>
      </div>
    </div>
    """
  end

  defp step_content(%{step: "style"} = assigns) do
    ~H"""
    <div class="onbAction">
      <div>
        <p>
          {dgettext(
            "settings",
            "Store tone, form of address, support contact and known issues per app; save recurring responses as templates."
          )}
        </p>
      </div>
      <div class="onbActionButtons">
        <.link class="button" navigate="/apps">{dgettext("settings", "App knowledge")}</.link>
        <.link class="button secondary" navigate="/templates">{dgettext("settings", "Templates")}</.link>
      </div>
    </div>
    """
  end

  defp model_id(%{id: id}), do: id
  defp model_label(%{label: label}), do: label
end

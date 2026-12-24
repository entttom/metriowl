defmodule MetriOwlWeb.SettingsComponents do
  @moduledoc """
  Components of the settings area (owner: Settings):

    * `setup_card/1`, `setup_strip/1`, `welcome_card/1` – dashboard onboarding cards (`SetupCard.tsx`,
      `WelcomeCard.tsx`); `welcome_card/1` pushes the `welcome_dismiss` event, which the hosting LiveView forwards
      to `MetriOwl.Onboarding.dismiss_welcome/2`.
    * `copy_button/1` – `CopyButton.tsx` (hook `CopyButton`)
    * `qr_code/1` – QR code as inline SVG
    * `focus_link/1` – `FocusTargetLink.tsx` (hook `FocusTargetLink`)
    * `backup_button/1` – `BackupButton.tsx` (hook `BackupButton`, encrypted download with inline step-up)
    * `step_up_fieldset/1` – `StepUpFields.tsx` (variant "adm") for forms that need a step-up
    * `repo_picker/1` – `owner/repository` field with a searchable list of the GitHub App's repositories
      (hook `RepoPicker`; GitHub page and the GitHub escalation of an app)
  """
  use Phoenix.Component
  use Gettext, backend: MetriOwlWeb.Gettext

  import MetriOwlWeb.CoreComponents, only: [icon: 1]
  alias MetriOwlWeb.OnboardingCopy

  attr :summary, :map, required: true

  def setup_card(assigns) do
    assigns =
      assign(assigns,
        copy: OnboardingCopy.step_copy(),
        open: assigns.summary.required_total - assigns.summary.required_done,
        pct: round(assigns.summary.required_done / max(assigns.summary.required_total, 1) * 100)
      )

    ~H"""
    <section class="card onbCard" aria-labelledby="setup-card-title">
      <div class="onbCardHead">
        <div>
          <h2 id="setup-card-title">{dgettext("settings", "Continue setup")}</h2>
          <p>
            {dngettext(
              "settings",
              "One required step left until your first reviews.",
              "%{count} required steps left until your first reviews.",
              @open
            )}
          </p>
        </div>
        <div class="onbCardProgress">
          <p role="status">
            <strong>
              {dgettext("settings", "%{done} of %{total}", done: @summary.required_done, total: @summary.required_total)}
            </strong>
            {dgettext("settings", "required steps")}
          </p>
          <div
            class="progress onbBar"
            role="progressbar"
            aria-label={dgettext("settings", "Required steps done")}
            aria-valuemin="0"
            aria-valuemax={@summary.required_total}
            aria-valuenow={@summary.required_done}
          >
            <span style={"width: #{@pct}%"}></span>
          </div>
        </div>
      </div>
      <div :if={@summary.next} class="onbNext">
        <div>
          <span>{dgettext("settings", "Up next")}</span>
          <strong>{@copy[@summary.next.id].title}</strong>
          <p>{@copy[@summary.next.id].why}</p>
        </div>
        <.link class="button" navigate="/onboarding">{dgettext("settings", "Continue")}<.icon name="arrowRight" /></.link>
      </div>
      <ol class="onbChecklist" aria-label={dgettext("settings", "All setup steps")}>
        <li :for={{step, index} <- Enum.with_index(@summary.steps, 1)} data-status={step.status}>
          <span class="onbMark" aria-hidden="true">
            <%= cond do %>
              <% step.done -> %>
                <.icon name="check" size={11} />
              <% step.skipped -> %>
                –
              <% true -> %>
                {index}
            <% end %>
          </span>
          <span>{@copy[step.id].title}<span class="srOnly"> – {OnboardingCopy.status_label(step)}</span></span>
          <small :if={step.status in ["optional", "recommended", "skipped"]} aria-hidden="true">
            {OnboardingCopy.status_label(step)}
          </small>
        </li>
      </ol>
    </section>
    """
  end

  @doc """
  While the tenant setup is open, settings pages offer a way back to /onboarding (`SetupReturnBar`). `summary` is
  `MetriOwl.Onboarding.summary/2` or the navigation summary `MetriOwl.Onboarding.nav_summary/1` (`visible` key); the
  settings layout renders it from the live navigation counts.
  """
  attr :summary, :map, default: nil

  def setup_return_bar(assigns) do
    ~H"""
    <div :if={return_bar_visible?(@summary)} class="notice info admSetupReturn">
      <span>{dgettext("settings", "Setup: %{done} of %{total} done", done: @summary.settled, total: @summary.total)}</span>
      <.link class="link" navigate="/onboarding#next">{dgettext("settings", "Back to setup")} →</.link>
    </div>
    """
  end

  defp return_bar_visible?(nil), do: false
  defp return_bar_visible?(%{visible: visible}), do: visible == true
  defp return_bar_visible?(summary), do: MetriOwl.Onboarding.visible?(summary)

  attr :summary, :map, required: true

  def setup_strip(assigns) do
    assigns =
      assign(assigns,
        copy: OnboardingCopy.step_copy(),
        remaining: assigns.summary.total - assigns.summary.settled,
        pct: round(assigns.summary.settled / max(assigns.summary.total, 1) * 100)
      )

    ~H"""
    <div class="onbStrip" role="note">
      <.icon name="setup" />
      <p>
        <strong>{dgettext("settings", "Setup")}:</strong>
        {dgettext("settings", "%{done} of %{total} steps done", done: @summary.settled, total: @summary.total)}<span :if={
          @summary.next
        }> · {dgettext("settings", "Up next")}: {@copy[@summary.next.id].title}</span>
      </p>
      <div
        class="progress"
        role="progressbar"
        aria-label={dgettext("settings", "Setup progress")}
        aria-valuemin="0"
        aria-valuemax={@summary.total}
        aria-valuenow={@summary.settled}
      >
        <span style={"width: #{@pct}%"}></span>
      </div>
      <.link class="button secondary sm" navigate="/onboarding">
        {if @remaining == 1, do: dgettext("settings", "View last step"), else: dpgettext("settings", "resume", "Continue")}
      </.link>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :role, :string, required: true, doc: "\"editor\" or \"viewer\""
  attr :secured, :boolean, default: false
  attr :has_apps, :boolean, default: true
  attr :tenant_has_apps, :boolean, default: true

  def welcome_card(assigns) do
    ~H"""
    <section class="card onbWelcome" aria-labelledby="welcome-title">
      <div class="onbWelcomeHead">
        <div>
          <h2 id="welcome-title">{dgettext("settings", "Welcome to the team, %{name}", name: @name)}</h2>
          <p :if={@role == "editor"}>
            {dgettext(
              "settings",
              "As an editor you respond to reviews: write drafts – with AI if you like –, publish them and claim or assign reviews. For apps that require admin approval, an administrator checks your response before it is published."
            )}
          </p>
          <p :if={@role != "editor"}>
            {dgettext(
              "settings",
              "As a viewer you can see reviews, analytics and insights for the apps shared with you. Editors and administrators handle responses and assignments."
            )}
          </p>
          <p :if={!@has_apps}>
            {if @tenant_has_apps,
              do:
                dgettext(
                  "settings",
                  "No apps are shared with you yet – once an administrator assigns apps to you, the reviews appear here."
                ),
              else:
                dgettext(
                  "settings",
                  "No store is connected yet – reviews appear here once an administrator has completed the setup."
                )}
          </p>
        </div>
      </div>
      <ul class="onbTips">
        <li>
          <.icon name="reviews" />
          <div>
            <strong>{dgettext("settings", "Work queue")}</strong>
            <p>
              {if @role == "editor",
                do: dgettext("settings", "Under Reviews you filter by open, assigned to you, unassigned or overdue."),
                else: dgettext("settings", "Under Reviews you find every review with its status, history and responses.")}
              <.link navigate={if @role == "editor", do: "/reviews?scope=mine", else: "/reviews"}>
                {dgettext("settings", "Open")}
              </.link>
            </p>
          </div>
        </li>
        <li :if={@role == "editor"}>
          <.icon name="inboxZero" />
          <div>
            <strong>{dgettext("settings", "Focus mode")}</strong>
            <p>
              {dgettext("settings", "One review at a time, with shortcuts:")} <kbd>O</kbd> {dgettext("settings", "open")} ·
              <kbd>C</kbd> {dgettext(
                "settings",
                "claim"
              )} · <kbd>S</kbd> {dgettext("settings", "snooze")} ·
              <kbd>N</kbd> {dgettext("settings", "no response needed")}.
              <.link navigate="/reviews/inbox-zero">{dgettext("settings", "Start")}</.link>
            </p>
          </div>
        </li>
        <li :if={@role != "editor"}>
          <.icon name="analytics" />
          <div>
            <strong>{dgettext("settings", "Analytics & insights")}</strong>
            <p>
              {dgettext("settings", "Rating trend, response rate, topics and issue clusters at a glance.")}
              <.link navigate="/analytics">{dgettext("settings", "Open")}</.link>
            </p>
          </div>
        </li>
        <li>
          <.icon name="notifications" />
          <div>
            <strong>{dgettext("settings", "Notifications")}</strong>
            <p>
              {dgettext("settings", "Choose what you hear about – in the inbox, by email or push, with quiet hours.")}
              <.link navigate="/notification-settings">{dgettext("settings", "Configure")}</.link>
            </p>
          </div>
        </li>
        <li>
          <.icon name={if @secured, do: "check", else: "security"} />
          <div>
            <strong>{dgettext("settings", "Secure your account")}</strong>
            <p>
              {if @secured,
                do: dgettext("settings", "Done – your account is protected with 2FA or a passkey."),
                else: dgettext("settings", "Set up two-factor authentication or a passkey – it takes under a minute.")}
              <.link :if={!@secured} navigate="/security">{dgettext("settings", "Secure")}</.link>
            </p>
          </div>
        </li>
      </ul>
      <div class="onbWelcomeFoot">
        <button class="button secondary" type="button" phx-click="welcome_dismiss">
          {dgettext("settings", "Got it, hide this")}
        </button>
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :text, :string, required: true
  attr :label, :string, required: true
  attr :copied_label, :string, required: true
  attr :failed_label, :string, required: true
  attr :class, :string, default: "button secondary sm"

  def copy_button(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      class={@class}
      phx-hook="CopyButton"
      data-text={@text}
      data-label={@label}
      data-copied={@copied_label}
      data-failed={@failed_label}
      data-state="idle"
    >
      <.icon name="copy" /><span data-copy-label>{@label}</span>
    </button>
    <span class="srOnly" role="status" aria-live="polite" id={"#{@id}-status"}></span>
    """
  end

  attr :id, :string, required: true
  attr :text, :string, required: true
  attr :label, :string, required: true, doc: "text alternative"

  @doc "QR code as inline SVG: always dark on white with the full quiet zone, so cameras read it in the dark theme too."
  def qr_code(assigns) do
    rows = EQRCode.encode(assigns.text, :m).matrix |> Tuple.to_list() |> Enum.map(&Tuple.to_list/1)
    assigns = assign(assigns, size: length(rows), path: qr_path(rows))

    ~H"""
    <svg
      id={@id}
      class="qrCode"
      viewBox={"-2 -2 #{@size + 4} #{@size + 4}"}
      role="img"
      aria-label={@label}
      shape-rendering="crispEdges"
    >
      <rect x="-2" y="-2" width={@size + 4} height={@size + 4} fill="#fff" />
      <path d={@path} fill="#0b1220" />
    </svg>
    """
  end

  # One rectangle per run of dark modules (the matrix brings two of the four quiet modules, the viewBox the others).
  defp qr_path(rows) do
    for {row, y} <- Enum.with_index(rows), {x, width} <- dark_runs(row), into: "" do
      "M#{x} #{y}h#{width}v1h-#{width}z"
    end
  end

  defp dark_runs(row) do
    row
    |> Enum.with_index()
    |> Enum.chunk_by(fn {module, _x} -> module == 1 end)
    |> Enum.filter(fn [{module, _x} | _] -> module == 1 end)
    |> Enum.map(fn [{_module, x} | _] = run -> {x, length(run)} end)
  end

  attr :id, :string, required: true
  attr :href, :string, required: true
  attr :focus_selector, :string, required: true
  attr :class, :string, default: nil
  slot :inner_block, required: true

  def focus_link(assigns) do
    ~H"""
    <a id={@id} href={@href} class={@class} phx-hook="FocusTargetLink" data-focus-selector={@focus_selector}>
      {render_slot(@inner_block)}
    </a>
    """
  end

  attr :primary, :boolean, default: false
  attr :step_up, :boolean, default: false, doc: "true when the step-up window is not active (fields shown on demand)"
  attr :username, :string, default: nil, doc: "signed-in account, for password managers next to the password fields"

  def backup_button(assigns) do
    ~H"""
    <form
      class="backupButtonForm"
      id="backup-download"
      phx-hook="BackupButton"
      phx-update="ignore"
      action="/api/backup/database"
      method="post"
      data-error={dgettext("settings", "The backup could not be created.")}
      data-download-error={dgettext("settings", "The backup could not be downloaded.")}
      data-busy={dgettext("settings", "Creating backup…")}
    >
      <input type="text" autocomplete="username" value={@username} hidden readonly />
      <label class="admField">
        <span class="admLabel">{dgettext("settings", "Backup passphrase")}</span>
        <input
          type="password"
          name="backupPassphrase"
          autocomplete="new-password"
          minlength="16"
          maxlength="1024"
          required
        />
        <small class="fieldHint admHint">
          {dgettext(
            "settings",
            "At least 16 characters. The download is encrypted with it; without it the backup cannot be restored."
          )}
        </small>
      </label>
      <fieldset class="stepUpFields" data-step-up hidden>
        <legend>{dgettext("settings", "Confirm with your password or 2FA code")}</legend>
        <label>
          {dgettext("settings", "Current password")}<input
            type="password"
            name="stepUpPassword"
            autocomplete="current-password"
            maxlength="1024"
          />
        </label>
        <label>
          {dgettext("settings", "… or 2FA code")}<input
            name="stepUpCode"
            autocomplete="one-time-code"
            autocapitalize="characters"
            spellcheck="false"
            maxlength="128"
          />
        </label>
      </fieldset>
      <button
        class={if @primary, do: "button", else: "button secondary"}
        type="submit"
        data-label={dgettext("settings", "Download backup")}
      >
        {dgettext("settings", "Download backup")}
      </button>
      <div class="actionError" role="alert" data-error-box hidden></div>
    </form>
    """
  end

  attr :active, :boolean, default: false
  attr :hint, :string, default: nil

  def step_up_fieldset(assigns) do
    ~H"""
    <fieldset :if={!@active} class="admFieldset stepUpFields">
      <legend>{dgettext("settings", "Confirm with your password or 2FA code")}</legend>
      <div class="admGrid2">
        <label class="admField">
          <span class="admLabel">{dgettext("settings", "Current password")}</span>
          <input type="password" name="stepUpPassword" autocomplete="current-password" maxlength="1024" />
        </label>
        <label class="admField">
          <span class="admLabel">{dgettext("settings", "… or 2FA code")}</span>
          <input
            name="stepUpCode"
            autocomplete="one-time-code"
            inputmode="text"
            autocapitalize="characters"
            spellcheck="false"
            maxlength="128"
          />
        </label>
      </div>
      <small class="fieldHint admHint">{@hint || dgettext("settings", "Then valid for 10 minutes in this session.")}</small>
    </fieldset>
    """
  end

  @doc """
  GitHub repository field (`owner/repository`). With `repos` (the `AsyncResult` of
  `MetriOwl.Settings.GithubApp.list_repositories/1`) it becomes a combobox: typing filters the repositories the
  GitHub App can access, arrow keys and Enter pick one, free input stays possible. A status line tells whether the
  list is loading, how many repositories were found or why loading failed; `reload` names the event that loads it
  again. Without `repos` (no GitHub App) it is a plain text field.
  """
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :string, default: nil
  attr :label, :string, required: true
  attr :optional, :string, default: nil
  attr :required, :boolean, default: false
  attr :repos, :any, default: nil, doc: "Phoenix.LiveView.AsyncResult with a list of repositories, or nil"
  attr :reload, :string, default: nil
  attr :locale, :string, default: "de"

  def repo_picker(assigns) do
    assigns =
      assign(assigns,
        list:
          case assigns.repos do
            %{ok?: true, result: list} when is_list(list) -> list
            _ -> []
          end
      )

    ~H"""
    <div id={@id} class="admField repoPicker" phx-hook={@repos && "RepoPicker"}>
      <label class="admLabel" for={"#{@id}-input"}>
        {@label}<span :if={@optional} class="fieldOptional admOptional">{@optional}</span>
      </label>
      <div class="repoPickerControl">
        <input
          id={"#{@id}-input"}
          type="text"
          name={@name}
          value={@value}
          required={@required}
          pattern="[A-Za-z0-9_.\-]+/[A-Za-z0-9_.\-]+"
          placeholder="owner/repository"
          autocapitalize="none"
          autocomplete="off"
          spellcheck="false"
          class="admMono"
          role={@repos && "combobox"}
          aria-autocomplete={@repos && "list"}
          aria-expanded={@repos && "false"}
          aria-controls={@repos && "#{@id}-list"}
          aria-describedby={"#{@id}-status"}
        />
        <ul
          :if={@repos}
          id={"#{@id}-list"}
          class="repoPickerList"
          role="listbox"
          aria-label={dgettext("settings", "Repositories of the GitHub App")}
          hidden
        >
          <li
            :for={{repo, index} <- Enum.with_index(@list)}
            id={"#{@id}-opt-#{index}"}
            class="repoPickerOption"
            role="option"
            aria-selected="false"
            data-value={repo.full_name}
          >
            <span class="repoPickerName"><span class="repoPickerOwner">{repo.owner}/</span><span class="repoPickerRepo">{repo.name}</span></span>
            <span :if={repo.private?} class="badge">{dgettext("settings", "private")}</span>
          </li>
          <li class="repoPickerEmpty" role="presentation" data-repo-empty hidden>
            {dgettext("settings", "No match – you can still type the repository yourself.")}
          </li>
        </ul>
      </div>
      <small id={"#{@id}-status"} class="fieldHint admHint repoPickerStatus" aria-live="polite">
        <%= cond do %>
          <% is_nil(@repos) -> %>
            {dgettext("settings", "Format: owner/repository")}
          <% @repos.loading -> %>
            <span class="repoPickerSpinner" aria-hidden="true"></span>{dgettext(
              "settings",
              "Loading the repositories of the GitHub App …"
            )}
          <% @repos.failed -> %>
            {dgettext("settings", "The repositories could not be loaded: %{reason} You can still type owner/repository.",
              reason: repo_error(@repos.failed, @locale)
            )}
          <% @list == [] -> %>
            {dgettext(
              "settings",
              "The GitHub App cannot access any repository yet – add one under “Manage repository access”."
            )}
          <% true -> %>
            {dngettext(
              "settings",
              "1 repository available – type to search or pick it from the list.",
              "%{count} repositories available – type to search or pick one from the list.",
              length(@list)
            )}
        <% end %>
        <button
          :if={@repos && @reload && !@repos.loading}
          type="button"
          class="linkButton repoPickerReload"
          phx-click={@reload}
        >
          {dgettext("settings", "Reload")}
        </button>
      </small>
    </div>
    """
  end

  defp repo_error({:error, error}, locale), do: repo_error(error, locale)
  defp repo_error({:exit, _}, locale), do: MetriOwlWeb.I18n.tr(locale, "Zeitüberschreitung.", "Timed out.")
  defp repo_error(error, locale), do: MetriOwlWeb.I18n.error_message(error, locale)
end

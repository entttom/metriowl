defmodule MetriOwlWeb.IntelligenceComponents do
  @moduledoc """
  Shared building blocks of the intelligence pages (ports of `src/components/intelligence/shared.tsx` and the chart
  helpers `Pill`, `Delta`, `Meter`, `HeatStrip`, `SectionHead`, `EmptyState`, `Disclosure` of
  `src/components/insights/Charts.tsx`), markup and CSS classes 1:1.

  Forms submit with `phx-submit="intel"`; a hidden `endpoint` names the former POST route (see
  `MetriOwlWeb.IntelligenceLive.Actions`).
  """
  use MetriOwlWeb, :html

  alias MetriOwlWeb.{Format, UILabels}

  # ---------------------------------------------------------------------------------------------------------------
  # Tones and labels
  # ---------------------------------------------------------------------------------------------------------------

  @doc "Tone → badge class (`toneClass`)."
  def tone_class("good"), do: "badge good"
  def tone_class("warn"), do: "badge warn"
  def tone_class("bad"), do: "badge bad"
  def tone_class(_), do: "badge"

  @doc "Severity / signal → tone (critical/hold/regression = bad, warning = warn, stable/clear/verified = good)."
  def severity_tone(value) do
    v = value |> to_string() |> String.downcase()

    cond do
      v in ~w(critical bad hold regression error failed block urgent) -> "bad"
      v in ~w(warning warn high pending monitoring investigating in_progress acknowledged) -> "warn"
      v in ~w(stable good clear verified fixed resolved shipped active current sent) -> "good"
      true -> "neutral"
    end
  end

  @doc "Status label of incidents and known issues."
  def issue_status_label(status, locale) do
    labels = %{
      "open" => {"Offen", "Open"},
      "monitoring" => {"Beobachtung", "Monitoring"},
      "resolved" => {"Erledigt", "Resolved"},
      "investigating" => {"In Prüfung", "Investigating"},
      "in_progress" => {"In Bearbeitung", "In progress"},
      "fixed" => {"Behoben", "Fixed"}
    }

    case labels[status] do
      {de, en} -> MetriOwlWeb.I18n.tr(locale, de, en)
      nil -> UILabels.humanize(status)
    end
  end

  def issue_status_tone("open"), do: "warn"
  def issue_status_tone(s) when s in ["monitoring", "in_progress", "investigating"], do: "neutral"
  def issue_status_tone(_), do: "good"

  def score_tone(score, warn_at \\ 50, bad_at \\ 75)
  def score_tone(score, _warn, bad) when is_number(score) and score >= bad, do: "bad"
  def score_tone(score, warn, _bad) when is_number(score) and score >= warn, do: "warn"
  def score_tone(_score, _warn, _bad), do: "neutral"

  def score_class(tone) when tone in ["neutral", "accent"], do: "ixScore"
  def score_class(tone), do: "ixScore #{tone}"

  @doc "ISO timestamp for `<time datetime>`."
  def iso(value) do
    case Format.to_datetime(value) do
      nil -> nil
      dt -> DateTime.to_iso8601(dt)
    end
  end

  @doc "Parses a JSON column (fallback on errors)."
  def parse_json(raw, fallback \\ []), do: MetriOwl.Intelligence.Util.json(raw, fallback)

  # ---------------------------------------------------------------------------------------------------------------
  # Chart helpers
  # ---------------------------------------------------------------------------------------------------------------

  attr :tone, :string, default: "neutral"
  attr :title, :string, default: nil
  slot :inner_block, required: true

  def pill(assigns) do
    ~H"""
    <span class={"#{tone_class(@tone)} ixPill"} title={@title}>{render_slot(@inner_block)}</span>
    """
  end

  attr :value, :any, default: nil
  attr :text, :string, required: true
  attr :positive_is_good, :boolean, default: true
  attr :label, :string, default: nil

  def delta(assigns) do
    value = assigns.value

    assigns =
      if is_number(value) and assigns.text != "—" do
        dir = if abs(value) < 1.0e-9, do: :flat, else: if(value > 0, do: :up, else: :down)
        good = if dir == :flat, do: nil, else: dir == :up == assigns.positive_is_good

        assign(assigns,
          valid: true,
          class: if(good == nil, do: "ixDeltaFlat", else: if(good, do: "ixDeltaGood", else: "ixDeltaBad")),
          arrow: %{up: "▲", down: "▼", flat: "■"}[dir]
        )
      else
        assign(assigns, valid: false)
      end

    ~H"""
    <span :if={!@valid} class="ixDelta ixDeltaFlat">—</span>
    <span :if={@valid} class={"ixDelta #{@class}"} aria-label={@label && "#{@label}: #{@text}"}>
      <span aria-hidden="true">{@arrow}</span> {@text}
    </span>
    """
  end

  attr :value, :any, required: true
  attr :max, :any, default: 1
  attr :tone, :string, default: "accent"
  attr :label, :string, default: nil

  def meter(assigns) do
    share =
      if is_number(assigns.value) and is_number(assigns.max) and assigns.max > 0,
        do: (assigns.value / assigns.max) |> max(0) |> min(1),
        else: 0

    assigns = assign(assigns, :width, "width: #{Float.round(share * 100.0, 2)}%")

    ~H"""
    <span
      class={"ixMeter ixTone-#{@tone}"}
      role={if @label, do: "img"}
      aria-label={@label}
      aria-hidden={if @label, do: nil, else: "true"}
    ><span style={@width}></span></span>
    """
  end

  attr :cells, :list, required: true
  attr :label, :string, required: true

  def heat_strip(assigns) do
    ~H"""
    <span :if={@cells != []} class="ixHeat" role="img" aria-label={@label}>
      <span :for={c <- @cells} class={"ixHeatCell ixTone-#{c.tone}"} title={c.title}></span>
    </span>
    """
  end

  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :count, :any, default: nil
  attr :count_tone, :string, default: nil
  attr :id, :string, default: nil
  attr :level, :integer, default: 2
  slot :actions

  def section_head(assigns) do
    ~H"""
    <div class="ixSectionHead">
      <div class="ixSectionTitle">
        <h2 :if={@level == 2} id={@id}>
          {@title}<span :if={@count != nil} class={"#{tone_class(@count_tone)} ixCount"}>{@count}</span>
        </h2>
        <h3 :if={@level != 2} id={@id}>
          {@title}<span :if={@count != nil} class={"#{tone_class(@count_tone)} ixCount"}>{@count}</span>
        </h3>
        <p :if={@description}>{@description}</p>
      </div>
      <div :if={@actions != []} class="ixSectionActions">{render_slot(@actions)}</div>
    </div>
    """
  end

  @doc "Charts `EmptyState`: `emptyState` (+ `ixEmptyCompact`) with title, body and action."
  attr :title, :string, required: true
  attr :body, :string, default: nil
  attr :compact, :boolean, default: false
  slot :action

  def ix_empty(assigns) do
    ~H"""
    <div class={["emptyState", @compact && "ixEmptyCompact"]}>
      <h3>{@title}</h3>
      <p :if={@body}>{@body}</p>
      <div :if={@action != []} class="inline">{render_slot(@action)}</div>
    </div>
    """
  end

  attr :summary, :string, default: nil
  attr :meta, :any, default: nil
  attr :open, :boolean, default: false
  attr :class, :string, default: nil
  attr :id, :string, default: nil
  slot :summary_slot
  slot :inner_block, required: true

  def disclosure(assigns) do
    ~H"""
    <details id={@id} class={["ixDisclosure", @class]} open={@open}>
      <summary>
        <span class="ixDisclosureTitle">
          <%= if @summary_slot != [] do %>
            {render_slot(@summary_slot)}
          <% else %>
            {@summary}
          <% end %>
        </span>
        <span :if={@meta not in [nil, ""]} class="ixDisclosureMeta">{@meta}</span>
      </summary>
      <div class="ixDisclosureBody">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  @doc "\"Evidenzpaket erstellen\" (advanced action `evidence_pack`). `menu` renders it as a ⋯-menu item."
  attr :entity_type, :string, required: true
  attr :entity_id, :string, required: true
  attr :menu, :boolean, default: false

  def evidence_pack_button(assigns) do
    ~H"""
    <form phx-submit="intel">
      <input type="hidden" name="endpoint" value="advanced" />
      <input type="hidden" name="entityType" value={@entity_type} />
      <input type="hidden" name="entityId" value={@entity_id} />
      <button class={if @menu, do: "menuItem", else: "button ghost sm"} name="action" value="evidence_pack">
        {dgettext("intelligence", "Create evidence pack")}
      </button>
    </form>
    """
  end

  @decisions ~w(needs_investigation accepted planned rejected wont_fix)
  def decisions, do: @decisions

  @doc "Inline \"Entscheidung festhalten\" form (advanced action `decision`)."
  attr :entity_type, :string, required: true
  attr :entity_id, :string, required: true
  attr :current, :string, default: nil
  attr :locale, :string, default: "de"

  def decision_form(assigns) do
    assigns = assign(assigns, :decisions, @decisions)

    ~H"""
    <form phx-submit="intel" class="ixInlineForm">
      <input type="hidden" name="endpoint" value="advanced" />
      <input type="hidden" name="entityType" value={@entity_type} />
      <input type="hidden" name="entityId" value={@entity_id} />
      <select name="decision" aria-label={dgettext("intelligence", "Decision")}>
        <option :for={d <- @decisions} value={d} selected={d == (@current || "needs_investigation")}>
          {UILabels.decision_label(d, @locale)}
        </option>
      </select>
      <input
        name="rationale"
        aria-label={dgettext("intelligence", "Rationale")}
        placeholder={dgettext("intelligence", "Rationale")}
      />
      <button class="button secondary sm" name="action" value="decision">
        {dgettext("intelligence", "Record decision")}
      </button>
    </form>
    """
  end

  @doc """
  Label of a linked GitHub issue: `GitHub #12`, or `GitHub owner/name#12` when the app has more than one repository
  and the record knows its repository.
  """
  def github_issue_label(record, repos) do
    repo = Map.get(record, :github_repo)

    if is_binary(repo) and repo != "" and length(repos || []) > 1,
      do: "GitHub #{repo}##{record.github_issue_number}",
      else: "GitHub ##{record.github_issue_number}"
  end

  @doc """
  "Create GitHub issue" action(s): one form without a repository choice when the app has at most one GitHub
  repository (the default is used), otherwise one form per repository with the hidden field `repository`, labelled
  with the repository (default first). `hidden` adds further hidden fields (e.g. `returnTo`).
  """
  attr :action, :string, required: true
  attr :id_name, :string, default: "incidentId"
  attr :id, :string, required: true
  attr :endpoint, :string, default: "intelligence"
  attr :class, :string, default: "button secondary sm"
  attr :repos, :list, default: []
  attr :hidden, :map, default: %{}

  def github_issue_actions(assigns) do
    ~H"""
    <%= if length(@repos) <= 1 do %>
      <form phx-submit="intel">
        <input type="hidden" name="endpoint" value={@endpoint} />
        <input type="hidden" name="action" value={@action} />
        <input type="hidden" name={@id_name} value={@id} />
        <input :for={{name, value} <- @hidden} type="hidden" name={name} value={value} />
        <button class={@class}>{dgettext("intelligence", "Create GitHub issue")}</button>
      </form>
    <% else %>
      <form :for={repo <- @repos} phx-submit="intel">
        <input type="hidden" name="endpoint" value={@endpoint} />
        <input type="hidden" name="action" value={@action} />
        <input type="hidden" name={@id_name} value={@id} />
        <input type="hidden" name="repository" value={repo.repo} />
        <input :for={{name, value} <- @hidden} type="hidden" name={name} value={value} />
        <button class={@class}>{dgettext("intelligence", "GitHub issue in %{repo}", repo: repo.repo)}</button>
      </form>
    <% end %>
    """
  end

  @doc """
  Choice of the target repository inside an existing form (`name="repository"`), only when the app has more than one
  GitHub repository; the default is preselected.
  """
  attr :repos, :list, default: []

  def github_repo_select(assigns) do
    ~H"""
    <label :if={length(@repos) > 1} class="field">
      <span>{dgettext("intelligence", "GitHub repository")}</span>
      <select name="repository">
        <option :for={repo <- @repos} value={repo.repo} selected={repo.is_default}>{repo.repo}</option>
      </select>
    </label>
    """
  end

  @doc "Small `/api/intelligence` action form (hidden action + id) with one button."
  attr :action, :string, required: true
  attr :id_name, :string, default: "incidentId"
  attr :id, :string, required: true
  attr :class, :string, default: "button secondary sm"
  attr :label, :string, required: true

  def action_form(assigns) do
    ~H"""
    <form phx-submit="intel">
      <input type="hidden" name="endpoint" value="intelligence" />
      <input type="hidden" name="action" value={@action} />
      <input type="hidden" name={@id_name} value={@id} />
      <button class={@class}>{@label}</button>
    </form>
    """
  end
end

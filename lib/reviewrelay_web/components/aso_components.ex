defmodule ReviewRelayWeb.AsoComponents do
  @moduledoc """
  Building blocks of the ASO pages (owner: ui agent, styles in `assets/css/areas/aso.css`, prefix `ao`): field and
  store labels, character/byte counters, score meter, rule findings with field anchors, text diffs and the rule
  check badges of suggestions.

  Honesty rules shown by these components: the score is a sum of rule penalties and no prediction; nothing here
  contains search volumes or rankings; suggestions are proposals and never change the store listing.
  """
  use ReviewRelayWeb, :html

  alias ReviewRelay.ASO.Rules
  alias ReviewRelayWeb.I18n

  # ------------------------------------------------------------------------------------------------ labels

  @doc "Store label."
  def store_name("apple"), do: dgettext("aso", "App Store")
  def store_name("google_play"), do: dgettext("aso", "Google Play")
  def store_name(other), do: to_string(other)

  @doc "Label of a listing field in the store's own vocabulary."
  def field_label("google_play", "name"), do: dgettext("aso", "Title")
  def field_label(_store, "name"), do: dgettext("aso", "Name")
  def field_label(_store, "subtitle"), do: dgettext("aso", "Subtitle")
  def field_label(_store, "keywords"), do: dgettext("aso", "Keyword field")
  def field_label(_store, "promotional_text"), do: dgettext("aso", "Promotional text")
  def field_label(_store, "description"), do: dgettext("aso", "Description")
  def field_label(_store, "whats_new"), do: dgettext("aso", "What's new")
  def field_label(_store, "short_description"), do: dgettext("aso", "Short description")
  def field_label(_store, "marketing_url"), do: dgettext("aso", "Marketing URL")
  def field_label(_store, "support_url"), do: dgettext("aso", "Support URL")
  def field_label(_store, other), do: ReviewRelayWeb.UILabels.humanize(other)

  @doc "Fields that carry a free-text value and a store limit (for forms and suggestions)."
  def text_fields(store), do: Rules.fields(store)

  @doc "`Zeichen` / `Bytes`."
  def unit_name(:bytes), do: dgettext("aso", "bytes")
  def unit_name("bytes"), do: dgettext("aso", "bytes")
  def unit_name(_), do: dgettext("aso", "characters")

  @doc "Severity of a rule finding: `error`, `warning`, `info`."
  def severity_label("error"), do: dgettext("aso", "Error")
  def severity_label("warning"), do: dgettext("aso", "Warning")
  def severity_label(_), do: dgettext("aso", "Notice")

  @doc "Message of a finding in the locale."
  def finding_text(finding, locale), do: I18n.tr(locale, finding.message_de, finding.message_en)

  @doc "Category of a keyword idea."
  def category_label("existing_feature"), do: dgettext("aso", "Existing feature")
  def category_label("use_case"), do: dgettext("aso", "Use case")
  def category_label("strength"), do: dgettext("aso", "Strength")
  def category_label("descriptive"), do: dgettext("aso", "Descriptive")
  def category_label("requested_feature"), do: dgettext("aso", "Requested feature")
  def category_label(other), do: ReviewRelayWeb.UILabels.humanize(other)

  @doc "Why a locale is missing."
  def missing_reason("primary_locale"), do: dgettext("aso", "Primary language of the app")
  def missing_reason("review_language"), do: dgettext("aso", "Customers write reviews in this language")
  def missing_reason("other_store"), do: dgettext("aso", "Exists in the other store")
  def missing_reason(other), do: other

  # ------------------------------------------------------------------------------------------------ counter

  @doc "Size of `text` in the unit of the field's limit and the limit (`nil` without limit)."
  def measure(store, field, text) do
    case Map.get(Rules.limits(store), field) do
      %{max: max, unit: unit} -> {Rules.measure(text || "", unit), max, unit}
      nil -> {String.length(text || ""), nil, :chars}
    end
  end

  attr :store, :string, required: true
  attr :field, :string, required: true
  attr :text, :string, default: nil

  @doc "`17 / 30 characters`; over the limit adds an icon and text, not only a colour."
  def counter(assigns) do
    {size, max, unit} = measure(assigns.store, assigns.field, assigns.text)

    state =
      cond do
        is_nil(max) -> :plain
        size > max -> :over
        size * 10 >= max * 9 -> :near
        true -> :ok
      end

    assigns = assign(assigns, size: size, max: max, unit: unit, state: state)

    ~H"""
    <span class={["aoCounter", "ao-#{@state}"]}>
      <span data-aso-count>{@size}</span><span :if={@max}> / {@max}</span>
      {unit_name(@unit)}
      <span :if={@state == :over} class="aoCounterFlag"><.icon name="alert" size={12} />{dgettext("aso", "Limit exceeded")}</span>
      <span :if={@state == :near} class="aoCounterFlag">{dgettext("aso", "Almost full")}</span>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :store, :string, required: true
  attr :field, :string, required: true
  attr :value, :string, default: nil
  attr :name, :string, required: true
  attr :rows, :integer, default: 3
  attr :disabled, :boolean, default: false

  @doc "Textarea with a live counter (hook `AsoCounter`); the server renders the same numbers."
  def counted_field(assigns) do
    {size, max, unit} = measure(assigns.store, assigns.field, assigns.value)
    assigns = assign(assigns, size: size, max: max, unit: unit)

    ~H"""
    <div
      class={["aoCounted", @max && @size > @max && "aoOver"]}
      id={"#{@id}-wrap"}
      phx-hook="AsoCounter"
      data-limit={@max}
      data-unit={Atom.to_string(@unit)}
    >
      <label class="admField" for={@id}>
        <span class="admLabel">{field_label(@store, @field)}</span>
      </label>
      <textarea id={@id} name={@name} rows={@rows} disabled={@disabled} spellcheck="true">{@value}</textarea>
      <span class="aoCounter">
        <span data-aso-count>{@size}</span><span :if={@max}> / {@max}</span>
        {unit_name(@unit)}
        <span data-aso-status class="aoCounterFlag" hidden={!(@max && @size > @max)}>
          <.icon name="alert" size={12} />{dgettext("aso", "Limit exceeded")}
        </span>
      </span>
    </div>
    """
  end

  # ------------------------------------------------------------------------------------------------ score / findings

  attr :score, :any, default: nil
  attr :label, :string, default: nil

  @doc "Score 0..100 as number and meter; `—` and no meter when nothing was evaluated."
  def score_meter(assigns) do
    score = assigns.score

    {tone, word} =
      cond do
        not is_integer(score) -> {"neutral", dgettext("aso", "Not evaluated")}
        score >= 80 -> {"good", dgettext("aso", "Good")}
        score >= 60 -> {"warn", dgettext("aso", "Needs work")}
        true -> {"bad", dgettext("aso", "Weak")}
      end

    assigns = assign(assigns, tone: tone, word: word)

    ~H"""
    <div class="aoScore" role="group" aria-label={@label || dgettext("aso", "Score")}>
      <strong class="aoScoreValue">{if is_integer(@score), do: @score, else: "—"}<small :if={is_integer(@score)}>/100</small></strong>
      <span class={["badge dot", @tone != "neutral" && @tone]}>{@word}</span>
      <span :if={is_integer(@score)} class="aoMeter" aria-hidden="true"><span
        style={"width: #{@score}%"}
        class={"ao-#{@tone}"}
      ></span></span>
    </div>
    """
  end

  attr :findings, :list, required: true
  attr :locale, :string, required: true
  attr :anchor, :any, default: nil, doc: "fn finding -> href | nil linking to the field in the listing tab"

  @doc "Findings grouped by severity (errors first), each with its field anchor."
  def finding_list(assigns) do
    groups =
      for severity <- ~w(error warning info),
          items = Enum.filter(assigns.findings, &(&1.severity == severity)),
          items != [],
          do: {severity, items}

    assigns = assign(assigns, groups: groups)

    ~H"""
    <div :for={{severity, items} <- @groups} class="aoFindings" role="group" aria-label={severity_label(severity)}>
      <h4>
        <span class={["badge", severity_tone(severity)]}>
          <.icon name={if severity == "info", do: "activity", else: "alert"} size={12} />{severity_label(severity)}
        </span>
        <span class="muted">{length(items)}</span>
      </h4>
      <ul>
        <li :for={finding <- items} data-finding={finding.id}>
          <span>{finding_text(finding, @locale)}</span>
          <small class="muted">
            <%= if finding.field && @anchor && @anchor.(finding) do %>
              <.link patch={@anchor.(finding)}>{dgettext("aso", "Field")}: {field_label(
                finding[:store] || "apple",
                finding.field
              )}</.link>
            <% else %>
              <span :if={finding.field}>{dgettext("aso", "Field")}: {finding.field}</span>
            <% end %>
          </small>
        </li>
      </ul>
    </div>
    """
  end

  defp severity_tone("error"), do: "bad"
  defp severity_tone("warning"), do: "warn"
  defp severity_tone(_), do: "info"

  # ------------------------------------------------------------------------------------------------ diff / checks

  attr :segments, :list, required: true, doc: "[{:eq | :del | :ins, text}]"

  @doc "Text diff: removed text struck through, added text underlined (not colour only)."
  def diff(assigns) do
    ~H"""
    <p class="aoDiff">
      <%= for {kind, text} <- @segments do %>
        <del :if={kind == :del}>{text}</del><ins :if={kind == :ins}>{text}</ins><span :if={kind == :eq}>{text}</span>
      <% end %>
    </p>
    """
  end

  attr :checks, :map, default: nil
  attr :locale, :string, required: true

  @doc "Rule check result of a suggestion: valid or the violations."
  def check_badges(assigns) do
    ~H"""
    <div :if={@checks} class="aoChecks">
      <span :if={@checks.valid?} class="badge good"><.icon name="check" size={12} />{dgettext(
        "aso",
        "Passes the rule checks"
      )}</span>
      <span :if={!@checks.valid?} class="badge bad"><.icon name="alert" size={12} />{dgettext("aso", "Violates rules")}</span>
      <ul :if={@checks.violations != []} class="aoViolations">
        <li :for={v <- @checks.violations}>{finding_text(v, @locale)}</li>
      </ul>
    </div>
    """
  end
end

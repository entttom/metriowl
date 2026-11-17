defmodule ReviewRelayWeb.AsoLive.Tabs do
  @moduledoc """
  The tabs of `/aso/apps/:id` as function components over plain maps (`ReviewRelay.ASO.*` results). They arrange what
  the domain returns and never invent figures: no search volumes, no rankings, no scores without an analysis. Forms
  and buttons that change data are rendered only for editors; AI actions show an explicit state when AI is not
  configured.
  """
  use ReviewRelayWeb, :html

  import ReviewRelayWeb.AsoComponents
  import ReviewRelayWeb.InsightsComponents, only: [section_head: 1, ix_empty: 1]

  import ReviewRelayWeb.SalesComponents,
    only: [
      dash: 0,
      count: 2,
      ratio: 2,
      signed_pct: 2,
      confidence_pill: 1,
      caveat_list: 1,
      availability_banner: 1,
      data_footnote: 1,
      definition_text: 1
    ]

  alias ReviewRelay.ASO.{Rules, Suggestions}
  alias ReviewRelayWeb.{Format, I18n}

  @stores ~w(apple google_play)

  # ------------------------------------------------------------------------------------------------ shared

  attr :editor, :boolean, required: true
  attr :ai_configured, :boolean, required: true
  attr :admin, :boolean, default: false
  attr :id, :string, required: true

  @doc "State of AI actions: configured or not (with the way to configure it)."
  def ai_state(assigns) do
    ~H"""
    <p :if={!@ai_configured} class="notice warn aoNotice" role="status" id={@id}>
      <strong>{dgettext("aso", "AI is not configured")}</strong>
      <span>
        {dgettext("aso", "AI suggestions need an AI provider.")}
        <.link :if={@admin} navigate="/openai">{dgettext("aso", "Set up AI")}</.link>
        <span :if={!@admin}>{dgettext("aso", "Ask an administrator to set it up.")}</span>
      </span>
    </p>
    """
  end

  def editor_note(assigns) do
    ~H"""
    <p class="muted aoEditorNote">{dgettext("aso", "Only editors and admins can change data here.")}</p>
    """
  end

  # ------------------------------------------------------------------------------------------------ listing

  attr :v, :map,
    required: true,
    doc: "view assigns: app, locale, editor?, busy, store, sel_locale, listings, listing, history"

  def listing_tab(assigns) do
    v = assigns.v
    assigns = assign(assigns, fields: if(v.listing, do: Rules.fields(v.listing.store), else: []))

    ~H"""
    <section class="aoSection" aria-labelledby="listing-title">
      <.section_head
        id="listing-title"
        title={dgettext("aso", "Store listing")}
        description={
          dgettext("aso", "The listing as ReviewRelay last read it. Read only: nothing is changed in the store.")
        }
      >
        <:actions>
          <button
            :if={@v.editor?}
            type="button"
            class="button secondary sm"
            phx-click="sync"
            disabled={MapSet.member?(@v.busy, :sync)}
          >
            {if MapSet.member?(@v.busy, :sync), do: dgettext("aso", "Syncing …"), else: dgettext("aso", "Sync listing")}
          </button>
        </:actions>
      </.section_head>

      <.selector v={@v} path_tab="listing" />

      <div :if={@v.sync_summary} class="notice info aoNotice" role="status" id="sync-summary">
        <strong>{dgettext("aso", "Last sync")}</strong>
        <p>
          {dgettext("aso", "%{updated} listings updated, %{unchanged} unchanged, %{snapshots} changes recorded.",
            updated: @v.sync_summary.listings_updated,
            unchanged: @v.sync_summary.listings_unchanged,
            snapshots: @v.sync_summary.snapshots_added
          )}
        </p>
        <ul :if={@v.sync_summary.skipped ++ @v.sync_summary.errors != []}>
          <li :for={entry <- @v.sync_summary.skipped ++ @v.sync_summary.errors}>
            {store_name(entry.store)}: {I18n.tr(@v.locale, entry.reason.de, entry.reason.en)}
          </li>
        </ul>
      </div>

      <.empty_state
        :if={@v.listing == nil}
        icon="tag"
        title={dgettext("aso", "No listing for this selection")}
        text={
          dgettext(
            "aso",
            "Sync the listing from the store or paste the texts by hand. Reading the App Store needs an App Manager, Admin or Developer role on the API key; for Google Play a service account with access to the Play Console."
          )
        }
      />

      <div :if={@v.listing} class="sxCard aoListing" id="listing-view">
        <div class="aoListingMeta">
          <span class="badge">{store_name(@v.listing.store)}</span>
          <span class="badge">{@v.listing.locale}</span>
          <span class="badge">{if @v.listing.source == "manual",
            do: dgettext("aso", "Entered by hand"),
            else: dgettext("aso", "Read from the store")}</span>
          <span :if={@v.listing.version_label} class="muted">{dgettext("aso", "Version: %{version}",
            version: @v.listing.version_label
          )}</span>
          <span :if={@v.listing.fetched_at} class="muted">{dgettext("aso", "Read %{when}",
            when: Format.relative(@v.listing.fetched_at, @v.locale)
          )}</span>
        </div>
        <dl class="aoFields">
          <div :for={field <- @fields} id={"field-#{field}"} class="aoField">
            <dt>
              {field_label(@v.listing.store, field)}
              <.counter store={@v.listing.store} field={field} text={value_of(@v.listing, field)} />
            </dt>
            <dd>
              <p :if={value_of(@v.listing, field) not in [nil, ""]} class="aoValue">{value_of(@v.listing, field)}</p>
              <p :if={value_of(@v.listing, field) in [nil, ""]} class="muted">{dgettext("aso", "— not filled")}</p>
            </dd>
          </div>
        </dl>
      </div>

      <details :if={@v.editor?} class="sxCard aoManual" id="manual-listing" phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>{dgettext("aso", "Enter or paste a listing by hand")}</summary>
        <form id="listing-form" phx-submit="save_listing" class="stack">
          <p class="fieldHint">
            {dgettext(
              "aso",
              "Use this when the API role is missing. Texts over the store limit are saved and flagged by the analysis; very long pasted text is cut off."
            )}
          </p>
          <div class="admGrid2">
            <.field label={dgettext("aso", "Store")}>
              <select name="store">
                <option :for={s <- stores()} value={s} selected={s == @v.store}>{store_name(s)}</option>
              </select>
            </.field>
            <.field label={dgettext("aso", "Locale")} hint={dgettext("aso", "e.g. de-DE, en-US")}>
              <input
                name="locale"
                value={@v.sel_locale}
                pattern="[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8})*"
                maxlength="20"
                required
              />
            </.field>
          </div>
          <.counted_field
            :for={field <- manual_fields(@v.store)}
            id={"manual-#{field}"}
            store={@v.store}
            field={field}
            name={"listing[#{field}]"}
            value={@v.listing && value_of(@v.listing, field)}
            rows={if field in ["description", "whats_new"], do: 6, else: 2}
          />
          <div class="formActions">
            <button type="submit" class="button">{dgettext("aso", "Save listing")}</button>
          </div>
        </form>
      </details>
      <.editor_note :if={!@v.editor?} />

      <.history v={@v} />
    </section>
    """
  end

  defp stores, do: @stores

  defp value_of(listing, field), do: Map.get(listing, String.to_existing_atom(field))

  # All text fields of the store; limits are shown for the store selected when the page was rendered.
  defp manual_fields("google_play"), do: Rules.fields("google_play")
  defp manual_fields(_), do: Rules.fields("apple")

  attr :v, :map, required: true
  attr :path_tab, :string, required: true

  @doc "Store and locale selector (links and a small form, no JS needed)."
  def selector(assigns) do
    base = "/aso/apps/#{assigns.v.app.id}"
    store_locales = for l <- assigns.v.listings, l.store == assigns.v.store, do: l.locale

    assigns =
      assign(assigns,
        base: base,
        store_links:
          for s <- stores() do
            %{
              store: s,
              active: s == assigns.v.store,
              href: "#{base}?" <> URI.encode_query(%{"tab" => assigns.path_tab, "store" => s})
            }
          end,
        locales: Enum.uniq(store_locales)
      )

    ~H"""
    <div class="aoSelector">
      <nav class="segmented" aria-label={dgettext("aso", "Store")}>
        <.link :for={link <- @store_links} patch={link.href} aria-current={if link.active, do: "page"}>
          {store_name(link.store)}
        </.link>
      </nav>
      <form id="locale-form" phx-change="select" class="aoLocale">
        <input type="hidden" name="tab" value={@path_tab} />
        <input type="hidden" name="store" value={@v.store} />
        <label class="sxField">
          <span>{dgettext("aso", "Locale")}</span>
          <select name="locale" disabled={@locales == []}>
            <option :for={l <- @locales} value={l} selected={l == @v.sel_locale}>{l}</option>
            <option :if={@locales == []} value="">{dash()}</option>
          </select>
        </label>
      </form>
    </div>
    """
  end

  attr :v, :map, required: true

  defp history(assigns) do
    history = assigns.v.history
    pairs = history |> Enum.with_index() |> Enum.map(fn {snap, i} -> {snap, Enum.at(history, i + 1)} end)
    assigns = assign(assigns, pairs: pairs)

    ~H"""
    <section aria-labelledby="history-title" class="aoHistory" id="listing-history">
      <h3 id="history-title">{dgettext("aso", "Change history")}</h3>
      <p class="muted">
        {dgettext("aso", "We only know when ReviewRelay saw a change, not when it was published in the store.")}
      </p>
      <p :if={@pairs == []} class="muted">{dgettext("aso", "No changes recorded for this listing yet.")}</p>
      <ol :if={@pairs != []} class="aoTimeline">
        <li :for={{snap, older} <- @pairs} class="sxCard">
          <h4>{dgettext("aso", "Seen on %{date}", date: Format.date_time(snap.observed_at, @v.locale))}</h4>
          <p :if={older == nil} class="muted">{dgettext("aso", "First recorded state.")}</p>
          <div :if={older} class="aoChanges">
            <div :for={field <- snap.changed_fields}>
              <strong>{field_label(snap.store, field)}</strong>
              <.diff segments={field_diff(snap, older, field)} />
            </div>
          </div>
        </li>
      </ol>
    </section>
    """
  end

  defp field_diff(snap, older, field) do
    Suggestions.compare(%{
      field: field,
      store: snap.store,
      current_text: Map.get(older.fields, field),
      suggested_text: Map.get(snap.fields, field) || ""
    }).diff
  end

  # ------------------------------------------------------------------------------------------------ analysis

  attr :v, :map, required: true

  def analysis_tab(assigns) do
    ~H"""
    <section class="aoSection" aria-labelledby="analysis-title">
      <.section_head
        id="analysis-title"
        title={dgettext("aso", "Analysis")}
        description={
          dgettext(
            "aso",
            "Rule checks against store limits and best practice. The score is the sum of rule penalties, not a forecast of rankings or downloads."
          )
        }
      >
        <:actions>
          <button
            :if={@v.editor?}
            type="button"
            class="button secondary sm"
            phx-click="analyze"
            disabled={MapSet.member?(@v.busy, :analyze)}
          >
            {dgettext("aso", "Run analysis")}
          </button>
        </:actions>
      </.section_head>
      <.ix_empty
        :if={@v.analyses == []}
        title={dgettext("aso", "No analysis yet")}
        body={dgettext("aso", "Sync or enter a listing first, then run the analysis.")}
      />
      <article
        :for={analysis <- @v.analyses}
        class="sxCard aoAnalysis"
        id={"analysis-#{analysis.store}-#{analysis.locale || "all"}"}
      >
        <header>
          <h3>
            {store_name(analysis.store)} · {if analysis.locale, do: analysis.locale, else: dgettext("aso", "All locales")}
          </h3>
          <.score_meter score={analysis.score} label={store_name(analysis.store)} />
        </header>
        <p :if={analysis.findings == []} class="muted">{dgettext("aso", "No findings.")}</p>
        <.finding_list
          findings={Enum.map(analysis.findings, &Map.put_new(&1, :store, analysis.store))}
          locale={@v.locale}
          anchor={fn f -> anchor_href(@v.app, analysis, f) end}
        />
        <p class="muted aoStamp">
          {dgettext("aso", "Analysed %{when}", when: Format.relative(analysis.created_at, @v.locale))}
        </p>
      </article>
    </section>
    """
  end

  defp anchor_href(app, analysis, finding) do
    if analysis.locale || finding[:locale] do
      query =
        URI.encode_query(%{
          "tab" => "listing",
          "store" => analysis.store,
          "locale" => analysis.locale || finding[:locale]
        })

      "/aso/apps/#{app.id}?#{query}#field-#{finding.field}"
    end
  end

  # ------------------------------------------------------------------------------------------------ suggestions

  attr :v, :map, required: true

  def suggestions_tab(assigns) do
    ~H"""
    <section class="aoSection" aria-labelledby="suggestions-title">
      <.section_head
        id="suggestions-title"
        title={dgettext("aso", "Suggestions")}
        description={
          dgettext("aso", "Proposals for listing texts. Every proposal is checked against the store limits and rules.")
        }
      />
      <div class="notice warn aoNotice aoBigNote" role="note" id="no-auto-publish">
        <strong>{dgettext("aso", "Suggestions are not published automatically in the store.")}</strong>
        <p>
          {dgettext(
            "aso",
            "“Accept” only means: you will apply the text yourself in App Store Connect or the Play Console. ReviewRelay never changes your store listing."
          )}
        </p>
      </div>

      <.ai_state ai_configured={@v.ai_configured?} editor={@v.editor?} admin={@v.admin?} id="suggest-ai-state" />

      <form :if={@v.editor?} id="suggest-form" phx-submit="generate" class="sxCard stack">
        <h3>{dgettext("aso", "Create suggestions")}</h3>
        <div class="admGrid2">
          <.field label={dgettext("aso", "Store")}>
            <select name="store">
              <option :for={s <- stores()} value={s} selected={s == @v.store}>{store_name(s)}</option>
            </select>
          </.field>
          <.field label={dgettext("aso", "Locale")}>
            <select name="locale">
              <option :for={l <- @v.store_locales} value={l} selected={l == @v.sel_locale}>{l}</option>
            </select>
          </.field>
        </div>
        <fieldset class="admFieldset">
          <legend>{dgettext("aso", "Fields")}</legend>
          <div class="aoFieldChoices">
            <.check_field
              :for={field <- Rules.fields(@v.store)}
              name="fields[]"
              value={field}
              label={field_label(@v.store, field)}
              checked={field in ["name", "subtitle", "short_description"]}
            />
          </div>
          <small class="fieldHint">{dgettext("aso", "Fields that do not exist in the selected store are ignored.")}</small>
        </fieldset>
        <div class="formActions">
          <button type="submit" class="button" disabled={!@v.ai_configured? or MapSet.member?(@v.busy, :generate)}>
            <.icon name="insights" size={14} />
            {if MapSet.member?(@v.busy, :generate),
              do: dgettext("aso", "Creating …"),
              else: dgettext("aso", "Create suggestions")}
          </button>
        </div>
      </form>
      <.editor_note :if={!@v.editor?} />

      <nav class="segmented" aria-label={dgettext("aso", "Status")}>
        <.link
          :for={{key, label} <- [{"proposed", dgettext("aso", "Open")}, {"all", dgettext("aso", "All")}]}
          patch={"/aso/apps/#{@v.app.id}?" <> URI.encode_query(%{"tab" => "suggestions", "status" => key, "store" => @v.store, "locale" => @v.sel_locale || ""})}
          aria-current={if @v.status == key, do: "page"}
        >{label}</.link>
      </nav>

      <.ix_empty
        :if={@v.suggestions == []}
        title={dgettext("aso", "No suggestions")}
        body={dgettext("aso", "Create suggestions above, or switch to “All” to see decided ones.")}
      />
      <.suggestion_card :for={s <- @v.suggestions} suggestion={s} v={@v} />
    </section>
    """
  end

  attr :suggestion, :map, required: true
  attr :v, :map, required: true

  defp suggestion_card(assigns) do
    s = assigns.suggestion
    comparison = Suggestions.compare(s)
    assigns = assign(assigns, c: comparison)

    ~H"""
    <article
      class="sxCard aoSuggestion"
      id={"suggestion-#{@suggestion.id}"}
      aria-labelledby={"suggestion-#{@suggestion.id}-title"}
    >
      <header>
        <h3 id={"suggestion-#{@suggestion.id}-title"}>
          {field_label(@suggestion.store, @suggestion.field)}
          <small class="muted">{store_name(@suggestion.store)} · {@suggestion.locale}</small>
        </h3>
        <span class="badge">{if @suggestion.kind == "ai",
          do: dgettext("aso", "AI suggestion"),
          else: dgettext("aso", "Rule suggestion")}</span>
        <span :if={@suggestion.status != "proposed"} class={["badge dot", @suggestion.status == "accepted" && "good"]}>
          {if @suggestion.status == "accepted",
            do: dgettext("aso", "Accepted (apply manually)"),
            else: dgettext("aso", "Dismissed")}
        </span>
        <small :if={@suggestion.model} class="muted">{dgettext("aso", "Model: %{model}", model: @suggestion.model)}</small>
      </header>

      <div class="aoVariants">
        <div class="aoVariant">
          <h4>{dgettext("aso", "Current")}</h4>
          <p :if={@c.current_text not in [nil, ""]} class="aoValue">{@c.current_text}</p>
          <p :if={@c.current_text in [nil, ""]} class="muted">{dgettext("aso", "— not filled")}</p>
          <.size_line c={@c} side={:current} />
        </div>
        <div class="aoVariant aoVariantNew">
          <h4>{dgettext("aso", "Suggested")}</h4>
          <p class="aoValue">{@c.suggested_text}</p>
          <.size_line c={@c} side={:suggested} />
        </div>
      </div>

      <details class="aoDiffBox">
        <summary>{dgettext("aso", "Show differences")}</summary>
        <.diff segments={@c.diff} />
      </details>

      <p :if={@suggestion.rationale} class="aoRationale">
        <strong>{dgettext("aso", "Why")}:</strong> {@suggestion.rationale}
      </p>
      <.check_badges checks={@suggestion.checks} locale={@v.locale} />

      <footer :if={@v.editor? and @suggestion.status == "proposed"} class="aoActions">
        <button
          type="button"
          class="button secondary sm"
          phx-click="decide"
          phx-value-id={@suggestion.id}
          phx-value-decision="accepted"
          disabled={@suggestion.checks && !@suggestion.checks.valid?}
        >{dgettext("aso", "Accept – I will apply it manually")}</button>
        <button
          type="button"
          class="button ghost sm"
          phx-click="decide"
          phx-value-id={@suggestion.id}
          phx-value-decision="dismissed"
        >
          {dgettext("aso", "Dismiss")}
        </button>
        <small :if={@suggestion.checks && !@suggestion.checks.valid?} class="muted">
          {dgettext("aso", "A suggestion that violates the rules cannot be accepted.")}
        </small>
      </footer>
    </article>
    """
  end

  attr :c, :map, required: true
  attr :side, :atom, required: true

  defp size_line(assigns) do
    sizes = Map.fetch!(assigns.c, assigns.side)
    unit = assigns.c.unit
    size = if unit == "bytes", do: sizes.bytes, else: sizes.length
    over = assigns.c.limit && size > assigns.c.limit
    assigns = assign(assigns, size: size, over: over)

    ~H"""
    <p class={["aoCounter", @over && "ao-over"]}>
      {@size}<span :if={@c.limit}> / {@c.limit}</span>
      {unit_name(@c.unit)}
      <span :if={@over} class="aoCounterFlag"><.icon name="alert" size={12} />{dgettext("aso", "Limit exceeded")}</span>
    </p>
    """
  end

  # ------------------------------------------------------------------------------------------------ keywords

  attr :v, :map, required: true

  def keywords_tab(assigns) do
    ~H"""
    <section class="aoSection" aria-labelledby="keywords-title">
      <.section_head
        id="keywords-title"
        title={dgettext("aso", "Keyword ideas")}
        description={
          dgettext("aso", "Terms customers use in your reviews. A suggestion – no search volume or ranking is known.")
        }
      >
        <:actions>
          <button
            :if={@v.editor?}
            type="button"
            class="button secondary sm"
            phx-click="generate_keywords"
            disabled={MapSet.member?(@v.busy, :keywords)}
          >
            {if MapSet.member?(@v.busy, :keywords),
              do: dgettext("aso", "Analysing …"),
              else: dgettext("aso", "Find ideas in reviews")}
          </button>
        </:actions>
      </.section_head>
      <div class="notice info aoNotice" role="note">
        <strong>{dgettext("aso", "Suggestion – no search volume or ranking known")}</strong>
        <p>
          {dgettext(
            "aso",
            "Ideas come from the wording of your own reviews. Do not promote requested features in the listing as long as the app does not offer them."
          )}
        </p>
      </div>

      <form id="keyword-filter" phx-change="keyword_filter" class="sxFilters">
        <div class="sxFilterGrid">
          <label class="sxField">
            <span>{dgettext("aso", "Category")}</span>
            <select name="category">
              <option value="">{dgettext("aso", "All")}</option>
              <option
                :for={c <- ~w(existing_feature use_case strength descriptive requested_feature)}
                value={c}
                selected={@v.category == c}
              >
                {category_label(c)}
              </option>
            </select>
          </label>
          <label class="sxField">
            <span>{dgettext("aso", "Status")}</span>
            <select name="status">
              <option value="">{dgettext("aso", "All")}</option>
              <option value="suggested" selected={@v.status == "suggested"}>{dgettext("aso", "Suggested")}</option>
              <option value="accepted" selected={@v.status == "accepted"}>{dgettext("aso", "Accepted")}</option>
              <option value="dismissed" selected={@v.status == "dismissed"}>{dgettext("aso", "Dismissed")}</option>
            </select>
          </label>
        </div>
      </form>

      <.ix_empty
        :if={@v.ideas == []}
        title={dgettext("aso", "No keyword ideas")}
        body={
          dgettext(
            "aso",
            "Ideas need enough reviews with recurring terms. Reviews must be synced first; then use “Find ideas in reviews”."
          )
        }
      />
      <div :if={@v.ideas != []} class="sxCard flush">
        <div class="tableWrap">
          <table id="keyword-ideas">
            <caption class="srOnly">{dgettext("aso", "Keyword ideas from reviews")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("aso", "Term")}</th>
                <th scope="col">{dgettext("aso", "Category")}</th>
                <th scope="col" class="num">{dgettext("aso", "Mentions")}</th>
                <th scope="col" class="num">{dgettext("aso", "Average rating")}</th>
                <th scope="col">{dgettext("aso", "Examples")}</th>
                <th scope="col">{dgettext("aso", "Status")}</th>
                <th :if={@v.editor?} scope="col" class="actions">
                  <span class="srOnly">{dgettext("aso", "Actions")}</span>
                </th>
              </tr>
            </thead>
            <tbody>
              <tr :for={idea <- @v.ideas} id={"idea-#{idea.id}"}>
                <th scope="row">
                  {idea.term}
                  <small class="muted">{idea.locale}</small>
                </th>
                <td>
                  <span class={["badge", idea.category == "requested_feature" && "warn"]}>{category_label(idea.category)}</span>
                </td>
                <td class="num">{idea.mentions}</td>
                <td class="num">{Format.rating(idea.rating_avg, @v.locale)}</td>
                <td>
                  <.link
                    :for={{rid, i} <- Enum.with_index(Enum.take(idea.evidence, 3), 1)}
                    navigate={"/reviews/#{rid}"}
                    class="aoEvidence"
                  >
                    {dgettext("aso", "Review %{n}", n: i)}
                  </.link>
                  <span :if={idea.evidence == []} class="muted">{dash()}</span>
                </td>
                <td>{idea_status(idea.status)}</td>
                <td :if={@v.editor?} class="actions">
                  <div class="inline">
                    <button
                      :if={idea.status != "accepted"}
                      type="button"
                      class="button secondary sm"
                      phx-click="keyword_status"
                      phx-value-id={idea.id}
                      phx-value-status="accepted"
                    >{dgettext("aso", "Use it")}</button>
                    <button
                      :if={idea.status != "dismissed"}
                      type="button"
                      class="button ghost sm"
                      phx-click="keyword_status"
                      phx-value-id={idea.id}
                      phx-value-status="dismissed"
                    >{dgettext("aso", "Dismiss")}</button>
                    <button
                      :if={idea.status != "suggested"}
                      type="button"
                      class="button ghost sm"
                      phx-click="keyword_status"
                      phx-value-id={idea.id}
                      phx-value-status="suggested"
                    >{dgettext("aso", "Reset")}</button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <.editor_note :if={!@v.editor?} />
    </section>
    """
  end

  defp mismatch_text(m) do
    dgettext("aso", "detected %{detected}, expected %{expected}",
      detected: m.detected_language,
      expected: m.expected_language
    )
  end

  defp idea_status("accepted"), do: dgettext("aso", "Accepted (use manually)")
  defp idea_status("dismissed"), do: dgettext("aso", "Dismissed")
  defp idea_status(_), do: dgettext("aso", "Suggested")

  # ------------------------------------------------------------------------------------------------ localizations

  attr :v, :map, required: true

  def localizations_tab(assigns) do
    overview = assigns.v.overview
    by_store = Enum.group_by(overview.locales, & &1.store)
    assigns = assign(assigns, overview: overview, by_store: by_store)

    ~H"""
    <section class="aoSection" aria-labelledby="loc-title">
      <.section_head
        id="loc-title"
        title={dgettext("aso", "Localizations")}
        description={dgettext("aso", "Which languages have a listing, what is missing and where texts repeat.")}
      />
      <.ix_empty
        :if={@overview.locales == [] and @overview.missing == []}
        title={dgettext("aso", "No localization data")}
        body={dgettext("aso", "Sync or enter listings first. Then you see here which locales exist and what is missing.")}
      />

      <div :for={{store, entries} <- @by_store} class="sxCard flush aoMatrix" id={"matrix-#{store}"}>
        <h3 class="aoMatrixTitle">{store_name(store)}</h3>
        <div class="tableWrap">
          <table>
            <caption class="srOnly">{dgettext("aso", "Filled fields per locale")} – {store_name(store)}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("aso", "Locale")}</th>
                <th :for={field <- Rules.fields(store)} scope="col">{field_label(store, field)}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={entry <- entries}>
                <th scope="row">
                  {entry.locale}
                  <span :if={entry.primary?} class="badge info">{dgettext("aso", "Primary")}</span>
                  <small class="muted">{if entry.source == "manual",
                    do: dgettext("aso", "by hand"),
                    else: dgettext("aso", "store")}</small>
                </th>
                <td :for={field <- Rules.fields(store)}>
                  <span :if={field in entry.filled_fields} class="aoFilled"><.icon name="check" size={13} /><span class="srOnly">{dgettext(
                    "aso",
                    "filled"
                  )}</span></span>
                  <span :if={field in entry.missing_fields} class="aoMissing">{dgettext("aso", "missing")}</span>
                  <span :if={field not in entry.filled_fields and field not in entry.missing_fields} class="muted">{dash()}</span>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <div :if={@overview.missing != []} class="sxCard" id="missing-locales">
        <h3>{dgettext("aso", "Missing locales")}</h3>
        <ul class="aoPlain">
          <li :for={m <- @overview.missing}>
            <strong>{store_name(m.store)} · {m.locale}</strong> – {missing_reason(m.reason)}
            <span :if={m.review_count} class="muted">({dgettext("aso", "%{count} reviews", count: m.review_count)})</span>
          </li>
        </ul>
      </div>

      <div :if={@overview.duplicates != []} class="sxCard" id="duplicate-texts">
        <h3>{dgettext("aso", "Identical texts in several locales")}</h3>
        <p class="muted">{dgettext("aso", "Identical text in different locales is often a missing translation.")}</p>
        <ul class="aoPlain">
          <li :for={d <- @overview.duplicates}>
            {store_name(d.store)} · {field_label(d.store, d.field)}: {Enum.join(d.locales, ", ")}
          </li>
        </ul>
      </div>

      <div :if={@overview.mismatches != []} class="sxCard" id="language-mismatches">
        <h3>{dgettext("aso", "Language does not match the locale")}</h3>
        <p class="muted">
          {dgettext("aso", "Heuristic: the detected language of a text differs from its locale. Check by hand.")}
        </p>
        <ul class="aoPlain">
          <li :for={m <- @overview.mismatches}>
            {store_name(m.store)} · {m.locale} · {field_label(m.store, m.field)}: {mismatch_text(m)}
          </li>
        </ul>
      </div>

      <.ai_state ai_configured={@v.ai_configured?} editor={@v.editor?} admin={@v.admin?} id="loc-ai-state" />
      <form :if={@v.editor?} id="localize-form" phx-submit="localize" class="sxCard stack">
        <h3>{dgettext("aso", "Suggest translations")}</h3>
        <p class="fieldHint">
          {dgettext(
            "aso",
            "The AI translates from one locale to another. The result is a proposal on the Suggestions tab, checked against the limits of the target store. A translation can be longer than the original."
          )}
        </p>
        <div class="admGrid3">
          <.field label={dgettext("aso", "Store")}>
            <select name="store">
              <option :for={s <- stores()} value={s} selected={s == @v.store}>{store_name(s)}</option>
            </select>
          </.field>
          <.field label={dgettext("aso", "From locale")}>
            <select name="from_locale">
              <option :for={l <- @v.store_locales} value={l}>{l}</option>
            </select>
          </.field>
          <.field label={dgettext("aso", "To locale")} hint={dgettext("aso", "e.g. fr-FR")}>
            <input name="to_locale" required maxlength="20" pattern="[A-Za-z]{2,3}([_-][A-Za-z0-9]{2,8})*" />
          </.field>
        </div>
        <fieldset class="admFieldset">
          <legend>{dgettext("aso", "Fields")}</legend>
          <div class="aoFieldChoices">
            <.check_field
              :for={f <- Rules.fields(@v.store)}
              name="fields[]"
              value={f}
              label={field_label(@v.store, f)}
              checked={f in ["name", "subtitle", "short_description"]}
            />
          </div>
        </fieldset>
        <div class="formActions">
          <button type="submit" class="button" disabled={!@v.ai_configured? or MapSet.member?(@v.busy, :localize)}>
            {if MapSet.member?(@v.busy, :localize),
              do: dgettext("aso", "Translating …"),
              else: dgettext("aso", "Suggest translations")}
          </button>
        </div>
      </form>
      <.editor_note :if={!@v.editor?} />
    </section>
    """
  end

  # ------------------------------------------------------------------------------------------------ conversion

  attr :v, :map, required: true
  attr :report, :map, required: true

  def conversion_tab(assigns) do
    ~H"""
    <section class="aoSection" aria-labelledby="conv-title">
      <.section_head
        id="conv-title"
        title={dgettext("aso", "Conversion around listing changes")}
        description={dgettext("aso", "The funnel before and after a change that ReviewRelay saw in the listing.")}
      />
      <div class="notice warn aoNotice" role="note" id="conversion-caveat">
        <strong>{dgettext("aso", "A coincidence in time, not proof of a cause")}</strong>
        <p>
          {dgettext(
            "aso",
            "A listing change is one of many influences (season, releases, ads, ratings). The figures coincide with the change; they are not attributed to it. We only know when the change was seen, not when it was published."
          )}
        </p>
      </div>
      <.availability_banner availability={@report.availability} locale={@v.locale} />
      <.ix_empty
        :if={@report.before_after == [] and @report.availability.status != :no_source}
        title={dgettext("aso", "No listing changes with conversion data")}
        body={dgettext("aso", "This needs recorded listing changes and Apple Analytics reports for the days around them.")}
      />
      <article :for={entry <- @report.before_after} class="sxCard aoConversion" id={"conversion-#{entry.snapshot_id}"}>
        <header>
          <h3>
            {store_name(entry.store)} · {entry.locale}
            <small class="muted">{dgettext("aso", "seen on %{date}", date: Format.date(entry.observed_at, @v.locale))}</small>
          </h3>
          <.confidence_pill confidence={entry.confidence} />
        </header>
        <p class="muted">
          {dgettext("aso", "Changed fields: %{fields} · Window: %{days} days before and after",
            fields: Enum.map_join(entry.changed_fields, ", ", &field_label(entry.store, &1)),
            days: entry.window_days
          )}
        </p>
        <div class="tableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("aso", "Funnel before and after the change")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("aso", "Measure")}</th>
                <th scope="col" class="num">{dgettext("aso", "Before")}</th>
                <th scope="col" class="num">{dgettext("aso", "After")}</th>
                <th scope="col" class="num">{dgettext("aso", "Change")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={{key, label, kind} <- measures()}>
                <th scope="row">{label}</th>
                <td class="num">{metric(entry.before[key], kind, @v.locale)}</td>
                <td class="num">{metric(entry.after[key], kind, @v.locale)}</td>
                <td class="num">{signed_pct(entry.delta && entry.delta[Atom.to_string(key)], @v.locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <.caveat_list caveats={entry.caveats} locale={@v.locale} />
      </article>

      <div :if={@report.by_country != []} class="sxCard flush">
        <h3 class="aoMatrixTitle">{dgettext("aso", "By country in the selected period")}</h3>
        <div class="tableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("aso", "Funnel by country")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("aso", "Country")}</th>
                <th scope="col" class="num">{dgettext("aso", "Impressions")}</th>
                <th scope="col" class="num">{dgettext("aso", "Page views")}</th>
                <th scope="col" class="num">{dgettext("aso", "First-time downloads")}</th>
                <th scope="col" class="num">{dgettext("aso", "Page view rate")}</th>
                <th scope="col" class="num">{dgettext("aso", "Download rate")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- Enum.take(@report.by_country, 25)}>
                <th scope="row">{row.country}</th>
                <td class="num">{count(row.impressions, @v.locale)}</td>
                <td class="num">{count(row.page_views, @v.locale)}</td>
                <td class="num">{count(row.first_downloads, @v.locale)}</td>
                <td class="num">{ratio(row.view_rate, @v.locale)}</td>
                <td class="num">{ratio(row.download_rate, @v.locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <p class="muted">{definition_text(:conversion)}</p>
      <.data_footnote availability={@report.availability} locale={@v.locale} />
    </section>
    """
  end

  defp measures do
    [
      {:impressions, dgettext("aso", "Impressions"), :int},
      {:page_views, dgettext("aso", "Page views"), :int},
      {:first_downloads, dgettext("aso", "First-time downloads"), :int},
      {:view_rate, dgettext("aso", "Page view rate"), :rate},
      {:download_rate, dgettext("aso", "Download rate"), :rate}
    ]
  end

  defp metric(value, :rate, locale), do: ratio(value, locale)
  defp metric(value, _kind, locale), do: count(value, locale)
end

defmodule ReviewRelayWeb.TemplatesLive.Index do
  @moduledoc "Templates & labels `/templates` (`src/app/templates/page.tsx`): response template and review label CRUD."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.{Labels, Templates}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: ReviewRelayWeb.I18n.tr(socket.assigns.locale, "Vorlagen & Labels", "Templates & labels"),
       form_nonce: 0
     )
     |> load()}
  end

  defp load(socket) do
    actor = actor(socket)
    apps = Templates.apps(actor)

    assign(socket,
      apps: apps,
      app_names: Map.new(apps, &{&1.id, &1.name}),
      templates: Templates.list(actor),
      labels: Labels.list(actor),
      variables: Templates.variables()
    )
  end

  @impl true
  def handle_event("create_template", params, socket),
    do: {:noreply, socket |> created(Templates.create(actor(socket), params)) |> load()}

  def handle_event("update_template", params, socket),
    do: {:noreply, socket |> result(Templates.update(actor(socket), params)) |> load()}

  def handle_event("create_label", params, socket),
    do: {:noreply, socket |> created(Labels.create(actor(socket), params)) |> load()}

  def handle_event("update_label", params, socket),
    do: {:noreply, socket |> result(Labels.update(actor(socket), params)) |> load()}

  # Flash plus a fresh (empty) create form after a success.
  defp created(socket, {:ok, _} = ok), do: socket |> result(ok) |> Phoenix.Component.update(:form_nonce, &(&1 + 1))
  defp created(socket, error), do: result(socket, error)

  attr :value, :string, default: nil
  attr :apps, :list, required: true
  attr :locale, :string, required: true

  defp scope_select(assigns) do
    ~H"""
    <.field label={tx("Gültig für", "Applies to")}>
      <select name="appId">
        <option value="">{tx("Alle Apps (global)", "All apps (global)")}</option>
        <option :for={app <- @apps} value={app.id} selected={app.id == @value}>{app.name}</option>
      </select>
    </.field>
    """
  end

  attr :value, :string, default: "text"
  attr :locale, :string, required: true

  defp kind_select(assigns) do
    ~H"""
    <.field
      label={tx("Typ", "Type")}
      hint={
        tx(
          "Antworttext wird direkt eingefügt; eine KI-Anweisung steuert den KI-Entwurf.",
          "Response text is inserted as-is; an AI instruction steers the AI draft."
        )
      }
    >
      <select name="kind">
        <option value="text" selected={@value != "ai_instruction"}>
          {tx("Fertiger Antworttext", "Complete response text")}
        </option>
        <option value="ai_instruction" selected={@value == "ai_instruction"}>{tx("KI-Anweisung", "AI instruction")}</option>
      </select>
    </.field>
    """
  end

  defp kind_label("ai_instruction", locale), do: ReviewRelayWeb.I18n.tr(locale, "KI-Anweisung", "AI instruction")
  defp kind_label(_, locale), do: ReviewRelayWeb.I18n.tr(locale, "Antworttext", "Response text")

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, variables_hint: tx("Variablen:", "Variables:") <> " " <> Enum.join(assigns.variables, " "))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={tx("Vorlagen & Labels", "Templates & labels")}
      description={
        tx(
          "Wiederverwendbare Antwortbausteine und die Kategorien, mit denen Reviews sortiert werden.",
          "Reusable response snippets and the categories used to sort reviews."
        )
      }
    >
      <.adm_section
        flush
        title={tx("Antwortvorlagen", "Response templates")}
        description={
          tx(
            "Vorlagen stehen beim Beantworten eines Reviews zur Auswahl.",
            "Templates can be picked when answering a review."
          )
        }
      >
        <:status>
          <.status_pill tone="info">{length(@templates)}</.status_pill>
        </:status>
        <%= if @templates != [] do %>
          <div class="admList">
            <details :for={template <- @templates} class="admDisclosure" id={"template-#{template.id}"}>
              <summary>
                <span class="admRowMain">
                  <span class="admRowTitle">{template.name}
                  <.status_pill :if={!template.enabled}>{tx("Inaktiv", "Inactive")}</.status_pill></span>
                  <span class="admRowMeta">{if template.app_id,
                    do: Map.get(@app_names, template.app_id) || tx("Unbekannte App", "Unknown app"),
                    else: tx("Alle Apps", "All apps")} · {kind_label(template.kind, @locale)}</span>
                </span>
                <span class="admChevron" aria-hidden="true"></span>
              </summary>
              <form class="admDisclosureBody" phx-submit="update_template" id={"template-form-#{template.id}"}>
                <input type="hidden" name="templateId" value={template.id} />
                <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
                  <input name="name" value={template.name} required maxlength="120" />
                </.field>
                <div class="admGrid2">
                  <.scope_select value={template.app_id} apps={@apps} locale={@locale} /><.kind_select
                    value={template.kind}
                    locale={@locale}
                  />
                </div>
                <.field
                  label={tx("Inhalt", "Content")}
                  hint={@variables_hint}
                  error={tx("Bitte einen Inhalt eingeben.", "Please enter content.")}
                >
                  <textarea name="body" required>{template.body}</textarea>
                </.field>
                <.check_field
                  name="enabled"
                  label={tx("Aktiv", "Active")}
                  description={
                    tx(
                      "Inaktive Vorlagen werden beim Antworten nicht angeboten.",
                      "Inactive templates are not offered when answering."
                    )
                  }
                  checked={template.enabled}
                />
                <div class="admRowActions">
                  <button class="button" type="submit">{tx("Vorlage speichern", "Save template")}</button>
                </div>
              </form>
            </details>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Vorlagen", "No templates yet")}>
            {tx("Lege unten deine erste Antwortvorlage an.", "Create your first response template below.")}
          </.empty_state>
        <% end %>
      </.adm_section>

      <%!-- keyed by form_nonce: after a successful create the form renders empty again (TS redirect) --%>
      <div id={"template-create-#{@form_nonce}"} style="display: contents">
        <form phx-submit="create_template" id="template-create-form">
          <.adm_section title={tx("Vorlage anlegen", "Create template")}>
            <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
              <input
                name="name"
                required
                maxlength="120"
                placeholder={tx("z. B. Support kontaktieren", "e.g. Contact support")}
              />
            </.field>
            <div class="admGrid2"><.scope_select apps={@apps} locale={@locale} /><.kind_select locale={@locale} /></div>
            <.field
              label={tx("Inhalt", "Content")}
              hint={@variables_hint}
              error={tx("Bitte einen Inhalt eingeben.", "Please enter content.")}
            >
              <textarea name="body" required placeholder={tx("Text oder KI-Anweisung …", "Text or AI instruction …")}></textarea>
            </.field>
            <:footer><button class="button" type="submit">{tx("Vorlage anlegen", "Create template")}</button></:footer>
          </.adm_section>
        </form>
      </div>

      <.adm_section
        flush
        title={tx("Review-Labels", "Review labels")}
        description={
          tx(
            "Labels kategorisieren Reviews – manuell oder per KI-Klassifizierung anhand der Beschreibung.",
            "Labels categorize reviews – manually or via AI classification based on the description."
          )
        }
      >
        <:status>
          <.status_pill tone="info">{length(@labels)}</.status_pill>
        </:status>
        <%= if @labels != [] do %>
          <div class="admList">
            <details :for={label <- @labels} class="admDisclosure" id={"label-#{label.id}"}>
              <summary>
                <span class="admRowMain">
                  <span class="admRowTitle">{label.name}
                  <.status_pill :if={!label.enabled}>{tx("Inaktiv", "Inactive")}</.status_pill></span>
                  <span class="admRowMeta"><span class="admMono">{label.slug}</span>{if label.description,
                    do: " · #{label.description}"}</span>
                </span>
                <span class="admChevron" aria-hidden="true"></span>
              </summary>
              <form class="admDisclosureBody" phx-submit="update_label" id={"label-form-#{label.id}"}>
                <input type="hidden" name="labelId" value={label.id} />
                <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
                  <input name="name" value={label.name} required maxlength="80" />
                </.field>
                <.field
                  label={tx("Beschreibung", "Description")}
                  hint={tx("Hilft der KI, das Label korrekt zuzuordnen.", "Helps the AI assign the label correctly.")}
                >
                  <textarea name="description">{label.description}</textarea>
                </.field>
                <.check_field name="enabled" label={tx("Aktiv", "Active")} checked={label.enabled} />
                <div class="admRowActions">
                  <button class="button" type="submit">{tx("Label speichern", "Save label")}</button>
                </div>
              </form>
            </details>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Labels", "No labels yet")}>
            {tx("Lege unten dein erstes Label an.", "Create your first label below.")}
          </.empty_state>
        <% end %>
      </.adm_section>

      <div id={"label-create-#{@form_nonce}"} style="display: contents">
        <form phx-submit="create_label" id="label-create-form">
          <.adm_section title={tx("Label anlegen", "Create label")}>
            <div class="admGrid2">
              <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
                <input name="name" required maxlength="80" placeholder={tx("z. B. Synchronisation", "e.g. Sync issues")} />
              </.field>
              <.field
                label="Slug"
                hint={
                  tx(
                    "2–64 Kleinbuchstaben, Zahlen oder Bindestriche. Nicht änderbar.",
                    "2–64 lowercase letters, digits or hyphens. Cannot be changed later."
                  )
                }
                error={
                  tx(
                    "Nur 2–64 Kleinbuchstaben, Zahlen oder Bindestriche.",
                    "Only 2–64 lowercase letters, digits or hyphens."
                  )
                }
              >
                <input
                  name="slug"
                  required
                  pattern="[a-z0-9\-]{2,64}"
                  minlength="2"
                  maxlength="64"
                  placeholder="sync-issues"
                  autocapitalize="none"
                  spellcheck="false"
                  class="admMono"
                />
              </.field>
            </div>
            <.field
              label={tx("Beschreibung", "Description")}
              optional={tx("empfohlen", "recommended")}
              hint={
                tx(
                  "Wann soll dieses Label verwendet werden? Wird auch von der KI genutzt.",
                  "When should this label be used? Also used by the AI."
                )
              }
            >
              <textarea name="description"></textarea>
            </.field>
            <:footer><button class="button" type="submit">{tx("Label anlegen", "Create label")}</button></:footer>
          </.adm_section>
        </form>
      </div>
    </Layouts.settings>
    """
  end
end

defmodule MetriOwl.Reviews.Templates do
  @moduledoc """
  Response templates (`src/lib/templates.ts` + `/api/templates/*`): templates for an app, rendering with
  `{{app}}`, `{{reviewer}}`, `{{rating}}`, `{{support_email}}`, `{{support_url}}` (case-insensitive) and admin CRUD.
  """

  require Ash.Query

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.{App, Records, ResponseTemplate}
  alias MetriOwl.Tenancy

  @variables ~w({{app}} {{reviewer}} {{rating}} {{support_email}} {{support_url}})

  def variables, do: @variables

  @doc "Enabled templates that are global or scoped to the app, sorted by name."
  def for_app(tenant_id, app_id) do
    ResponseTemplate
    |> Ash.Query.filter(enabled == true and (is_nil(app_id) or app_id == ^app_id))
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  @doc "Renders a template for a review. `{:ok, %{template, body}}` or `{:error, %MetriOwl.UserError{}}`."
  def render(tenant_id, template_id, review, app) do
    template = get(tenant_id, template_id)

    cond do
      is_nil(template) or not template.enabled ->
        {:error,
         MetriOwl.UserError.new(
           "Die Vorlage wurde nicht gefunden oder ist deaktiviert.",
           "Response template not found or disabled"
         )}

      template.app_id && template.app_id != app.id ->
        {:error,
         MetriOwl.UserError.new(
           "Die Vorlage ist für diese App nicht verfügbar.",
           "Response template is not available for this app"
         )}

      true ->
        {:ok, %{template: template, body: render_body(template.body, review, app)}}
    end
  end

  @doc "Replaces the template variables (case-insensitive, optional inner spaces)."
  def render_body(body, review, app) do
    values = %{
      "app" => app.name,
      "reviewer" => review.reviewer_nickname || "",
      "rating" => to_string(review.rating),
      "support_email" => app.support_email || "",
      "support_url" => app.support_url || ""
    }

    Regex.replace(~r/\{\{\s*(app|reviewer|rating|support_email|support_url)\s*\}\}/i, body, fn _match, key ->
      Map.get(values, String.downcase(key), "")
    end)
  end

  def get(tenant_id, id) when is_binary(id) and id != "" do
    Ash.get!(ResponseTemplate, id, Tenancy.system_opts(tenant_id, error?: false))
  rescue
    _ -> nil
  end

  def get(_tenant_id, _id), do: nil

  def list(%Actor{} = actor) do
    ResponseTemplate |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))
  end

  @doc "Creates a template (admin). Params: name, appId, kind, body. Returns `{:ok | :error, {de, en}}`."
  def create(%Actor{} = actor, params) do
    case create_template(actor, params) do
      {:ok, _template, text} -> {:ok, text}
      error -> error
    end
  end

  @doc "Like `create/2`, but returns `{:ok, template, {de, en}}` on success."
  def create_template(%Actor{} = actor, params) do
    name = params |> param("name") |> String.trim()
    app_id = blank(params |> param("appId") |> String.trim())
    kind = if param(params, "kind") == "ai_instruction", do: "ai_instruction", else: "text"
    body = params |> param("body") |> String.trim()

    cond do
      name == "" ->
        {:error, {"Bitte einen Namen für die Vorlage eingeben.", "Please enter a name for the template."}}

      body == "" ->
        {:error, {"Die Vorlage darf nicht leer sein.", "The template must not be empty."}}

      app_id && is_nil(Records.get_app(actor.tenant_id, app_id)) ->
        {:error, {"Die ausgewählte App existiert nicht mehr.", "The selected app no longer exists."}}

      true ->
        template =
          ResponseTemplate
          |> Ash.Changeset.for_create(:create, %{app_id: app_id, name: name, kind: kind, body: body, enabled: true})
          |> Ash.create!(Tenancy.opts(actor))

        MetriOwl.Audit.log(actor.tenant_id, "template.created",
          entity_type: "response_template",
          entity_id: template.id,
          user_id: actor.user_id,
          actor: Records.actor_label(actor),
          detail: %{appId: app_id, name: name, kind: kind}
        )

        {:ok, template, {"Vorlage „#{name}“ wurde angelegt.", "Template “#{name}” was created."}}
    end
  end

  @doc "Updates a template (admin), including the enabled flag."
  def update(%Actor{} = actor, params) do
    case update_template(actor, params) do
      {:ok, _template, text} -> {:ok, text}
      error -> error
    end
  end

  @doc "Like `update/2`, but returns `{:ok, template, {de, en}}` on success."
  def update_template(%Actor{} = actor, params) do
    template = get(actor.tenant_id, param(params, "templateId"))
    name = params |> param("name") |> String.trim()
    app_id = blank(params |> param("appId") |> String.trim())
    kind = if param(params, "kind") == "ai_instruction", do: "ai_instruction", else: "text"
    body = params |> param("body") |> String.trim()
    enabled = param(params, "enabled") == "1"

    cond do
      is_nil(template) ->
        {:error, {"Die Vorlage wurde nicht gefunden.", "The template was not found."}}

      name == "" or body == "" ->
        {:error, {"Name und Inhalt der Vorlage sind erforderlich.", "Template name and content are required."}}

      app_id && is_nil(Records.get_app(actor.tenant_id, app_id)) ->
        {:error, {"Die ausgewählte App existiert nicht mehr.", "The selected app no longer exists."}}

      true ->
        updated =
          template
          |> Ash.Changeset.for_update(:update, %{name: name, app_id: app_id, kind: kind, body: body, enabled: enabled})
          |> Ash.update!(Tenancy.opts(actor))

        MetriOwl.Audit.log(actor.tenant_id, "template.updated",
          entity_type: "response_template",
          entity_id: template.id,
          user_id: actor.user_id,
          actor: Records.actor_label(actor),
          detail: %{appId: app_id, name: name, kind: kind, enabled: enabled}
        )

        {:ok, updated, {"Vorlage „#{name}“ wurde gespeichert.", "Template \"#{name}\" was saved."}}
    end
  end

  @doc "App options for the scope select (all apps, sorted)."
  def apps(%Actor{} = actor), do: App |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

  defp param(params, key), do: params |> Map.get(key, "") |> to_string()
  defp blank(""), do: nil
  defp blank(value), do: value
end

defmodule MetriOwl.Sales.HomeViews do
  @moduledoc """
  The personal overview `/` (`docs/SALES_DASHBOARDS_CONCEPT.md`, section 6): one saved view per user and team
  templates, stored as `MetriOwl.Sales.SalesDashboard` rows with `scope: "home"`.

  * `ensure/2` creates the user's view lazily: from the team template marked as default for new members
    (`default_template`), otherwise from the built-in preset `"all"` (`MetriOwl.Sales.DashboardLayout.home_presets/0`).
  * The layout holds the blocks of `DashboardLayout.blocks(:home)` plus pinned chart blocks; `filters_json` holds the
    money mode of the view (`amounts`, see `MetriOwl.Sales.Filters`).
  * Templates: admins publish a copy of their view (`publish_template/3`), delete templates and mark one as the
    default for new members (`set_default/2`). Anyone applies a template or a preset to their own view
    (`use_template/3`); a template is never changed by using it.
  * Limits: 20 templates per tenant, names up to 60 characters, at most `DashboardLayout.max_visible/0` visible blocks.

  Audit: `sales.home_template_published`, `sales.home_template_deleted`, `sales.home_template_default`.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Sales.{DashboardLayout, Filters, SalesDashboard}

  @max_templates 20
  @max_name 60

  # ------------------------------------------------------------------------------------------------ reading

  @doc """
  The user's overview view, created when missing (web users and API credentials, whose view is the one of their
  user; `nil` for actors without a user).
  """
  @spec ensure(Actor.t(), String.t()) :: SalesDashboard.t() | nil
  def ensure(%Actor{kind: kind, user_id: user_id} = actor, locale)
      when kind in [:user, :api_token] and is_binary(user_id) do
    case own(actor) do
      nil ->
        {layout, filters} =
          case Enum.find(templates(actor), & &1.default_template) do
            nil -> {DashboardLayout.home_preset("all").layout, %{}}
            template -> {layout(template), filters(template)}
          end

        case insert(actor, user_id, preset_name("all", locale), layout, filters) do
          {:ok, view} -> view
          {:error, _} -> own(actor)
        end

      view ->
        view
    end
  end

  def ensure(_actor, _locale), do: nil

  defp own(%Actor{user_id: user_id} = actor) do
    SalesDashboard
    |> Ash.Query.filter(user_id == ^user_id and scope == "home")
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.opts(actor))
    |> List.first()
  end

  @doc "Team templates of the overview (by name)."
  @spec templates(Actor.t()) :: [SalesDashboard.t()]
  def templates(%Actor{tenant_id: tenant_id} = actor) when is_binary(tenant_id) do
    SalesDashboard
    |> Ash.Query.filter(is_nil(user_id) and scope == "home")
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  def templates(_actor), do: []

  @doc "The layout of a view or template (normalised; the default without a view)."
  @spec layout(SalesDashboard.t() | nil) :: DashboardLayout.t()
  def layout(%{layout_json: json}), do: DashboardLayout.normalize(json, :home)
  def layout(_), do: DashboardLayout.default(:home)

  @doc "The stored params of a view (`amounts` only)."
  @spec filters(SalesDashboard.t() | nil) :: map()
  def filters(%{filters_json: json}) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> Map.take(map, ["amounts"]) |> Map.filter(fn {_k, v} -> v in Filters.amounts() end)
      _ -> %{}
    end
  end

  def filters(_), do: %{}

  @doc ~s(The money mode of a view: `nil` per currency, `"converted"` or `"payouts"`.)
  @spec amounts(SalesDashboard.t() | nil) :: String.t() | nil
  def amounts(view), do: Map.get(filters(view), "amounts")

  # ------------------------------------------------------------------------------------------------ writing

  @doc "Saves a layout into the actor's view (unchanged layouts are not written)."
  @spec save_layout(Actor.t(), SalesDashboard.t(), term()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def save_layout(actor, %SalesDashboard{} = view, layout) do
    json = DashboardLayout.encode(layout, :home)

    if json == DashboardLayout.encode(layout(view), :home),
      do: {:ok, view},
      else: write(actor, view, %{layout_json: json})
  end

  @doc "Saves the money mode of the actor's view."
  @spec save_amounts(Actor.t(), SalesDashboard.t(), String.t() | nil) ::
          {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def save_amounts(actor, %SalesDashboard{} = view, amounts) do
    filters = if amounts in Filters.amounts(), do: %{"amounts" => amounts}, else: %{}
    write(actor, view, %{filters_json: Jason.encode!(filters)})
  end

  @doc """
  Adds a chart block with `settings` (a chart of `/sales`) to the actor's overview: `{:ok, view}`, or an error when
  the overview already shows the most blocks.
  """
  @spec pin_chart(Actor.t(), map(), String.t()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def pin_chart(actor, settings, locale) do
    case ensure(actor, locale) do
      nil ->
        {:error, forbidden()}

      view ->
        case DashboardLayout.add_chart(layout(view), settings) do
          {:ok, layout, _id} -> save_layout(actor, view, layout)
          {:error, :limit} -> {:error, limit_error()}
        end
    end
  end

  @doc "Replaces the actor's view by a team template (`{:template, id}`) or a preset (`{:preset, key}`)."
  @spec use_template(Actor.t(), SalesDashboard.t(), term()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def use_template(actor, %SalesDashboard{} = view, {:template, id}) do
    case Enum.find(templates(actor), &(&1.id == id)) do
      nil ->
        {:error, not_found()}

      template ->
        write(actor, view, %{
          layout_json: DashboardLayout.encode(layout(template), :home),
          filters_json: Jason.encode!(filters(template))
        })
    end
  end

  def use_template(actor, %SalesDashboard{} = view, {:preset, key}) do
    case DashboardLayout.home_preset(key) do
      nil -> {:error, not_found()}
      preset -> write(actor, view, %{layout_json: DashboardLayout.encode(preset.layout, :home)})
    end
  end

  def use_template(_actor, _view, _from), do: {:error, not_found()}

  @doc "Publishes a copy of the actor's view as a team template (admins)."
  @spec publish_template(Actor.t(), SalesDashboard.t(), String.t() | nil) ::
          {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def publish_template(%Actor{} = actor, %SalesDashboard{} = view, name) do
    with true <- Actor.admin?(actor) || {:error, forbidden()},
         true <- length(templates(actor)) < @max_templates || {:error, template_limit()},
         {:ok, name} <- name(name),
         {:ok, template} <- insert(actor, nil, name, layout(view), filters(view)) do
      Audit.log(actor.tenant_id, "sales.home_template_published",
        entity_type: "sales_dashboard",
        entity_id: template.id,
        actor: actor,
        detail: %{name: name}
      )

      {:ok, template}
    end
  end

  @doc "Deletes a team template (admins)."
  @spec delete_template(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def delete_template(%Actor{} = actor, id) do
    with true <- Actor.admin?(actor) || {:error, forbidden()},
         %SalesDashboard{} = template <- Enum.find(templates(actor), &(&1.id == id)) || {:error, not_found()} do
      Ash.destroy!(template, Tenancy.opts(actor))

      Audit.log(actor.tenant_id, "sales.home_template_deleted",
        entity_type: "sales_dashboard",
        entity_id: template.id,
        actor: actor,
        detail: %{name: template.name}
      )

      :ok
    end
  end

  @doc "Marks a team template as the start of new members (`nil` = the built-in default again). Admins."
  @spec set_default(Actor.t(), String.t() | nil) :: :ok | {:error, UserError.t()}
  def set_default(%Actor{} = actor, id) do
    with true <- Actor.admin?(actor) || {:error, forbidden()} do
      list = templates(actor)

      if id && not Enum.any?(list, &(&1.id == id)) do
        {:error, not_found()}
      else
        Enum.each(list, fn template ->
          wanted = template.id == id
          if template.default_template != wanted, do: write(actor, template, %{default_template: wanted})
        end)

        Audit.log(actor.tenant_id, "sales.home_template_default",
          entity_type: "sales_dashboard",
          entity_id: id || "builtin",
          actor: actor,
          detail: %{name: Enum.find_value(list, &(&1.id == id && &1.name))}
        )

        :ok
      end
    end
  end

  @doc "Localised name of a built-in overview preset."
  def preset_name("all", "en"), do: "Everything"
  def preset_name("all", _), do: "Alles"
  def preset_name("support", "en"), do: "Support"
  def preset_name("support", _), do: "Support"
  def preset_name("revenue", "en"), do: "Revenue"
  def preset_name("revenue", _), do: "Umsatz"
  def preset_name(_key, "en"), do: "Overview"
  def preset_name(_key, _), do: "Übersicht"

  @doc "Error when a layout already shows the most blocks."
  def limit_error do
    UserError.new(
      "Es können höchstens #{DashboardLayout.max_visible()} Blöcke gleichzeitig angezeigt werden. Bitte zuerst einen ausblenden.",
      "At most #{DashboardLayout.max_visible()} blocks can be shown at once. Please hide one first."
    )
  end

  # ------------------------------------------------------------------------------------------------ internals

  defp insert(actor, user_id, name, layout, filters) do
    SalesDashboard
    |> Ash.Changeset.for_create(:create, %{
      user_id: user_id,
      name: name,
      scope: "home",
      position: 0,
      layout_json: DashboardLayout.encode(layout, :home),
      filters_json: Jason.encode!(filters),
      last_used_at: if(user_id, do: DateTime.utc_now())
    })
    |> Ash.create(Tenancy.opts(actor))
    |> result()
  end

  defp write(actor, view, attrs) do
    view |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(Tenancy.opts(actor)) |> result()
  end

  defp result({:ok, row}), do: {:ok, row}
  defp result({:error, %Ash.Error.Forbidden{}}), do: {:error, forbidden()}

  defp result({:error, _}),
    do: {:error, UserError.new("Die Übersicht konnte nicht gespeichert werden.", "The overview could not be saved.")}

  defp name(name) do
    name = name |> to_string() |> String.trim()

    cond do
      name == "" ->
        {:error, UserError.new("Bitte einen Namen eingeben.", "Please enter a name.")}

      String.length(name) > @max_name ->
        {:error,
         UserError.new(
           "Der Name ist zu lang (höchstens #{@max_name} Zeichen).",
           "The name is too long (at most #{@max_name} characters)."
         )}

      true ->
        {:ok, name}
    end
  end

  defp template_limit do
    UserError.new(
      "Es sind höchstens #{@max_templates} Vorlagen möglich. Bitte zuerst eine löschen.",
      "At most #{@max_templates} templates are possible. Please delete one first."
    )
  end

  defp not_found, do: UserError.new("Die Vorlage wurde nicht gefunden.", "The template was not found.")
  defp forbidden, do: UserError.new("Für diese Aktion fehlt die Berechtigung.", "You are not allowed to do this.")
end

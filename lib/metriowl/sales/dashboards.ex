defmodule MetriOwl.Sales.Dashboards do
  @moduledoc """
  Saved views of `/sales` (`MetriOwl.Sales.SalesDashboard`): personal dashboards and team templates.

  * Every signed-in user has at least one personal dashboard; `ensure/2` creates the first one ("Overview") lazily.
  * `/sales` opens the dashboard used last (`last_used_at`, so the same one on every device). Filter changes made on
    the page are saved into it right away (`save_filters/3`), so the filters are remembered across devices; a
    relative period (`period`) stays relative.
  * Team templates (`user_id` `nil`) are published by admins (`publish_template/3`) and copied into a personal
    dashboard by anyone (`create/3` with `from: {:template, id}`); a template itself is never changed by using it.
  * Limits: 20 personal dashboards per user, 20 templates per tenant, names up to 60 characters.

  Only rows with `scope: "sales"` belong here; the overview views (`scope: "home"`) are `MetriOwl.Sales.HomeViews`.

  Results are `{:ok, dashboard}` or `{:error, %MetriOwl.UserError{}}`. Authorization is the policy of the resource;
  the functions here only look up rows the actor may see. Audit: `sales.dashboard_template_published` and
  `sales.dashboard_template_deleted` (admin actions); personal dashboards are not audited (like saved review views).
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Sales.{DashboardLayout, SalesDashboard}

  @max_personal 20
  @max_templates 20
  @max_name 60
  @filter_keys ~w(period from to granularity compare apps store country platform currency kind activity amounts)

  @doc "Most personal dashboards per user."
  def max_personal, do: @max_personal

  @doc "The filter param keys a dashboard stores."
  def filter_keys, do: @filter_keys

  # ------------------------------------------------------------------------------------------------ reading

  @doc "The actor's personal dashboards (ordered by position, then creation)."
  @spec list(Actor.t()) :: [SalesDashboard.t()]
  def list(%Actor{user_id: user_id} = actor) when is_binary(user_id) do
    SalesDashboard
    |> Ash.Query.filter(user_id == ^user_id and scope == "sales")
    |> Ash.Query.sort(position: :asc, created_at: :asc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  def list(_actor), do: []

  @doc "Team templates of the tenant (by name)."
  @spec templates(Actor.t()) :: [SalesDashboard.t()]
  def templates(%Actor{} = actor) do
    SalesDashboard
    |> Ash.Query.filter(is_nil(user_id) and scope == "sales")
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  @doc """
  The personal dashboards, creating the first one when there is none. `locale` names it ("Überblick"/"Overview").
  Web users and API credentials (the dashboards of the credential's user); actors without a user get `[]`.
  """
  @spec ensure(Actor.t(), String.t()) :: [SalesDashboard.t()]
  def ensure(%Actor{kind: kind, user_id: user_id} = actor, locale)
      when kind in [:user, :api_token] and is_binary(user_id) do
    case list(actor) do
      [] ->
        preset = DashboardLayout.preset("overview")
        {:ok, _} = insert(actor, user_id, preset_name("overview", locale), preset.layout, preset.filters, 0)
        list(actor)

      dashboards ->
        dashboards
    end
  end

  def ensure(_actor, _locale), do: []

  @doc """
  The dashboard to show: the one with `id` among `dashboards` if given and present, otherwise the one used last
  (then the first).
  """
  @spec pick([SalesDashboard.t()], String.t() | nil) :: SalesDashboard.t() | nil
  def pick([], _id), do: nil

  def pick(dashboards, id) do
    Enum.find(dashboards, &(&1.id == id)) ||
      Enum.max_by(dashboards, &last_used_key/1, fn -> List.first(dashboards) end)
  end

  defp last_used_key(%{last_used_at: nil}), do: 0
  defp last_used_key(%{last_used_at: at}), do: DateTime.to_unix(at, :microsecond)

  @doc "The stored filter params of a dashboard (only `filter_keys/0`, string values)."
  @spec filters(SalesDashboard.t() | map()) :: %{String.t() => String.t()}
  def filters(%{filters_json: json}), do: json |> decode_map() |> clean_filters()
  def filters(_), do: %{}

  @doc "The layout of a dashboard (normalised)."
  @spec layout(SalesDashboard.t() | map()) :: DashboardLayout.t()
  def layout(%{layout_json: json}), do: DashboardLayout.normalize(json)
  def layout(_), do: DashboardLayout.default()

  # ------------------------------------------------------------------------------------------------ writing

  @doc """
  Creates a personal dashboard named `name` (blank: a default name). `from`: `:blank` (default layout, default
  filters), `{:preset, key}` (built-in starting point), `{:copy, id}` (one of the actor's dashboards) or
  `{:template, id}` (a team template).
  """
  @spec create(Actor.t(), String.t() | nil, term()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def create(actor, name, from \\ :blank)

  def create(%Actor{kind: kind, user_id: user_id} = actor, name, from)
      when kind in [:user, :api_token] and is_binary(user_id) do
    existing = list(actor)

    with :ok <- below_limit(length(existing), @max_personal, :personal),
         {:ok, {default_name, layout, filters}} <- source(actor, existing, from),
         {:ok, name} <- name(name, default_name) do
      position = existing |> Enum.map(& &1.position) |> Enum.max(fn -> -1 end) |> Kernel.+(1)
      insert(actor, user_id, name, layout, filters, position)
    end
  end

  def create(_actor, _name, _from), do: {:error, not_found()}

  @doc "Renames one of the actor's dashboards."
  @spec rename(Actor.t(), String.t(), String.t()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def rename(actor, id, name) do
    with {:ok, dashboard} <- own(actor, id), {:ok, name} <- name(name, nil) do
      write(actor, dashboard, %{name: name})
    end
  end

  @doc "Deletes one of the actor's dashboards; the last one cannot be deleted."
  @spec delete(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def delete(actor, id) do
    with {:ok, dashboard} <- own(actor, id) do
      if length(list(actor)) <= 1 do
        {:error,
         UserError.new(
           "Das letzte Dashboard kann nicht gelöscht werden.",
           "The last dashboard cannot be deleted."
         )}
      else
        Ash.destroy!(dashboard, Tenancy.opts(actor))
        :ok
      end
    end
  end

  @doc "Marks a dashboard as the one used last (opened on every device next time)."
  @spec touch(Actor.t(), SalesDashboard.t()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def touch(actor, %SalesDashboard{} = dashboard), do: write(actor, dashboard, %{last_used_at: DateTime.utc_now()})

  @doc "Saves the filter params (URL params of `Sales.Filters`) into a dashboard; unchanged params are not written."
  @spec save_filters(Actor.t(), SalesDashboard.t(), map()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def save_filters(actor, %SalesDashboard{} = dashboard, params) when is_map(params) do
    clean = clean_filters(params)

    if clean == filters(dashboard),
      do: {:ok, dashboard},
      else: write(actor, dashboard, %{filters_json: Jason.encode!(clean)})
  end

  @doc "Saves a layout (normalised) into a dashboard; an unchanged layout is not written."
  @spec save_layout(Actor.t(), SalesDashboard.t(), term()) :: {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def save_layout(actor, %SalesDashboard{} = dashboard, layout) do
    json = DashboardLayout.encode(layout)

    if json == DashboardLayout.encode(layout(dashboard)),
      do: {:ok, dashboard},
      else: write(actor, dashboard, %{layout_json: json})
  end

  @doc "Publishes a copy of one of the actor's dashboards as a team template (admins)."
  @spec publish_template(Actor.t(), String.t(), String.t() | nil) ::
          {:ok, SalesDashboard.t()} | {:error, UserError.t()}
  def publish_template(%Actor{} = actor, id, name) do
    with true <- Actor.admin?(actor) || {:error, forbidden()},
         {:ok, dashboard} <- own(actor, id),
         :ok <- below_limit(length(templates(actor)), @max_templates, :templates),
         {:ok, name} <- name(name, dashboard.name),
         {:ok, template} <- insert(actor, nil, name, layout(dashboard), filters(dashboard), 0) do
      Audit.log(actor.tenant_id, "sales.dashboard_template_published",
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

      Audit.log(actor.tenant_id, "sales.dashboard_template_deleted",
        entity_type: "sales_dashboard",
        entity_id: template.id,
        actor: actor,
        detail: %{name: template.name}
      )

      :ok
    end
  end

  @doc "Localised name of a built-in preset."
  @spec preset_name(String.t(), String.t()) :: String.t()
  def preset_name("overview", "en"), do: "Overview"
  def preset_name("overview", _), do: "Überblick"
  def preset_name("revenue", "en"), do: "Revenue"
  def preset_name("revenue", _), do: "Umsatz"
  def preset_name("downloads", "en"), do: "Downloads"
  def preset_name("downloads", _), do: "Downloads"
  def preset_name(_key, "en"), do: "Dashboard"
  def preset_name(_key, _), do: "Dashboard"

  # ------------------------------------------------------------------------------------------------ internals

  defp source(_actor, _existing, :blank) do
    {:ok, {nil, DashboardLayout.default(), %{}}}
  end

  defp source(_actor, _existing, {:preset, key}) do
    case DashboardLayout.preset(key) do
      nil -> {:error, not_found()}
      preset -> {:ok, {preset_name(key, "de"), preset.layout, preset.filters}}
    end
  end

  defp source(_actor, existing, {:copy, id}) do
    case Enum.find(existing, &(&1.id == id)) do
      nil -> {:error, not_found()}
      dashboard -> {:ok, {copy_name(dashboard.name), layout(dashboard), filters(dashboard)}}
    end
  end

  defp source(actor, _existing, {:template, id}) do
    case Enum.find(templates(actor), &(&1.id == id)) do
      nil -> {:error, not_found()}
      template -> {:ok, {template.name, layout(template), filters(template)}}
    end
  end

  defp source(_actor, _existing, _from), do: {:error, not_found()}

  defp copy_name(name), do: String.slice(name <> " (2)", 0, @max_name)

  defp own(%Actor{} = actor, id) when is_binary(id) do
    case Enum.find(list(actor), &(&1.id == id)) do
      nil -> {:error, not_found()}
      dashboard -> {:ok, dashboard}
    end
  end

  defp own(_actor, _id), do: {:error, not_found()}

  defp insert(actor, user_id, name, layout, filters, position) do
    SalesDashboard
    |> Ash.Changeset.for_create(:create, %{
      user_id: user_id,
      name: name,
      position: position,
      layout_json: DashboardLayout.encode(layout),
      filters_json: Jason.encode!(clean_filters(filters)),
      last_used_at: if(user_id, do: DateTime.utc_now())
    })
    |> Ash.create(Tenancy.opts(actor))
    |> result()
  end

  defp write(actor, dashboard, attrs) do
    dashboard
    |> Ash.Changeset.for_update(:update, attrs)
    |> Ash.update(Tenancy.opts(actor))
    |> result()
  end

  defp result({:ok, row}), do: {:ok, row}
  defp result({:error, %Ash.Error.Forbidden{}}), do: {:error, forbidden()}

  defp result({:error, _error}) do
    {:error, UserError.new("Das Dashboard konnte nicht gespeichert werden.", "The dashboard could not be saved.")}
  end

  defp name(name, default) do
    name = name |> to_string() |> String.trim()
    name = if name == "", do: default || "", else: name

    cond do
      name == "" ->
        {:error, UserError.new("Bitte einen Namen eingeben.", "Please enter a name.")}

      String.length(name) > @max_name ->
        {:error,
         UserError.new(
           "Der Name darf höchstens #{@max_name} Zeichen lang sein.",
           "The name may be at most #{@max_name} characters long."
         )}

      true ->
        {:ok, name}
    end
  end

  defp below_limit(count, max, _kind) when count < max, do: :ok

  defp below_limit(_count, max, :personal) do
    {:error,
     UserError.new(
       "Es sind höchstens #{max} Dashboards möglich. Bitte zuerst eines löschen.",
       "At most #{max} dashboards are possible. Please delete one first."
     )}
  end

  defp below_limit(_count, max, :templates) do
    {:error,
     UserError.new(
       "Es sind höchstens #{max} Team-Vorlagen möglich. Bitte zuerst eine löschen.",
       "At most #{max} team templates are possible. Please delete one first."
     )}
  end

  defp not_found, do: UserError.new("Das Dashboard wurde nicht gefunden.", "The dashboard was not found.")

  defp forbidden do
    UserError.new(
      "Für diese Aktion fehlt die Berechtigung.",
      "You are not allowed to do this."
    )
  end

  defp decode_map(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decode_map(_), do: %{}

  defp clean_filters(params) do
    params
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
    |> Map.take(@filter_keys)
    |> Enum.flat_map(fn {key, value} ->
      case value do
        v when is_binary(v) and v != "" -> [{key, String.slice(String.trim(v), 0, 4000)}]
        v when is_integer(v) -> [{key, Integer.to_string(v)}]
        _ -> []
      end
    end)
    |> Map.new()
  end
end

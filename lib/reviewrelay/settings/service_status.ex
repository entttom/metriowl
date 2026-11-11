defmodule ReviewRelay.Settings.ServiceStatus do
  @moduledoc """
  Service-status sources (port of `src/lib/service-status.ts`). Providers: `statuspage` (Statuspage.io
  `/api/v2/incidents/unresolved.json`), `generic`, `apple` and `google` (JSON: an `incidents` array, a plain array
  of events or a single status object). Events are upserted by `(integration_id, external_id)`; unresolved events
  that no longer appear are resolved automatically.
  """

  require Ash.Query
  alias ReviewRelay.{Crypto, ExternalHTTP, Tenancy, UserError}
  alias ReviewRelay.Reviews.{App, Review}
  alias ReviewRelay.Settings.{ServiceStatusEvent, ServiceStatusIntegration}

  @providers ~w(generic statuspage apple google)

  def list(tenant_id) do
    ServiceStatusIntegration |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  Saves a source. `input`: `id`, `app_id`, `name`, `provider`, `url`, `auth` (blank keeps the stored value),
  `clear_auth` (removes it), `enabled`. An `id` that no longer exists is an error, not a new source.
  """
  def save(tenant_id, actor, input) do
    provider = to_string(input[:provider] || "generic")
    name = String.trim(to_string(input[:name] || ""))
    url = String.trim(to_string(input[:url] || ""))
    app_id = blank(input[:app_id])
    auth = blank(input[:auth])
    id = blank(input[:id])
    existing = if id, do: get(tenant_id, id)

    with :ok <-
           check(
             is_nil(id) or existing != nil,
             "Die Statusquelle wurde nicht gefunden.",
             "The status source was not found."
           ),
         :ok <- check(provider in @providers, "Unbekannter Anbieter.", "Unknown provider."),
         :ok <- check(name != "" and url != "", "Name und URL sind erforderlich.", "Name and URL are required."),
         {:ok, _} <- ExternalHTTP.validate_external_http_url(url, "Service-Status-URL"),
         :ok <-
           check(
             is_nil(app_id) or app_exists?(tenant_id, app_id),
             "Die ausgewählte App existiert nicht mehr.",
             "The selected app no longer exists."
           ) do
      attrs = %{app_id: app_id, name: name, provider: provider, url: url, enabled: input[:enabled] != false}

      attrs =
        cond do
          auth -> Map.put(attrs, :auth_encrypted, Crypto.encrypt_secret(tenant_id, auth))
          input[:clear_auth] == true -> Map.put(attrs, :auth_encrypted, nil)
          true -> attrs
        end

      opts = Tenancy.opts(actor)

      result =
        if existing,
          do: existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts),
          else: ServiceStatusIntegration |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(opts)

      with {:ok, row} <- result do
        ReviewRelay.Audit.log(tenant_id, "operations.service_status_saved",
          entity_type: "service_status_integration",
          entity_id: row.id,
          actor: actor
        )

        {:ok, row.id}
      end
    end
  end

  @doc """
  Deletes a status source together with the incidents it reported (they exist only as long as their source).
  Returns `{:ok, name}` or `{:error, %UserError{}}`.
  """
  def delete(tenant_id, actor, id) do
    case get(tenant_id, to_string(id)) do
      nil ->
        {:error, UserError.new("Die Statusquelle wurde nicht gefunden.", "The status source was not found.")}

      row ->
        with :ok <- Ash.destroy(row, Tenancy.opts(actor)) do
          ReviewRelay.Audit.log(tenant_id, "operations.service_status_deleted",
            entity_type: "service_status_integration",
            entity_id: row.id,
            actor: actor,
            detail: %{name: row.name}
          )

          {:ok, row.name}
        end
    end
  end

  @doc "Syncs every enabled source. Returns `%{checked, active, failed}`."
  def sync(tenant_id) do
    ServiceStatusIntegration
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.reduce(%{checked: 0, active: 0, failed: 0}, fn integration, acc ->
      case fetch(tenant_id, integration) do
        {:ok, count} -> %{acc | checked: acc.checked + 1, active: acc.active + count}
        {:error, _} -> %{acc | failed: acc.failed + 1}
      end
    end)
  end

  defp fetch(tenant_id, integration) do
    url =
      if integration.provider == "statuspage" and not String.contains?(integration.url, "/api/v2/"),
        do: String.trim_trailing(integration.url, "/") <> "/api/v2/incidents/unresolved.json",
        else: integration.url

    headers =
      case Crypto.decrypt_secret_or_nil(tenant_id, integration.auth_encrypted) do
        nil -> [{"accept", "application/json"}]
        auth -> [{"accept", "application/json"}, {"authorization", auth_header(auth)}]
      end

    with {:ok, %{status: status} = response} <-
           ExternalHTTP.request(:get, url, headers: headers, label: "Service-Status-URL"),
         :ok <- ok_status(integration, response, status),
         {:ok, data} <- ExternalHTTP.json(response, "Service status response") do
      events = parse(integration, data, url)
      Enum.each(events, &upsert(tenant_id, integration, &1))
      resolve_missing(tenant_id, integration, MapSet.new(events, & &1.external_id))
      {:ok, length(events)}
    end
  end

  defp ok_status(_i, _response, status) when status in 200..299, do: :ok

  defp ok_status(i, response, status) do
    text = "#{i.name} status #{status}: " <> ExternalHTTP.upstream_error_detail(response)
    {:error, UserError.new(text, text)}
  end

  @doc "Parses a status response into events (`%{external_id, state, title, detail, started_at, resolved_at, source_url}`)."
  def parse(_integration, %{"incidents" => incidents}, url) when is_list(incidents) do
    incidents
    |> Enum.take(500)
    |> Enum.map(fn x ->
      %{
        external_id: id_of([x["id"], x["name"]]),
        state: to_string(x["status"] || x["impact"] || "active"),
        title: to_string(x["name"] || x["title"] || "Service incident"),
        detail: nonblank(get_in(x, ["incident_updates", Access.at(0), "body"]) || x["description"]),
        started_at: x["started_at"] || x["created_at"],
        resolved_at: x["resolved_at"],
        source_url: x["shortlink"] || x["url"] || url
      }
    end)
  end

  def parse(_integration, data, url) when is_list(data) do
    data
    |> Enum.take(500)
    |> Enum.filter(&is_map/1)
    |> Enum.map(fn x ->
      %{
        external_id: id_of([x["id"], x["key"], x["name"]]),
        state: to_string(x["state"] || x["status"] || "active"),
        title: to_string(x["title"] || x["name"] || "Service incident"),
        detail: nonblank(x["detail"] || x["description"]),
        started_at: x["startedAt"] || x["started_at"],
        resolved_at: x["resolvedAt"] || x["resolved_at"],
        source_url: x["url"] || url
      }
    end)
  end

  def parse(integration, %{} = data, url) do
    status = data["status"]
    indicator = if is_map(status), do: status["indicator"], else: status
    state = to_string(data["state"] || indicator || "operational")

    if Regex.match?(~r/operational|none|ok|healthy/i, state) do
      []
    else
      description = if is_map(status), do: status["description"]

      [
        %{
          external_id: String.slice(to_string(data["id"] || "status-#{integration.id}"), 0, 500),
          state: state,
          title: to_string(data["title"] || description || "#{integration.name}: #{state}"),
          detail: nonblank(data["detail"] || data["description"]),
          started_at: data["startedAt"],
          resolved_at: nil,
          source_url: url
        }
      ]
    end
  end

  def parse(_integration, _data, _url), do: []

  defp upsert(tenant_id, integration, event) do
    opts = Tenancy.system_opts(tenant_id)
    external_id = String.slice(event.external_id, 0, 500)

    attrs = %{
      state: event.state |> to_string() |> String.slice(0, 100),
      title: event.title |> to_string() |> String.slice(0, 1000),
      detail: event.detail && String.slice(to_string(event.detail), 0, 10_000),
      started_at: datetime(event.started_at),
      resolved_at: datetime(event.resolved_at),
      source_url: http_url(event.source_url)
    }

    ServiceStatusEvent
    |> Ash.Query.filter(integration_id == ^integration.id and external_id == ^external_id)
    |> Ash.read_one!(opts)
    |> case do
      nil ->
        ServiceStatusEvent
        |> Ash.Changeset.for_create(
          :create,
          Map.merge(attrs, %{integration_id: integration.id, external_id: external_id})
        )
        |> Ash.create!(opts)

      existing ->
        existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(opts)
    end
  end

  defp resolve_missing(tenant_id, integration, seen) do
    opts = Tenancy.system_opts(tenant_id)
    now = DateTime.utc_now()

    ServiceStatusEvent
    |> Ash.Query.filter(integration_id == ^integration.id and is_nil(resolved_at))
    |> Ash.read!(opts)
    |> Enum.reject(&(is_nil(&1.external_id) or MapSet.member?(seen, &1.external_id)))
    |> Enum.each(fn event ->
      event |> Ash.Changeset.for_update(:update, %{state: "resolved", resolved_at: now}) |> Ash.update!(opts)
    end)
  end

  @doc "Unresolved events (optionally for an app: events of global sources plus the app's sources), max. 100."
  def active_events(tenant_id, app_id \\ nil) do
    opts = Tenancy.system_opts(tenant_id)
    integrations = list(tenant_id) |> Map.new(&{&1.id, &1})

    ids =
      for {id, i} <- integrations, is_nil(app_id) or is_nil(i.app_id) or i.app_id == app_id, do: id

    ServiceStatusEvent
    |> Ash.Query.filter(is_nil(resolved_at) and integration_id in ^ids)
    |> Ash.Query.sort(updated_at: :desc)
    |> Ash.Query.limit(100)
    |> Ash.read!(opts)
    |> Enum.map(fn e ->
      i = Map.fetch!(integrations, e.integration_id)
      e |> Map.from_struct() |> Map.merge(%{integration_name: i.name, app_id: i.app_id})
    end)
  end

  def events_for_review(tenant_id, review_id) do
    case Ash.get(Review, review_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %Review{app_id: app_id}} -> active_events(tenant_id, app_id)
      _ -> []
    end
  end

  defp get(tenant_id, id) do
    case Ash.get(ServiceStatusIntegration, id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  defp app_exists?(tenant_id, app_id),
    do: match?({:ok, %App{}}, Ash.get(App, app_id, Tenancy.system_opts(tenant_id, not_found_error?: false)))

  defp id_of(candidates) do
    candidates
    |> Enum.find(&(&1 not in [nil, ""]))
    |> Kernel.||(Ash.UUID.generate())
    |> to_string()
    |> String.slice(0, 500)
  end

  defp nonblank(nil), do: nil
  defp nonblank(""), do: nil
  defp nonblank(value), do: to_string(value)

  defp http_url(value) when is_binary(value) do
    if Regex.match?(~r/^https?:\/\//i, value), do: String.slice(value, 0, 2048)
  end

  defp http_url(_), do: nil

  defp datetime(nil), do: nil

  defp datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp datetime(_), do: nil

  defp auth_header(value) do
    if Regex.match?(~r/^(Bearer|Basic|token)\s/i, value), do: value, else: "Bearer " <> value
  end

  defp check(true, _de, _en), do: :ok
  defp check(_, de, en), do: {:error, UserError.new(de, en)}

  defp blank(nil), do: nil

  defp blank(value) do
    case String.trim(to_string(value)) do
      "" -> nil
      v -> v
    end
  end
end

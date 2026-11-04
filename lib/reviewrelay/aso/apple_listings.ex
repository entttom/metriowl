defmodule ReviewRelay.ASO.AppleListings do
  @moduledoc """
  Reads the App Store listing texts of one app from App Store Connect. **Owner: ASO agent (4). Read only: every
  request is a `GET`** (through `ReviewRelay.Reviews.AppStore.request/4`, which signs the token and refuses links to
  other hosts).

  Requests:

  * `GET /v1/apps/{id}/appInfos?include=appInfoLocalizations` – `name` and `subtitle` per locale
  * `GET /v1/apps/{id}/appStoreVersions?filter[platform]=IOS` – to pick the version
  * `GET /v1/appStoreVersions/{id}/appStoreVersionLocalizations` – `description`, `keywords`, `promotionalText`,
    `whatsNew`, `marketingUrl`, `supportUrl` per locale (pagination links are followed, at most 10 pages)

  **Version choice:** the live version (`READY_FOR_SALE`) is what customers see and is preferred; without a live
  version the newest editable one (prepare for submission, in review, rejected, pending release) is used, else the
  newest version. The app info of the same kind (live or editable) is used for name and subtitle. `version_label`
  records which version and state were read (`"1.4.2 (READY_FOR_SALE)"`).

  Results: `{:ok, [%{locale, fields, version_label}]}` or `{:error, kind, text}` with `kind` one of `:forbidden`,
  `:unauthorized`, `:not_found`, `:rate_limited`, `:other` (the text is Apple's sanitised status line).
  """

  alias ReviewRelay.Reviews.AppStore

  @live_states ~w(READY_FOR_SALE READY_FOR_DISTRIBUTION)
  @editable_states ~w(PREPARE_FOR_SUBMISSION DEVELOPER_REJECTED REJECTED METADATA_REJECTED WAITING_FOR_REVIEW IN_REVIEW
                      PENDING_DEVELOPER_RELEASE PENDING_APPLE_RELEASE READY_FOR_REVIEW)
  @max_pages 10

  @type result ::
          {:ok, [%{locale: String.t(), fields: map(), version_label: String.t() | nil}]} | {:error, atom(), String.t()}

  @doc "Reads the listing of `app` (an app with `apple_id`) with the connection."
  @spec fetch(String.t(), struct(), map()) :: result()
  def fetch(tenant_id, connection, %{apple_id: apple_id}) do
    id = URI.encode_www_form(apple_id)

    with {:ok, version, versions_state} <- pick_version(tenant_id, connection, id),
         {:ok, info_localizations} <-
           app_info_localizations(tenant_id, connection, id, is_nil(version) or live?(versions_state)),
         {:ok, version_localizations} <- version_localizations(tenant_id, connection, version) do
      {:ok, merge(info_localizations, version_localizations, label(version, versions_state))}
    end
  end

  # ------------------------------------------------------------------------------------------------ versions

  defp pick_version(tenant_id, connection, id) do
    with {:ok, versions} <-
           pages(
             tenant_id,
             connection,
             "/v1/apps/#{id}/appStoreVersions?" <> query(%{"filter[platform]" => "IOS", "limit" => "50"})
           ),
         {:ok, versions} <- non_ios_fallback(versions.data, tenant_id, connection, id) do
      case choose(versions) do
        nil -> {:ok, nil, nil}
        version -> {:ok, version, state(version)}
      end
    end
  end

  defp non_ios_fallback([], tenant_id, connection, id) do
    with {:ok, all} <- pages(tenant_id, connection, "/v1/apps/#{id}/appStoreVersions?" <> query(%{"limit" => "50"})) do
      {:ok, all.data}
    end
  end

  defp non_ios_fallback(data, _tenant_id, _connection, _id), do: {:ok, data}

  defp choose(versions) do
    newest = fn list -> Enum.max_by(list, &(get_in(&1, ["attributes", "createdDate"]) || ""), fn -> nil end) end

    newest.(Enum.filter(versions, &(state(&1) in @live_states))) ||
      newest.(Enum.filter(versions, &(state(&1) in @editable_states))) ||
      newest.(versions)
  end

  defp state(version),
    do: get_in(version, ["attributes", "appStoreState"]) || get_in(version, ["attributes", "appVersionState"])

  defp live?(state), do: state in @live_states

  defp label(nil, _state), do: nil

  defp label(version, state) do
    string = get_in(version, ["attributes", "versionString"])
    [string, state && "(#{state})"] |> Enum.reject(&is_nil/1) |> Enum.join(" ") |> String.slice(0, 80)
  end

  # ------------------------------------------------------------------------------------------------ localizations

  defp app_info_localizations(tenant_id, connection, id, prefer_live?) do
    path = "/v1/apps/#{id}/appInfos?" <> query(%{"include" => "appInfoLocalizations", "limit" => "10"})

    with {:ok, %{data: infos, included: included}} <- pages(tenant_id, connection, path) do
      case choose_info(infos, prefer_live?) do
        nil -> {:ok, []}
        info -> info_localizations(tenant_id, connection, info, included)
      end
    end
  end

  defp choose_info(infos, prefer_live?) do
    live = Enum.find(infos, &(info_state(&1) in @live_states))
    other = Enum.find(infos, &(info_state(&1) not in @live_states))
    if prefer_live?, do: live || other, else: other || live
  end

  defp info_state(info), do: get_in(info, ["attributes", "appStoreState"]) || get_in(info, ["attributes", "state"])

  defp info_localizations(tenant_id, connection, info, included) do
    ids = for %{"id" => id} <- get_in(info, ["relationships", "appInfoLocalizations", "data"]) || [], do: id
    found = Enum.filter(included, &(&1["type"] == "appInfoLocalizations" and &1["id"] in ids))

    if length(found) >= length(ids) do
      {:ok, found}
    else
      # the include is capped per resource; read the complete list from its own endpoint
      path = "/v1/appInfos/#{URI.encode_www_form(info["id"])}/appInfoLocalizations?" <> query(%{"limit" => "200"})

      with {:ok, %{data: data}} <- pages(tenant_id, connection, path), do: {:ok, data}
    end
  end

  defp version_localizations(_tenant_id, _connection, nil), do: {:ok, []}

  defp version_localizations(tenant_id, connection, version) do
    path =
      "/v1/appStoreVersions/#{URI.encode_www_form(version["id"])}/appStoreVersionLocalizations?" <>
        query(%{"limit" => "200"})

    with {:ok, %{data: data}} <- pages(tenant_id, connection, path), do: {:ok, data}
  end

  defp merge(info_localizations, version_localizations, label) do
    info = Map.new(info_localizations, &{locale(&1), &1["attributes"] || %{}})
    versions = Map.new(version_localizations, &{locale(&1), &1["attributes"] || %{}})

    (Map.keys(info) ++ Map.keys(versions))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn locale ->
      i = Map.get(info, locale, %{})
      v = Map.get(versions, locale, %{})

      %{
        locale: locale,
        version_label: label,
        fields: %{
          "name" => i["name"],
          "subtitle" => i["subtitle"],
          "description" => v["description"],
          "keywords" => v["keywords"],
          "promotional_text" => v["promotionalText"],
          "whats_new" => v["whatsNew"],
          "marketing_url" => v["marketingUrl"],
          "support_url" => v["supportUrl"]
        }
      }
    end)
  end

  defp locale(resource), do: get_in(resource, ["attributes", "locale"])

  # ------------------------------------------------------------------------------------------------ HTTP

  defp query(params), do: URI.encode_query(params)

  # GET all pages of a collection; returns the concatenated `data` and `included`.
  defp pages(tenant_id, connection, path), do: pages(tenant_id, connection, path, %{data: [], included: []}, 1)

  defp pages(tenant_id, connection, path, acc, page) do
    case AppStore.request(tenant_id, connection, path) do
      {:ok, %{} = body} ->
        acc = %{data: acc.data ++ List.wrap(body["data"]), included: acc.included ++ List.wrap(body["included"])}

        case get_in(body, ["links", "next"]) do
          next when is_binary(next) and next != "" and page < @max_pages ->
            pages(tenant_id, connection, next, acc, page + 1)

          _ ->
            {:ok, acc}
        end

      {:ok, _other} ->
        {:ok, acc}

      {:error, message} ->
        text = AppStore.error_text(message)
        {:error, classify(text), text}
    end
  end

  @doc false
  def classify(text) do
    cond do
      String.contains?(text, "App Store Connect 403") -> :forbidden
      String.contains?(text, "App Store Connect 401") -> :unauthorized
      String.contains?(text, "App Store Connect 404") -> :not_found
      String.contains?(text, "App Store Connect 429") -> :rate_limited
      true -> :other
    end
  end
end

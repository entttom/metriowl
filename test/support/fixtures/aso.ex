defmodule ReviewRelay.ASOFakeAI do
  @moduledoc """
  Stand-in for `ReviewRelay.AI.OpenAI` in ASO tests (installed through `ReviewRelay.ASOFixtures.install_ai/1`). It
  records every call as `{:ai_call, operation, params, opts}` in the test process and answers with what the test
  configured: a JSON/text string, `{:error, %UserError{}}` or a function of the params.
  """

  def configured?(_tenant_id), do: Process.get(:aso_ai_configured, true)

  def respond(_tenant_id, operation, params, opts) do
    send(self(), {:ai_call, operation, params, opts})

    case Process.get(:aso_ai_answer) do
      {:error, _} = error -> error
      fun when is_function(fun, 1) -> fun.(params)
      text when is_binary(text) -> {:ok, %{text: text, model: "fake-model", usage: %{}}}
    end
  end
end

defmodule ReviewRelay.ASOFakeMetrics do
  @moduledoc """
  Stand-in for `ReviewRelay.Sales.Metrics.funnel/2` in conversion tests: daily series from a function installed in the
  test process (`Process.put(:aso_funnel, fn from, to -> %{page_views: n, ...} end)`).
  """

  alias ReviewRelay.Sales.Availability

  def funnel(_actor, filters) do
    send(self(), {:funnel_call, filters.from, filters.to})
    daily = Process.get(:aso_funnel_daily)
    countries = Process.get(:aso_funnel_countries, fn _from, _to -> [] end)

    series =
      if daily do
        for day <- Date.range(filters.from, filters.to) do
          values = daily.(day)

          %{
            date: day,
            period_end: day,
            days: 1,
            partial: false,
            complete: true,
            impressions: values.impressions,
            page_views: values.page_views,
            first_downloads: values.first_downloads,
            redownloads: 0,
            view_rate: ratio(values.page_views, values.impressions),
            download_rate: ratio(values.first_downloads, values.page_views)
          }
        end
      else
        []
      end

    sum = fn key -> if series == [], do: nil, else: series |> Enum.map(&Map.get(&1, key)) |> Enum.sum() end
    impressions = sum.(:impressions)
    page_views = sum.(:page_views)
    downloads = sum.(:first_downloads)

    %{
      filters: filters,
      impressions: impressions,
      page_views: page_views,
      first_downloads: downloads,
      redownloads: nil,
      downloads: downloads,
      conversion: %{
        view_rate: ratio(page_views, impressions),
        download_rate: ratio(downloads, page_views),
        formulas: %{view_rate: %{de: "", en: ""}, download_rate: %{de: "", en: ""}},
        previous: nil,
        note: nil
      },
      series: series,
      by_country: countries.(filters.from, filters.to),
      availability:
        if(series == [], do: Availability.no_source(), else: %{Availability.no_source() | status: :ok, source_count: 1})
    }
  end

  defp ratio(_a, b) when b in [nil, 0], do: nil
  defp ratio(nil, _b), do: nil
  defp ratio(a, b), do: a / b
end

defmodule ReviewRelay.ASOFixtures do
  @moduledoc "Test helpers of the ASO area: store API stubs (Apple, Google Play), the fake AI and reviews."

  import ExUnit.Callbacks, only: [on_exit: 1]

  alias ReviewRelay.{Fixtures, ReviewsFixtures}

  # ------------------------------------------------------------------------------------------------ HTTP

  def json(conn, status, body) do
    conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(body))
  end

  @doc """
  Apple Connect stub. Records `{:request, method, path}` messages in `test_pid`. `state` is a map with the responses:
  `:versions` (list of version resources), `:info_localizations`, `:version_localizations` (list per version id or a
  list), `:status` (`403` makes every request fail), `:pages` (number of pages for the version localizations).
  """
  def stub_apple(apple_id, state, test_pid \\ self()) do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      send(test_pid, {:request, conn.method, conn.request_path})
      state = if is_function(state, 0), do: state.(), else: state

      cond do
        state[:status] in [401, 403, 404, 429, 500] ->
          json(conn, state[:status], %{errors: [%{code: "FORBIDDEN_ERROR", detail: "This request is forbidden"}]})

        conn.method != "GET" ->
          json(conn, 405, %{errors: []})

        conn.request_path == "/v1/apps/#{apple_id}/appInfos" ->
          json(conn, 200, %{
            data: state.infos,
            included: state.info_localizations
          })

        conn.request_path == "/v1/apps/#{apple_id}/appStoreVersions" ->
          json(conn, 200, %{data: state.versions})

        String.starts_with?(conn.request_path, "/v1/appStoreVersions/") ->
          version_localizations(conn, state)

        true ->
          json(conn, 404, %{errors: [%{detail: "not found"}]})
      end
    end)
  end

  defp version_localizations(conn, state) do
    version_id = conn.request_path |> String.split("/") |> Enum.at(3)
    all = Map.get(state.version_localizations, version_id, [])

    paginate? = length(all) > 1 and Map.get(state, :paginate) == true

    case conn.query_params["cursor"] do
      nil when paginate? ->
        [first | _] = all
        next = "https://api.appstoreconnect.apple.com#{conn.request_path}?cursor=2&limit=200"
        json(conn, 200, %{data: [first], links: %{next: next}})

      "2" ->
        json(conn, 200, %{data: Enum.drop(all, 1), links: %{}})

      _ ->
        json(conn, 200, %{data: all, links: %{}})
    end
  end

  def info(id, state, localization_ids) do
    %{
      "id" => id,
      "type" => "appInfos",
      "attributes" => %{"appStoreState" => state},
      "relationships" => %{
        "appInfoLocalizations" => %{
          "data" => Enum.map(localization_ids, &%{"type" => "appInfoLocalizations", "id" => &1})
        }
      }
    }
  end

  def info_localization(id, locale, name, subtitle) do
    %{
      "id" => id,
      "type" => "appInfoLocalizations",
      "attributes" => %{"locale" => locale, "name" => name, "subtitle" => subtitle}
    }
  end

  def version(id, string, state, created) do
    %{
      "id" => id,
      "type" => "appStoreVersions",
      "attributes" => %{
        "versionString" => string,
        "appStoreState" => state,
        "platform" => "IOS",
        "createdDate" => created
      }
    }
  end

  def version_localization(id, locale, attrs) do
    %{"id" => id, "type" => "appStoreVersionLocalizations", "attributes" => Map.put(attrs, "locale", locale)}
  end

  @doc """
  Google Play stub: OAuth token, `edits.insert`, `edits.listings.list`, `edits.delete`. Records
  `{:request, method, path}`. `listings` is the list for the listings call; `listings_status` makes that call fail.
  """
  def stub_google(package, listings, opts \\ [], test_pid \\ self()) do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      base = "/androidpublisher/v3/applications/#{package}/edits"

      if conn.host == "oauth2.googleapis.com" do
        json(conn, 200, %{access_token: "tok", expires_in: 3600})
      else
        send(test_pid, {:request, conn.method, conn.request_path})
        google_response(conn, base, listings, opts)
      end
    end)
  end

  defp google_response(conn, base, listings, opts) do
    cond do
      opts[:insert_status] && conn.method == "POST" ->
        json(conn, opts[:insert_status], %{
          error: %{status: "PERMISSION_DENIED", message: "The caller does not have permission"}
        })

      conn.method == "POST" and conn.request_path == base ->
        json(conn, 200, %{id: "edit-1", expiryTimeSeconds: "9999999999"})

      conn.method == "GET" and conn.request_path == base <> "/edit-1/listings" ->
        if opts[:listings_status],
          do: json(conn, opts[:listings_status], %{error: %{status: "INTERNAL", message: "boom"}}),
          else: json(conn, 200, %{kind: "androidpublisher#listingsListResponse", listings: listings})

      conn.method == "DELETE" and conn.request_path == base <> "/edit-1" ->
        Plug.Conn.send_resp(conn, 204, "")

      true ->
        json(conn, 404, %{error: %{message: "not found"}})
    end
  end

  @doc "Collects all `{:request, method, path}` messages sent to the test process so far."
  def requests(acc \\ []) do
    receive do
      {:request, method, path} -> requests([{method, path} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # ------------------------------------------------------------------------------------------------ AI

  @doc "Installs `ReviewRelay.ASOFakeAI` for the current test; `answer` is a string, `{:error, e}` or a function."
  def install_ai(answer) do
    previous = Application.get_env(:reviewrelay, :aso_ai_client)
    Application.put_env(:reviewrelay, :aso_ai_client, ReviewRelay.ASOFakeAI)
    Process.put(:aso_ai_answer, answer)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:reviewrelay, :aso_ai_client, previous),
        else: Application.delete_env(:reviewrelay, :aso_ai_client)
    end)
  end

  @doc "Switches demo mode on for the current test."
  def enable_demo do
    previous = Application.get_env(:reviewrelay, :demo_mode)
    Application.put_env(:reviewrelay, :demo_mode, true)
    on_exit(fn -> Application.put_env(:reviewrelay, :demo_mode, previous) end)
  end

  # ------------------------------------------------------------------------------------------------ data

  @doc "An App Store app with connection (see `ReviewsFixtures.apple_app_fixture/2`)."
  def apple_app(tenant, attrs \\ %{}), do: ReviewsFixtures.apple_app_fixture(tenant, attrs)

  @doc "An app with an enabled Google Play connection and package name."
  def google_app(tenant, attrs \\ %{}) do
    connection = ReviewsFixtures.google_connection_fixture(tenant)
    n = Fixtures.unique()

    Fixtures.app_fixture(
      tenant,
      Map.merge(
        %{
          google_play_connection_id: connection.id,
          google_package_name: "com.example.aso#{n}",
          google_play_enabled: true
        },
        Map.new(attrs)
      )
    )
  end

  @doc "Reviews of an app: `[{rating, language, title, body}]`."
  def reviews(tenant, app, entries) do
    for {rating, language, title, body} <- entries do
      Fixtures.review_fixture(tenant, app, %{rating: rating, detected_language: language, title: title, body: body})
    end
  end
end

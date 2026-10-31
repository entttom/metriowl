defmodule ReviewRelayWeb.API.V1.ReviewsController do
  @moduledoc """
  `GET /api/v1/reviews` (scope `reviews:read`). Query: `limit` (default 50, 1..200), `before` (cursor
  `"<createdAt>|<id>"` as emitted in `nextBefore`, or a bare timestamp), `appId`, `source`. Ordered by
  `COALESCE(apple_created_at, created_at) DESC, id DESC`; app access is filtered in the query, so restricted users
  get full pages. `nextBefore` is set only when the page is full.
  """
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  alias ReviewRelay.Public.API

  @scope "reviews:read"

  def index(conn, params) do
    case authenticate(conn, @scope) do
      {:ok, actor} ->
        page =
          API.reviews_page(actor,
            limit: limit(params["limit"]),
            before: blank(params["before"]),
            app_id: blank(params["appId"]),
            source: blank(params["source"])
          )

        json_resp(conn, 200, page)

      :error ->
        unauthorized(conn, @scope)
    end
  end

  defp limit(value) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {n, ""} -> n |> trunc() |> max(1) |> min(200)
      _ -> 50
    end
  end

  defp limit(_), do: 50

  defp blank(value) when is_binary(value) and value != "", do: value
  defp blank(_), do: nil
end

defmodule ReviewRelayWeb.API.V1.AnalyticsController do
  @moduledoc "`GET /api/v1/analytics` (scope `analytics:read`): review aggregates per accessible app."
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  alias ReviewRelay.Public.API

  @scope "analytics:read"

  def index(conn, _params) do
    case authenticate(conn, @scope) do
      {:ok, actor} -> json_resp(conn, 200, %{data: API.analytics(actor)})
      :error -> unauthorized(conn, @scope)
    end
  end
end

defmodule ReviewRelayWeb.API.V1.IncidentsController do
  @moduledoc "`GET /api/v1/incidents` (scope `incidents:read`): incidents of accessible apps, at most 500."
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  alias ReviewRelay.Public.API

  @scope "incidents:read"

  def index(conn, _params) do
    case authenticate(conn, @scope) do
      {:ok, actor} -> json_resp(conn, 200, %{data: API.incidents(actor)})
      :error -> unauthorized(conn, @scope)
    end
  end
end

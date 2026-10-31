defmodule ReviewRelayWeb.Public.EvidenceShareController do
  @moduledoc """
  Public, read-only evidence-pack page `/share/evidence/:tenant/:token` (port of the Node.js route).

  * GET shows the pack or the password form; POST (`password`, request ≤ 4096 bytes) checks the password
  * 404 for invalid, expired or revoked links, 403 for a wrong password, 429 with `Retry-After` when the
    per-client or per-share limit is reached, 413 for oversized requests
  * every answer: `noindex, nofollow` (meta + `X-Robots-Tag`), `Referrer-Policy: no-referrer`, no-store
  * language: `reviewrelay_locale` cookie, else Accept-Language
  * `/share/evidence/:tenant` (no token) is a plain-text 404

  The page is a standalone document (`ReviewRelayWeb.Public.EvidenceShareHTML`, no app layout), like the original. The
  form carries Phoenix's CSRF token because the route lives in the `:browser` pipeline.
  """
  use ReviewRelayWeb, :controller

  alias ReviewRelay.Public.EvidenceSharing

  def missing_token(conn, _params) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("x-robots-tag", "noindex, nofollow")
    |> put_resp_content_type("text/plain")
    |> send_resp(404, "Evidence share link is invalid. A tenant-scoped link is required.")
  end

  def show(conn, %{"tenant" => slug, "token" => token}) do
    lang = lang_of(conn)

    with_locale(lang, fn ->
      if String.length(token) > 256,
        do: page(conn, lang, :invalid, 404),
        else: inside_tenant(conn, lang, slug, &render_share(&1, &2, lang, token, nil))
    end)
  end

  def unlock(conn, %{"tenant" => slug, "token" => token} = params) do
    lang = lang_of(conn)

    with_locale(lang, fn ->
      cond do
        String.length(token) > 256 ->
          page(conn, lang, :invalid, 404)

        ReviewRelayWeb.Public.APIHelpers.content_length(conn) > 4096 ->
          page(conn, lang, :too_large, 413)

        not is_nil(params["password"]) and not is_binary(params["password"]) ->
          page(conn, lang, :bad_request, 413)

        true ->
          inside_tenant(conn, lang, slug, &render_share(&1, &2, lang, token, params["password"] || ""))
      end
    end)
  end

  defp inside_tenant(conn, lang, slug, fun) do
    with true <- String.length(slug) <= 50,
         {:ok, %{enabled: true, id: tenant_id}} <- ReviewRelay.Tenants.get_by_slug(slug) do
      fun.(conn, tenant_id)
    else
      _ -> page(conn, lang, :invalid, 404)
    end
  end

  defp render_share(conn, tenant_id, lang, token, password) do
    case EvidenceSharing.resolve(tenant_id, token, password, ReviewRelay.Auth.ClientIP.from_conn(conn)) do
      %{status: :invalid} ->
        page(conn, lang, :invalid, 404)

      %{status: :rate_limited} = result ->
        retry = max(1, result[:retry_after_seconds] || 60)

        conn
        |> put_resp_header("retry-after", Integer.to_string(retry))
        |> page(lang, :rate_limited, 429, title: title(result), retry: retry)

      %{status: status} = result when status in [:password_required, :password_invalid] ->
        page(conn, lang, :password, if(status == :password_invalid, do: 403, else: 200),
          title: title(result),
          password_invalid: status == :password_invalid,
          csrf_token: Plug.CSRFProtection.get_csrf_token()
        )

      %{status: :ok} = result ->
        page(conn, lang, :pack, 200, title: title(result), body: result.body, expires_at: result.expires_at)
    end
  end

  defp title(result), do: if(result[:title] in [nil, ""], do: "Evidence Pack", else: result.title)

  defp page(conn, lang, view, status, assigns \\ []) do
    defaults = [
      lang: lang,
      view: view,
      title: "Evidence Pack",
      retry: nil,
      password_invalid: false,
      csrf_token: nil,
      body: nil,
      expires_at: nil
    ]

    assigns = Keyword.merge(defaults, assigns)

    conn
    |> put_resp_header("cache-control", "no-store, max-age=0")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("x-robots-tag", "noindex, nofollow")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_root_layout(false)
    |> put_layout(false)
    |> put_view(html: ReviewRelayWeb.Public.EvidenceShareHTML)
    |> put_status(status)
    |> render(:page, assigns)
  end

  defp lang_of(conn) do
    conn = fetch_cookies(conn)

    case conn.cookies["reviewrelay_locale"] do
      lang when lang in ["de", "en"] ->
        lang

      _ ->
        accept = conn |> get_req_header("accept-language") |> List.first("") |> String.downcase() |> String.trim()
        if String.starts_with?(accept, "de"), do: "de", else: "en"
    end
  end

  defp with_locale(lang, fun), do: Gettext.with_locale(ReviewRelayWeb.Gettext, lang, fun)
end

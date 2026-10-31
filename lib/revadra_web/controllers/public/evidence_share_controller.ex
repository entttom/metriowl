defmodule RevadraWeb.Public.EvidenceShareController do
  @moduledoc """
  Public, read-only evidence-pack page `/share/evidence/:tenant/:token` (port of the Node.js route).

  * GET shows the pack or the password form; POST (`password`, request ≤ 4096 bytes) checks the password
  * 404 for invalid, expired or revoked links, 403 for a wrong password, 429 with `Retry-After` when the
    per-client or per-share limit is reached, 413 for oversized requests
  * every answer: `noindex, nofollow` (meta + `X-Robots-Tag`), `Referrer-Policy: no-referrer`, no-store
  * language: `revadra_locale` cookie, else Accept-Language
  * `/share/evidence/:tenant` (no token) is a plain-text 404

  The page is self-contained HTML with its own small stylesheet (no app layout), like the original. The form
  carries Phoenix's CSRF token because the route lives in the `:browser` pipeline.
  """
  use RevadraWeb, :controller

  alias Revadra.Public.EvidenceSharing

  @style """
  :root{color-scheme:light dark;--bg:#f6f7f9;--panel:#fff;--line:#dfe3e8;--text:#14181f;--muted:#5d6673;--code:#f1f3f6;--accent:#3b5bdb;--on-accent:#fff;--bad:#c92a2a}
  @media(prefers-color-scheme:dark){:root{--bg:#0d1014;--panel:#151a20;--line:#2a313a;--text:#eef1f4;--muted:#9aa4b1;--code:#1b2128;--accent:#8ea6ff;--on-accent:#0b1020;--bad:#ff8787}}
  *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.55 system-ui,-apple-system,"Segoe UI",sans-serif}
  main{max-width:960px;margin:0 auto;padding:32px 16px 48px}h1{margin:0 0 6px;font-size:24px;line-height:1.25;letter-spacing:-.01em}h2{margin:0 0 10px;font-size:16px}
  .meta{margin:0 0 20px;color:var(--muted);font-size:13px}.card{margin:14px 0;padding:18px;border:1px solid var(--line);border-radius:12px;background:var(--panel)}
  pre{margin:0;padding:14px;border-radius:8px;background:var(--code);white-space:pre-wrap;overflow-wrap:anywhere;overflow:auto;font:12.5px/1.5 ui-monospace,Menlo,Consolas,monospace;max-height:70vh}
  .review+.review{margin-top:14px;padding-top:14px;border-top:1px solid var(--line)}.review p{margin:4px 0 0}
  form{display:grid;gap:10px;max-width:360px}label{display:grid;gap:6px;font-weight:600;font-size:13px}
  input{font:inherit;padding:10px 12px;border:1px solid var(--line);border-radius:8px;background:var(--panel);color:var(--text)}input:focus{outline:2px solid var(--accent);outline-offset:1px}
  button{font:inherit;font-weight:600;padding:10px 14px;border:0;border-radius:8px;background:var(--accent);color:var(--on-accent);cursor:pointer}button:focus-visible{outline:2px solid var(--accent);outline-offset:2px}
  .error{color:var(--bad);font-weight:600}footer{margin-top:28px;padding-top:14px;border-top:1px solid var(--line);color:var(--muted);font-size:12.5px}
  """

  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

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
        do: invalid(conn, lang),
        else: inside_tenant(conn, lang, slug, &render_share(&1, &2, lang, token, nil))
    end)
  end

  def unlock(conn, %{"tenant" => slug, "token" => token} = params) do
    lang = lang_of(conn)

    with_locale(lang, fn ->
      cond do
        String.length(token) > 256 ->
          invalid(conn, lang)

        RevadraWeb.Public.APIHelpers.content_length(conn) > 4096 ->
          page(conn, lang, "Evidence Pack", "<p>#{esc(dgettext("public", "Request too large."))}</p>", 413)

        not is_nil(params["password"]) and not is_binary(params["password"]) ->
          page(conn, lang, "Evidence Pack", "<p>#{esc(dgettext("public", "Invalid or too large request."))}</p>", 413)

        true ->
          inside_tenant(conn, lang, slug, &render_share(&1, &2, lang, token, params["password"] || ""))
      end
    end)
  end

  defp inside_tenant(conn, lang, slug, fun) do
    with true <- String.length(slug) <= 50,
         {:ok, %{enabled: true, id: tenant_id}} <- Revadra.Tenants.get_by_slug(slug) do
      fun.(conn, tenant_id)
    else
      _ -> invalid(conn, lang)
    end
  end

  defp render_share(conn, tenant_id, lang, token, password) do
    case EvidenceSharing.resolve(tenant_id, token, password, Revadra.Auth.ClientIP.from_conn(conn)) do
      %{status: :invalid} ->
        invalid(conn, lang)

      %{status: :rate_limited} = result ->
        retry = max(1, result[:retry_after_seconds] || 60)

        page(
          conn,
          lang,
          title(result),
          ~s(<p class="error">#{esc(dgettext("public", "Too many incorrect password attempts."))}</p>) <>
            ~s(<p class="meta">#{esc(dgettext("public", "Please try again in %{seconds} seconds or later.", seconds: retry))}</p>),
          429,
          [{"retry-after", Integer.to_string(retry)}]
        )

      %{status: status} = result when status in [:password_required, :password_invalid] ->
        error =
          if status == :password_invalid,
            do: ~s(<p class="error" role="alert">#{esc(dgettext("public", "The password is incorrect."))}</p>),
            else: ""

        form =
          ~s(<form method="post"><input type="hidden" name="_csrf_token" value="#{esc(Plug.CSRFProtection.get_csrf_token())}">) <>
            ~s(<label>#{esc(dgettext("public", "Password"))}<input name="password" type="password" maxlength="256" autocomplete="current-password" required autofocus></label>) <>
            ~s(<button type="submit">#{esc(dgettext("public", "Open"))}</button></form>)

        page(
          conn,
          lang,
          title(result),
          ~s(<p class="meta">#{esc(dgettext("public", "This evidence pack is password-protected."))}</p>) <>
            error <> form,
          if(status == :password_invalid, do: 403, else: 200)
        )

      %{status: :ok} = result ->
        page(conn, lang, title(result), expires_text(result.expires_at, lang) <> blocks(result.body))
    end
  end

  defp title(result), do: if(result[:title] in [nil, ""], do: "Evidence Pack", else: result.title)

  defp blocks(body) do
    body_map = if is_map(body), do: body, else: %{}
    representative = body_map |> Map.get("representativeReviews") |> list() |> Enum.take(100)
    feedback = body_map |> Map.get("linkedExternalFeedback") |> list() |> Enum.take(100)

    [
      if(truthy?(body_map["details"]),
        do:
          ~s(<section class="card"><h2>#{esc(dgettext("public", "Details"))}</h2><pre>#{esc(pretty(body_map["details"], 200_000))}</pre></section>)
      ),
      if(representative != [],
        do:
          ~s(<section class="card"><h2>#{esc(dgettext("public", "Representative reviews"))}</h2>) <>
            Enum.map_join(representative, "", fn r ->
              r = if is_map(r), do: r, else: %{}

              ~s(<div class="review"><strong>#{esc(r["rating"])}★ #{esc(r["title"] || "")}</strong><p>#{esc(String.slice(to_text(r["body"]), 0, 10_000))}</p></div>)
            end) <> "</section>"
      ),
      if(feedback != [],
        do:
          ~s(<section class="card"><h2>#{esc(dgettext("public", "Linked external feedback"))}</h2>) <>
            Enum.map_join(feedback, "", fn r ->
              r = if is_map(r), do: r, else: %{}

              ~s(<div class="review"><strong>#{esc(r["source_name"] || r["source_kind"] || "Feedback")}</strong><p>#{esc(String.slice(to_text(r["body"]), 0, 10_000))}</p></div>)
            end) <> "</section>"
      ),
      ~s(<section class="card"><h2>#{esc(dgettext("public", "Full snapshot"))}</h2><pre>#{esc(pretty(body, 500_000))}</pre></section>)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join()
  end

  defp list(value) when is_list(value), do: value
  defp list(_), do: []

  defp truthy?(value), do: value not in [nil, false, 0, ""]

  defp to_text(nil), do: ""
  defp to_text(value) when is_binary(value), do: value
  defp to_text(value) when is_number(value) or is_atom(value), do: to_string(value)
  defp to_text(value), do: Jason.encode!(value)

  defp pretty(value, max), do: value |> Jason.encode!(pretty: true) |> String.slice(0, max)

  defp expires_text(nil, _lang), do: ""

  defp expires_text(%DateTime{} = dt, lang) do
    dt = DateTime.shift_zone!(dt, "Etc/UTC")
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")

    formatted =
      if lang == "de" do
        "#{pad.(dt.day)}.#{pad.(dt.month)}.#{dt.year}, #{pad.(dt.hour)}:#{pad.(dt.minute)}"
      else
        hour12 = rem(dt.hour + 11, 12) + 1

        "#{Enum.at(@months, dt.month - 1)} #{dt.day}, #{dt.year}, #{hour12}:#{pad.(dt.minute)} #{if dt.hour < 12, do: "AM", else: "PM"}"
      end

    ~s(<p class="meta">#{esc(dgettext("public", "Valid until %{date}", date: formatted <> " UTC"))}</p>)
  end

  defp invalid(conn, lang) do
    page(
      conn,
      lang,
      "Evidence Pack",
      "<p>#{esc(dgettext("public", "This share link is invalid, expired or revoked."))}</p>",
      404
    )
  end

  defp page(conn, lang, title, content, status \\ 200, extra_headers \\ []) do
    footer =
      dgettext(
        "public",
        "Read-only Revadra evidence pack · Automated hypotheses and correlations are not established facts."
      )

    html =
      ~s(<!doctype html><html lang="#{lang}"><head><meta charset="utf-8"><meta name="robots" content="noindex,nofollow">) <>
        ~s(<meta name="viewport" content="width=device-width,initial-scale=1"><title>#{esc(title)} · Revadra</title>) <>
        ~s(<style>#{@style}</style></head><body><main><h1>#{esc(title)}</h1>#{content}<footer>#{esc(footer)}</footer></main></body></html>)

    extra_headers
    |> Enum.reduce(conn, fn {k, v}, acc -> put_resp_header(acc, k, v) end)
    |> put_resp_header("cache-control", "no-store, max-age=0")
    |> put_resp_header("referrer-policy", "no-referrer")
    |> put_resp_header("x-robots-tag", "noindex, nofollow")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_content_type("text/html")
    |> send_resp(status, html)
  end

  defp esc(value), do: value |> to_text() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp lang_of(conn) do
    conn = fetch_cookies(conn)

    case conn.cookies["revadra_locale"] do
      lang when lang in ["de", "en"] ->
        lang

      _ ->
        accept = conn |> get_req_header("accept-language") |> List.first("") |> String.downcase() |> String.trim()
        if String.starts_with?(accept, "de"), do: "de", else: "en"
    end
  end

  defp with_locale(lang, fun), do: Gettext.with_locale(RevadraWeb.Gettext, lang, fun)
end

defmodule ReviewRelayWeb.Public.EvidenceShareHTML do
  @moduledoc """
  Markup of the public evidence-pack page (`src/app/share/evidence/[tenant]/[token]/route.ts`): a standalone
  document with its own small stylesheet, rendered without the app layout. All content is escaped by HEEx.
  """
  use ReviewRelayWeb, :html

  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  attr :lang, :string, required: true
  attr :title, :string, required: true
  attr :view, :atom, required: true
  attr :retry, :integer, default: nil
  attr :password_invalid, :boolean, default: false
  attr :csrf_token, :string, default: nil
  attr :body, :any, default: nil
  attr :expires_at, :any, default: nil

  def page(assigns) do
    ~H"""
    <!doctype html>
    <html lang={@lang}>
      <head>
        <meta charset="utf-8" />
        <meta name="robots" content="noindex,nofollow" />
        <meta name="viewport" content="width=device-width,initial-scale=1" />
        <title>{@title} · ReviewRelay</title>
        <style>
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
        </style>
      </head>
      <body>
        <main>
          <h1>{@title}</h1>
          <.content
            view={@view}
            lang={@lang}
            retry={@retry}
            password_invalid={@password_invalid}
            csrf_token={@csrf_token}
            body={@body}
            expires_at={@expires_at}
          />
          <footer>
            {dgettext(
              "public",
              "Read-only ReviewRelay evidence pack · Automated hypotheses and correlations are not established facts."
            )}
          </footer>
        </main>
      </body>
    </html>
    """
  end

  defp content(%{view: :invalid} = assigns) do
    ~H"""
    <p>{dgettext("public", "This share link is invalid, expired or revoked.")}</p>
    """
  end

  defp content(%{view: :too_large} = assigns) do
    ~H"""
    <p>{dgettext("public", "Request too large.")}</p>
    """
  end

  defp content(%{view: :bad_request} = assigns) do
    ~H"""
    <p>{dgettext("public", "Invalid or too large request.")}</p>
    """
  end

  defp content(%{view: :rate_limited} = assigns) do
    ~H"""
    <p class="error">{dgettext("public", "Too many incorrect password attempts.")}</p>
    <p class="meta">
      {dgettext("public", "Please try again in %{seconds} seconds or later.", seconds: @retry)}
    </p>
    """
  end

  defp content(%{view: :password} = assigns) do
    ~H"""
    <p class="meta">{dgettext("public", "This evidence pack is password-protected.")}</p>
    <p :if={@password_invalid} class="error" role="alert">
      {dgettext("public", "The password is incorrect.")}
    </p>
    <form method="post">
      <input type="hidden" name="_csrf_token" value={@csrf_token} />
      <label>
        {dgettext("public", "Password")}<input
          name="password"
          type="password"
          maxlength="256"
          autocomplete="current-password"
          required
          autofocus
        />
      </label>
      <button type="submit">{dgettext("public", "Open")}</button>
    </form>
    """
  end

  defp content(%{view: :pack} = assigns) do
    body = if is_map(assigns.body), do: assigns.body, else: %{}

    assigns =
      assigns
      |> assign(:details, body["details"])
      |> assign(:representative, body |> Map.get("representativeReviews") |> list() |> Enum.take(100))
      |> assign(:feedback, body |> Map.get("linkedExternalFeedback") |> list() |> Enum.take(100))
      |> assign(:expires_text, expires_text(assigns.expires_at, assigns.lang))

    ~H"""
    <p :if={@expires_text} class="meta">{dgettext("public", "Valid until %{date}", date: @expires_text)}</p>
    <section :if={truthy?(@details)} class="card">
      <h2>{dgettext("public", "Details")}</h2>
      <pre>{pretty(@details, 200_000)}</pre>
    </section>
    <section :if={@representative != []} class="card">
      <h2>{dgettext("public", "Representative reviews")}</h2>
      <div :for={review <- @representative} class="review">
        <strong>{text(field(review, "rating"))}★ {text(field(review, "title"))}</strong>
        <p>{review |> field("body") |> text() |> String.slice(0, 10_000)}</p>
      </div>
    </section>
    <section :if={@feedback != []} class="card">
      <h2>{dgettext("public", "Linked external feedback")}</h2>
      <div :for={item <- @feedback} class="review">
        <strong>{text(field(item, "source_name") || field(item, "source_kind") || "Feedback")}</strong>
        <p>{item |> field("body") |> text() |> String.slice(0, 10_000)}</p>
      </div>
    </section>
    <section class="card">
      <h2>{dgettext("public", "Full snapshot")}</h2>
      <pre>{pretty(@body, 500_000)}</pre>
    </section>
    """
  end

  defp list(value) when is_list(value), do: value
  defp list(_), do: []

  defp field(map, key) when is_map(map), do: Map.get(map, key)
  defp field(_, _), do: nil

  defp truthy?(value), do: value not in [nil, false, 0, ""]

  defp text(nil), do: ""
  defp text(value) when is_binary(value), do: value
  defp text(value) when is_number(value) or is_atom(value), do: to_string(value)
  defp text(value), do: Jason.encode!(value)

  defp pretty(value, max), do: value |> Jason.encode!(pretty: true) |> String.slice(0, max)

  @doc "Expiry as `toLocaleString(de-AT | en-US, {dateStyle: medium, timeStyle: short, timeZone: UTC})` + \" UTC\"."
  def expires_text(%DateTime{} = dt, lang) do
    dt = DateTime.shift_zone!(dt, "Etc/UTC")
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")

    formatted =
      if lang == "de" do
        "#{pad.(dt.day)}.#{pad.(dt.month)}.#{dt.year}, #{pad.(dt.hour)}:#{pad.(dt.minute)}"
      else
        hour12 = rem(dt.hour + 11, 12) + 1
        am_pm = if dt.hour < 12, do: "AM", else: "PM"
        "#{Enum.at(@months, dt.month - 1)} #{dt.day}, #{dt.year}, #{hour12}:#{pad.(dt.minute)} #{am_pm}"
      end

    formatted <> " UTC"
  end

  def expires_text(_, _lang), do: nil
end

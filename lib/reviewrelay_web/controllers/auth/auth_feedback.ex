defmodule ReviewRelayWeb.AuthFeedback do
  @moduledoc """
  Redirect-with-feedback for the auth controllers (`redirectWithFeedback` of `src/lib/http-feedback.ts`): 303 to a
  fixed path, the message travels in the flash (session), never in the URL. Texts are German/English pairs
  (`%ReviewRelay.UserError{}`) resolved with the request locale.
  """
  import Plug.Conn
  import Phoenix.Controller, only: [put_flash: 3, redirect: 2]

  alias ReviewRelay.UserError

  def locale(conn), do: conn.assigns[:locale] || "de"

  def text(_conn, nil), do: nil
  def text(_conn, text) when is_binary(text), do: text
  def text(conn, %UserError{} = error), do: UserError.localized(error, locale(conn))

  def error(conn, path, error, detail \\ nil) do
    message = %{message: text(conn, error), detail: text(conn, detail)}
    conn |> put_flash(:error, message) |> see_other(path)
  end

  def success(conn, path, message, detail \\ nil) do
    conn |> put_flash(:info, %{message: text(conn, message), detail: text(conn, detail)}) |> see_other(path)
  end

  def see_other(conn, path), do: conn |> put_status(303) |> redirect(to: path)

  @doc "Generic failure (`friendlyError` fallback); never shows exception text."
  def generic(conn, path) do
    error(
      conn,
      path,
      UserError.new("Die Aktion konnte nicht abgeschlossen werden.", "The action could not be completed."),
      UserError.new(
        "Bitte die Eingaben prüfen und die Aktion erneut versuchen. Falls der Fehler bestehen bleibt, die ReviewRelay-Logs prüfen.",
        "Please check your input and try again. If the error persists, check the ReviewRelay logs."
      )
    )
  end

  def no_store(conn), do: put_resp_header(conn, "cache-control", "no-store")
end

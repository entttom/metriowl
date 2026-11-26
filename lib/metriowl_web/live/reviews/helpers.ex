defmodule MetriOwlWeb.ReviewsLive.NotFoundError do
  @moduledoc "Raised when a review is missing or belongs to an app the user cannot access (renders 404)."
  defexception message: "not found", plug_status: 404
end

defmodule MetriOwlWeb.ReviewsLive.Helpers do
  @moduledoc "Shared helpers of the Reviews LiveViews (feedback flashes, loading reviews for the current actor)."

  import Phoenix.LiveView, only: [put_flash: 3]

  alias MetriOwl.Reviews.Records

  def actor(socket), do: socket.assigns.current_actor
  def tenant_id(socket), do: socket.assigns.current_actor.tenant_id

  @doc "Puts a `{de, en}` feedback pair (and optional detail pair) into the flash."
  def flash(socket, kind, text, detail \\ nil) do
    locale = socket.assigns[:locale] || "de"
    message = MetriOwlWeb.ReviewComponents.pair(text, locale)

    case MetriOwlWeb.ReviewComponents.pair(detail, locale) do
      nil -> put_flash(socket, kind, message)
      detail_text -> put_flash(socket, kind, %{message: message, detail: detail_text})
    end
  end

  @doc "Flash for a `MetriOwl.Reviews.Feedback` result. Returns the socket."
  def feedback(socket, {:ok, %{text: text, detail: detail}}), do: flash(socket, :info, text, detail)
  def feedback(socket, {:error, %{text: text, detail: detail}}), do: flash(socket, :error, text, detail)

  @doc "Flash for `{:ok, text}` / `{:error, text, detail}` / `{:error, text}` results of admin modules."
  def result(socket, {:ok, text}), do: flash(socket, :info, text)
  def result(socket, {:error, text, detail}), do: flash(socket, :error, text, detail)
  def result(socket, {:error, %MetriOwl.UserError{de: de, en: en}}), do: flash(socket, :error, {de, en})
  def result(socket, {:error, text}), do: flash(socket, :error, text)

  @doc "Review + app for the actor or raises NotFound."
  def load_review!(socket, id) do
    case Records.review_and_app(actor(socket), id) do
      {:ok, review, app} -> {review, app}
      _ -> raise MetriOwlWeb.ReviewsLive.NotFoundError
    end
  end

  def parse_int(value, default \\ 0) do
    case Integer.parse(to_string(value || "")) do
      {n, _} -> n
      :error -> default
    end
  end
end

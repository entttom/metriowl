defmodule MetriOwl.Support.AppErrors do
  @moduledoc """
  Errors of the app endpoints (`/api/v0/support/*`). Domain code returns an error `code` (an atom); this module gives
  its HTTP status and a `MetriOwl.UserError` with the German and English text. The texts are Gettext literals of the
  domain `support` (German in `priv/gettext/de/LC_MESSAGES/support.po`); nothing of an upstream answer, an exception
  or a path is ever part of them.

  The response body is `{"error": code, "detail": text}`; the text follows the `Accept-Language` header of the app
  (German for `de…`, English otherwise).
  """
  use Gettext, backend: MetriOwlWeb.Gettext

  alias MetriOwl.UserError

  @categories ~w(problem bug idea question)

  @statuses %{
    missing_app_key: 401,
    invalid_app_key: 401,
    invalid_installation: 401,
    invalid_body: 400,
    unsupported_media_type: 415,
    payload_too_large: 413,
    too_many_attachments: 413,
    attachment_too_large: 413,
    invalid_installation_id: 422,
    invalid_category: 422,
    message_required: 422,
    message_too_long: 422,
    subject_too_long: 422,
    invalid_attachment: 422,
    invalid_rating: 422,
    invalid_push_token: 422,
    invalid_receipt: 422,
    not_found: 404,
    rating_not_allowed: 409,
    already_rated: 409,
    rate_limited: 429,
    internal_error: 500
  }

  @doc "Allowed conversation categories."
  def categories, do: @categories

  @doc "HTTP status of an error code."
  @spec status(atom()) :: pos_integer()
  def status(code), do: Map.fetch!(@statuses, code)

  @doc "All error codes."
  def codes, do: Map.keys(@statuses)

  @doc "The error as a `MetriOwl.UserError` with both texts."
  @spec user_error(atom()) :: UserError.t()
  def user_error(code), do: UserError.new(text(code, "de"), text(code, "en"))

  @doc "The text of an error for a locale (`\"de\"` or anything else for English)."
  @spec detail(atom(), String.t()) :: String.t()
  def detail(code, locale), do: code |> user_error() |> UserError.localized(locale)

  @doc "German (`de`) for an `Accept-Language` value that starts with `de`, English (`en`) otherwise."
  def locale(nil), do: "en"

  def locale(header) when is_binary(header) do
    if header |> String.trim() |> String.downcase() |> String.starts_with?("de"), do: "de", else: "en"
  end

  defp text(code, locale), do: Gettext.with_locale(MetriOwlWeb.Gettext, locale, fn -> message(code) end)

  defp message(:missing_app_key), do: dgettext("support", "The App-Key header is missing.")
  defp message(:invalid_app_key), do: dgettext("support", "The app key is not valid.")

  defp message(:invalid_installation),
    do: dgettext("support", "The installation is unknown or the installation secret is missing or wrong.")

  defp message(:invalid_body),
    do: dgettext("support", "The request body could not be read. Send valid JSON or multipart/form-data.")

  defp message(:unsupported_media_type),
    do: dgettext("support", "Content-Type must be application/json or multipart/form-data.")

  defp message(:payload_too_large), do: dgettext("support", "The request is too large.")
  defp message(:too_many_attachments), do: dgettext("support", "A message can contain at most 5 images.")
  defp message(:attachment_too_large), do: dgettext("support", "An image can be at most 8 MB.")

  defp message(:invalid_installation_id),
    do: dgettext("support", "The installation id must have 8 to 64 letters, digits, hyphens or underscores.")

  defp message(:invalid_category),
    do: dgettext("support", "The category must be one of: problem, bug, idea, question.")

  defp message(:message_required), do: dgettext("support", "The message needs a text or an image.")
  defp message(:message_too_long), do: dgettext("support", "The message can have at most 8000 characters.")
  defp message(:subject_too_long), do: dgettext("support", "The subject can have at most 200 characters.")
  defp message(:invalid_attachment), do: dgettext("support", "Only valid JPEG and PNG images are accepted.")
  defp message(:invalid_rating), do: dgettext("support", "The rating must be helpful or not_helpful.")

  defp message(:invalid_push_token),
    do:
      dgettext(
        "support",
        "The push token is not valid. Send provider (apns or fcm), token and, for apns, environment (production or sandbox)."
      )

  defp message(:invalid_receipt),
    do: dgettext("support", "The receipt must be one of: shown, dismissed, clicked.")

  defp message(:not_found), do: dgettext("support", "Not found.")

  defp message(:rating_not_allowed),
    do: dgettext("support", "Only a resolved conversation can be rated.")

  defp message(:already_rated), do: dgettext("support", "This conversation was already rated.")
  defp message(:rate_limited), do: dgettext("support", "Too many requests. Try again later.")
  defp message(:internal_error), do: dgettext("support", "Something went wrong. Try again later.")
end

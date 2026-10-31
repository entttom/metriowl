defmodule ReviewRelay.Reviews.StoreLinks do
  @moduledoc """
  Public store pages (`src/lib/store-links.ts`). Android-only apps have no Apple id, App Store-only apps no package
  name; callers handle nil.
  """

  @package_pattern ~r/^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/

  def google_package_name_pattern, do: @package_pattern

  def app_store_url(apple_id) when is_binary(apple_id) and apple_id != "",
    do: "https://apps.apple.com/app/id" <> URI.encode_www_form(apple_id)

  def app_store_url(_), do: nil

  def google_play_url(package) when is_binary(package) and package != "",
    do: "https://play.google.com/store/apps/details?id=" <> URI.encode_www_form(package)

  def google_play_url(_), do: nil

  @doc "The store page matching a review's source, falling back to whichever store the app is listed in."
  def store_url_for_app(app, source \\ nil) do
    play = google_play_url(app.google_package_name)
    apple = app_store_url(app.apple_id)
    if source == "google_play", do: play || apple, else: apple || play
  end
end

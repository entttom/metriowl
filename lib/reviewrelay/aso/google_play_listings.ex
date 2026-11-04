defmodule ReviewRelay.ASO.GooglePlayListings do
  @moduledoc """
  Reads the Google Play store listings of one app through the Android Publisher API. **Owner: ASO agent (4). The edit
  is never committed.**

  Google exposes listings only inside an *edit*: `edits.insert` opens an edit, `edits.listings.list` reads it,
  `edits.delete` discards it. This module sends exactly these three requests and nothing else (`call/5` refuses every
  other method/path combination, so a later change cannot accidentally write: there is no `edits.commit`, no
  `listings.update`). The edit is deleted even when reading fails.

  Authentication is `ReviewRelay.Reviews.GooglePlay.request/4` (the existing service-account token cache), so no
  credential handling is duplicated here.

  Result: `{:ok, [%{locale, fields, version_label: nil}]}` or `{:error, kind, text}` (`:forbidden`, `:unauthorized`,
  `:not_found`, `:rate_limited`, `:other`).
  """

  alias ReviewRelay.Reviews.{AppStore, GooglePlay}

  @type result :: {:ok, [%{locale: String.t(), fields: map(), version_label: nil}]} | {:error, atom(), String.t()}

  @doc "Reads the listings of an app with `google_play_connection_id` and `google_package_name`."
  @spec fetch(String.t(), map()) :: result()
  def fetch(tenant_id, %{google_play_connection_id: connection_id, google_package_name: package}) do
    base = "/androidpublisher/v3/applications/#{URI.encode_www_form(package)}/edits"

    case call(tenant_id, connection_id, :post, base, %{}) do
      {:ok, %{"id" => edit_id}} when is_binary(edit_id) and edit_id != "" ->
        try do
          read_listings(tenant_id, connection_id, base, edit_id)
        after
          # the edit is discarded in every case; a failing delete only leaves an edit that expires on its own
          call(tenant_id, connection_id, :delete, "#{base}/#{URI.encode_www_form(edit_id)}", nil)
        end

      {:ok, _} ->
        {:error, :other, "Google Play returned no edit"}

      {:error, kind, text} ->
        {:error, kind, text}
    end
  end

  defp read_listings(tenant_id, connection_id, base, edit_id) do
    case call(tenant_id, connection_id, :get, "#{base}/#{URI.encode_www_form(edit_id)}/listings", nil) do
      {:ok, body} ->
        {:ok,
         for %{"language" => locale} = listing <- List.wrap(body["listings"]) do
           %{
             locale: locale,
             version_label: nil,
             fields: %{
               "name" => listing["title"],
               "short_description" => listing["shortDescription"],
               "description" => listing["fullDescription"]
             }
           }
         end
         |> Enum.sort_by(& &1.locale)}

      {:error, kind, text} ->
        {:error, kind, text}
    end
  end

  @doc """
  True for the only three requests this module may send: `POST .../edits` (insert), `GET .../edits/{id}/listings` (list)
  and `DELETE .../edits/{id}` (delete). A commit (`POST .../edits/{id}:commit`), any `PUT`/`PATCH`/`POST` on listings or
  images and everything else is refused.

      iex> base = "/androidpublisher/v3/applications/com.example/edits"
      iex> {ReviewRelay.ASO.GooglePlayListings.allowed?(:post, base), ReviewRelay.ASO.GooglePlayListings.allowed?(:post, base <> "/e1:commit")}
      {true, false}
      iex> ReviewRelay.ASO.GooglePlayListings.allowed?(:put, base <> "/e1/listings/de-DE")
      false
  """
  @spec allowed?(atom(), String.t()) :: boolean()
  def allowed?(:post, path), do: Regex.match?(~r{\A/androidpublisher/v3/applications/[^/]+/edits\z}, path)

  def allowed?(:get, path),
    do: Regex.match?(~r{\A/androidpublisher/v3/applications/[^/]+/edits/[^/:]+/listings\z}, path)

  def allowed?(:delete, path), do: Regex.match?(~r{\A/androidpublisher/v3/applications/[^/]+/edits/[^/:]+\z}, path)
  def allowed?(_method, _path), do: false

  # Anything else raises (a programming error, never user input).
  defp call(tenant_id, connection_id, method, path, json) do
    unless allowed?(method, path),
      do: raise(ArgumentError, "ASO.GooglePlayListings: request not allowed (#{method} #{path})")

    opts = [method: method] ++ if(json, do: [json: json], else: [])

    case GooglePlay.request(tenant_id, connection_id, path, opts) do
      {:ok, body} -> {:ok, body}
      {:error, message} -> {:error, classify(AppStore.error_text(message)), AppStore.error_text(message)}
    end
  end

  @doc false
  def classify(text) do
    cond do
      String.contains?(text, "Google Play 403") -> :forbidden
      String.contains?(text, "Google OAuth 4") -> :unauthorized
      String.contains?(text, "Google Play 401") -> :unauthorized
      String.contains?(text, "Google Play 404") -> :not_found
      String.contains?(text, "Google Play 429") -> :rate_limited
      true -> :other
    end
  end
end

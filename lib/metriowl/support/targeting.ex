defmodule MetriOwl.Support.Targeting do
  @moduledoc """
  The audience of an announcement (`Announcement.targeting`): restrictions on platforms, a range of app versions,
  device languages, countries and one feature flag. An empty map (no restriction) matches every installation of the
  app.

      %{"platforms" => ["ios"], "min_version" => "2.0", "max_version" => "2.3", "languages" => ["de", "en"],
        "countries" => ["AT", "DE"], "flag" => "new_checkout"}

  * `platforms`: lower-case platform names as the usage analytics know them (`ios`, `android`, `macos`, …).
  * `min_version` / `max_version`: inclusive. Versions are compared by their numeric parts (`2.10` is newer than
    `2.9`); a missing part counts as 0. The upper bound is inclusive for the whole line: `max_version` `2.3` includes
    `2.3.1`, because "up to and including 2.3" means every 2.3 build; `2.4` is excluded.
  * `languages`: two-letter codes of the device language; `countries`: ISO codes of the newest session with geo data.
  * `flag`: the key of a feature that the installation reported as on in its `feature_state` event.

  A restriction on something the installation has not reported (no version, no country, no flag state) does not
  match: the announcement is never shown to an installation that cannot be shown to be in the audience.
  """

  @max_list 50
  @version ~r/^\d+(\.\d+){0,3}([-+][0-9A-Za-z.\-+]*)?$/
  @flag ~r/^[A-Za-z0-9][A-Za-z0-9_.:-]{0,49}$/

  @type facts :: %{
          optional(:platform) => String.t(),
          optional(:app_version) => String.t(),
          optional(:language) => String.t(),
          optional(:country) => String.t(),
          optional(:feature_state) => map()
        }

  @doc "True when an installation with the given facts belongs to the audience."
  @spec match?(map() | nil, facts()) :: boolean()
  def match?(targeting, facts) do
    targeting = targeting || %{}

    in_list?(targeting["platforms"], downcase(facts[:platform])) and
      version_in_range?(targeting["min_version"], targeting["max_version"], facts[:app_version]) and
      in_list?(targeting["languages"], downcase(facts[:language])) and
      in_list?(targeting["countries"], upcase(facts[:country])) and
      flag_on?(targeting["flag"], facts[:feature_state])
  end

  @doc "True when the audience needs facts of the usage analytics (platform, version, country, flag)."
  @spec needs_usage_facts?(map() | nil) :: boolean()
  def needs_usage_facts?(targeting) do
    targeting = targeting || %{}

    Enum.any?(~w(platforms min_version max_version countries flag), fn key -> present?(targeting[key]) end)
  end

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?([]), do: false
  defp present?(_), do: true

  defp in_list?(list, _value) when list in [nil, []], do: true
  defp in_list?(list, value) when is_list(list), do: is_binary(value) and value != "" and value in list
  defp in_list?(_, _), do: false

  defp flag_on?(key, _state) when key in [nil, ""], do: true
  defp flag_on?(key, state) when is_map(state), do: Map.get(state, key) == true
  defp flag_on?(_key, _state), do: false

  defp version_in_range?(min, max, _version) when min in [nil, ""] and max in [nil, ""], do: true

  defp version_in_range?(min, max, version) do
    case parts(version) do
      nil -> false
      current -> at_least?(current, min) and at_most?(current, max)
    end
  end

  defp at_least?(_current, min) when min in [nil, ""], do: true

  defp at_least?(current, min) do
    case parts(min) do
      nil -> false
      bound -> compare(current, bound) != :lt
    end
  end

  defp at_most?(_current, max) when max in [nil, ""], do: true

  defp at_most?(current, max) do
    case parts(max) do
      nil ->
        false

      bound ->
        compare(current, bound) != :gt or List.starts_with?(current, bound)
    end
  end

  # `[2, 4, 1]` for "2.4.1" (suffixes like `-beta` are ignored); nil for anything that is not a version.
  defp parts(version) when is_binary(version) do
    version = String.trim(version)

    if Regex.match?(@version, version) do
      version
      |> String.split(~r/[-+]/, parts: 2)
      |> hd()
      |> String.split(".")
      |> Enum.map(&String.to_integer/1)
    end
  end

  defp parts(_), do: nil

  defp compare(a, b) do
    size = max(length(a), length(b))
    pad = fn list -> list ++ List.duplicate(0, size - length(list)) end

    cond do
      pad.(a) == pad.(b) -> :eq
      pad.(a) < pad.(b) -> :lt
      true -> :gt
    end
  end

  # ------------------------------------------------------------------------------------------------ validation

  @doc """
  Normalises and checks a targeting map from a form or the API (string keys). Returns `{:ok, map}` (empty values
  removed) or `{:error, :invalid_version | :invalid_flag | :invalid_range | :too_many}`.
  """
  @spec normalize(map() | nil) :: {:ok, map()} | {:error, atom()}
  def normalize(nil), do: {:ok, %{}}

  def normalize(input) when is_map(input) do
    input = Map.new(input, fn {k, v} -> {to_string(k), v} end)

    with {:ok, platforms} <- list(input["platforms"], &String.downcase/1, ~r/^[a-z0-9_-]{1,20}$/),
         {:ok, languages} <- list(input["languages"], &String.downcase/1, ~r/^[a-z]{2,3}$/),
         {:ok, countries} <- list(input["countries"], &String.upcase/1, ~r/^[A-Z]{2}$/),
         {:ok, min} <- version(input["min_version"]),
         {:ok, max} <- version(input["max_version"]),
         :ok <- range(min, max),
         {:ok, flag} <- flag(input["flag"]) do
      {:ok,
       [
         {"platforms", platforms},
         {"min_version", min},
         {"max_version", max},
         {"languages", languages},
         {"countries", countries},
         {"flag", flag}
       ]
       |> Enum.reject(fn {_key, value} -> value in [nil, "", []] end)
       |> Map.new()}
    end
  end

  def normalize(_), do: {:error, :invalid_version}

  defp list(value, _fun, _regex) when value in [nil, ""], do: {:ok, []}

  defp list(value, fun, regex) do
    items =
      value
      |> then(fn
        list when is_list(list) -> list
        text -> String.split(to_string(text), [",", " ", ";", "\n"], trim: true)
      end)
      |> Enum.map(&(&1 |> to_string() |> String.trim() |> fun.()))
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    cond do
      length(items) > @max_list -> {:error, :too_many}
      Enum.all?(items, &Regex.match?(regex, &1)) -> {:ok, items}
      true -> {:error, :invalid_list}
    end
  end

  defp version(value) when value in [nil, ""], do: {:ok, nil}

  defp version(value) do
    value = value |> to_string() |> String.trim()
    if Regex.match?(@version, value), do: {:ok, value}, else: {:error, :invalid_version}
  end

  defp range(min, max) when is_binary(min) and is_binary(max) do
    if compare(parts(min), parts(max)) == :gt, do: {:error, :invalid_range}, else: :ok
  end

  defp range(_min, _max), do: :ok

  defp flag(value) when value in [nil, ""], do: {:ok, nil}

  defp flag(value) do
    value = value |> to_string() |> String.trim()
    if Regex.match?(@flag, value), do: {:ok, value}, else: {:error, :invalid_flag}
  end

  defp downcase(value) when is_binary(value), do: String.downcase(value)
  defp downcase(_), do: nil
  defp upcase(value) when is_binary(value), do: String.upcase(value)
  defp upcase(_), do: nil
end

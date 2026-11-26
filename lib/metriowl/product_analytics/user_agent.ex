defmodule MetriOwl.ProductAnalytics.UserAgent do
  @moduledoc """
  Minimal User-Agent parsing for events of the Aptabase web SDK, which sends no `osName`/`osVersion` (the browser
  only exposes them in its User-Agent). Returns the operating system (name and, where the User-Agent reveals it, a
  version) and the browser engine (`engine_name`, `engine_version`). The User-Agent itself is never stored.

  Native SDKs send their system properties themselves; their User-Agent is not used for parsing.
  """

  # Order matters: iPad before iPhone/iOS, Android before Linux, Chrome OS before Linux.
  @os [
    {"ipad", "iPadOS"},
    {"iphone", "iOS"},
    {"ipod", "iOS"},
    {"windows nt", "Windows"},
    {"windows", "Windows"},
    {"android", "Android"},
    {"cros", "Chrome OS"},
    {"mac os x", "macOS"},
    {"macintosh", "macOS"},
    {"macos", "macOS"},
    {"ubuntu", "Ubuntu"},
    {"fedora", "Fedora"},
    {"arch linux", "Arch Linux"},
    {"linux", "Linux"}
  ]

  # {token in the User-Agent, display name}; checked in this order (Edge and Opera also contain "Chrome",
  # Chrome contains "Safari").
  @browsers [
    {"Edg", "Edge"},
    {"EdgA", "Edge"},
    {"EdgiOS", "Edge"},
    {"OPR", "Opera"},
    {"OPiOS", "Opera"},
    {"YaBrowser", "Yandex Browser"},
    {"SamsungBrowser", "Samsung Internet"},
    {"Firefox", "Firefox"},
    {"FxiOS", "Firefox"},
    {"CriOS", "Chrome"},
    {"Electron", "Electron"},
    {"Chrome", "Chrome"}
  ]

  @doc "Operating system `{name, version}` from a User-Agent (`{\"\", \"\"}` when unknown)."
  @spec os(String.t() | nil) :: {String.t(), String.t()}
  def os(ua) when is_binary(ua) do
    lc = String.downcase(ua)

    case Enum.find(@os, fn {token, _} -> String.contains?(lc, token) end) do
      nil -> {"", ""}
      {_token, name} -> {name, os_version(name, ua)}
    end
  end

  def os(_ua), do: {"", ""}

  defp os_version(name, ua) when name in ["iOS", "iPadOS"],
    do: capture(~r/OS (\d+[_\d]*) like Mac OS X/, ua) |> String.replace("_", ".")

  defp os_version("Android", ua), do: capture(~r/Android (\d+(?:\.\d+)*)/, ua)
  defp os_version("macOS", ua), do: capture(~r/Mac OS X (\d+[_.\d]*)/, ua) |> String.replace("_", ".")
  defp os_version("Windows", ua), do: capture(~r/Windows NT (\d+\.\d+)/, ua)
  defp os_version(_name, _ua), do: ""

  @doc "Browser engine `{name, version}` from a User-Agent (`{\"\", \"\"}` when unknown)."
  @spec browser(String.t() | nil) :: {String.t(), String.t()}
  def browser(ua) when is_binary(ua) do
    found =
      Enum.find_value(@browsers, fn {token, name} ->
        case Regex.run(~r/(?:^|[\s(;])#{token}\/([\d.]+)/, ua) do
          [_, version] -> {name, version}
          _ -> nil
        end
      end)

    safari = if String.contains?(ua, "Safari/"), do: capture(~r/Version\/([\d.]+)/, ua), else: ""

    cond do
      found -> found
      safari != "" -> {"Safari", safari}
      true -> {"", ""}
    end
  end

  def browser(_ua), do: {"", ""}

  defp capture(regex, ua) do
    case Regex.run(regex, ua) do
      [_, value] -> value
      _ -> ""
    end
  end
end

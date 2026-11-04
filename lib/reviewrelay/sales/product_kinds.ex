defmodule ReviewRelay.Sales.ProductKinds do
  @moduledoc """
  Classification of Apple Sales/Summary rows (pure, no database). Owner: Apple agent (importer) – shared with the
  metrics agent so that "download", "units sold" and "platform" mean the same thing everywhere.

  ## Product type identifier to kind (`sales_facts.product_kind`, `sales_daily.kind`)

  | Product Type Identifier | kind |
  |---|---|
  | `1`, `1F`, `1T`, `F1`, `1E`, `1EP`, `1EU`, `1-B`, `F1-B` | `"download"` (first-time purchase or download) |
  | `3`, `3F` | `"redownload"` |
  | `7`, `7F`, `7T`, `F7` | `"update"` |
  | `IA1`, `IA1-M`, `FI1`, `IA3`, `IA9`, `IA9-M` | `"iap"` (IA9: non-renewing subscription, the exact type stays in `product_type_identifier`) |
  | `IAY`, `IAY-M` | `"subscription"` (auto-renewable) |
  | anything else (including `nil`) | `"other"` |

  Identifiers are trimmed and compared case-insensitively. "Paid" is **not** a kind: a `"download"` row is a paid-app
  unit when `developer_proceeds > 0` (`paid?/1`).

  ## Vocabulary (hard product rule 2)

  * **downloads** = units of kinds `"download"` and `"redownload"` (`download_kind?/1`), free and paid;
    updates are neither.
  * **units sold** = units of `"iap"`, `"subscription"` and *paid* `"download"` rows (`unit_sold?/2`).

  ## Platform

  `platform/2` maps the `Supported Platforms` and `Device` columns to `"ios" | "macos" | "tvos" | "visionos" | "other"`
  (iPadOS counts as `"ios"`; watchOS and unknown values are `"other"`). A single supported platform wins; with none or
  several, the device decides (`iPhone`, `iPad`, `iPod Touch` to ios; `Desktop` to macos; `Apple TV` to tvos;
  `Apple Vision` to visionos); if that is unknown too the result is `"other"` – a platform is never guessed.
  """

  @type kind :: String.t()
  @type platform :: String.t()

  @kinds ~w(download redownload update iap subscription other)
  @platforms ~w(ios macos tvos visionos other)

  @download ~w(1 1F 1T F1 1E 1EP 1EU 1-B F1-B)
  @redownload ~w(3 3F)
  @update ~w(7 7F 7T F7)
  @iap ~w(IA1 IA1-M FI1 IA3 IA9 IA9-M)
  @subscription ~w(IAY IAY-M)

  @doc "All kinds."
  @spec kinds() :: [kind()]
  def kinds, do: @kinds

  @doc "All platform values."
  @spec platforms() :: [platform()]
  def platforms, do: @platforms

  @doc """
  Kind of a Product Type Identifier.

      iex> ReviewRelay.Sales.ProductKinds.classify("1F")
      "download"
      iex> ReviewRelay.Sales.ProductKinds.classify(" 3 ")
      "redownload"
      iex> ReviewRelay.Sales.ProductKinds.classify("7T")
      "update"
      iex> ReviewRelay.Sales.ProductKinds.classify("IA9-M")
      "iap"
      iex> ReviewRelay.Sales.ProductKinds.classify("iay")
      "subscription"
      iex> ReviewRelay.Sales.ProductKinds.classify("C1")
      "other"
      iex> ReviewRelay.Sales.ProductKinds.classify(nil)
      "other"
  """
  @spec classify(term()) :: kind()
  def classify(identifier) when is_binary(identifier) do
    code = identifier |> String.trim() |> String.upcase()

    cond do
      code in @download -> "download"
      code in @redownload -> "redownload"
      code in @update -> "update"
      code in @iap -> "iap"
      code in @subscription -> "subscription"
      true -> "other"
    end
  end

  def classify(_), do: "other"

  @doc "True for kinds that count as downloads (first-time and re-downloads)."
  @spec download_kind?(term()) :: boolean()
  def download_kind?(kind), do: kind in ["download", "redownload"]

  @doc """
  True when proceeds per unit are greater than zero (a paid unit).

      iex> ReviewRelay.Sales.ProductKinds.paid?(Decimal.new("0.70"))
      true
      iex> ReviewRelay.Sales.ProductKinds.paid?("0")
      false
      iex> ReviewRelay.Sales.ProductKinds.paid?(nil)
      false
  """
  @spec paid?(term()) :: boolean()
  def paid?(developer_proceeds) do
    case ReviewRelay.Sales.Money.to_decimal(developer_proceeds) do
      %Decimal{} = value -> Decimal.gt?(value, 0)
      nil -> false
    end
  end

  @doc """
  True when a row counts as units sold: IAP, subscription, and paid app downloads.

      iex> ReviewRelay.Sales.ProductKinds.unit_sold?("download", "0.70")
      true
      iex> ReviewRelay.Sales.ProductKinds.unit_sold?("download", "0")
      false
      iex> ReviewRelay.Sales.ProductKinds.unit_sold?("iap", "0")
      true
      iex> ReviewRelay.Sales.ProductKinds.unit_sold?("update", "0")
      false
  """
  @spec unit_sold?(kind(), term()) :: boolean()
  def unit_sold?(kind, _proceeds) when kind in ["iap", "subscription"], do: true
  def unit_sold?("download", proceeds), do: paid?(proceeds)
  def unit_sold?(_kind, _proceeds), do: false

  @doc """
  Platform from the `Supported Platforms` and `Device` columns (either may be `nil`).

      iex> ReviewRelay.Sales.ProductKinds.platform("iOS", "iPad")
      "ios"
      iex> ReviewRelay.Sales.ProductKinds.platform("macOS", "Desktop")
      "macos"
      iex> ReviewRelay.Sales.ProductKinds.platform("iOS, macOS", "Desktop")
      "macos"
      iex> ReviewRelay.Sales.ProductKinds.platform(nil, "Apple TV")
      "tvos"
      iex> ReviewRelay.Sales.ProductKinds.platform("visionOS", nil)
      "visionos"
      iex> ReviewRelay.Sales.ProductKinds.platform("watchOS", "Apple Watch")
      "other"
      iex> ReviewRelay.Sales.ProductKinds.platform(nil, nil)
      "other"
  """
  @spec platform(term(), term()) :: platform()
  def platform(supported_platforms, device) do
    case supported_platforms |> supported() |> Enum.uniq() do
      [single] -> single
      _ -> device_platform(device)
    end
  end

  # Known platforms listed in the column; watchOS and unknown tokens are ignored when others are present.
  defp supported(value) when is_binary(value) do
    value
    |> String.downcase()
    |> String.split(~r/[^a-z]+/, trim: true)
    |> Enum.flat_map(fn
      "ios" -> ["ios"]
      "ipados" -> ["ios"]
      "macos" -> ["macos"]
      "tvos" -> ["tvos"]
      "visionos" -> ["visionos"]
      "watchos" -> ["other"]
      _ -> []
    end)
  end

  defp supported(_), do: []

  defp device_platform(device) when is_binary(device) do
    case String.downcase(String.trim(device)) do
      d when d in ["iphone", "ipad", "ipod touch", "ipod"] -> "ios"
      d when d in ["desktop", "mac"] -> "macos"
      "apple tv" -> "tvos"
      "apple vision" <> _ -> "visionos"
      "vision" <> _ -> "visionos"
      _ -> "other"
    end
  end

  defp device_platform(_), do: "other"
end

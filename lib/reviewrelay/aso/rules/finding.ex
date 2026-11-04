defmodule ReviewRelay.ASO.Rules.Finding do
  @moduledoc """
  Builder and (de)serialisation of `ASO.Rules` findings. **Owner: ASO agent (4).**

  A finding is a plain map with atom keys: `id` (stable), `severity` (`"error" | "warning" | "info"`), `field`
  (`nil` = listing-wide), `locale`, `message_de`, `message_en`, `hint_de`, `hint_en` (advice, may be `nil`) and `data`
  (the numbers behind the message, string keys, JSON-safe).
  """

  @type t :: %{
          id: String.t(),
          severity: String.t(),
          field: String.t() | nil,
          locale: String.t() | nil,
          message_de: String.t(),
          message_en: String.t(),
          hint_de: String.t() | nil,
          hint_en: String.t() | nil,
          data: map()
        }

  @severities ["error", "warning", "info"]

  @doc "Severities from the most to the least serious."
  @spec severities() :: [String.t()]
  def severities, do: @severities

  @doc """
  Builds a finding. `ctx` supplies the locale; `opts`: `:data` (map) and `:hint` (`{de, en}`).
  """
  @spec new(map(), String.t(), String.t(), String.t() | nil, {String.t(), String.t()}, keyword()) :: t()
  def new(ctx, id, severity, field, {de, en}, opts \\ []) when severity in @severities do
    {hint_de, hint_en} = Keyword.get(opts, :hint, {nil, nil})

    %{
      id: id,
      severity: severity,
      field: field,
      locale: Map.get(ctx, :locale),
      message_de: de,
      message_en: en,
      hint_de: hint_de,
      hint_en: hint_en,
      data: Keyword.get(opts, :data, %{})
    }
  end

  @doc "Sort key: severity first (errors first), then the id and the field, so the order is deterministic."
  @spec sort_key(t()) :: {non_neg_integer(), String.t(), String.t()}
  def sort_key(%{severity: severity, id: id, field: field}),
    do: {Enum.find_index(@severities, &(&1 == severity)) || 3, id, field || ""}

  @doc "Penalty points of a severity for the score (error 15, warning 6, info 1)."
  @spec penalty(String.t()) :: non_neg_integer()
  def penalty("error"), do: 15
  def penalty("warning"), do: 6
  def penalty(_), do: 1

  @doc """
  Finding from its stored JSON form (string keys) back to the atom-key map; unknown keys are dropped.
  """
  @spec from_json(map()) :: t()
  def from_json(%{} = json) do
    %{
      id: to_string(json["id"]),
      severity: json["severity"] || "info",
      field: json["field"],
      locale: json["locale"],
      message_de: json["message_de"] || "",
      message_en: json["message_en"] || "",
      hint_de: json["hint_de"],
      hint_en: json["hint_en"],
      data: json["data"] || %{}
    }
  end

  @doc "Joins a list of strings for messages (`a, b and c` is not needed: a plain comma list, at most `max` entries)."
  @spec list([String.t()], pos_integer()) :: String.t()
  def list(items, max \\ 5) do
    shown = items |> Enum.take(max) |> Enum.join(", ")
    if length(items) > max, do: shown <> ", …", else: shown
  end
end

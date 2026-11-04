defmodule ReviewRelay.ASO.DemoAI do
  @moduledoc """
  Deterministic answers of the demo AI for the ASO operations `aso_suggest`, `aso_localize` and `aso_keywords`
  (called by `ReviewRelay.AI.DemoResponder`; no request, no cost). **Owner: ASO agent (4).**

  The answers are plausible, generic example texts in the format the callers parse (JSON). They invent no functions:
  the wording is neutral on purpose. They go through the same validation as real AI output.
  """

  alias ReviewRelay.ASO.Text

  @doc "Answer text (JSON) for one of the three operations."
  @spec answer(String.t(), String.t(), String.t()) :: String.t()
  def answer("aso_keywords", _instructions, input) do
    groups =
      input
      |> terms()
      |> Enum.group_by(fn {_term, category} -> category end, fn {term, _category} -> term end)
      |> Enum.map(fn {category, terms} -> %{label: label(category), terms: terms} end)
      |> Enum.sort_by(& &1.label)

    Jason.encode!(%{groups: groups})
  end

  def answer(operation, _instructions, input) when operation in ["aso_suggest", "aso_localize"] do
    locale = target_locale(operation, input)
    language = Text.language_of(locale)
    brand = line(input, "App") || "App"
    fields = requested_fields(input)
    variants = variants(input)

    suggestions =
      for field <- fields, {text, index} <- Enum.with_index(texts(field, language, brand)), index < variants do
        %{field: field, text: text, rationale: rationale(operation, language)}
      end

    Jason.encode!(%{suggestions: suggestions})
  end

  # ------------------------------------------------------------------------------------------------ parsing the prompt

  defp line(input, key) do
    case Regex.run(~r/^#{Regex.escape(key)}: (.*)$/m, input) do
      [_, value] -> String.trim(value)
      _ -> nil
    end
  end

  # suggest: "Locale: de-DE (German)"; localize: "Localise these fields into German (de-DE): a, b."
  defp target_locale("aso_localize", input) do
    case Regex.run(~r/Localise these fields into [^(]*\(([^)]+)\)/, input) do
      [_, locale] -> locale
      _ -> line(input, "Locale") || "en-US"
    end
  end

  defp target_locale(_operation, input) do
    case line(input, "Locale") do
      nil -> "en-US"
      value -> value |> String.split(" ", parts: 2) |> hd()
    end
  end

  defp requested_fields(input) do
    case Regex.run(~r/(?:Propose texts for these fields|Localise these fields into [^:]+): ([a-z_, ]+?)\./, input) do
      [_, list] -> list |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
      _ -> []
    end
  end

  defp variants(input) do
    case Regex.run(~r/Give (\d) variant/, input) do
      [_, n] -> String.to_integer(n)
      _ -> 1
    end
  end

  defp terms(input) do
    ~r/^(.+) \(([a-z_]+), \d+ mentions\)$/m
    |> Regex.scan(input)
    |> Enum.map(fn [_, term, category] -> {term, category} end)
  end

  defp label("existing_feature"), do: "Existing features"
  defp label("use_case"), do: "Use cases"
  defp label("strength"), do: "Strengths"
  defp label("requested_feature"), do: "Requested (not available)"
  defp label(_), do: "Other terms"

  defp rationale("aso_localize", "de"), do: "Demo-KI: simulierte Lokalisierung, bitte prüfen."
  defp rationale("aso_localize", _), do: "Demo AI: simulated localisation, please review."
  defp rationale(_, "de"), do: "Demo-KI: Beispielvorschlag mit klarem Nutzen und ohne Superlative."
  defp rationale(_, _), do: "Demo AI: example proposal with a clear benefit and no superlatives."

  # ------------------------------------------------------------------------------------------------ example texts

  defp texts("name", language, brand) do
    descriptor = if language == "de", do: "Einfach organisiert", else: "Simply organised"

    [
      fit("#{brand}: #{descriptor}", 30, brand),
      fit("#{brand} – #{if language == "de", do: "Dein Alltag", else: "Your day"}", 30, brand)
    ]
  end

  defp texts("subtitle", "de", _), do: ["Übersichtlich durch den Alltag", "Einfach und klar organisiert"]
  defp texts("subtitle", _, _), do: ["Simple, clear, every day", "Stay organised with ease"]

  defp texts("short_description", "de", _),
    do: ["Übersichtlich organisieren, einfach und schnell im Alltag", "Klar, schnell und einfach durch den Tag"]

  defp texts("short_description", _, _),
    do: ["Stay organised every day, simple and quick", "Clear, quick and simple, all day long"]

  defp texts("keywords", "de", _),
    do: ["organisieren,planer,alltag,übersicht,listen,notizen", "planer,übersicht,listen,tagebuch,notizen"]

  defp texts("keywords", _, _),
    do: ["organizer,planner,daily,overview,lists,notes", "planner,overview,lists,journal,notes"]

  defp texts("promotional_text", "de", _),
    do: [
      "Aufgeräumt und übersichtlich: schneller Zugriff und weniger Aufwand im Alltag.",
      "Mehr Überblick, weniger Aufwand: so bleibt der Alltag leichter."
    ]

  defp texts("promotional_text", _, _),
    do: [
      "Tidy and clear: quick access and less effort every day.",
      "More overview, less effort: keep your day lighter."
    ]

  defp texts("whats_new", "de", _),
    do: [
      "Kleine Verbesserungen und Fehlerbehebungen für mehr Stabilität.",
      "Verbesserungen an der Bedienung und Fehlerbehebungen."
    ]

  defp texts("whats_new", _, _),
    do: ["Small improvements and bug fixes for more stability.", "Improvements to usability and bug fixes."]

  defp texts("description", "de", brand) do
    [
      "#{brand} hilft dir, den Alltag übersichtlich zu organisieren.\n\n" <>
        "Du legst Einträge an, sortierst sie nach deinen Bedürfnissen und findest alles schnell wieder. Die Oberfläche ist klar aufgebaut und lässt sich ohne lange Einarbeitung bedienen.\n\n" <>
        "Wir freuen uns über dein Feedback. Schreib uns über den Support in der App, wenn dir etwas fehlt."
    ]
  end

  defp texts("description", _, brand) do
    [
      "#{brand} helps you keep your day organised.\n\n" <>
        "You create entries, sort them the way you need and find everything again quickly. The interface is clear and needs no long introduction.\n\n" <>
        "We appreciate your feedback. Write to us through support in the app if something is missing for you."
    ]
  end

  defp texts(_field, _language, _brand), do: []

  # A name that exceeds the limit falls back to the brand alone.
  defp fit(text, limit, brand), do: if(String.length(text) <= limit, do: text, else: String.slice(brand, 0, limit))
end

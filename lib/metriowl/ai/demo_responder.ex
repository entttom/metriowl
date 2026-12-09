defmodule MetriOwl.AI.DemoResponder do
  @moduledoc """
  Demo AI (owner: AI). In demo mode (`MetriOwl.DemoMode`) `MetriOwl.AI.OpenAI.respond/4` answers every
  operation here instead of calling a provider: no key is resolved, no budget is reserved, no request is built and
  nothing is billed. The answers are deterministic (same input, same answer), plausible and in the format each
  caller parses:

    * `draft`, `draft_revision`, `connection_test` – plain text (reply templates per language and sentiment)
    * `support_draft` – short acknowledgement of an in-app message in German or English
    * `translation`, `review_translation`, `draft_backtranslation` – the source text marked as a simulated translation
    * `classification` – JSON array of label slugs (keyword rules, only slugs from the supplied list)
    * `review_enrichment` – JSON `{language, state, score, reason}` (stop-word language guess, simple spam rules)
    * `quality_gate` – JSON `{status, issues}` (warns about promises the demo cannot verify)
    * `review_query_plan` – `{}` (the caller's deterministic fallback plan applies)
    * `product_analyst` – JSON `{answer, evidence: [], caveats}` explaining the demo
  """

  @model "demo-ki"

  # -- content -------------------------------------------------------------------------------------------------------

  @replies %{
    "de" => %{
      positive: [
        "Vielen Dank für die tolle Bewertung! Es freut uns sehr, dass dir {app} gefällt. Viel Spaß weiterhin!",
        "Danke für dein Feedback und die Sterne! Das motiviert das ganze Team von {app}."
      ],
      neutral: [
        "Danke für deine ehrliche Rückmeldung zu {app}. Wir haben deine Punkte an das Produktteam weitergegeben. Wenn du uns mehr Details schicken möchtest, melde dich gerne über den Support in der App."
      ],
      negative: [
        "Danke für deine Rückmeldung und entschuldige die Unannehmlichkeiten. Wir sehen uns das genau an. Schreib uns gerne über den Support in der App, damit wir dir direkt helfen können.",
        "Das tut uns leid! Bitte prüfe, ob du die neueste Version von {app} installiert hast. Falls das Problem bleibt, melde dich bitte über den Support in der App, dann schauen wir es uns gemeinsam an."
      ]
    },
    "en" => %{
      positive: [
        "Thank you so much for the kind words! We're thrilled you enjoy {app}.",
        "Thanks for the great review, it really motivates the whole {app} team!"
      ],
      neutral: [
        "Thanks for your honest feedback on {app}. We've shared your points with our product team. If you'd like to send us more details, please reach out through in-app support."
      ],
      negative: [
        "Thanks for letting us know, and sorry for the trouble. We're looking into it. Please reach out through in-app support so we can help you directly.",
        "We're sorry about that! Please make sure you're on the latest version of {app}. If it still happens, contact us through in-app support and we'll look into it together."
      ]
    },
    "fr" => %{
      positive: ["Merci beaucoup pour votre avis ! Nous sommes ravis que {app} vous plaise."],
      neutral: ["Merci pour votre retour sur {app}. Nous l'avons transmis à notre équipe produit."],
      negative: [
        "Merci pour votre retour et désolés pour la gêne occasionnée. Contactez-nous via le support dans l'application afin que nous puissions vous aider."
      ]
    },
    "es" => %{
      positive: ["¡Muchas gracias por tu reseña! Nos alegra mucho que te guste {app}."],
      neutral: ["Gracias por tu opinión sobre {app}. La hemos compartido con nuestro equipo de producto."],
      negative: [
        "Gracias por tu comentario y disculpa las molestias. Escríbenos a través del soporte de la aplicación para que podamos ayudarte."
      ]
    }
  }

  @revision_openers %{
    "de" => "Hallo und danke, dass du dir die Zeit genommen hast!",
    "en" => "Hi, and thanks for taking the time to write!",
    "fr" => "Bonjour et merci d'avoir pris le temps d'écrire !",
    "es" => "¡Hola y gracias por tomarte el tiempo de escribir!"
  }

  @translation_marker %{
    "de" => "[Demo-KI: simulierte Übersetzung ins Deutsche]",
    "en" => "[Demo AI: simulated translation into English]",
    "fr" => "[IA de démo : traduction simulée en français]",
    "es" => "[IA de demostración: traducción simulada al español]"
  }

  @no_text %{
    "de" => "(kein geschriebener Text)",
    "en" => "(no written text)",
    "fr" => "(aucun texte)",
    "es" => "(sin texto)"
  }

  # Substrings of the lower-cased review text per label slug (phrases stay together).
  @label_rules [
    {"crash", ["crash", "absturz", "abstürz", "stürzt ab", "friert ein", "freeze", "se cierra", "plante"]},
    {"bug", ["bug", "fehler", "error", "funktioniert nicht", "doesn't work", "does not work", "broken", "kaputt"]},
    {"login", ["login", "anmeld", "einlogg", "passwort", "password", "sign in", "konto", "account", "connexion"]},
    {"performance", ["langsam", "slow", "lädt ewig", "akku", "battery", "ruckelt", "laggy", "lent", "lento"]},
    {"pricing", ["preis", "abo", "teuer", "price", "subscription", "expensive", "refund", "erstatt", "prix", "precio"]},
    {"feature-request",
     ["wünsche mir", "wäre schön", "bitte fügt", "please add", "would love", "feature", "fonction", "función"]},
    {"ui", ["design", "bedienung", "unübersichtlich", "layout", "dark mode", "dunkelmodus", "menü", "menu"]},
    {"support", ["support", "kundenservice", "customer service", "keine antwort", "no response", "hilfe"]},
    {"praise", ["super", "toll", "great", "love", "perfekt", "perfect", "excellent", "genial", "génial", "excelente"]}
  ]

  @spam_markers ["http://", "https://", "www.", "gratis coins", "free coins", "promo code", "whatsapp", "telegram.me"]

  @promise_markers [
    "morgen",
    "tomorrow",
    "nächste woche",
    "next week",
    "garantiert",
    "guarantee",
    "erstatten",
    "rückerstattung",
    "refund",
    "bis ende"
  ]

  @doc "Model name recorded for demo answers."
  def model, do: @model

  @doc "Answers one operation. Returns `{:ok, %{text, model, usage}}`."
  def respond(operation, params) do
    params = Map.new(params)
    text = answer(to_string(operation), to_string(params[:instructions] || ""), to_string(params[:input] || ""))
    {:ok, %{text: text, model: @model, usage: %{}}}
  end

  @target_languages [{"German", "de"}, {"English", "en"}, {"French", "fr"}, {"Spanish", "es"}]

  @stop_words %{
    "de" => ~w(und die der das ist nicht ich mit sehr aber auch eine bitte kann wird funktioniert),
    "en" => ~w(the and is not it this with very but app please can does great works),
    "fr" => ~w(le la les et est pas je avec très mais une merci application),
    "es" => ~w(el la los y es no con muy pero una por gracias aplicación funciona)
  }

  # -- operations ----------------------------------------------------------------------------------------------------

  defp answer(op, _instructions, input) when op in ["draft", "draft_revision"] do
    body = field(input, "Review body") || ""
    rating = rating(input)
    language = language(body)
    app = field(input, "App") || "App"
    previous = section(input, "Previous draft to improve")
    seed = :erlang.phash2({body, rating, previous})

    templates = Map.get(@replies, language, @replies["de"])
    pool = Map.fetch!(templates, sentiment(rating))
    template = Enum.at(pool, rem(seed, length(pool)))

    reply = String.replace(template, "{app}", app)
    if previous, do: Map.fetch!(@revision_openers, language) <> " " <> reply, else: reply
  end

  defp answer(op, instructions, input) when op in ["translation", "review_translation", "draft_backtranslation"] do
    target = target_language(instructions)
    source = String.trim(input)

    cond do
      source in ["", "(no written text)"] -> Map.fetch!(@no_text, target)
      language(source) == target -> source
      true -> Map.fetch!(@translation_marker, target) <> " " <> source
    end
  end

  # Reply draft of the support inbox (MetriOwl.AI.SupportDrafts): a short acknowledgement in the user's language.
  defp answer("support_draft", _instructions, input) do
    app = field(input, "App") || "App"

    if language(field(input, "Latest user message") || "") == "en",
      do:
        "Thanks for getting in touch about #{app}. We're looking into it and will come back to you here as soon as we know more.",
      else:
        "Danke für deine Nachricht zu #{app}. Wir sehen uns das an und melden uns hier bei dir, sobald wir mehr wissen."
  end

  defp answer("classification", _instructions, input) do
    available = available_labels(input)
    text = String.downcase("#{field(input, "Title")} #{field(input, "Review")}")
    rating = rating(input)

    matched =
      @label_rules
      |> Enum.filter(fn {slug, words} -> slug in available and Enum.any?(words, &String.contains?(text, &1)) end)
      |> Enum.map(&elem(&1, 0))

    slugs =
      cond do
        matched != [] -> Enum.take(matched, 3)
        rating >= 4 and "praise" in available -> ["praise"]
        "other" in available -> ["other"]
        true -> Enum.take(available, 1)
      end

    Jason.encode!(slugs)
  end

  defp answer("review_enrichment", _instructions, input) do
    text = input |> String.split("\n") |> Enum.reject(&String.starts_with?(&1, "App:")) |> Enum.join(" ")
    lower = String.downcase(text)

    {state, score, reason} =
      cond do
        Enum.any?(@spam_markers, &String.contains?(lower, &1)) ->
          {"spam", 0.86, "Demo-KI: enthält typische Werbe- oder Link-Muster."}

        String.length(String.replace(text, ~r/[^\p{L}]/u, "")) in 1..3 ->
          {"nonsense", 0.62, "Demo-KI: kaum lesbarer Text."}

        true ->
          {"clean", 0.04, "Demo-KI: normale Rezension."}
      end

    Jason.encode!(%{language: language(text), state: state, score: score, reason: reason})
  end

  defp answer("quality_gate", _instructions, input) do
    candidate = section(input, "Candidate public response") || ""
    lower = String.downcase(candidate)

    issues =
      if Enum.any?(@promise_markers, &String.contains?(lower, &1)) do
        [
          %{
            severity: "warning",
            code: "unverified_promise",
            message:
              "Demo-KI: Die Antwort enthält ein Versprechen (Termin, Erstattung oder Garantie), das nicht durch hinterlegte Fakten gedeckt ist."
          }
        ]
      else
        []
      end

    Jason.encode!(%{status: if(issues == [], do: "pass", else: "warning"), issues: issues})
  end

  defp answer("review_query_plan", _instructions, _input), do: "{}"

  defp answer("product_analyst", instructions, input) do
    question = field(input, "Question") || ""

    {answer, caveat} =
      if String.contains?(instructions, "in English") do
        {"Demo AI: in a real installation the product analyst answers \"#{question}\" from your reviews, incidents, feature requests and releases, with linked evidence. The figures and lists on this page are computed from the demo data without AI.",
         "Simulated answer: no AI provider is called in demo mode."}
      else
        {"Demo-KI: In einer echten Installation beantwortet der Produkt-Analyst „#{question}“ aus euren Reviews, Incidents, Feature-Wünschen und Releases, mit verlinkten Belegen. Die Zahlen und Listen auf dieser Seite sind ohne KI aus den Demo-Daten berechnet.",
         "Simulierte Antwort: Im Demo-Modus wird kein KI-Anbieter aufgerufen."}
      end

    Jason.encode!(%{answer: answer, evidence: [], caveats: [caveat]})
  end

  # ASO operations (owner: ASO area): JSON example proposals, see MetriOwl.ASO.DemoAI
  defp answer(op, instructions, input) when op in ["aso_suggest", "aso_localize", "aso_keywords"],
    do: MetriOwl.ASO.DemoAI.answer(op, instructions, input)

  defp answer(_op, _instructions, _input),
    do: "Demo-KI aktiv: Im Demo-Modus wird kein KI-Anbieter aufgerufen und es entstehen keine Kosten."

  # -- parsing helpers -----------------------------------------------------------------------------------------------

  # Value of a one-line `Key: value` part of the prompt input.
  defp field(input, key) do
    case Regex.run(~r/^#{Regex.escape(key)}: (.*)$/m, input) do
      [_, value] -> String.trim(value)
      _ -> nil
    end
  end

  # Text after a `Heading…:\n` line up to the next blank line.
  defp section(input, heading) do
    case Regex.run(~r/^#{Regex.escape(heading)}[^\n]*:\n(.*?)(?:\n\n|\z)/ms, input) do
      [_, value] -> value |> String.trim() |> then(&if(&1 == "", do: nil, else: &1))
      _ -> nil
    end
  end

  defp rating(input) do
    case Regex.run(~r/Rating: (\d)\/5/, input) do
      [_, digit] -> String.to_integer(digit)
      _ -> 3
    end
  end

  defp sentiment(rating) when rating >= 4, do: :positive
  defp sentiment(3), do: :neutral
  defp sentiment(_), do: :negative

  defp available_labels(input) do
    case String.split(input, "Available labels:\n", parts: 2) do
      [_, list] ->
        list
        |> String.split("\n")
        |> Enum.map(&(&1 |> String.split(":", parts: 2) |> hd() |> String.trim()))
        |> Enum.reject(&(&1 == ""))

      _ ->
        []
    end
  end

  defp target_language(instructions) do
    Enum.find_value(@target_languages, "de", fn {name, code} ->
      if String.contains?(instructions, "into " <> name), do: code
    end)
  end

  @doc false
  def language(text) do
    words = text |> String.downcase() |> String.split(~r/[^\p{L}]+/u, trim: true)

    {code, hits} =
      @stop_words
      |> Enum.map(fn {code, stop} -> {code, Enum.count(words, &(&1 in stop))} end)
      |> Enum.max_by(&elem(&1, 1))

    if hits == 0, do: "de", else: code
  end
end

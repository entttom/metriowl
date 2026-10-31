defmodule ReviewRelay.DemoSeed.Content do
  @moduledoc """
  Text pools and app definitions of the demo seed (ported from `src/scripts/demo-seed.ts`): review texts per topic
  and language (German, English, French, Spanish), responses, nicknames, territories and the three demo apps with
  their version history (days ago).
  """

  @topic_labels %{
    "praise" => ["praise"],
    "crash" => ["crash"],
    "login" => ["login"],
    "performance" => ["performance"],
    "pricing" => ["pricing"],
    "feature" => ["feature-request"],
    "ui" => ["ui"],
    "sync" => ["bug"],
    "support" => ["support"],
    "mixed" => ["other", "ui"]
  }

  @features %{
    pulse: %{
      "de" => ["die Trainingspläne", "das Intervalltraining", "die Apple-Watch-App", "die Laufstatistiken"],
      "en" => ["the training plans", "interval training", "the Apple Watch app", "the running stats"]
    },
    budget: %{
      "de" => ["die Budgetübersicht", "der Belegscanner", "die Monatsauswertung", "das Widget"],
      "en" => ["the budget overview", "the receipt scanner", "the monthly report", "the widget"]
    },
    cook: %{
      "de" => ["die Einkaufsliste", "der Wochenplaner", "der Rezept-Import", "die Schritt-für-Schritt-Ansicht"],
      "en" => ["the shopping list", "the meal planner", "the recipe import", "the step-by-step mode"]
    }
  }

  # {title, body} or {title, body, german translation} for fr/es.
  @texts %{
    "praise" => %{
      "de" => [
        {"Beste App ihrer Art",
         "Ich nutze die App jetzt seit über einem Jahr täglich. {feature} ist einfach durchdacht und alles funktioniert zuverlässig. Weiter so!"},
        {"Super!", "Übersichtlich, schnell und ohne nervige Werbung. Genau so muss das sein."},
        {"Hat meinen Alltag verändert", "Endlich eine App, die wirklich hilft. Besonders {feature} nutze ich ständig."},
        {"Top Update", "Mit dem letzten Update ist die App nochmal deutlich besser geworden. Danke an das Team!"},
        {"Klare Empfehlung",
         "Habe schon viele Alternativen ausprobiert, das hier ist mit Abstand die beste. Fünf Sterne verdient."},
        {"Sehr zufrieden", "Macht genau was sie soll. Der Support hat mir letztens auch super schnell geholfen."}
      ],
      "en" => [
        {"Love it", "Been using this daily for months. {feature} is fantastic and everything just works."},
        {"Exactly what I needed", "Clean design, no clutter, fast. Worth every cent."},
        {"Great app", "Simple to use and really well thought out. The latest update made it even better."},
        {"Five stars", "I tried at least five other apps before this one. Nothing comes close, especially {feature}."},
        {"Fantastic support", "Had a question and got a helpful answer within a few hours. Rare these days!"}
      ],
      "fr" => [
        {"Excellente application", "Je l'utilise tous les jours, elle est simple et efficace. Merci à l'équipe !",
         "Ich benutze sie jeden Tag, sie ist einfach und effizient. Danke an das Team!"},
        {"Parfait", "Interface claire et aucune publicité. Je recommande vivement.",
         "Übersichtliche Oberfläche und keine Werbung. Sehr empfehlenswert."}
      ],
      "es" => [
        {"Muy buena", "La uso todos los días y funciona perfectamente. ¡Gracias!",
         "Ich nutze sie jeden Tag und sie funktioniert perfekt. Danke!"},
        {"Recomendada", "Fácil de usar y muy completa. La mejor app que he probado.",
         "Einfach zu bedienen und sehr umfangreich. Die beste App, die ich ausprobiert habe."}
      ]
    },
    "crash" => %{
      "de" => [
        {"Stürzt ständig ab",
         "Seit dem letzten Update stürzt die App jedes Mal ab, sobald ich {feature} öffne. Neu installieren hat nichts gebracht."},
        {"Absturz beim Start",
         "Die App startet nicht mehr, der Bildschirm wird kurz weiß und dann bin ich wieder am Homescreen. iPhone 15, aktuelles iOS."},
        {"Unbrauchbar nach Update",
         "Nach dem Update friert alles ein und schließt sich. So kann ich die App nicht nutzen."},
        {"Crash beim Speichern",
         "Jedes Mal wenn ich etwas speichern will, schließt sich die App und die Daten sind weg. Sehr ärgerlich."}
      ],
      "en" => [
        {"Crashes constantly",
         "Since the update the app crashes every time I open {feature}. Reinstalling didn't help."},
        {"Won't open", "App closes immediately on launch. Was working fine last week."},
        {"Crash after update", "Freezes and then closes. Lost my data twice now. Please fix asap."}
      ],
      "fr" => [
        {"Plante sans arrêt", "Depuis la mise à jour, l'application plante à chaque ouverture.",
         "Seit dem Update stürzt die App bei jedem Öffnen ab."}
      ],
      "es" => [
        {"Se cierra sola", "Desde la última actualización la app se cierra al abrirla. Inservible.",
         "Seit dem letzten Update schließt sich die App beim Öffnen. Unbrauchbar."}
      ]
    },
    "login" => %{
      "de" => [
        {"Login geht nicht",
         "Ich werde ständig ausgeloggt und kann mich danach nicht mehr anmelden. Passwort zurücksetzen hilft auch nicht."},
        {"Anmeldung mit Apple-ID kaputt",
         "Sign in with Apple endet immer in einer Fehlermeldung. Komme nicht mehr an meine Daten."},
        {"Bestätigungs-Mail kommt nie an",
         "Habe mich registriert, aber die Bestätigungs-Mail kommt einfach nicht an. Auch nicht im Spam."}
      ],
      "en" => [
        {"Can't log in", "Keeps logging me out and then says my password is wrong. Reset email never arrives."},
        {"Login loop", "Stuck in a login loop after the update. Google sign-in just spins forever."}
      ],
      "fr" => [
        {"Connexion impossible", "Impossible de me connecter depuis hier, le mot de passe est refusé.",
         "Seit gestern kann ich mich nicht anmelden, das Passwort wird abgelehnt."}
      ]
    },
    "performance" => %{
      "de" => [
        {"Sehr langsam geworden", "Die App braucht inzwischen fast zehn Sekunden zum Starten. {feature} lädt ewig."},
        {"Akku-Fresser", "Seit dem Update zieht die App im Hintergrund massiv Akku. 20 % am Tag nur durch diese App."},
        {"Ruckelt", "Scrollen ruckelt stark, vor allem bei längeren Listen. Auf dem alten iPhone kaum benutzbar."}
      ],
      "en" => [
        {"So slow", "Takes forever to load. {feature} sometimes doesn't load at all."},
        {"Battery drain", "This app is draining my battery in the background. Please look into it."}
      ],
      "es" => [
        {"Muy lenta", "La aplicación tarda mucho en cargar desde la actualización.",
         "Die App lädt seit dem Update sehr lange."}
      ]
    },
    "pricing" => %{
      "de" => [
        {"Abo viel zu teuer",
         "Früher war {feature} kostenlos, jetzt nur noch im Abo. 9,99 € im Monat ist einfach zu viel."},
        {"Abzocke",
         "Nach dem Probezeitraum wurde sofort das Jahresabo abgebucht, ohne Erinnerung. Gibt es eine Rückerstattung?"},
        {"Kauf nicht wiederhergestellt",
         "Habe Premium gekauft, nach dem Gerätewechsel ist alles weg. Wiederherstellen funktioniert nicht."}
      ],
      "en" => [
        {"Subscription is too expensive",
         "Used to be a one-time purchase, now everything is behind a subscription. Not cool."},
        {"Charged twice", "I was charged twice for the yearly plan. Support hasn't answered yet."}
      ],
      "fr" => [
        {"Trop cher", "L'abonnement est beaucoup trop cher pour ce que propose l'application.",
         "Das Abo ist viel zu teuer für das, was die App bietet."}
      ]
    },
    "feature" => %{
      "de" => [
        {"Bitte Dark Mode",
         "Tolle App, aber bitte bringt endlich einen Dark Mode. Abends ist das helle Design sehr anstrengend."},
        {"Dunkelmodus fehlt", "Ein dunkles Design wäre super, besonders für die Nutzung am Abend. Sonst alles top."},
        {"Export als CSV",
         "Ich würde meine Daten gerne als CSV oder PDF exportieren können, z. B. für die Steuer oder meinen Coach."},
        {"Widget für den Homescreen",
         "Ein Widget für den Sperrbildschirm wäre genial. Dann müsste ich die App nicht jedes Mal öffnen."},
        {"Familienfreigabe",
         "Bitte eine Möglichkeit, {feature} mit meiner Partnerin zu teilen. Familienfreigabe wäre ideal."},
        {"iPad-Version", "Gute App, aber auf dem iPad nur hochskaliert. Eine echte iPad-Version wäre toll."}
      ],
      "en" => [
        {"Dark mode please", "Great app, but please add a dark mode. The white screen is blinding at night."},
        {"Need CSV export", "Would love to export my data as CSV or PDF. Otherwise perfect."},
        {"Widget?", "A home screen widget would make this app perfect."},
        {"Apple Health integration", "Please sync with Apple Health so everything is in one place."}
      ],
      "fr" => [
        {"Mode sombre SVP", "Très bonne application, mais il manque un mode sombre.",
         "Sehr gute App, aber es fehlt ein Dark Mode."}
      ],
      "es" => [
        {"Modo oscuro", "Me encanta, pero por favor añadan un modo oscuro.",
         "Ich liebe sie, aber bitte fügt einen Dark Mode hinzu."}
      ]
    },
    "ui" => %{
      "de" => [
        {"Neues Design ist unübersichtlich",
         "Seit dem Redesign finde ich {feature} nicht mehr. Warum muss man alles umbauen, was funktioniert hat?"},
        {"Schrift zu klein", "Die Schrift ist teilweise sehr klein und die dynamische Schriftgröße wird ignoriert."},
        {"Zu viele Klicks",
         "Für einen einfachen Eintrag braucht man jetzt vier Klicks statt einem. Bitte vereinfachen."}
      ],
      "en" => [
        {"Confusing new layout", "The redesign hides {feature} behind two menus. Please bring back the old layout."},
        {"Buttons too small", "Hard to hit the buttons, especially with one hand. Otherwise good."}
      ]
    },
    "sync" => %{
      "de" => [
        {"Synchronisierung funktioniert nicht",
         "Daten zwischen iPhone und iPad werden nicht mehr abgeglichen. {feature} zeigt auf beiden Geräten etwas anderes."},
        {"Einträge verschwinden",
         "Manche Einträge sind nach einem Tag einfach weg. Das darf bei so einer App nicht passieren."},
        {"Bank-Sync kaputt", "Die Verbindung zur Bank bricht jeden Tag ab und ich muss mich neu anmelden."}
      ],
      "en" => [
        {"Sync is broken", "Changes on my phone don't show up on my tablet anymore. {feature} is out of sync."},
        {"Data missing", "Some entries vanished after the last sync. Please fix this, it's a data loss bug."}
      ]
    },
    "support" => %{
      "de" => [
        {"Keine Antwort vom Support",
         "Habe vor zwei Wochen den Support angeschrieben und bis heute keine Antwort bekommen."},
        {"Wie kann ich mein Konto löschen?",
         "Ich finde nirgends die Möglichkeit, mein Konto und meine Daten zu löschen. Bitte um Hilfe."}
      ],
      "en" => [
        {"No reply from support", "Emailed support three times, no answer. Very disappointing."},
        {"How do I cancel?", "Can't find how to cancel my subscription inside the app. Please help."}
      ]
    },
    "mixed" => %{
      "de" => [
        {"Gut, aber ausbaufähig",
         "Grundsätzlich eine gute App. {feature} könnte aber übersichtlicher sein und manchmal hakt es ein wenig."},
        {"Solide", "Macht was sie soll, aber nichts Besonderes. Für den Preis okay."}
      ],
      "en" => [
        {"Good but not great", "Does the job, but {feature} could be more intuitive. Some small bugs here and there."},
        {"Decent", "Solid app overall, a few rough edges."}
      ]
    }
  }

  @long_addons %{
    "de" => [
      "Ich möchte noch etwas ausführlicher werden, weil mir die App eigentlich sehr am Herzen liegt. Ich nutze sie seit Version 2 und habe sie mehreren Freunden empfohlen. In den letzten Monaten habe ich aber das Gefühl, dass neue Funktionen wichtiger sind als Stabilität. Konkret: Beim Wechsel zwischen den Tabs geht manchmal der Zustand verloren, die Suche findet ältere Einträge nicht, und die Benachrichtigungen kommen teilweise doppelt. Wenn das behoben ist, gebe ich gerne wieder fünf Sterne.",
      "Kurz zu meinem Setup, falls es hilft: iPhone 14 Pro, iOS 18, App frisch installiert, iCloud aktiv, kein VPN. Das Problem tritt reproduzierbar auf, wenn ich die App aus dem Hintergrund hole, nachdem sie länger als etwa eine Stunde nicht genutzt wurde. Ich habe bereits Cache geleert, mich ab- und wieder angemeldet und das Gerät neu gestartet."
    ],
    "en" => [
      "Let me elaborate a bit because I genuinely care about this app. I've been a paying user for almost three years and recommended it to my whole team. Lately it feels like new features matter more than reliability. Specifically: switching tabs sometimes resets the view, search doesn't find older entries, and notifications occasionally arrive twice. Fix those and I'll happily go back to five stars.",
      "Some details in case it helps the developers: Pixel 8, Android 15, fresh install, battery optimisation disabled for the app. It happens every time I resume the app after it has been in the background for a while. I already cleared the cache, logged out and in again and rebooted."
    ]
  }

  @responses %{
    "de" => %{
      positive: [
        "Vielen Dank für die tolle Bewertung! Es freut uns sehr, dass dir {app} gefällt. Viel Spaß weiterhin!",
        "Danke für dein Feedback und die fünf Sterne! Das motiviert das ganze Team.",
        "Herzlichen Dank! Deinen Vorschlag haben wir an unser Produktteam weitergegeben."
      ],
      negative: [
        "Danke für deine Rückmeldung und entschuldige die Unannehmlichkeiten. Das Problem ist uns bekannt und wir arbeiten mit Hochdruck an einer Lösung. Schreib uns gerne an support@demo.test, damit wir dir direkt helfen können.",
        "Das tut uns leid! Bitte aktualisiere auf die neueste Version – dort haben wir mehrere Stabilitätsprobleme behoben. Falls es weiterhin auftritt, melde dich bitte bei support@demo.test.",
        "Danke für den Hinweis. Wir haben uns den Fall angesehen und eine Korrektur ist bereits in Arbeit. Wir melden uns, sobald das Update verfügbar ist."
      ]
    },
    "en" => %{
      positive: [
        "Thank you so much for the kind words! We're thrilled you enjoy {app}.",
        "Thanks for the great review – it really motivates the whole team!",
        "Thank you! We've passed your suggestion on to our product team."
      ],
      negative: [
        "Thanks for letting us know, and sorry for the trouble. We're aware of the issue and working on a fix. Please reach out to support@demo.test so we can help you directly.",
        "We're sorry about that! Please update to the latest version, which includes several stability fixes. If it still happens, contact us at support@demo.test."
      ]
    },
    "fr" => %{
      positive: ["Merci beaucoup pour votre avis ! Nous sommes ravis que {app} vous plaise."],
      negative: [
        "Merci pour votre retour et désolés pour la gêne occasionnée. Nous travaillons sur une correction. Contactez-nous à support@demo.test."
      ]
    },
    "es" => %{
      positive: ["¡Muchas gracias por tu reseña! Nos alegra mucho que te guste {app}."],
      negative: [
        "Gracias por tu comentario y disculpa las molestias. Ya estamos trabajando en una solución. Escríbenos a support@demo.test."
      ]
    }
  }

  @nicknames ~w(Sonnenschein84 kathi.r Joggerin2024 TechnikFan MaxiM jlee_92 coffee&code Lena_K nightowl AppNutzer123
    BudgetQueen Heimkoch runner_tom Anni mobilemike GreenTea Clara Fabi_93 OliverW Pauline Niko) ++
               [
                 "Bernd aus Graz",
                 "Sarah M.",
                 "Marco P.",
                 "Thomas K.",
                 "Léa D.",
                 "Javier R.",
                 "Steffi aus Wien",
                 "J. Fischer",
                 "Ruth S."
               ]

  @google_names [
    "Julia Becker",
    "Martin Gruber",
    "Sophie Wagner",
    "Lukas Hofmann",
    "Emma Schulz",
    "David Klein",
    "Laura Moser",
    "Jonas Bauer",
    "Hannah Weiß",
    "Felix Lang",
    "Maria Pichler",
    "Chris Taylor",
    "Amélie Martin",
    "Lucía García"
  ]

  @territories %{
    "de" => [{"DEU", 6}, {"AUT", 3}, {"CHE", 2}],
    "en" => [{"USA", 5}, {"GBR", 3}, {"CAN", 1}, {"AUS", 1}, {"IRL", 1}],
    "fr" => [{"FRA", 4}, {"BEL", 1}, {"CHE", 1}],
    "es" => [{"ESP", 3}, {"MEX", 2}]
  }

  @locales %{"de" => "de_DE", "en" => "en_US", "fr" => "fr_FR", "es" => "es_ES"}

  @apps [
    %{
      key: :pulse,
      name: "Pulse Fitness",
      apple_id: "6450000101",
      bundle_id: "test.demo.pulsefitness",
      package_name: nil,
      primary_locale: "de-DE",
      platforms: ["IOS"],
      weight: 40,
      sla_enabled: true,
      sla_low: 12,
      sla_normal: 48,
      requires_admin_approval: false,
      tone: "freundlich, motivierend, per Du",
      addressing: "Du",
      support_email: "support@demo.test",
      known_issues: "Apple-Watch-Sync nach watchOS-Update instabil (wird untersucht).",
      versions: %{
        "IOS" => [{"3.8.2", 95, 58}, {"3.9.0", 58, 30}, {"3.9.1", 30, 11}, {"4.0.0", 11, 0}],
        "ANDROID" => []
      }
    },
    %{
      key: :budget,
      name: "Haushaltsbuch Plus",
      apple_id: nil,
      bundle_id: nil,
      package_name: "test.demo.haushaltsbuch",
      primary_locale: "de-DE",
      platforms: ["ANDROID"],
      weight: 25,
      sla_enabled: false,
      sla_low: 4,
      sla_normal: 24,
      requires_admin_approval: false,
      tone: "sachlich, hilfsbereit, per Sie",
      addressing: "Sie",
      support_email: "hilfe@demo.test",
      known_issues: nil,
      versions: %{
        "IOS" => [],
        "ANDROID" => [{"2.14.0", 95, 50}, {"2.15.0", 50, 20}, {"2.15.3", 20, 0}]
      }
    },
    %{
      key: :cook,
      name: "Kochbuch Pro",
      apple_id: "6450000303",
      bundle_id: "test.demo.kochbuchpro",
      package_name: "test.demo.kochbuchpro",
      primary_locale: "de-AT",
      platforms: ["IOS", "ANDROID"],
      weight: 35,
      sla_enabled: true,
      sla_low: 24,
      sla_normal: 72,
      requires_admin_approval: true,
      tone: "herzlich, locker, per Du",
      addressing: "Du",
      support_email: "kochbuch@demo.test",
      known_issues: "Einkaufsliste-Sync wurde in 5.2.0 behoben.",
      versions: %{
        "IOS" => [{"5.1.0", 95, 40}, {"5.2.0", 40, 0}],
        "ANDROID" => [{"5.1.0", 95, 35}, {"5.2.0", 35, 6}, {"5.2.1", 6, 0}]
      }
    }
  ]

  def apps, do: @apps
  def topic_labels(topic), do: Map.fetch!(@topic_labels, topic)
  def nicknames, do: @nicknames
  def google_names, do: @google_names
  def territories(lang), do: Map.fetch!(@territories, lang)
  def locale(lang), do: Map.fetch!(@locales, lang)
  def long_addons(lang), do: Map.get(@long_addons, lang, [])

  @doc "Text pool for a topic and language, falling back to German or English like the Node.js seed."
  def texts(topic, lang) do
    pool = @texts |> Map.fetch!(topic) |> Map.get(lang, [])

    if pool != [] do
      {lang, pool}
    else
      fallback = if lang == "de", do: "de", else: "en"
      {fallback, @texts |> Map.fetch!(topic) |> Map.get(fallback, @texts["mixed"]["de"])}
    end
  end

  def responses(lang, tone), do: @responses |> Map.fetch!(lang) |> Map.fetch!(tone)

  def features(app_key, lang),
    do: @features |> Map.fetch!(app_key) |> Map.fetch!(if(lang == "de", do: "de", else: "en"))
end

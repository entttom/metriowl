defmodule ReviewRelay.Tenancy.Seeds do
  @moduledoc "Defaults inserted into every new tenant schema (`src/lib/db/seed.ts`): review labels and AI model prices."

  @default_labels [
    {"bug", "Bug", "Fehler oder fehlerhaftes Verhalten"},
    {"crash", "Absturz", "Crash, Freeze oder unerwartetes Beenden"},
    {"login", "Login", "Anmeldung, Konto oder Authentifizierung"},
    {"performance", "Performance", "Geschwindigkeit, Ladezeit oder Ressourcenverbrauch"},
    {"pricing", "Preis / Abo", "Preis, Kauf, Abo oder Bezahlinhalt"},
    {"feature-request", "Feature-Wunsch", "Wunsch nach neuer oder geänderter Funktion"},
    {"ui", "UI / Bedienung", "Darstellung, Bedienung oder Benutzerführung"},
    {"support", "Support", "Supportkontakt oder Hilfeanfrage"},
    {"praise", "Lob", "Positives Feedback oder Dank"},
    {"other", "Sonstiges", "Keiner anderen Kategorie eindeutig zuordenbar"}
  ]

  @doc "Idempotent (INSERT … ON CONFLICT DO NOTHING)."
  def run(tenant_id) do
    prefix = ReviewRelay.Tenancy.prefix(tenant_id)
    now = DateTime.utc_now()

    labels =
      Enum.map(@default_labels, fn {slug, name, description} ->
        %{
          id: "default:" <> slug,
          name: name,
          slug: slug,
          description: description,
          enabled: true,
          created_at: now,
          updated_at: now
        }
      end)

    prices =
      Enum.map(ReviewRelay.AI.Models.suggestions(), fn model ->
        %{
          model: model.id,
          input_per_million_usd: model.input_per_million_usd,
          output_per_million_usd: model.output_per_million_usd,
          updated_at: now
        }
      end)

    ReviewRelay.Repo.insert_all("review_labels", labels, prefix: prefix, on_conflict: :nothing)
    ReviewRelay.Repo.insert_all("ai_model_prices", prices, prefix: prefix, on_conflict: :nothing)
    :ok
  end
end

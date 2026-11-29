defmodule MetriOwl.ASO.APIOperations do
  @moduledoc """
  API operations of the ASO area (REST `/api/v1/aso/…` and MCP), see `MetriOwl.Public.Operations`.

  Reads need `aso:read`, every change `aso:write` (editor). The functions call the same domain functions as
  `MetriOwlWeb.AsoLive.App`, which check app access and the editor role themselves (`MetriOwl.ASO.Access`), so a
  token sees exactly what its user sees in the web. Apps the user may not access answer 404. Nothing is ever written
  to a store: "accepted" means "I will apply it myself", as in the web.
  """

  alias MetriOwl.ASO.{
    Access,
    Analyses,
    Conversion,
    KeywordIdeas,
    Listings,
    Localization,
    MetadataSync,
    Rules,
    Suggestions
  }

  alias MetriOwl.Public.Operation
  alias MetriOwl.UserError

  @stores ["apple", "google_play"]
  @fields Rules.all_fields()
  @read ["aso:read"]
  @write ["aso:write"]

  defp app_id, do: %{type: "string", description: "App id"}
  defp store, do: %{type: "string", enum: @stores}
  defp locale, do: %{type: "string", maxLength: 35, description: "BCP-47 locale such as de-DE"}

  defp field_list,
    do: %{
      type: "array",
      items: %{type: "string", enum: @fields},
      maxItems: length(@fields),
      description:
        "Listing fields (apple: #{Enum.join(Rules.fields("apple"), ", ")}; google_play: " <>
          "#{Enum.join(Rules.fields("google_play"), ", ")})"
    }

  def operations do
    reads() ++ writes()
  end

  defp reads do
    [
      Operation.new(
        name: "aso_apps_list",
        method: :get,
        path: "/v1/aso/apps",
        permissions: @read,
        summary: "ASO overview of all accessible apps: scores, locales, open issues and suggestions",
        paginated?: true,
        run: &__MODULE__.apps/2
      ),
      Operation.new(
        name: "aso_listings_list",
        method: :get,
        path: "/v1/aso/apps/:app_id/listings",
        permissions: @read,
        summary: "Current store listings of an app (every store and locale)",
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.listings/2
      ),
      Operation.new(
        name: "aso_listing_history_list",
        method: :get,
        path: "/v1/aso/apps/:app_id/listings/:store/:locale/history",
        permissions: @read,
        summary: "Observed changes of one listing, newest first (when we saw them, not when they were published)",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{app_id: app_id(), store: store(), locale: locale()},
          required: ["app_id", "store", "locale"]
        },
        run: &__MODULE__.history/2
      ),
      Operation.new(
        name: "aso_analyses_list",
        method: :get,
        path: "/v1/aso/apps/:app_id/analyses",
        permissions: @read,
        summary: "Latest rule analysis per store and locale (findings and score)",
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.analyses/2
      ),
      Operation.new(
        name: "aso_suggestions_list",
        method: :get,
        path: "/v1/aso/apps/:app_id/suggestions",
        permissions: @read,
        summary: "Stored suggestions of an app with rule checks, newest first",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            status: %{type: "string", enum: ["proposed", "accepted", "dismissed"]},
            store: store(),
            locale: locale(),
            field: %{type: "string", enum: @fields}
          },
          required: ["app_id"]
        },
        run: &__MODULE__.suggestions/2
      ),
      Operation.new(
        name: "aso_keywords_list",
        method: :get,
        path: "/v1/aso/apps/:app_id/keywords",
        permissions: @read,
        summary: "Keyword ideas from the app's reviews (mentions and ratings, no search volumes), most mentions first",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            category: %{
              type: "string",
              enum: ["existing_feature", "use_case", "strength", "descriptive", "requested_feature"]
            },
            status: %{type: "string", enum: ["suggested", "accepted", "dismissed"]},
            locale: %{type: "string", maxLength: 35, description: "Review language or locale"}
          },
          required: ["app_id"]
        },
        run: &__MODULE__.keywords/2
      ),
      Operation.new(
        name: "aso_localization_get",
        method: :get,
        path: "/v1/aso/apps/:app_id/localization",
        permissions: @read,
        summary: "Localization overview: locales, missing locales, duplicates, language mismatches, limits",
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.localization/2
      ),
      Operation.new(
        name: "aso_conversion_get",
        method: :get,
        path: "/v1/aso/apps/:app_id/conversion",
        permissions: @read,
        summary: "Product page conversion before and after observed listing changes (correlation, not causation)",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            from: %{type: "string", format: "date"},
            to: %{type: "string", format: "date"},
            period: %{type: "integer", enum: [7, 30, 90, 365]},
            country: %{type: "string", minLength: 2, maxLength: 2}
          },
          required: ["app_id"]
        },
        run: &__MODULE__.conversion/2
      )
    ]
  end

  defp writes do
    [
      Operation.new(
        name: "aso_listings_sync",
        method: :post,
        path: "/v1/aso/apps/:app_id/sync",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        summary: "Read the current store listings of an app from App Store Connect / Google Play (read only)",
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.sync/2
      ),
      Operation.new(
        name: "aso_listing_save",
        method: :put,
        path: "/v1/aso/apps/:app_id/listings/:store/:locale",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        idempotent?: true,
        summary: "Save a listing entered by hand (the whole listing: fields left out become empty)",
        input: %{
          type: "object",
          properties:
            Map.merge(
              %{
                app_id: app_id(),
                store: store(),
                locale: locale(),
                version_label: %{type: "string", maxLength: 80}
              },
              Map.new(@fields, &{&1, %{type: "string", maxLength: 10_000}})
            ),
          required: ["app_id", "store", "locale"]
        },
        run: &__MODULE__.save_listing/2
      ),
      Operation.new(
        name: "aso_analysis_run",
        method: :post,
        path: "/v1/aso/apps/:app_id/analyses",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        summary: "Run the rule analysis over every stored listing of an app",
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.analyze/2
      ),
      Operation.new(
        name: "aso_suggestions_generate",
        method: :post,
        path: "/v1/aso/apps/:app_id/suggestions",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        summary: "Generate AI suggestions for fields of one listing (checked against the store rules, never published)",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            store: store(),
            locale: locale(),
            fields: field_list(),
            variants: %{type: "integer", minimum: 1, maximum: 3}
          },
          required: ["app_id", "store", "locale", "fields"]
        },
        run: &__MODULE__.generate/2
      ),
      Operation.new(
        name: "aso_suggestion_decide",
        method: :post,
        path: "/v1/aso/suggestions/:id/decision",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        summary: "Accept or dismiss a suggestion (accepted means: I apply the text myself in the store)",
        input: %{
          type: "object",
          properties: %{id: %{type: "string"}, decision: %{type: "string", enum: ["accepted", "dismissed"]}},
          required: ["id", "decision"]
        },
        run: &__MODULE__.decide/2
      ),
      Operation.new(
        name: "aso_keywords_generate",
        method: :post,
        path: "/v1/aso/apps/:app_id/keywords",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        summary: "Recompute keyword ideas from the app's reviews (decided ideas keep their status)",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            locale: %{type: "string", maxLength: 35, description: "Only this review language"}
          },
          required: ["app_id"]
        },
        run: &__MODULE__.generate_keywords/2
      ),
      Operation.new(
        name: "aso_keyword_status_set",
        method: :post,
        path: "/v1/aso/keywords/:id/status",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        idempotent?: true,
        summary: "Set the status of a keyword idea (accepted means: I will use it manually)",
        input: %{
          type: "object",
          properties: %{id: %{type: "string"}, status: %{type: "string", enum: ["suggested", "accepted", "dismissed"]}},
          required: ["id", "status"]
        },
        run: &__MODULE__.keyword_status/2
      ),
      Operation.new(
        name: "aso_localization_suggest",
        method: :post,
        path: "/v1/aso/apps/:app_id/localization/suggestions",
        permissions: @write,
        min_role: "editor",
        read_only?: false,
        summary: "Generate AI translation suggestions from one locale to another (stored as suggestions)",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            from_locale: locale(),
            to_locale: locale(),
            fields: field_list(),
            store: store()
          },
          required: ["app_id", "from_locale", "to_locale", "fields"]
        },
        run: &__MODULE__.localize/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ reads

  @doc false
  def apps(actor, _input) do
    {:ok, Enum.map(Access.accessible_apps(actor), &app_row(actor, &1))}
  end

  # The same figures as the ASO overview page (`MetriOwlWeb.AsoLive.Index`).
  defp app_row(actor, app) do
    listings = Listings.list(actor, app.id)
    analyses = Analyses.latest(actor, app.id)
    open = Suggestions.list(actor, app.id, status: "proposed")

    scores =
      for store <- listings |> Enum.map(& &1.store) |> Enum.uniq() |> Enum.sort() do
        overall = Enum.find(analyses, &(&1.store == store and is_nil(&1.locale)))
        %{store: store, score: overall && overall.score}
      end

    %{
      app_id: app.id,
      name: app.name,
      scores: scores,
      last_sync: listings |> Enum.map(& &1.fetched_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end),
      locales: listings |> Enum.map(& &1.locale) |> Enum.uniq() |> length(),
      listings: length(listings),
      issues: analyses |> Enum.flat_map(& &1.findings) |> Enum.count(&(&1.severity in ["error", "warning"])),
      open_suggestions: length(open)
    }
  end

  @doc false
  def listings(actor, %{"app_id" => app_id}),
    do: with_app(actor, app_id, fn app -> {:ok, Listings.list(actor, app.id)} end)

  @doc false
  def history(actor, %{"app_id" => app_id, "store" => store, "locale" => locale}),
    do: with_app(actor, app_id, fn app -> {:ok, Listings.history(actor, app.id, store, locale)} end)

  @doc false
  def analyses(actor, %{"app_id" => app_id}),
    do: with_app(actor, app_id, fn app -> {:ok, Analyses.latest(actor, app.id)} end)

  @doc false
  def suggestions(actor, %{"app_id" => app_id} = input) do
    opts = [limit: 500] ++ list_opts(input, [:status, :store, :locale, :field])
    with_app(actor, app_id, fn app -> {:ok, Suggestions.list(actor, app.id, opts)} end)
  end

  @doc false
  def keywords(actor, %{"app_id" => app_id} = input) do
    opts = [limit: 500] ++ list_opts(input, [:category, :status, :locale])
    with_app(actor, app_id, fn app -> {:ok, KeywordIdeas.list(actor, app.id, opts)} end)
  end

  defp list_opts(input, keys) do
    Enum.flat_map(keys, fn key ->
      case input[Atom.to_string(key)] do
        nil -> []
        value -> [{key, value}]
      end
    end)
  end

  @doc false
  def localization(actor, %{"app_id" => app_id}),
    do: with_app(actor, app_id, fn app -> {:ok, Localization.overview(actor, app.id)} end)

  @doc false
  def conversion(actor, %{"app_id" => app_id} = input),
    do: with_app(actor, app_id, fn app -> {:ok, Conversion.report(actor, app.id, Conversion.filters(input))} end)

  # ------------------------------------------------------------------------------------------------ writes

  @doc false
  def sync(actor, %{"app_id" => app_id}), do: actor |> MetadataSync.sync_app(app_id) |> result()

  @doc false
  def save_listing(actor, %{"app_id" => app_id, "store" => store, "locale" => locale} = input) do
    attrs =
      for field <- ["version_label" | @fields], Map.has_key?(input, field), into: %{}, do: {field, input[field] || ""}

    actor |> Listings.save_manual(app_id, store, locale, attrs) |> result()
  end

  @doc false
  def analyze(actor, %{"app_id" => app_id}), do: actor |> Analyses.run(app_id, force: true) |> result()

  @doc false
  def generate(actor, %{"app_id" => app_id} = input) do
    with_app(actor, app_id, fn app ->
      with :ok <- ai_configured(actor) do
        opts = if input["variants"], do: [variants: input["variants"]], else: []

        actor
        |> Suggestions.generate(app.id, input["store"], input["locale"], input["fields"] || [], opts)
        |> created()
      end
    end)
  end

  @doc false
  def decide(actor, %{"id" => id, "decision" => decision}) do
    decision = if decision == "accepted", do: :accepted, else: :dismissed
    actor |> Suggestions.decide(id, decision) |> result()
  end

  @doc false
  def generate_keywords(actor, %{"app_id" => app_id} = input) do
    opts = if input["locale"], do: [locale: input["locale"]], else: []
    actor |> KeywordIdeas.generate(app_id, opts) |> result()
  end

  @doc false
  def keyword_status(actor, %{"id" => id, "status" => status}),
    do: actor |> KeywordIdeas.set_status(id, status) |> result()

  @doc false
  def localize(actor, %{"app_id" => app_id} = input) do
    with_app(actor, app_id, fn app ->
      with :ok <- ai_configured(actor) do
        opts = if input["store"], do: [store: input["store"]], else: []

        actor
        |> Localization.suggest(app.id, input["from_locale"], input["to_locale"], input["fields"] || [], opts)
        |> created()
      end
    end)
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp with_app(actor, app_id, fun) do
    case Access.fetch_app(actor, app_id) do
      {:ok, app} -> fun.(app)
      {:error, _} -> {:error, :not_found}
    end
  end

  # As in the web: without AI access there is nothing to generate.
  defp ai_configured(actor) do
    configured? =
      case Access.tenant_id(actor) do
        {:ok, tenant_id} -> MetriOwl.ASO.AIClient.configured?(tenant_id)
        :error -> false
      end

    if configured?,
      do: :ok,
      else:
        {:error,
         UserError.new(
           "KI ist nicht eingerichtet. Ein Admin kann sie unter KI-Einstellungen einrichten.",
           "AI is not configured. An administrator can set it up under AI settings."
         )}
  rescue
    _ ->
      {:error, UserError.new("KI ist nicht eingerichtet.", "AI is not configured.")}
  end

  defp created({:ok, value}), do: {:created, value}
  defp created(other), do: result(other)

  # The domain answers "not found" as a user error; the API answers 404 for it (unknown, foreign or hidden).
  defp result({:ok, _} = ok), do: ok
  defp result({:error, %UserError{en: en}}) when en in ["App not found.", "Record not found"], do: {:error, :not_found}

  defp result({:error, %UserError{} = error}) do
    if error == elem(Access.forbidden(), 1), do: {:error, {:forbidden, error}}, else: {:error, error}
  end

  defp result({:error, other}), do: {:error, other}
end

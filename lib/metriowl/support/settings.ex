defmodule MetriOwl.Support.Settings do
  @moduledoc """
  Support settings of an app and of the workspace (`MetriOwl.Support.SupportSetting`).

  * **Per app:** `expected_response` (what the chat of the SDK shows as the expected response time), `away_text`
    (`%{"de" => ..., "en" => ...}`, shown in the chat while the team is away), the switches `shake_enabled`,
    `screenshot_enabled` and `crash_prompt_enabled`. An app without a row has the defaults (no response time, no away
    text, all switches on).
  * **Workspace:** `retention_days` (7 to 3650, default 365) on the row with `app_id` NULL.

  `expected_response` is one of `expected_responses/0`; the SDK gets the code and the text in the device language
  (`expected_response_text/2`). `away_text/2` picks the text in the device language, otherwise English, otherwise nothing.

  Reads and writes go through the Ash resource with the actor (members read, tenant admins write, always with access to
  the app); every change writes the audit event `support.settings_changed` (changed keys only, never the texts).
  """
  use Gettext, backend: MetriOwlWeb.Gettext

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Support.{Attachment, SupportSetting}

  @expected ~w(few_minutes few_hours one_day few_days)
  @away_max 500
  @retention_range 7..3650

  @doc "Allowed values of `expected_response` (besides the empty string for \"no statement\")."
  def expected_responses, do: @expected

  @doc "The text of an expected response time in a locale (`\"de\"` or anything else for English); nil without one."
  @spec expected_response_text(String.t() | nil, String.t()) :: String.t() | nil
  def expected_response_text(code, locale) when code in @expected do
    Gettext.with_locale(MetriOwlWeb.Gettext, locale, fn -> expected_text(code) end)
  end

  def expected_response_text(_code, _locale), do: nil

  defp expected_text("few_minutes"), do: dgettext("support", "We usually reply within a few minutes.")
  defp expected_text("few_hours"), do: dgettext("support", "We usually reply within a few hours.")
  defp expected_text("one_day"), do: dgettext("support", "We usually reply within a day.")
  defp expected_text("few_days"), do: dgettext("support", "We usually reply within a few days.")

  @doc "Short label of an expected response time for the settings page."
  @spec expected_response_label(String.t() | nil) :: String.t()
  def expected_response_label("few_minutes"), do: dgettext("support", "Within a few minutes")
  def expected_response_label("few_hours"), do: dgettext("support", "Within a few hours")
  def expected_response_label("one_day"), do: dgettext("support", "Within a day")
  def expected_response_label("few_days"), do: dgettext("support", "Within a few days")
  def expected_response_label(_), do: dgettext("support", "No statement")

  @doc "The away text for a device language (`\"de\"` or anything else for English): that language, else English, else nil."
  @spec away_text(map() | nil, String.t()) :: String.t() | nil
  def away_text(texts, locale) when is_map(texts) do
    [Map.get(texts, locale), Map.get(texts, "en")]
    |> Enum.find(&(is_binary(&1) and String.trim(&1) != ""))
  end

  def away_text(_texts, _locale), do: nil

  @doc "The settings of an app as a map (defaults for an app without a row), read as the system (app endpoints)."
  @spec for_app(String.t(), String.t()) :: map()
  def for_app(tenant_id, app_id), do: app_id |> row(Tenancy.system_opts(tenant_id)) |> to_map()

  @doc "The settings of an app for an actor, `{:ok, map}` or `{:error, UserError}` without access to the app."
  @spec get(Actor.t(), String.t()) :: {:ok, map()} | {:error, UserError.t()}
  def get(%Actor{} = actor, app_id) do
    if Actor.can_access_app?(actor, app_id),
      do: {:ok, app_id |> row(Tenancy.opts(actor)) |> to_map()},
      else: {:error, not_found()}
  end

  @doc "Retention period of the workspace in days."
  @spec retention_days(String.t()) :: pos_integer()
  def retention_days(tenant_id), do: MetriOwl.Support.Retention.retention_days(tenant_id)

  @doc """
  Saves the settings of an app (admin). `params` (string keys): `expected_response`, `away_text_de`, `away_text_en`,
  `shake_enabled`, `screenshot_enabled`, `crash_prompt_enabled` (`"true"`/`"false"`/booleans; a missing switch keeps
  its value) and the workspace value `retention_days`.
  """
  @spec update(Actor.t(), String.t(), map()) :: :ok | {:error, UserError.t()}
  def update(%Actor{} = actor, app_id, params) when is_map(params) do
    with :ok <- admin(actor),
         :ok <- access(actor, app_id),
         {:ok, attrs} <- app_attrs(params),
         {:ok, retention} <- retention(params) do
      opts = Tenancy.opts(actor)
      current = row(app_id, opts)
      save_app(current, app_id, attrs, opts)
      if retention, do: save_retention(actor.tenant_id, retention, opts)

      Audit.log(actor.tenant_id, "support.settings_changed",
        entity_type: "app",
        entity_id: app_id,
        actor: actor,
        detail: %{keys: attrs |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort(), retention_days: retention}
      )

      :ok
    end
  end

  @doc "Bytes used by the attachments of an app (rows of `support_attachments`, visible to the actor's access)."
  @spec storage_bytes(Actor.t(), String.t()) :: non_neg_integer()
  def storage_bytes(%Actor{} = actor, app_id) do
    if Actor.can_access_app?(actor, app_id) do
      Attachment
      |> Ash.Query.filter(app_id == ^app_id)
      |> Ash.sum!(:bytes, Tenancy.system_opts(actor.tenant_id)) || 0
    else
      0
    end
  end

  # ------------------------------------------------------------------------------------------------ internals

  defp row(app_id, opts) do
    SupportSetting |> Ash.Query.filter(app_id == ^app_id) |> Ash.read_one!(opts)
  end

  defp to_map(nil) do
    %{
      expected_response: "",
      away_text: %{},
      shake_enabled: true,
      screenshot_enabled: true,
      crash_prompt_enabled: true,
      updated_at: nil
    }
  end

  defp to_map(%SupportSetting{} = row) do
    %{
      expected_response: row.expected_response,
      away_text: row.away_text || %{},
      shake_enabled: row.shake_enabled,
      screenshot_enabled: row.screenshot_enabled,
      crash_prompt_enabled: row.crash_prompt_enabled,
      updated_at: row.updated_at
    }
  end

  defp save_app(nil, app_id, attrs, opts),
    do: SupportSetting |> Ash.Changeset.for_create(:create, Map.put(attrs, :app_id, app_id), opts) |> Ash.create!()

  defp save_app(row, _app_id, attrs, opts),
    do: row |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update!()

  defp save_retention(tenant_id, days, opts) do
    case SupportSetting |> Ash.Query.filter(is_nil(app_id)) |> Ash.read_one!(Tenancy.system_opts(tenant_id)) do
      nil ->
        SupportSetting |> Ash.Changeset.for_create(:create, %{app_id: nil, retention_days: days}, opts) |> Ash.create!()

      row ->
        row |> Ash.Changeset.for_update(:update, %{retention_days: days}, opts) |> Ash.update!()
    end
  end

  defp app_attrs(params) do
    code = params |> Map.get("expected_response", "") |> to_string() |> String.trim()

    if code != "" and code not in @expected do
      {:error, UserError.new("Ungültige Antwortzeit.", "Invalid response time.")}
    else
      attrs = %{
        expected_response: code,
        away_text: %{"de" => away(params, "away_text_de"), "en" => away(params, "away_text_en")}
      }

      {:ok,
       Enum.reduce(~w(shake_enabled screenshot_enabled crash_prompt_enabled), attrs, fn key, acc ->
         case Map.fetch(params, key) do
           {:ok, value} -> Map.put(acc, String.to_existing_atom(key), value in [true, "true", "1", "on"])
           :error -> acc
         end
       end)}
    end
  end

  defp away(params, key) do
    params
    |> Map.get(key, "")
    |> to_string()
    |> String.replace(<<0>>, "")
    |> String.trim()
    |> String.slice(0, @away_max)
  end

  defp retention(%{"retention_days" => value}) when value not in [nil, ""] do
    case Integer.parse(to_string(value)) do
      {days, ""} when days in @retention_range ->
        {:ok, days}

      _ ->
        {:error,
         UserError.new(
           "Die Aufbewahrung muss zwischen 7 und 3650 Tagen liegen.",
           "Retention must be between 7 and 3650 days."
         )}
    end
  end

  defp retention(_params), do: {:ok, nil}

  defp admin(actor) do
    if Actor.admin?(actor),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Nur Admins dürfen die Support-Einstellungen ändern.",
           "Only admins can change the support settings."
         )}
  end

  defp access(actor, app_id) do
    if Actor.can_access_app?(actor, app_id), do: :ok, else: {:error, not_found()}
  end

  defp not_found, do: UserError.new("App nicht gefunden.", "App not found.")
end

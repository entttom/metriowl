defmodule ReviewRelay.ASO.KeywordIdeas do
  @moduledoc """
  Keyword *ideas* mined from the app's own reviews (`AsoKeywordIdea`). **Owner: ASO agent (4). Consumer: UI agent
  (tab "Keywords").** Stub: no ideas.

  ## Honesty rules

  * An idea is a term customers use in reviews, with `mentions` and `rating_avg`. There are **no search volumes, no
    rankings, no difficulty scores** – nothing the data does not contain. The UI labels every idea *Vorschlag*
    (suggestion).
  * Rule-based extraction per review language (n-grams, stopwords per language, minimum mentions, rating-aware);
    `category`: `"existing_feature"` (also in the description/release notes or praised), `"use_case"`, `"strength"`,
    `"descriptive"`, `"requested_feature"` (patterns such as "wish", "missing", "please add", "wünsche", "fehlt").
    Requested features must not be promoted in a listing (they are not offered): the UI says so.
  * `evidence` holds up to 5 review ids; review text passes the existing privacy redaction before any optional AI step
    (operation `aso_keywords`, only to group/label, bounded by the evidence).

  ## Functions

  * `generate/3` (`opts`: `locale`, `min_mentions` (default 3), `limit` (default 50)) – recomputes ideas, keeps the
    status of ideas already decided (unique `[app_id, locale, term]`). Needs editor rights, audited.
  * `list/3` (`opts`: `locale`, `category`, `status`, `limit`) – stored ideas, most mentions first.
  * `set_status/3` – `"suggested" | "accepted" | "dismissed"`; "accepted" means "I will use it manually".
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Stub
  alias ReviewRelay.UserError

  @type idea :: %{
          id: String.t(),
          app_id: String.t(),
          locale: String.t(),
          term: String.t(),
          category: String.t(),
          mentions: pos_integer(),
          rating_avg: float() | nil,
          evidence: [String.t()],
          status: String.t(),
          generated_at: DateTime.t()
        }

  @type opts :: [
          locale: String.t(),
          category: String.t(),
          status: String.t(),
          min_mentions: pos_integer(),
          limit: pos_integer()
        ]

  @doc "Generates and stores ideas. Stub: `{:ok, []}`."
  @spec generate(Actor.t(), String.t(), opts()) :: {:ok, [idea()]} | {:error, UserError.t()}
  def generate(_actor, _app_id, _opts \\ []), do: {:ok, []}

  @doc "Stored ideas. Stub: `[]`."
  @spec list(Actor.t(), String.t(), opts()) :: [idea()]
  def list(_actor, _app_id, _opts \\ []), do: []

  @doc ~S|Sets the status of an idea (`"suggested"`, `"accepted"`, `"dismissed"`).|
  @spec set_status(Actor.t(), String.t(), String.t()) :: {:ok, idea()} | {:error, UserError.t()}
  def set_status(_actor, _id, _status), do: Stub.not_available()
end

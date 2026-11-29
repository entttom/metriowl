defmodule MetriOwl.Reviews.SavedViews do
  @moduledoc """
  Saved work-queue views per user (`src/lib/saved-views.ts`, `/api/reviews/views/create|delete`): name ≤ 80,
  query string restricted to the work-queue keys, values ≤ 200 characters, sorted by name, owner only.
  """

  require Ash.Query

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.{Records, SavedReviewView, WorkQueue}
  alias MetriOwl.Tenancy

  def for_user(%Actor{} = actor) do
    user_id = actor.user_id

    SavedReviewView
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  @doc "Keeps only work-queue keys with non-blank values (trimmed, ≤ 200 characters)."
  def normalize_query(raw) do
    raw
    |> to_string()
    |> String.trim()
    |> String.trim_leading("?")
    |> URI.query_decoder()
    |> Enum.reduce([], fn {key, value}, acc ->
      value = String.trim(value)

      if key in WorkQueue.query_keys() and value != "",
        do: List.keystore(acc, key, 0, {key, String.slice(value, 0, 200)}),
        else: acc
    end)
    |> URI.encode_query()
  rescue
    _ -> ""
  end

  def save(%Actor{} = actor, name, query) do
    case create_view(actor, name, query) do
      {:ok, view} -> {:ok, {"Ansicht „#{view.name}“ wurde gespeichert.", "View “#{view.name}” was saved."}}
      error -> error
    end
  end

  @doc "Saves a view like `save/3`; returns `{:ok, view}` or `{:error, {de, en}}`."
  def create_view(%Actor{} = actor, name, query) do
    name = String.trim(to_string(name || ""))

    if name == "" or String.length(name) > 80 do
      {:error,
       {"Bitte einen Namen mit maximal 80 Zeichen eingeben.", "Please enter a name with at most 80 characters."}}
    else
      query_string = normalize_query(query)

      view =
        SavedReviewView
        |> Ash.Changeset.for_create(:create, %{user_id: actor.user_id, name: name, query_string: query_string})
        |> Ash.create!(Tenancy.opts(actor))

      MetriOwl.Audit.log(actor.tenant_id, "review_view.created",
        entity_type: "saved_review_view",
        entity_id: view.id,
        user_id: actor.user_id,
        actor: Records.actor_label(actor),
        detail: %{name: name, queryString: query_string}
      )

      {:ok, view}
    end
  end

  def delete(%Actor{} = actor, view_id) do
    view =
      if view_id in [nil, ""],
        do: nil,
        else: Enum.find(for_user(actor), &(&1.id == view_id))

    if view do
      Ash.destroy!(view, Tenancy.opts(actor))

      MetriOwl.Audit.log(actor.tenant_id, "review_view.deleted",
        entity_type: "saved_review_view",
        entity_id: view.id,
        user_id: actor.user_id,
        actor: Records.actor_label(actor)
      )

      {:ok, {"Gespeicherte Ansicht wurde gelöscht.", "The saved view was deleted."}}
    else
      {:error, {"Die gespeicherte Ansicht wurde nicht gefunden.", "The saved view was not found."}}
    end
  end
end

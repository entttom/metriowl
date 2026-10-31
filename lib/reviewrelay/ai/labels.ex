defmodule ReviewRelay.AI.Labels do
  @moduledoc """
  Review labels (`src/app/api/labels/create|update/route.ts`, `src/lib/review-labels.ts` list helpers).
  The templates page of the Reviews area renders the forms and calls `create/2` / `update/3`; both run the
  `ReviewLabel` actions as the given actor (admin policy) and return bilingual feedback.
  """

  require Ash.Query

  alias ReviewRelay.AI.{Feedback, ReviewLabel}
  alias ReviewRelay.{Tenancy, UserError}

  @slug ~r/^[a-z0-9-]{2,64}$/

  @doc "All labels, ordered by name."
  def list(%ReviewRelay.Actor{} = actor) do
    ReviewLabel |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))
  end

  @doc "Enabled labels (system read, used by the classifier)."
  def enabled(tenant_id) do
    ReviewLabel
    |> Ash.Query.filter(enabled == true)
    |> Ash.Query.sort(created_at: :asc, slug: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  Creates a label from form params (`name`, `slug`, `description`).
  Returns `{:ok, label, %Feedback{}}` or `{:error, %UserError{} | %Feedback{}}`.
  """
  def create(%ReviewRelay.Actor{} = actor, params) do
    name = params |> param("name") |> String.trim()
    slug = params |> param("slug") |> String.trim() |> String.downcase()
    description = params |> param("description") |> String.trim() |> then(&if(&1 == "", do: nil, else: &1))

    cond do
      name == "" ->
        {:error, UserError.new("Bitte einen Label-Namen eingeben.", "Please enter a label name.")}

      not Regex.match?(@slug, slug) ->
        {:error,
         Feedback.with_detail(
           "Der Label-Slug ist ungültig.",
           "The label slug is invalid.",
           "Erlaubt sind 2–64 Kleinbuchstaben, Zahlen und Bindestriche.",
           "Allowed are 2–64 lowercase letters, digits and hyphens."
         )}

      slug_taken?(actor, slug) ->
        {:error, UserError.new("Dieser Label-Slug ist bereits vergeben.", "This label slug is already taken.")}

      true ->
        ReviewLabel
        |> Ash.Changeset.for_create(:create, %{name: name, slug: slug, description: description}, actor: actor)
        |> Ash.create(Tenancy.opts(actor))
        |> case do
          {:ok, label} ->
            {:ok, label, Feedback.new("Label „#{name}“ wurde angelegt.", "Label “#{name}” was created.")}

          {:error, error} ->
            {:error, ash_error(error)}
        end
    end
  end

  @doc """
  Updates a label from form params (`labelId`, `name`, `description`, `enabled` = "1").
  Returns `{:ok, label, %Feedback{}}` or `{:error, %UserError{}}`.
  """
  def update(%ReviewRelay.Actor{} = actor, params) do
    label_id = param(params, "labelId")
    name = params |> param("name") |> String.trim()
    description = params |> param("description") |> String.trim() |> then(&if(&1 == "", do: nil, else: &1))

    with {:ok, label} <- fetch(actor, label_id),
         :ok <-
           if(name == "",
             do: {:error, UserError.new("Bitte einen Label-Namen eingeben.", "Please enter a label name.")},
             else: :ok
           ) do
      label
      |> Ash.Changeset.for_update(
        :update,
        %{name: name, description: description, enabled: param(params, "enabled") == "1"},
        actor: actor
      )
      |> Ash.update(Tenancy.opts(actor))
      |> case do
        {:ok, label} ->
          {:ok, label, Feedback.new("Label „#{name}“ wurde gespeichert.", "Label “#{name}” was saved.")}

        {:error, error} ->
          {:error, ash_error(error)}
      end
    end
  end

  defp fetch(actor, id) when is_binary(id) and id != "" do
    case Ash.get(ReviewLabel, id, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, %ReviewLabel{} = label} -> {:ok, label}
      {:error, %Ash.Error.Forbidden{}} -> {:error, forbidden()}
      _ -> {:error, not_found()}
    end
  end

  defp fetch(_actor, _id), do: {:error, not_found()}

  defp slug_taken?(actor, slug) do
    ReviewLabel |> Ash.Query.filter(slug == ^slug) |> Ash.exists?(Tenancy.opts(actor))
  end

  defp not_found, do: UserError.new("Das Label wurde nicht gefunden.", "The label was not found.")

  defp forbidden,
    do: UserError.new("Für diese Aktion fehlen die Berechtigungen.", "You do not have permission for this action.")

  defp ash_error(%Ash.Error.Forbidden{}), do: forbidden()

  defp ash_error(_error),
    do:
      UserError.new(
        "Die Datenbankoperation ist fehlgeschlagen.",
        "The database operation failed."
      )

  defp param(params, key), do: to_string(Map.get(params, key) || "")
end

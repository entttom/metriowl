defmodule Revadra.Reviews.Labels do
  @moduledoc """
  Label administration on the templates page (`/api/labels/create`, `/api/labels/update`). Labels are the AI resource
  `Revadra.AI.ReviewLabel`; this module only validates the form and calls its actions as the acting admin.
  """

  require Ash.Query

  alias Revadra.Actor
  alias Revadra.AI.ReviewLabel
  alias Revadra.Reviews.Records
  alias Revadra.Tenancy

  def list(%Actor{} = actor), do: ReviewLabel |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

  def enabled(tenant_id) do
    ReviewLabel
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.sort_by(&String.downcase(&1.name))
  end

  def get(tenant_id, id) when is_binary(id) and id != "" do
    Ash.get!(ReviewLabel, id, Tenancy.system_opts(tenant_id, error?: false))
  rescue
    _ -> nil
  end

  def get(_tenant_id, _id), do: nil

  @doc "Creates a label. Returns `{:ok, {de, en}}` or `{:error, {de, en}, detail | nil}`."
  def create(%Actor{} = actor, params) do
    name = params |> Map.get("name", "") |> to_string() |> String.trim()
    slug = params |> Map.get("slug", "") |> to_string() |> String.trim() |> String.downcase()
    description = blank(params |> Map.get("description", "") |> to_string() |> String.trim())

    cond do
      name == "" ->
        {:error, {"Bitte einen Label-Namen eingeben.", "Please enter a label name."}, nil}

      not Regex.match?(~r/^[a-z0-9-]{2,64}$/, slug) ->
        {:error, {"Der Label-Slug ist ungültig.", "The label slug is invalid."},
         {"Erlaubt sind 2–64 Kleinbuchstaben, Zahlen und Bindestriche.",
          "Allowed are 2–64 lowercase letters, digits and hyphens."}}

      ReviewLabel |> Ash.Query.filter(slug == ^slug) |> Ash.exists?(Tenancy.system_opts(actor.tenant_id)) ->
        {:error, {"Dieser Label-Slug ist bereits vergeben.", "This label slug is already taken."}, nil}

      true ->
        label =
          ReviewLabel
          |> Ash.Changeset.for_create(:create, %{name: name, slug: slug, description: description, enabled: true})
          |> Ash.create!(Tenancy.opts(actor))

        Revadra.Audit.log(actor.tenant_id, "label.created",
          entity_type: "review_label",
          entity_id: label.id,
          user_id: actor.user_id,
          actor: Records.actor_label(actor),
          detail: %{name: name, slug: slug}
        )

        {:ok, {"Label „#{name}“ wurde angelegt.", "Label “#{name}” was created."}}
    end
  end

  def update(%Actor{} = actor, params) do
    label = get(actor.tenant_id, Map.get(params, "labelId"))
    name = params |> Map.get("name", "") |> to_string() |> String.trim()
    description = blank(params |> Map.get("description", "") |> to_string() |> String.trim())
    enabled = Map.get(params, "enabled") == "1"

    cond do
      is_nil(label) ->
        {:error, {"Das Label wurde nicht gefunden.", "The label was not found."}, nil}

      name == "" ->
        {:error, {"Bitte einen Label-Namen eingeben.", "Please enter a label name."}, nil}

      true ->
        label
        |> Ash.Changeset.for_update(:update, %{name: name, description: description, enabled: enabled})
        |> Ash.update!(Tenancy.opts(actor))

        Revadra.Audit.log(actor.tenant_id, "label.updated",
          entity_type: "review_label",
          entity_id: label.id,
          user_id: actor.user_id,
          actor: Records.actor_label(actor),
          detail: %{name: name, enabled: enabled}
        )

        {:ok, {"Label „#{name}“ wurde gespeichert.", "Label “#{name}” was saved."}}
    end
  end

  defp blank(""), do: nil
  defp blank(value), do: value
end

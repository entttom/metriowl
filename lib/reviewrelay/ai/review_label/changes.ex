defmodule ReviewRelay.AI.ReviewLabel.Normalize do
  @moduledoc "Trims name/description (empty description → nil) and lowercases the slug (`/api/labels/*`)."
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> update(:name, &String.trim/1)
    |> update(:slug, &(&1 |> String.trim() |> String.downcase()))
    |> update(:description, fn value ->
      case String.trim(value) do
        "" -> nil
        trimmed -> trimmed
      end
    end)
  end

  defp update(changeset, attribute, fun) do
    if Ash.Changeset.changing_attribute?(changeset, attribute) do
      case Ash.Changeset.get_attribute(changeset, attribute) do
        value when is_binary(value) -> Ash.Changeset.force_change_attribute(changeset, attribute, fun.(value))
        _ -> changeset
      end
    else
      changeset
    end
  end
end

defmodule ReviewRelay.AI.ReviewLabel.Validate do
  @moduledoc "Label validation of `/api/labels/create` and `/api/labels/update` (name required, slug `[a-z0-9-]{2,64}`)."
  use Ash.Resource.Validation

  @slug ~r/^[a-z0-9-]{2,64}$/

  @impl true
  def validate(changeset, _opts, _context) do
    name = Ash.Changeset.get_attribute(changeset, :name)
    slug = Ash.Changeset.get_attribute(changeset, :slug)

    cond do
      not is_binary(name) or String.trim(name) == "" ->
        {:error, field: :name, message: "Please enter a label name."}

      changeset.action_type == :create and not (is_binary(slug) and Regex.match?(@slug, slug)) ->
        {:error, field: :slug, message: "The label slug is invalid."}

      true ->
        :ok
    end
  end
end

defmodule ReviewRelay.AI.ReviewLabel.Audit do
  @moduledoc "Writes `label.created` / `label.updated` with the acting user (like the TS routes)."
  use Ash.Resource.Change

  @impl true
  def change(changeset, opts, context) do
    Ash.Changeset.after_action(changeset, fn changeset, label ->
      tenant_id = ReviewRelay.Tenancy.tenant_id_from_prefix(changeset.tenant)

      detail =
        case opts[:event] do
          "label.created" -> Jason.OrderedObject.new(name: label.name, slug: label.slug)
          _ -> Jason.OrderedObject.new(name: label.name, enabled: label.enabled)
        end

      ReviewRelay.Audit.log(tenant_id, opts[:event],
        entity_type: "review_label",
        entity_id: label.id,
        actor: context.actor || "system",
        detail: Jason.encode!(detail)
      )

      {:ok, label}
    end)
  end
end

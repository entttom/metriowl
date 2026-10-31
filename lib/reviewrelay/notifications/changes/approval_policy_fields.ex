defmodule ReviewRelay.Notifications.Changes.ApprovalPolicyFields do
  @moduledoc """
  Normalization of an approval policy (`saveApprovalPolicy` in src/lib/approval-policies.ts): a name is required,
  ratings 1–5 (invalid → none), min ≤ max, unknown route/quality/role values become NULL, priority 1–10000
  (invalid → 100), the label slug is lower-cased. Values come from the arguments `priority_order`, `min_rating`,
  `max_rating` (strings or integers from forms).
  """
  use Ash.Resource.Change

  alias ReviewRelay.Notifications.InvalidInput
  alias ReviewRelay.UserError

  @impl true
  def change(changeset, _opts, _context) do
    name = changeset |> Ash.Changeset.get_attribute(:name) |> to_string() |> String.trim()
    min = int_in(Ash.Changeset.get_argument(changeset, :min_rating), 1, 5)
    max = int_in(Ash.Changeset.get_argument(changeset, :max_rating), 1, 5)

    cond do
      name == "" ->
        Ash.Changeset.add_error(
          changeset,
          InvalidInput.new(
            :name,
            UserError.new(
              "Bitte einen Namen für die Freigaberegel eingeben.",
              "Please enter a name for the approval rule."
            )
          )
        )

      min && max && min > max ->
        Ash.Changeset.add_error(
          changeset,
          InvalidInput.new(
            :min_rating,
            UserError.new(
              "Die minimale Bewertung darf nicht größer als die maximale sein.",
              "The minimum rating must not be greater than the maximum rating."
            )
          )
        )

      true ->
        changeset
        |> Ash.Changeset.force_change_attribute(:name, name)
        |> Ash.Changeset.force_change_attribute(:min_rating, min)
        |> Ash.Changeset.force_change_attribute(:max_rating, max)
        |> Ash.Changeset.force_change_attribute(
          :priority_order,
          int_in(Ash.Changeset.get_argument(changeset, :priority_order), 1, 10_000) || 100
        )
        |> one_of(:route, ~w(general support development))
        |> one_of(:quality_status, ~w(pass warning block))
        |> one_of(:author_role, ~w(admin editor viewer))
        |> normalize_slug()
        |> blank_to_nil(:app_id)
    end
  end

  @doc false
  def int_in(nil, _min, _max), do: nil
  def int_in("", _min, _max), do: nil
  def int_in(value, min, max) when is_integer(value) and value >= min and value <= max, do: value
  def int_in(value, _min, _max) when is_integer(value), do: nil

  def int_in(value, min, max) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {n, ""} -> int_in(n, min, max)
      _ -> nil
    end
  end

  def int_in(_value, _min, _max), do: nil

  defp one_of(changeset, field, allowed) do
    value = Ash.Changeset.get_attribute(changeset, field)
    Ash.Changeset.force_change_attribute(changeset, field, if(value in allowed, do: value, else: nil))
  end

  defp normalize_slug(changeset) do
    slug = changeset |> Ash.Changeset.get_attribute(:label_slug) |> to_string() |> String.trim() |> String.downcase()
    Ash.Changeset.force_change_attribute(changeset, :label_slug, if(slug == "", do: nil, else: slug))
  end

  defp blank_to_nil(changeset, field) do
    if Ash.Changeset.get_attribute(changeset, field) in ["", nil],
      do: Ash.Changeset.force_change_attribute(changeset, field, nil),
      else: changeset
  end
end

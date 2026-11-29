defmodule MetriOwl.Reviews.Labels do
  @moduledoc """
  Label administration on the templates page (`/api/labels/create`, `/api/labels/update`). Labels are the AI resource
  `MetriOwl.AI.ReviewLabel`; writes go through `MetriOwl.AI.Labels` (validation, actions, audit); this module adapts the results for the
  templates page and keeps the read helpers of the Reviews area.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.AI.{Feedback, ReviewLabel}
  alias MetriOwl.AI.Labels, as: AILabels

  def list(%Actor{} = actor), do: ReviewLabel |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

  @doc """
  Review topics (labels) of one app in a period, as seen by `actor` (policies apply): `[%{label_id, name, count}]`,
  most frequent first. The period is `[from, to]` (UTC days) of the review date (store date, else import date). Used
  by other areas for release comparisons (e.g. `MetriOwlWeb.ProductAnalyticsLive.AppOverview`); at most 5 000
  assignments are read.
  """
  def label_counts(%Actor{} = actor, app_id, %Date{} = from, %Date{} = to) when is_binary(app_id) do
    start = DateTime.new!(from, ~T[00:00:00], "Etc/UTC")
    stop = DateTime.new!(Date.add(to, 1), ~T[00:00:00], "Etc/UTC")

    MetriOwl.Reviews.ReviewLabelAssignment
    |> Ash.Query.filter(
      review.app_id == ^app_id and
        ((not is_nil(review.apple_created_at) and review.apple_created_at >= ^start and review.apple_created_at < ^stop) or
           (is_nil(review.apple_created_at) and review.created_at >= ^start and review.created_at < ^stop))
    )
    |> Ash.Query.load(:label)
    |> Ash.Query.limit(5000)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.reject(&is_nil(&1.label))
    |> Enum.group_by(& &1.label_id)
    |> Enum.map(fn {id, list} -> %{label_id: id, name: hd(list).label.name, count: length(list)} end)
    |> Enum.sort_by(&{-&1.count, &1.name})
  rescue
    _ -> []
  end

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

  @doc """
  Creates a label through the AI area (`MetriOwl.AI.Labels.create/2`: validation, `ReviewLabel :create`, audit
  `label.created`). Returns `{:ok, {de, en}}` or `{:error, {de, en}, detail | nil}`.
  """
  def create(%Actor{} = actor, params), do: actor |> AILabels.create(params) |> to_result()

  @doc "Updates name, description and enabled through `MetriOwl.AI.Labels.update/2` (audit `label.updated`)."
  def update(%Actor{} = actor, params), do: actor |> AILabels.update(params) |> to_result()

  @doc "Like `create/2` for the API: `{:ok, label}` or `{:error, %MetriOwl.UserError{}}` (message and detail joined)."
  def create_label(%Actor{} = actor, params), do: actor |> AILabels.create(params) |> to_record()

  @doc "Like `update/2` for the API: `{:ok, label}` or `{:error, %MetriOwl.UserError{}}`."
  def update_label(%Actor{} = actor, params), do: actor |> AILabels.update(params) |> to_record()

  defp to_record({:ok, label, _feedback}), do: {:ok, label}
  defp to_record({:error, %UserError{} = error}), do: {:error, error}

  defp to_record({:error, %Feedback{message: %UserError{} = message, detail: %UserError{} = detail}}),
    do: {:error, UserError.new(message.de <> " " <> detail.de, message.en <> " " <> detail.en)}

  defp to_record({:error, %Feedback{message: %UserError{} = message}}), do: {:error, message}

  defp to_result({:ok, _label, %Feedback{message: message}}), do: {:ok, pair(message)}
  defp to_result({:error, %Feedback{message: message, detail: detail}}), do: {:error, pair(message), pair(detail)}
  defp to_result({:error, %UserError{} = error}), do: {:error, pair(error), nil}

  defp pair(nil), do: nil
  defp pair(%UserError{de: de, en: en}), do: {de, en}
end

defmodule MetriOwl.Reviews.Export do
  @moduledoc """
  Review export rows (`/api/reviews/export`): CSV with BOM, quoted cells and CRLF line ends (19 columns) or JSON.
  The controller streams the chunks produced here.
  """

  alias MetriOwl.Reviews.WorkQueue

  @headers [
    "App",
    "App Version",
    "Platform",
    "Rating",
    "Title",
    "Body",
    "Reviewer",
    "Territory",
    "Review Date",
    "Status",
    "Assignee",
    "Labels",
    "Priority",
    "Route",
    "SLA Due",
    "Published Response",
    "Apple Response State",
    "Apple Review ID",
    "App Store Version ID"
  ]

  def csv_cell(nil), do: ~s("")

  def csv_cell(value) when is_number(value), do: ~s(") <> to_string(value) <> ~s(")

  # Security review finding 12: review text is customer-controlled; a cell starting with = + - @ or a tab/CR would
  # run as a formula in spreadsheet apps, so it gets a leading apostrophe (OWASP CSV injection guidance).
  def csv_cell(value) do
    text = to_string(value)
    text = if Regex.match?(~r/\A[=+\-@\t\r]/, text), do: "'" <> text, else: text
    ~s(") <> String.replace(text, ~s("), ~s("")) <> ~s(")
  end

  def csv_header, do: "﻿" <> Enum.map_join(@headers, ",", &csv_cell/1) <> "\r\n"

  defp iso(nil), do: nil
  defp iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  @doc "Export fields of a loaded review (app, assigned_user, triage_state, label_assignments)."
  def data(review) do
    triage = loaded(review.triage_state)
    assignee = loaded(review.assigned_user)
    app = loaded(review.app)

    %{
      app: (app && app.name) || review.app_id,
      appVersion: review.app_version,
      platform: review.platform,
      rating: review.rating,
      title: review.title,
      body: review.body,
      reviewer: review.reviewer_nickname,
      territory: review.territory,
      reviewDate: iso(review.apple_created_at),
      status: review.status,
      assignee: (assignee && assignee.display_name) || review.assigned_user_id,
      labels: review |> WorkQueue.label_names() |> Enum.join(", "),
      priority: triage && triage.priority,
      route: triage && triage.route,
      slaDueAt: iso(review.sla_due_at),
      publishedResponse: review.published_response_body,
      appleResponseState: review.published_response_state,
      appleReviewId: review.apple_review_id,
      appStoreVersionId: review.app_store_version_id
    }
  end

  defp loaded(%Ash.NotLoaded{}), do: nil
  defp loaded(value), do: value

  def csv_line(review) do
    row = data(review)

    [
      row.app,
      row.appVersion,
      row.platform,
      row.rating,
      row.title,
      row.body,
      row.reviewer,
      row.territory,
      row.reviewDate,
      row.status,
      row.assignee,
      row.labels,
      row.priority,
      row.route,
      row.slaDueAt,
      row.publishedResponse,
      row.appleResponseState,
      row.appleReviewId,
      row.appStoreVersionId
    ]
    |> Enum.map_join(",", &csv_cell/1)
    |> Kernel.<>("\r\n")
  end

  def json_prefix(exported_at, count),
    do: ~s({"exportedAt":#{Jason.encode!(exported_at)},"count":#{count},"reviews":[)

  def json_row(review, first?), do: if(first?, do: "", else: ",") <> Jason.encode!(data(review))

  def json_suffix, do: "]}\n"

  @doc """
  The whole export of the filtered view as one binary (API download; the web controller streams the same chunks).
  `format` is "csv" or "json". Returns `%{body, count, filename, content_type}`.
  """
  def build(%MetriOwl.Actor{} = actor, filters, format, exported_at \\ DateTime.utc_now()) do
    ids = WorkQueue.export_ids(actor, filters)
    rows = WorkQueue.export_stream(actor, ids)

    body =
      if format == "json" do
        {parts, _} = Enum.map_reduce(rows, true, fn review, first? -> {json_row(review, first?), false} end)
        IO.iodata_to_binary([json_prefix(DateTime.to_iso8601(exported_at), length(ids)), parts, json_suffix()])
      else
        IO.iodata_to_binary([csv_header() | Enum.map(rows, &csv_line/1)])
      end

    extension = if format == "json", do: "json", else: "csv"

    %{
      body: body,
      count: length(ids),
      filename: "metriowl-reviews-#{stamp(exported_at)}.#{extension}",
      content_type: if(format == "json", do: "application/json", else: "text/csv")
    }
  end

  @doc "File name stamp like the Node.js version (`2026-10-31-14-05-00`)."
  def stamp(%DateTime{} = at) do
    at |> DateTime.to_iso8601() |> String.slice(0, 19) |> String.replace(~r/[:T]/, "-")
  end
end

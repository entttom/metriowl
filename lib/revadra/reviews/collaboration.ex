defmodule Revadra.Reviews.Collaboration do
  @moduledoc """
  Work permissions and draft staleness (owner: Reviews, port of src/lib/review-collaboration.ts).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "True when the user may work on the review (admins always; editors when assigned; nobody but admins while awaiting approval)."
  def user_can_work_on_review?(_tenant_id, _user, _review), do: false

  @doc "nil when the draft is current, otherwise a reason atom (`:review_edited`, `:newer_draft_submitted`)."
  def draft_stale_reason(_tenant_id, _review, _draft), do: nil

  @doc "Next version number for a new draft of the review."
  def next_draft_version(_tenant_id, _review_id), do: 1
end

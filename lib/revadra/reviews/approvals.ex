defmodule Revadra.Reviews.Approvals do
  @moduledoc """
  Drafts awaiting approval (owner: Reviews).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Number of drafts awaiting approval whose review and app still exist (navigation badge)."
  def pending_count(_actor), do: 0
end

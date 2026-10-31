defmodule Revadra.Settings.Integrations do
  @moduledoc """
  Issue/support integrations used from the review workspace (owner: Settings).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Creates a support ticket for a review. Returns `{:ok, ticket}`."
  def create_support_ticket(_tenant_id, _actor, _review, _integration_id), do: {:error, :not_implemented}

  @doc "Creates an issue (GitHub/Jira/Linear) for a review. Returns `{:ok, link}`."
  def create_issue(_tenant_id, _actor, _review, _integration_id), do: {:error, :not_implemented}

  @doc "Installation token or PAT for a GitHub repository. Returns `{:ok, token}`."
  def github_token(_tenant_id, _owner, _repo), do: {:error, :not_configured}
end

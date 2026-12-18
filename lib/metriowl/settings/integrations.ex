defmodule MetriOwl.Settings.Integrations do
  @moduledoc """
  Issue/support integrations used from the review workspace (owner: Settings).

  Thin contract over `MetriOwl.Settings.SupportTickets`, `MetriOwl.Settings.IssueSync` and
  `MetriOwl.Settings.GithubApp`. `review` may be a `%MetriOwl.Reviews.Review{}` or a review id; the actor must be
  allowed to access the review's app.
  """

  alias MetriOwl.Settings.{GithubApp, IssueSync, SupportTickets}

  @doc "Creates a support ticket for a review. Returns `{:ok, ticket}` (`%{id, external_id, url, state}`)."
  def create_support_ticket(tenant_id, actor, review, integration_id),
    do: SupportTickets.create_ticket(tenant_id, actor, review, integration_id)

  @doc "Creates an issue (GitHub/Jira/Linear) for a review. Returns `{:ok, link}` (`%MetriOwl.Settings.IssueLink{}`)."
  def create_issue(tenant_id, actor, review, integration_id),
    do: IssueSync.create_from_review(tenant_id, actor, review, integration_id)

  @doc """
  Installation token or PAT for a GitHub repository. With `app_id` the PAT stored on that app's entry for the
  repository wins over another app's (`MetriOwl.Reviews.Repositories.token_encrypted/3`). Returns `{:ok, token}`,
  `{:error, :not_configured}` (neither a GitHub App nor a PAT for this repository) or
  `{:error, %MetriOwl.UserError{}}`.
  """
  def github_token(tenant_id, owner, repo, app_id \\ nil) do
    full = "#{owner}/#{repo}"
    pat = MetriOwl.Reviews.Repositories.token_encrypted(tenant_id, app_id, full)

    cond do
      GithubApp.get_config(tenant_id) != nil -> GithubApp.auth_token(tenant_id, full, pat)
      pat != nil -> GithubApp.auth_token(tenant_id, full, pat)
      true -> {:error, :not_configured}
    end
  end
end

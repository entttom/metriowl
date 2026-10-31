defmodule Revadra.Auth.ApiTokens do
  @moduledoc """
  API tokens (owner: Auth, port of src/lib/api-tokens.ts). Contract stub created by the foundation; the Auth area
  replaces the bodies. Used by the REST API and MCP (Public area).
  """

  @doc """
  Authenticates `Authorization: Bearer rr_…` plus `X-Revadra-Tenant` (request headers as `[{name, value}]`) for
  `scope`. Returns `{:ok, %Revadra.Actor{kind: :api_token}}` or `:error`.
  """
  def authenticate(_headers, _scope), do: :error
end

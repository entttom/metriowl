defmodule Revadra.Intelligence.Analytics do
  @moduledoc """
  Review analytics (owner: Intelligence, port of src/lib/analytics.ts). Contract stub created by the foundation.
  """

  @doc "Active trends per app (7 days vs. 28 days): `[%{key, app_id, kind, severity, title, detail}]`. Used by trend alerts."
  def detect_trends(_tenant_id), do: []
end

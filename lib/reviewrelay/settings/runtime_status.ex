defmodule ReviewRelay.Settings.RuntimeStatus do
  @moduledoc """
  Where the server-wide runtime secrets come from (port of `runtimeSecretStatus()` used by the runtime page and the
  configuration warnings). Never exposes secret values, only `"env"` or `"file"` plus the file path if it exists.
  """

  @doc "`%{session_source, session_path, encryption_source, encryption_path}`."
  def secrets do
    %{
      session_source: source("SESSION_SECRET"),
      session_path: path("SESSION_SECRET", "reviewrelay-session.secret"),
      encryption_source: source("APP_ENCRYPTION_KEY"),
      encryption_path: path("APP_ENCRYPTION_KEY", "reviewrelay-encryption.key")
    }
  end

  defp source(env), do: if(ReviewRelay.Env.get(env), do: "env", else: "file")

  defp path(env, file) do
    candidate = Path.join(ReviewRelay.Env.data_dir(), file)
    if is_nil(ReviewRelay.Env.get(env)) and File.regular?(candidate), do: candidate
  end

  @doc "Storage location of the runtime configuration (a database table since the port)."
  def runtime_config_location, do: "runtime_settings (PostgreSQL)"
end

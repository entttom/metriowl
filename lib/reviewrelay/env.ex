defmodule ReviewRelay.Env do
  @moduledoc """
  Environment variables. Product settings use the `REVIEWRELAY_` prefix (no legacy fallback).
  """

  @doc "Value of `REVIEWRELAY_<name>`, else `default`."
  def app_env(name, default \\ nil), do: blank_to_nil(System.get_env("REVIEWRELAY_" <> name)) || default

  @doc "Plain environment variable, empty string counts as unset."
  def get(name, default \\ nil), do: blank_to_nil(System.get_env(name)) || default

  @doc "True for 1/true/yes/on (case-insensitive), like `envEnabled()` in the Node.js version."
  def enabled?(name) do
    String.downcase(System.get_env(name) || "") in ["1", "true", "yes", "on"]
  end

  @doc "Data directory (REVIEWRELAY_DATA_DIR, default /data in production)."
  def data_dir do
    app_env("DATA_DIR") || Application.get_env(:reviewrelay, :data_dir, "/data")
  end

  @doc "Directory for files that belong to one tenant (support-handoff attachments)."
  def tenant_files_dir(tenant_id) do
    Path.join([data_dir(), "tenant-files", tenant_id])
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value
end

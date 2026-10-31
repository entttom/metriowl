defmodule ReviewRelay.TestDNS do
  @moduledoc """
  DNS stub for tests: hosts resolve to a public documentation-free address (93.184.216.34) unless mapped with
  `ReviewRelay.TestDNS.put(host, [ip_tuple])` (process-independent, stored in the application env).
  """

  def resolve(host) do
    case Map.get(Application.get_env(:reviewrelay, :test_dns, %{}), host) do
      nil -> {:ok, [{93, 184, 216, 34}]}
      :nxdomain -> {:error, :nxdomain}
      ips -> {:ok, ips}
    end
  end

  def put(host, ips),
    do:
      Application.put_env(
        :reviewrelay,
        :test_dns,
        Map.put(Application.get_env(:reviewrelay, :test_dns, %{}), host, ips)
      )

  def reset, do: Application.put_env(:reviewrelay, :test_dns, %{})
end

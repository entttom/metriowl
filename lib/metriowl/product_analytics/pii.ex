defmodule MetriOwl.ProductAnalytics.PII do
  @moduledoc """
  Removes personal data that apps send by mistake – in error messages, stack traces and string properties – before
  anything is stored. Replaced by `[redacted]`:

  * e-mail addresses
  * IPv4 addresses (not in event properties, where `1.2.3.4` is usually a version) and full IPv6 addresses (not `::`
    scope operators such as `std::vector`)
  * payment card numbers (grouped, or 15/16 digits with a card prefix; Luhn-valid)
  * phone numbers with separators (`+43 660 1234567`, `(123) 456-7890`, `123-456-7890`)
  * secrets after `token`, `api_key`, `apikey`, `secret`, `password`, `bearer`, `auth` (values of 16+ characters)

  The patterns are deliberately conservative: version numbers, build numbers, hex addresses and plain digit runs
  in stack traces stay readable.
  """

  @redacted "[redacted]"

  @email ~r/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/u
  @ipv4 ~r/(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?![\d.])/
  @ipv6 ~r/(?<![0-9A-Za-z:])(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}(?![0-9A-Za-z:])|(?<![0-9A-Za-z:])(?:[0-9a-fA-F]{1,4}:){2,6}:(?:[0-9a-fA-F]{1,4}:){0,5}[0-9a-fA-F]{1,4}(?![0-9A-Za-z:])/
  # Grouped (4-4-4-…) or contiguous 15/16 digits with a card prefix (3, 4, 5, 6): plain digit runs such as
  # millisecond timestamps or order numbers stay.
  @card ~r/(?<![\d-])(?:\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{1,7}|3\d{3}[ -]\d{6}[ -]\d{5}|[3-6]\d{14,15})(?![\d-])/
  @phone ~r/(?<![\w+-])(?:\+\d{1,3}[ .-])?\(?\d{2,4}\)?[ .-]\d{3,4}[ .-]?\d{3,5}(?![\w-])/
  @secret ~r/\b(api[_-]?key|apikey|token|secret|password|passwd|bearer|auth)(["']?\s*[:=]\s*["']?|\s+)([A-Za-z0-9_\-\.~+\/]{16,}=*)/i

  @doc """
  Cleans a text. Non-strings are returned unchanged. With `props: true` (event properties) IPv4 addresses are left
  alone, since four-part version and build numbers (`1.2.3.4`) look the same.
  """
  @spec clean(term(), keyword()) :: term()
  def clean(text, opts \\ [])

  def clean(text, opts) when is_binary(text) do
    text
    |> String.replace(<<0>>, "")
    |> then(&Regex.replace(@secret, &1, fn _all, name, sep, _value -> name <> sep <> @redacted end))
    |> then(&Regex.replace(@email, &1, @redacted))
    |> then(&Regex.replace(@card, &1, fn match -> if luhn?(match), do: @redacted, else: match end))
    |> then(&Regex.replace(@ipv6, &1, @redacted))
    |> then(&if(opts[:props], do: &1, else: Regex.replace(@ipv4, &1, @redacted)))
    |> then(&Regex.replace(@phone, &1, fn match -> if phone?(match), do: @redacted, else: match end))
  end

  def clean(other, _opts), do: other

  # A phone number needs at least 9 digits and must not look like a date or a version (1.2.3).
  defp phone?(match) do
    digits = match |> String.replace(~r/\D/, "") |> String.length()
    digits >= 9 and not Regex.match?(~r/^\d{4}-\d{2}-\d{2}/, match)
  end

  defp luhn?(match) do
    digits = match |> String.replace(~r/\D/, "") |> String.to_charlist() |> Enum.map(&(&1 - ?0))

    length(digits) in 13..19 and
      digits
      |> Enum.reverse()
      |> Enum.with_index()
      |> Enum.map(fn {d, i} -> if rem(i, 2) == 1, do: double(d), else: d end)
      |> Enum.sum()
      |> rem(10) == 0
  end

  defp double(d) when d * 2 > 9, do: d * 2 - 9
  defp double(d), do: d * 2
end

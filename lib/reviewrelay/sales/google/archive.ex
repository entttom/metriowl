defmodule ReviewRelay.Sales.Google.Archive do
  @moduledoc """
  Reads a downloaded Cloud Storage object into CSV bodies, in memory only (nothing is written to disk).

  Sales and earnings reports are ZIP archives (one CSV inside; more than one CSV is allowed and returned in name order),
  installs reports are plain CSV files. `csv_entries/2` detects a ZIP by its magic bytes and otherwise returns the data
  as a single entry, so a plain CSV object works too.

  ## Zip-bomb protection

  The archive is parsed here (end-of-central-directory record, central directory, local headers) instead of with
  `:zip`, so inflating is truly bounded:

  * more than `max_entries` CSV entries, or an entry / the sum of the **declared** uncompressed sizes above
    `max_entry_bytes` / `max_total_bytes`, refuses the archive before anything is inflated (`{:error, :too_large}`);
  * every entry is then inflated incrementally (`:zlib.safeInflate/2`, raw deflate) with a running byte count; as soon
    as an entry or the running total passes its cap, inflating stops and the archive is refused – a directory that lies
    about the sizes never makes us hold more than the cap plus one inflate chunk in memory;
  * the inflated size and CRC-32 must match the central directory, otherwise `{:error, :invalid_response}`;
  * encrypted entries, ZIP64, multi-disk archives and methods other than store/deflate are `{:error, :invalid_response}`.

  The compressed object itself is capped by `Google.Client` at 64 MiB. Defaults: 20 entries, 128 MiB per entry,
  256 MiB in total.
  """

  @max_entries 20
  @max_entry_bytes 128 * 1024 * 1024
  @max_total_bytes 256 * 1024 * 1024

  @eocd_sig <<0x50, 0x4B, 0x05, 0x06>>
  @cd_sig 0x02014B50
  @local_sig 0x04034B50
  @zip64 0xFFFFFFFF

  @type entry :: %{name: String.t(), data: binary()}

  @doc "CSV bodies of an object (ZIP or plain data). `{:error, :too_large | :invalid_response}`."
  @spec csv_entries(binary(), keyword()) :: {:ok, [entry()]} | {:error, :too_large | :invalid_response}
  def csv_entries(data, opts \\ [])

  def csv_entries(<<"PK", 3, 4, _::binary>> = data, opts), do: unzip(data, opts)
  def csv_entries(<<"PK", 5, 6, _::binary>>, _opts), do: {:error, :invalid_response}

  def csv_entries(data, opts) when is_binary(data) do
    if byte_size(data) > Keyword.get(opts, :max_total_bytes, @max_total_bytes),
      do: {:error, :too_large},
      else: {:ok, [%{name: "", data: data}]}
  end

  @doc "The CSV files of a ZIP archive, see the module doc."
  @spec unzip(binary(), keyword()) :: {:ok, [entry()]} | {:error, :too_large | :invalid_response}
  def unzip(data, opts \\ []) do
    max_entries = Keyword.get(opts, :max_entries, @max_entries)
    max_entry = Keyword.get(opts, :max_entry_bytes, @max_entry_bytes)
    max_total = Keyword.get(opts, :max_total_bytes, @max_total_bytes)

    with {:ok, entries} <- central_directory(data),
         files = Enum.filter(entries, &csv_file?/1),
         :ok <- check_declared(files, max_entries, max_entry, max_total),
         {:ok, extracted} <- extract_all(data, files, max_entry, max_total) do
      {:ok, Enum.sort_by(extracted, & &1.name)}
    end
  end

  # ------------------------------------------------------------------------------------------------ directory

  defp central_directory(data) do
    with {:ok, eocd_at} <- find_eocd(data),
         <<_sig::binary-4, disk::little-16, cd_disk::little-16, _here::little-16, count::little-16,
           cd_size::little-32, cd_offset::little-32, _::binary>> <- binary_part(data, eocd_at, byte_size(data) - eocd_at),
         true <- disk == 0 and cd_disk == 0,
         true <- cd_offset != @zip64 and cd_size != @zip64,
         true <- cd_offset + cd_size <= eocd_at do
      parse_entries(binary_part(data, cd_offset, cd_size), count, [])
    else
      _ -> {:error, :invalid_response}
    end
  end

  # The EOCD record is at least 22 bytes and may be followed by a comment of up to 65535 bytes.
  defp find_eocd(data) do
    size = byte_size(data)
    from = max(size - 22 - 0xFFFF, 0)

    case :binary.matches(data, @eocd_sig, scope: {from, size - from}) do
      [] -> :error
      matches -> {:ok, matches |> List.last() |> elem(0)}
    end
  end

  defp parse_entries(_rest, 0, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_entries(
         <<@cd_sig::little-32, _made::little-16, _needed::little-16, flags::little-16, method::little-16,
           _time::little-16, _date::little-16, crc::little-32, csize::little-32, usize::little-32,
           name_len::little-16, extra_len::little-16, comment_len::little-16, _disk::little-16, _int::little-16,
           _ext::little-32, offset::little-32, name::binary-size(name_len), _extra::binary-size(extra_len),
           _comment::binary-size(comment_len), rest::binary>>,
         count,
         acc
       ) do
    entry = %{
      name: name,
      flags: flags,
      method: method,
      crc: crc,
      csize: csize,
      usize: usize,
      offset: offset
    }

    parse_entries(rest, count - 1, [entry | acc])
  end

  defp parse_entries(_rest, _count, _acc), do: {:error, :invalid_response}

  # Only regular CSV entries count; directories and macOS resource forks are ignored.
  defp csv_file?(%{name: name}) do
    not String.ends_with?(name, "/") and not String.starts_with?(name, "__MACOSX/") and
      name |> String.downcase() |> String.ends_with?(".csv")
  end

  defp check_declared(files, max_entries, max_entry, max_total) do
    cond do
      files == [] -> {:error, :invalid_response}
      length(files) > max_entries -> {:error, :too_large}
      Enum.any?(files, &unsupported?/1) -> {:error, :invalid_response}
      Enum.any?(files, &(&1.usize > max_entry)) -> {:error, :too_large}
      files |> Enum.map(& &1.usize) |> Enum.sum() > max_total -> {:error, :too_large}
      true -> :ok
    end
  end

  # bit 0: encrypted; ZIP64 markers; only store (0) and deflate (8)
  defp unsupported?(entry) do
    Bitwise.band(entry.flags, 1) == 1 or entry.csize == @zip64 or entry.usize == @zip64 or entry.offset == @zip64 or
      entry.method not in [0, 8] or not String.valid?(entry.name)
  end

  # ------------------------------------------------------------------------------------------------ extraction

  defp extract_all(data, files, max_entry, max_total) do
    files
    |> Enum.reduce_while({:ok, [], 0}, fn entry, {:ok, acc, total} ->
      budget = min(max_entry, max_total - total)

      case extract(data, entry, budget) do
        {:ok, body} -> {:cont, {:ok, [%{name: entry.name, data: body} | acc], total + byte_size(body)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc, _total} -> {:ok, acc}
      {:error, _} = error -> error
    end
  end

  defp extract(data, entry, budget) do
    with {:ok, compressed} <- compressed_slice(data, entry),
         {:ok, body} <- inflate(entry.method, compressed, budget),
         true <- byte_size(body) == entry.usize and :erlang.crc32(body) == entry.crc do
      {:ok, body}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_response}
    end
  end

  defp compressed_slice(data, %{offset: offset, csize: csize}) do
    with <<@local_sig::little-32, _::binary-22, name_len::little-16, extra_len::little-16, _::binary>> <-
           safe_part(data, offset, 30),
         start = offset + 30 + name_len + extra_len,
         slice when is_binary(slice) <- safe_part(data, start, csize) do
      {:ok, slice}
    else
      _ -> {:error, :invalid_response}
    end
  end

  defp safe_part(data, start, len) when start >= 0 and len >= 0 and start + len <= byte_size(data),
    do: binary_part(data, start, len)

  defp safe_part(_data, _start, _len), do: nil

  defp inflate(0, stored, budget) do
    if byte_size(stored) > budget, do: {:error, :too_large}, else: {:ok, stored}
  end

  defp inflate(8, compressed, budget) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, -15)
      inflate_loop(z, :zlib.safeInflate(z, compressed), budget, 0, [])
    rescue
      _ -> {:error, :invalid_response}
    catch
      _, _ -> {:error, :invalid_response}
    after
      :zlib.close(z)
    end
  end

  defp inflate_loop(z, {status, output}, budget, size, acc) do
    size = size + IO.iodata_length(output)

    cond do
      size > budget -> {:error, :too_large}
      status == :finished -> {:ok, IO.iodata_to_binary(Enum.reverse([output | acc]))}
      true -> inflate_loop(z, :zlib.safeInflate(z, []), budget, size, [output | acc])
    end
  end
end

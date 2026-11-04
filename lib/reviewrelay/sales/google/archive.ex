defmodule ReviewRelay.Sales.Google.Archive do
  @moduledoc """
  Reads a downloaded Cloud Storage object into CSV bodies, in memory only (nothing is written to disk).

  Sales and earnings reports are ZIP archives (one CSV inside; more than one CSV is allowed and returned in file order),
  installs reports are plain CSV files. `csv_entries/2` detects a ZIP by its magic bytes and otherwise returns the data
  as a single entry, so a plain CSV object works too.

  ## Zip-bomb protection

  The entry list is read first (`:zip.list_dir/1` only parses the directory): more than `max_entries` entries, an entry
  or the sum of the **declared** uncompressed sizes above `max_entry_bytes` / `max_total_bytes` refuses the archive
  before anything is inflated (`{:error, :too_large}`), encrypted or non-deflate/store archives are refused as
  `{:error, :invalid_response}`. After extraction the real sizes are checked again (a lying directory cannot get past the
  second check, but would already have been inflated: the compressed object is capped by `Google.Client` at 64 MiB and
  the data comes from the tenant's own Play Console bucket, not from third parties). Defaults: 20 entries, 128 MiB per
  entry, 256 MiB in total.
  """

  require Record

  Record.defrecordp(:file_info, Record.extract(:file_info, from_lib: "kernel/include/file.hrl"))

  @max_entries 20
  @max_entry_bytes 128 * 1024 * 1024
  @max_total_bytes 256 * 1024 * 1024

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

    with {:ok, listing} <- list(data),
         files =
           for({:zip_file, name, info, _comment, _offset, _compressed} <- listing, file?(name, info), do: {name, info}),
         :ok <- check_declared(files, max_entries, max_entry, max_total),
         {:ok, extracted} <- extract(data, Enum.map(files, &elem(&1, 0))),
         :ok <- check_actual(extracted, max_entry, max_total) do
      {:ok,
       extracted |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(fn {name, body} -> %{name: to_string(name), data: body} end)}
    end
  end

  defp list(data) do
    case :zip.list_dir(data) do
      {:ok, listing} -> {:ok, listing}
      _ -> {:error, :invalid_response}
    end
  rescue
    _ -> {:error, :invalid_response}
  catch
    _, _ -> {:error, :invalid_response}
  end

  # Only regular CSV entries count; directories and macOS resource forks are ignored.
  defp file?(name, info) do
    name = to_string(name)
    file_info(info, :type) == :regular and not String.starts_with?(name, "__MACOSX/") and csv?(name)
  end

  defp csv?(name), do: name |> String.downcase() |> String.ends_with?(".csv")

  defp check_declared(files, max_entries, max_entry, max_total) do
    sizes = Enum.map(files, fn {_name, info} -> file_info(info, :size) end)

    cond do
      files == [] -> {:error, :invalid_response}
      length(files) > max_entries -> {:error, :too_large}
      Enum.any?(sizes, &(&1 > max_entry)) -> {:error, :too_large}
      Enum.sum(sizes) > max_total -> {:error, :too_large}
      true -> :ok
    end
  end

  defp extract(data, names) do
    case :zip.unzip(data, [:memory, {:file_list, names}]) do
      {:ok, files} -> {:ok, files}
      _ -> {:error, :invalid_response}
    end
  rescue
    _ -> {:error, :invalid_response}
  catch
    _, _ -> {:error, :invalid_response}
  end

  defp check_actual(files, max_entry, max_total) do
    sizes = Enum.map(files, fn {_name, body} -> byte_size(body) end)

    if Enum.any?(sizes, &(&1 > max_entry)) or Enum.sum(sizes) > max_total,
      do: {:error, :too_large},
      else: :ok
  end
end

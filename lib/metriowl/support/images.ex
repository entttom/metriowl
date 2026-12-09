defmodule MetriOwl.Support.Images do
  @moduledoc """
  Checks and cleans images of support messages without a native library (design 6 of `add-in-app-support`).

  * The format is decided by the **magic bytes** only (JPEG `FF D8 FF`, PNG signature); the content type or file name
    the client claims is ignored. Anything else, and damaged files, are rejected.
  * Metadata is removed by rewriting the container, pixels are never touched:
    * JPEG: the segments APP1 to APP15 (EXIF, GPS, XMP, …) and COM are dropped, everything else is copied; trailing
      bytes after the end-of-image marker are dropped. Kept are only what changes how the picture looks: the EXIF
      orientation (rebuilt as a minimal EXIF block holding nothing but that tag), the ICC profile (APP2) and the
      standard 12-byte Adobe segment.
    * PNG: only a whitelist of chunks is copied (`IHDR`, `PLTE`, `IDAT`, `IEND`, `tRNS`, `gAMA`, `cHRM`, `sRGB`,
      `iCCP`, `sBIT`, `bKGD`, `hIST`, `pHYs`); `eXIf`, `tEXt`, `zTXt`, `iTXt`, `tIME` and every unknown chunk are
      dropped. Chunk CRCs are verified.
  * Images larger than #{12_000} pixels on one side or 100 megapixels are rejected (decompression bombs).

  `sanitize/1` returns the cleaned bytes with content type, extension and dimensions.
  """

  @max_side 12_000
  @max_pixels 100_000_000
  @png_signature <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A>>
  @png_keep ~w(IHDR PLTE IDAT IEND tRNS gAMA cHRM sRGB iCCP sBIT bKGD hIST pHYs)

  @type result :: %{
          content_type: String.t(),
          extension: String.t(),
          data: binary(),
          width: pos_integer(),
          height: pos_integer()
        }

  @doc "Cleaned image or `{:error, :unsupported}` (not JPEG/PNG) / `{:error, :invalid}` (damaged or too large)."
  @spec sanitize(binary()) :: {:ok, result()} | {:error, :unsupported | :invalid}
  def sanitize(<<0xFF, 0xD8, 0xFF, _::binary>> = data), do: jpeg(data)
  def sanitize(<<@png_signature, rest::binary>>), do: png(rest)
  def sanitize(_), do: {:error, :unsupported}

  # ------------------------------------------------------------------------------------------------------ JPEG

  defp jpeg(<<0xFF, 0xD8, rest::binary>>) do
    case jpeg_segments(rest, [<<0xFF, 0xD8>>], nil) do
      {:ok, parts, {w, h}} -> finish("image/jpeg", "jpg", IO.iodata_to_binary(Enum.reverse(parts)), w, h)
      :error -> {:error, :invalid}
    end
  end

  # Marker loop; `acc` holds the kept parts newest first. `size` is set by the first frame header (SOF).
  defp jpeg_segments(data, acc, size) do
    case next_marker(data) do
      {0xD9, _rest} ->
        if size, do: {:ok, [<<0xFF, 0xD9>> | acc], size}, else: :error

      {marker, rest} when marker in 0xD0..0xD7 or marker == 0x01 ->
        jpeg_segments(rest, [<<0xFF, marker>> | acc], size)

      {marker, <<len::16, _::binary>> = rest} when len >= 2 ->
        jpeg_segment(marker, len, rest, acc, size)

      _ ->
        :error
    end
  end

  defp jpeg_segment(marker, len, rest, acc, size) do
    body_len = len - 2

    case rest do
      <<_len::16, payload::binary-size(^body_len), after_segment::binary>> ->
        size = size || frame_size(marker, payload)
        segment = <<0xFF, marker, len::16, payload::binary>>

        cond do
          marker == 0xDA ->
            {entropy, tail} = scan_data(after_segment, 0)
            jpeg_segments(tail, [entropy, segment | acc], size)

          marker in 0xE1..0xEF or marker == 0xFE ->
            jpeg_segments(after_segment, keep_app_segment(marker, payload, acc), size)

          true ->
            jpeg_segments(after_segment, [segment | acc], size)
        end

      _ ->
        :error
    end
  end

  # Entropy-coded data runs to the next marker that is not a stuffed 0x00, a restart marker or fill.
  defp scan_data(data, pos) do
    case :binary.match(data, <<0xFF>>, scope: {pos, byte_size(data) - pos}) do
      :nomatch ->
        {data, <<>>}

      {at, 1} ->
        case data do
          <<_::binary-size(^at), 0xFF, 0xFF, _::binary>> ->
            scan_data(data, at + 1)

          <<_::binary-size(^at), 0xFF, next, _::binary>> when next == 0x00 or next in 0xD0..0xD7 ->
            scan_data(data, at + 2)

          <<entropy::binary-size(^at), tail::binary>> ->
            {entropy, tail}
        end
    end
  end

  # Of the application segments only what changes how the picture looks survives: the orientation of an EXIF block
  # (rebuilt as a minimal EXIF with that single tag, so phone photos are not shown rotated), the ICC colour profile
  # (APP2, phones shoot in Display P3) and the standard 12-byte Adobe segment (colour transform of CMYK/YCCK images).
  defp keep_app_segment(0xE1, <<"Exif", 0, 0, tiff::binary>>, acc) do
    case exif_orientation(tiff) do
      orientation when orientation in 2..8 -> [orientation_segment(orientation) | acc]
      _ -> acc
    end
  end

  defp keep_app_segment(0xE2, <<"ICC_PROFILE", 0, _::binary>> = payload, acc), do: [app_segment(0xE2, payload) | acc]
  defp keep_app_segment(0xEE, <<"Adobe", _::binary-size(7)>> = payload, acc), do: [app_segment(0xEE, payload) | acc]
  defp keep_app_segment(_marker, _payload, acc), do: acc

  defp app_segment(marker, payload), do: <<0xFF, marker, byte_size(payload) + 2::16, payload::binary>>

  defp orientation_segment(orientation) do
    tiff = <<"MM", 42::16, 8::32, 1::16, 0x0112::16, 3::16, 1::32, orientation::16, 0::16, 0::32>>
    app_segment(0xE1, <<"Exif", 0, 0, tiff::binary>>)
  end

  # Orientation tag (0x0112, SHORT) of IFD0 in either byte order; nil when absent or damaged.
  defp exif_orientation(<<"MM", 42::16, offset::32, _::binary>> = tiff), do: ifd_orientation(tiff, offset, :big)

  defp exif_orientation(<<"II", 42::16-little, offset::32-little, _::binary>> = tiff),
    do: ifd_orientation(tiff, offset, :little)

  defp exif_orientation(_tiff), do: nil

  defp ifd_orientation(tiff, offset, endian) when offset + 2 <= byte_size(tiff) do
    <<_::binary-size(^offset), count_bytes::binary-size(2), entries::binary>> = tiff
    count = uint(count_bytes, endian)
    entries = binary_part(entries, 0, min(count * 12, div(byte_size(entries), 12) * 12))

    Enum.find_value(for(<<entry::binary-size(12) <- entries>>, do: entry), fn
      <<tag::binary-size(2), type::binary-size(2), _count::binary-size(4), value::binary-size(2), _::binary>> ->
        if uint(tag, endian) == 0x0112 and uint(type, endian) == 3, do: uint(value, endian)
    end)
  end

  defp ifd_orientation(_tiff, _offset, _endian), do: nil

  defp uint(<<value::16-big>>, :big), do: value
  defp uint(<<value::16-little>>, :little), do: value

  defp next_marker(<<0xFF, 0xFF, rest::binary>>), do: next_marker(<<0xFF, rest::binary>>)
  defp next_marker(<<0xFF, marker, rest::binary>>) when marker != 0x00, do: {marker, rest}
  defp next_marker(_), do: :error

  # Start-of-frame markers carry height and width after the sample precision.
  defp frame_size(marker, <<_precision, height::16, width::16, _::binary>>)
       when marker in [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF],
       do: {width, height}

  defp frame_size(_marker, _payload), do: nil

  # ------------------------------------------------------------------------------------------------------- PNG

  defp png(<<13::32, "IHDR", width::32, height::32, _::binary-size(5), _crc::32, _::binary>> = data) do
    case png_chunks(data, [], false) do
      {:ok, chunks} -> finish("image/png", "png", IO.iodata_to_binary([@png_signature | chunks]), width, height)
      :error -> {:error, :invalid}
    end
  end

  defp png(_), do: {:error, :invalid}

  defp png_chunks(<<len::32, type::binary-size(4), rest::binary>>, acc, idat?) when len <= byte_size(rest) - 4 do
    <<payload::binary-size(^len), crc::32, tail::binary>> = rest

    cond do
      :erlang.crc32([type, payload]) != crc ->
        :error

      type == "IEND" ->
        if idat?, do: {:ok, Enum.reverse([<<len::32, type::binary, payload::binary, crc::32>> | acc])}, else: :error

      type in @png_keep ->
        png_chunks(tail, [<<len::32, type::binary, payload::binary, crc::32>> | acc], idat? or type == "IDAT")

      true ->
        png_chunks(tail, acc, idat?)
    end
  end

  defp png_chunks(_data, _acc, _idat?), do: :error

  # ---------------------------------------------------------------------------------------------------- common

  defp finish(content_type, extension, data, width, height)
       when is_integer(width) and is_integer(height) and width > 0 and height > 0 and width <= @max_side and
              height <= @max_side and width * height <= @max_pixels do
    {:ok, %{content_type: content_type, extension: extension, data: data, width: width, height: height}}
  end

  defp finish(_content_type, _extension, _data, _width, _height), do: {:error, :invalid}
end

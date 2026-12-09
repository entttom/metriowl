defmodule MetriOwl.Support.ImagesTest do
  # Task 4.1: magic-byte check, JPEG/PNG only, metadata (EXIF, GPS, XMP, text chunks) is gone afterwards.
  use ExUnit.Case, async: true

  import MetriOwl.SupportFixtures,
    only: [jpeg_fixture: 0, jpeg_fixture: 1, png_fixture: 0, png_fixture: 1, png_chunk: 2]

  alias MetriOwl.Support.Images

  defp refute_metadata(data) do
    for needle <- ["Exif", "GPS", "secret", "xmpmeta", "tEXt", "eXIf", "tIME", "iTXt", "zTXt", "Adobe", "trailing"] do
      refute :binary.match(data, needle) != :nomatch, "#{needle} is still in the image"
    end
  end

  describe "JPEG" do
    test "EXIF, GPS, XMP, comment, Adobe segment and trailing bytes are removed, the image stays valid" do
      input = jpeg_fixture()
      assert :binary.match(input, "GPSLatitude") != :nomatch

      assert {:ok, %{content_type: "image/jpeg", extension: "jpg", width: 32, height: 16, data: data}} =
               Images.sanitize(input)

      refute_metadata(data)
      assert <<0xFF, 0xD8, 0xFF, 0xE0, _::binary>> = data
      assert binary_part(data, byte_size(data) - 2, 2) == <<0xFF, 0xD9>>
      # JFIF, tables, frame header and the entropy-coded data with stuffing and restart marker are untouched
      assert :binary.match(data, "JFIF") != :nomatch
      assert :binary.match(data, <<0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD0, 0x56, 0x78>>) != :nomatch
    end

    test "cleaning twice changes nothing" do
      {:ok, %{data: once}} = Images.sanitize(jpeg_fixture())
      assert {:ok, %{data: ^once}} = Images.sanitize(once)
    end

    test "only the orientation of an EXIF block survives, in both byte orders, next to the ICC profile" do
      minimal = <<"Exif", 0, 0, "MM", 42::16, 8::32, 1::16, 0x0112::16, 3::16, 1::32, 6::16, 0::16, 0::32>>

      for endian <- [:big, :little] do
        input = jpeg_with_app_segments([{0xE1, exif_with_orientation(6, endian)}, {0xE2, icc()}])
        assert {:ok, %{data: data}} = Images.sanitize(input)

        assert :binary.match(data, minimal) != :nomatch
        assert :binary.match(data, icc()) != :nomatch
        refute :binary.match(data, "secret") != :nomatch
        refute :binary.match(data, "GPS") != :nomatch
        assert {:ok, %{data: ^data}} = Images.sanitize(data)
      end
    end

    test "an upright orientation, a broken EXIF block and a non-standard Adobe segment are dropped" do
      input =
        jpeg_with_app_segments([
          {0xE1, exif_with_orientation(1, :big)},
          {0xE1, <<"Exif", 0, 0, "MM", 42::16, 9999::32>>},
          {0xEE, "Adobe secret-adobe"}
        ])

      assert {:ok, %{data: data}} = Images.sanitize(input)
      refute :binary.match(data, "Exif") != :nomatch
      refute :binary.match(data, "Adobe") != :nomatch
    end

    test "damaged files are invalid" do
      good = jpeg_fixture()
      assert {:error, :invalid} = Images.sanitize(binary_part(good, 0, 40))
      assert {:error, :invalid} = Images.sanitize(<<0xFF, 0xD8, 0xFF, 0xD9>>)
      # a segment whose length runs past the end of the file
      assert {:error, :invalid} = Images.sanitize(<<0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF, 1, 2, 3>>)
    end

    test "oversized dimensions are rejected" do
      assert {:error, :invalid} = Images.sanitize(jpeg_fixture(size: {20_000, 100}))
      assert {:error, :invalid} = Images.sanitize(jpeg_fixture(size: {0, 100}))
    end
  end

  describe "PNG" do
    test "text, EXIF, time chunks and trailing bytes are removed, safe chunks stay" do
      assert {:ok, %{content_type: "image/png", extension: "png", width: 32, height: 16, data: data}} =
               Images.sanitize(png_fixture())

      refute_metadata(data)
      assert <<0x89, "PNG", _::binary>> = data
      assert :binary.match(data, "pHYs") != :nomatch
      assert :binary.match(data, "IDAT") != :nomatch
      assert binary_part(data, byte_size(data) - 12, 12) == png_chunk("IEND", "")
    end

    test "cleaning twice changes nothing" do
      {:ok, %{data: once}} = Images.sanitize(png_fixture())
      assert {:ok, %{data: ^once}} = Images.sanitize(once)
    end

    test "a wrong CRC, a missing IDAT and oversized dimensions are invalid" do
      <<head::binary-size(33), _rest::binary>> = png_fixture()
      broken = corrupt_last_crc(head <> png_chunk("IDAT", "abc")) <> png_chunk("IEND", "")
      assert {:error, :invalid} = Images.sanitize(broken)

      no_idat = binary_part(png_fixture(), 0, 33) <> png_chunk("IEND", "")
      assert {:error, :invalid} = Images.sanitize(no_idat)

      assert {:error, :invalid} = Images.sanitize(png_fixture(size: {30_000, 10}))
    end
  end

  test "everything else is unsupported, whatever the claimed type" do
    assert {:error, :unsupported} = Images.sanitize("GIF89a" <> :binary.copy(<<0>>, 40))
    assert {:error, :unsupported} = Images.sanitize("%PDF-1.7 ...")

    assert {:error, :unsupported} =
             Images.sanitize("<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>")

    assert {:error, :unsupported} = Images.sanitize("")
    assert {:error, :unsupported} = Images.sanitize("RIFF....WEBPVP8 ")
  end

  defp corrupt_last_crc(data) do
    size = byte_size(data) - 4
    <<head::binary-size(^size), crc::32>> = data
    head <> <<Bitwise.bxor(crc, 1)::32>>
  end

  defp icc, do: <<"ICC_PROFILE", 0, 1, 1, "fake-display-p3-profile">>

  # EXIF (IFD0) with a GPS-like ASCII tag holding `secret`, then the orientation tag; values in the given byte order.
  defp exif_with_orientation(orientation, endian) do
    {bo, u16, u32} =
      case endian do
        :big -> {"MM", &<<&1::16-big>>, &<<&1::32-big>>}
        :little -> {"II", &<<&1::16-little>>, &<<&1::32-little>>}
      end

    text = "secret GPS 48.2N\0"
    text_offset = 8 + 2 + 2 * 12 + 4

    tiff =
      bo <>
        u16.(42) <>
        u32.(8) <>
        u16.(2) <>
        u16.(0x010E) <>
        u16.(2) <>
        u32.(byte_size(text)) <>
        u32.(text_offset) <>
        u16.(0x0112) <> u16.(3) <> u32.(1) <> u16.(orientation) <> u16.(0) <> u32.(0) <> text

    <<"Exif", 0, 0>> <> tiff
  end

  defp jpeg_with_app_segments(segments) do
    <<0xFF, 0xD8, rest::binary>> = jpeg_fixture()
    extra = for {marker, payload} <- segments, into: <<>>, do: <<0xFF, marker, byte_size(payload) + 2::16>> <> payload
    <<0xFF, 0xD8>> <> extra <> rest
  end
end

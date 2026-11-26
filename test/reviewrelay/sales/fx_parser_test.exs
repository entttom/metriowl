defmodule ReviewRelay.Sales.FX.ParserTest do
  use ExUnit.Case, async: true

  alias ReviewRelay.Sales.FX.Parser

  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
    <gesmes:subject>Reference rates</gesmes:subject>
    <gesmes:Sender><gesmes:name>European Central Bank</gesmes:name></gesmes:Sender>
    <Cube>
      <Cube time="2026-11-25">
        <Cube currency="USD" rate="1.0512"/>
        <Cube currency="JPY" rate="160.12"/>
        <Cube currency="GBP" rate="N/A"/>
        <Cube currency="eur" rate="1"/>
        <Cube currency="XX" rate="2"/>
      </Cube>
      <Cube time='2026-11-24'>
        <Cube currency='USD' rate='1.0498' />
        <Cube currency="CHF" rate="-0.93"/>
        <Cube currency="SEK" rate=""/>
      </Cube>
      <Cube time="not-a-date">
        <Cube currency="USD" rate="9.99"/>
      </Cube>
    </Cube>
  </gesmes:Envelope>
  """

  defp d(value), do: Decimal.new(value)

  defp simple(rows), do: Enum.map(rows, &{Date.to_iso8601(&1.date), &1.currency, Decimal.to_string(&1.rate, :normal)})

  test "the 90-day XML: rows per day, invalid values skipped" do
    assert {:ok, rows} = Parser.parse_xml(@xml)

    assert simple(rows) == [
             {"2026-11-24", "USD", "1.04980000"},
             {"2026-11-25", "JPY", "160.12000000"},
             {"2026-11-25", "USD", "1.05120000"}
           ]

    assert Enum.all?(rows, &match?(%Decimal{}, &1.rate))
    assert Decimal.equal?(hd(rows).rate, d("1.0498"))
  end

  test "XML without the ECB envelope or without any rate is invalid" do
    assert {:error, :invalid} = Parser.parse_xml("<html><body>Maintenance</body></html>")

    assert {:error, :invalid} =
             Parser.parse_xml(~s(<gesmes:Envelope><Cube><Cube time="2026-11-25"/></Cube></gesmes:Envelope>))

    assert {:error, :invalid} = Parser.parse_xml("")
    assert {:error, :invalid} = Parser.parse_xml(<<0xFF, 0xFE>>)
  end

  test "a duplicated day and currency keeps the last value" do
    xml = """
    <gesmes:Envelope><Cube>
      <Cube time="2026-11-25"><Cube currency="USD" rate="1.1"/></Cube>
      <Cube time="2026-11-25"><Cube currency="USD" rate="1.2"/></Cube>
    </Cube></gesmes:Envelope>
    """

    assert {:ok, [%{currency: "USD", rate: rate}]} = Parser.parse_xml(xml)
    assert Decimal.equal?(rate, d("1.2"))
  end

  @csv """
  Date,USD,JPY,BGN,CYP,GBP,
  2026-11-25,1.0512,160.12,N/A,N/A,0.8312,
  2026-11-24,1.0498,159.80,N/A,,0.8301,
  garbage,1,2,3,4,5,
  1999-01-04,1.1789,133.73,N/A,0.58231,0.7111,
  """

  test "the history CSV: header columns, N/A and empty values skipped, trailing comma tolerated" do
    assert {:ok, rows} = Parser.parse_csv(@csv)

    assert simple(rows) == [
             {"1999-01-04", "CYP", "0.58231000"},
             {"1999-01-04", "GBP", "0.71110000"},
             {"1999-01-04", "JPY", "133.73000000"},
             {"1999-01-04", "USD", "1.17890000"},
             {"2026-11-24", "GBP", "0.83010000"},
             {"2026-11-24", "JPY", "159.80000000"},
             {"2026-11-24", "USD", "1.04980000"},
             {"2026-11-25", "GBP", "0.83120000"},
             {"2026-11-25", "JPY", "160.12000000"},
             {"2026-11-25", "USD", "1.05120000"}
           ]
  end

  test "CSV with CRLF line endings and a BOM" do
    csv = "﻿Date,USD\r\n2026-11-25,1.05\r\n"
    assert {:ok, [%{currency: "USD", date: ~D[2026-11-25]}]} = Parser.parse_csv(csv)
  end

  test "CSV without the Date header or without rates is invalid" do
    assert {:error, :invalid} = Parser.parse_csv("Day,USD\n2026-11-25,1.05\n")
    assert {:error, :invalid} = Parser.parse_csv("Date,USD\n2026-11-25,N/A\n")
    assert {:error, :invalid} = Parser.parse_csv("")
  end

  test "zero and too large rates are skipped, exponent notation is accepted" do
    csv = "Date,USD,JPY,GBP,CHF\n2026-11-25,0,99999999999,1e3,0.9\n"
    assert {:ok, [%{currency: "CHF"}, %{currency: "GBP"}]} = Parser.parse_csv(csv)
  end

  describe "unzip_csv/2" do
    defp zip(entries) do
      {:ok, {_, zip}} = :zip.create(~c"x.zip", entries, [:memory])
      zip
    end

    test "extracts the CSV entry in memory" do
      zip = zip([{~c"eurofxref-hist.csv", @csv}])
      assert {:ok, @csv} = Parser.unzip_csv(zip, 1_000_000)
    end

    test "refuses entries above the size limit and archives without a CSV" do
      assert {:error, :too_large} = Parser.unzip_csv(zip([{~c"eurofxref-hist.csv", @csv}]), 10)
      assert {:error, :invalid} = Parser.unzip_csv(zip([{~c"readme.txt", "hello"}]), 1_000_000)
      assert {:error, :invalid} = Parser.unzip_csv("not a zip", 1_000_000)
    end
  end
end

defmodule MetriOwl.Workers.ExchangeRatesTest do
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  @moduletag :capture_log

  alias MetriOwl.Sales.{ExchangeRate, FX}
  alias MetriOwl.Sales.FX.Fetch
  alias MetriOwl.Workers.ExchangeRates

  @xml """
  <?xml version="1.0" encoding="UTF-8"?>
  <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
    <gesmes:subject>Reference rates</gesmes:subject>
    <Cube>
      <Cube time="2026-11-25"><Cube currency="USD" rate="1.0512"/><Cube currency="GBP" rate="0.8312"/></Cube>
      <Cube time="2026-11-24"><Cube currency="USD" rate="1.0498"/><Cube currency="GBP" rate="0.8301"/></Cube>
    </Cube>
  </gesmes:Envelope>
  """

  @csv """
  Date,USD,GBP,CYP,
  2026-11-20,1.0400,0.8250,N/A,
  2026-11-19,1.0350,0.8240,N/A,
  1999-01-04,1.1789,0.7111,0.58231,
  """

  defp d(value), do: Decimal.new(value)
  defp count, do: Repo.one(from(r in "exchange_rates", select: count()))

  defp zip(csv) do
    {:ok, {_, zip}} = :zip.create(~c"eurofxref-hist.zip", [{~c"eurofxref-hist.csv", csv}], [:memory])
    zip
  end

  # Answers like the ECB; records every requested path.
  defp stub_ecb(responses) do
    pid = self()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      send(pid, {:ecb, conn.host, conn.request_path})

      case Map.fetch(responses, conn.request_path) do
        {:ok, {status, body}} -> Plug.Conn.send_resp(conn, status, body)
        :error -> Plug.Conn.send_resp(conn, 404, "not found")
      end
    end)
  end

  setup do
    Application.put_env(:metriowl, :demo_mode, false)
    on_exit(fn -> Application.put_env(:metriowl, :demo_mode, false) end)
  end

  test "first run: loads the full history from the ZIP" do
    stub_ecb(%{"/stats/eurofxref/eurofxref-hist.zip" => {200, zip(@csv)}})

    assert :ok = perform_job(ExchangeRates, %{})
    assert_received {:ecb, "www.ecb.europa.eu", "/stats/eurofxref/eurofxref-hist.zip"}
    assert count() == 7
    assert FX.newest_date() == ~D[2026-11-20]

    table = FX.table(~D[1999-01-04], ~D[1999-01-04])
    assert Decimal.equal?(FX.rate(table, "CYP", ~D[1999-01-04]), d("0.58231"))
  end

  test "later runs load the 90-day XML and upsert idempotently" do
    stub_ecb(%{
      "/stats/eurofxref/eurofxref-hist.zip" => {200, zip(@csv)},
      "/stats/eurofxref/eurofxref-hist-90d.xml" => {200, @xml}
    })

    assert {:ok, %{source: :history}} = Fetch.run()
    assert Fetch.pick_source(~D[2026-11-26]) == :recent
    # Ohne `source:` entscheidet das Alter des Bestands; mit festem `today:` bleibt der Test unabhängig vom Kalender.
    assert {:ok, %{source: :recent, rows: 4, newest: ~D[2026-11-25]}} = Fetch.run(today: ~D[2026-11-26])
    assert count() == 11
    assert {:ok, %{source: :recent}} = Fetch.run(today: ~D[2026-11-26])
    assert count() == 11

    table = FX.table(~D[2026-11-26], ~D[2026-11-26])
    assert Decimal.equal?(FX.rate(table, "USD", ~D[2026-11-26]), d("1.0512"))
  end

  test "a stale table loads the full history again" do
    stub_ecb(%{"/stats/eurofxref/eurofxref-hist.zip" => {200, zip(@csv)}})
    assert {:ok, _} = Fetch.run(source: :history)
    assert Fetch.pick_source(~D[2026-11-26]) == :recent
    assert Fetch.pick_source(~D[2027-03-01]) == :history
  end

  test "HTTP 500 leaves the stored rates unchanged and fails the attempt" do
    stub_ecb(%{"/stats/eurofxref/eurofxref-hist-90d.xml" => {200, @xml}})
    assert {:ok, _} = Fetch.run(source: :recent)
    assert count() == 4

    stub_ecb(%{
      "/stats/eurofxref/eurofxref-hist-90d.xml" => {500, "<html>secret upstream page</html>"},
      "/stats/eurofxref/eurofxref-hist.zip" => {500, "<html>secret upstream page</html>"}
    })

    assert {:error, message} = perform_job(ExchangeRates, %{})
    assert message =~ "HTTP 500"
    refute message =~ "secret"
    assert {:error, %MetriOwl.UserError{de: de}} = Fetch.run(source: :recent)
    assert de =~ "HTTP 500"
    assert count() == 4
  end

  test "an invalid body (maintenance page, broken ZIP) leaves the data unchanged" do
    stub_ecb(%{
      "/stats/eurofxref/eurofxref-hist-90d.xml" => {200, "<html>Wartung</html>"},
      "/stats/eurofxref/eurofxref-hist.zip" => {200, "PK not really a zip"}
    })

    assert {:error, %MetriOwl.UserError{en: en}} = Fetch.run(source: :recent)
    assert en =~ "no valid exchange rates"
    assert {:error, %MetriOwl.UserError{}} = Fetch.run(source: :history)
    assert count() == 0
  end

  test "demo mode: the job does nothing (no request)" do
    Application.put_env(:metriowl, :demo_mode, true)
    stub_ecb(%{"/stats/eurofxref/eurofxref-hist.zip" => {200, zip(@csv)}})

    assert :ok = perform_job(ExchangeRates, %{})
    assert {:ok, %{source: :demo, rows: 0}} = Fetch.run()
    refute_received {:ecb, _, _}
    assert count() == 0
  end

  test "queue maintenance, unique while queued, max 3 attempts" do
    assert {:ok, %Oban.Job{conflict?: false, queue: "maintenance", max_attempts: 3}} =
             ExchangeRates.new(%{}) |> Oban.insert()

    assert {:ok, %Oban.Job{conflict?: true}} = ExchangeRates.new(%{}) |> Oban.insert()
  end

  test "the cron entry schedules the job every 6 hours" do
    plugins = Application.get_env(:metriowl, Oban)[:plugins] || []
    crontab = Enum.find_value(plugins, [], fn {plugin, opts} -> plugin == Oban.Plugins.Cron && opts[:crontab] end)
    assert {"17 */6 * * *", ExchangeRates} in crontab
  end

  describe "ensure_fresh/1 (after a start)" do
    test "enqueues a fetch without stored rates, not with fresh ones" do
      assert ExchangeRates.ensure_fresh(today: ~D[2026-11-26]) == :enqueued
      assert_enqueued(worker: ExchangeRates)

      %Ash.BulkResult{status: :success} =
        Ash.bulk_create(
          [%{date: ~D[2026-11-25], currency: "USD", rate: Decimal.new("1.05")}],
          MetriOwl.Sales.ExchangeRate,
          :upsert,
          actor: MetriOwl.Actor.system(),
          return_errors?: true
        )

      assert ExchangeRates.ensure_fresh(today: ~D[2026-11-26]) == :fresh
      assert ExchangeRates.ensure_fresh(today: ~D[2026-12-05]) == :enqueued
    end
  end
end

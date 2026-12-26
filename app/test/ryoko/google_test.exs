defmodule Ryoko.GoogleTest do
  use ExUnit.Case, async: true

  alias Ryoko.Google.{Flights, Tfs}

  test "tfs coincide con una URL que Google respondió con vuelos (GDL-MEX, 2027-01-20 a 27)" do
    assert Tfs.tfs("GDL", "MEX", ~D[2027-01-20], ~D[2027-01-27]) ==
             "CBwQAhoeEgoyMDI3LTAxLTIwagcIARIDR0RMcgcIARIDTUVYGh4SCjIwMjctMDEtMjdqBwgBEgNNRVhyBwgBEgNHRExAAUgBcAGCAQsI____________AZgBAQ"
  end

  test "tfs sencillo coincide con una URL que Google respondió con vuelos (Tokio-GDL, 2027-08-10)" do
    assert Tfs.tfs("/m/07dfk", "GDL", ~D[2027-08-10], nil) ==
             "CBwQAhojEgoyMDI3LTA4LTEwagwIAxIIL20vMDdkZmtyBwgBEgNHRExAAUgBcAGCAQsI____________AZgBAg"
  end

  test "tfs de ciudad usa el tipo 3 como las URLs de Google" do
    # Primer tramo de una URL real de Guadalajara (/m/0jp26) a Tokio (/m/07dfk)
    tfs =
      Tfs.tfs("/m/0jp26", "/m/07dfk", ~D[2025-02-01], nil) |> Base.url_decode64!(padding: false)

    assert tfs =~ <<8, 3, 18, 8, "/m/07dfk">>
  end

  test "lugares acepta varios códigos y los normaliza" do
    assert Tfs.lugares("mex, nlu") == ["MEX", "NLU"]
    assert Tfs.lugares("/M/07dfk") == ["/m/07dfk"]
    assert Tfs.codigo_valido?("GDL")
    refute Tfs.codigo_valido?("Tokio")
  end

  test "parsear lee vuelos y perspectiva del JSON embebido" do
    {:ok, %{vuelos: vuelos, perspectiva: p}} =
      Flights.parsear(File.read!("test/fixtures/gdl_mex.html"))

    assert length(vuelos) > 5
    primero = hd(vuelos)
    assert primero.origen == "GDL"
    assert primero.destino in ["MEX", "NLU"]
    assert primero.sale =~ ~r/^\d\d:\d\d$/
    assert primero.duracion_min in 60..120
    assert primero.escalas == 0
    assert primero.destacado
    assert Enum.any?(vuelos, &is_integer(&1.precio))
    assert is_map(p)
  end

  test "parsear lee el historial diario de Google en fechas de Guadalajara" do
    {:ok, %{historial: h, vuelos: vuelos}} =
      Flights.parsear(File.read!("test/fixtures/gdl_mex.html"))

    assert length(h) == 61
    assert hd(h) == {~D[2026-10-08], 1868}
    # El último punto es hoy y coincide con el vuelo más barato de la búsqueda
    assert List.last(h) == {~D[2026-12-07], vuelos |> Enum.map(& &1.precio) |> Enum.min()}
  end

  test "parsear distingue captcha de página sin datos" do
    assert Flights.parsear("<html>Our systems have detected unusual traffic</html>") ==
             {:error, {:bloqueo, :captcha}}

    assert Flights.parsear("<html></html>") == {:error, :sin_datos}
  end
end

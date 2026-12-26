defmodule Ryoko.RastreoTest do
  use Ryoko.DataCase, async: true

  alias Ryoko.Rastreo
  alias Ryoko.Rastreo.{PuntoGoogle, Ruta}

  @hoy ~D[2027-01-01]

  defp ruta(attrs \\ %{}) do
    {:ok, r} =
      Rastreo.crear_ruta(
        Map.merge(
          %{
            nombre: "Prueba",
            origen: "gdl",
            destino: "mex",
            estancias: "3, 7",
            horizonte_dias: 10
          },
          attrs
        )
      )

    r
  end

  defp resultado(precios) do
    {:ok,
     %{
       vuelos:
         Enum.map(
           precios,
           &%{
             precio: &1,
             aerolinea: "VB",
             origen: "GDL",
             destino: "MEX",
             escalas: 0,
             destacado: true
           }
         ),
       perspectiva: %{nivel: 2, tipico: 2000, rango_min: 1500, rango_max: 2500}
     }}
  end

  test "valida y normaliza la ruta" do
    r = ruta()
    assert {r.origen, r.destino, r.estancias} == {"GDL", "MEX", "3,7"}

    assert {:error, cs} =
             Rastreo.crear_ruta(%{nombre: "x", origen: "Tokio", destino: "MEX", estancias: "7"})

    assert %{origen: [_]} = errors_on(cs)

    assert {:error, _} =
             Rastreo.crear_ruta(%{nombre: "y", origen: "GDL", destino: "MEX", estancias: "7"})
  end

  test "pendientes cubre cada salida y estancia del horizonte" do
    ruta()
    assert length(Rastreo.pendientes(@hoy, 1000)) == 10 * 2
  end

  test "no pide viajes cuyo regreso Google ya no busca" do
    ruta(%{estancias: "3, 29", horizonte_dias: 330})
    regresos = Rastreo.pendientes(@hoy, 10_000) |> Enum.map(fn {_, _, re} -> re end)
    assert Enum.max(Enum.map(regresos, &Date.diff(&1, @hoy))) == 328
    # 330 salidas con 3 noches caben hasta la 325; con 29 noches, hasta la 299
    assert length(regresos) == 325 + 299
  end

  test "una observación buena saca el viaje del día; un error no" do
    r = ruta()
    ahora = DateTime.new!(@hoy, ~T[08:00:00])

    {:ok, _} =
      Rastreo.registrar(r, ~D[2027-01-04], ~D[2027-01-07], resultado([1900, 2100]), ahora)

    {:ok, _} = Rastreo.registrar(r, ~D[2027-01-04], ~D[2027-01-11], {:error, :sin_datos}, ahora)

    pend = Rastreo.pendientes(@hoy, 1000) |> Enum.map(fn {_, s, re} -> {s, re} end)
    refute {~D[2027-01-04], ~D[2027-01-07]} in pend
    assert {~D[2027-01-04], ~D[2027-01-11]} in pend

    # Al día siguiente vuelve a tocar (frescura diaria a menos de 60 días)
    pend = Rastreo.pendientes(Date.add(@hoy, 1), 1000) |> Enum.map(fn {_, s, re} -> {s, re} end)
    assert {~D[2027-01-04], ~D[2027-01-07]} in pend
  end

  test "tres errores en el día dejan el viaje para mañana" do
    r = ruta(%{estancias: "3", horizonte_dias: 1})
    ahora = DateTime.new!(@hoy, ~T[08:00:00])
    for _ <- 1..3, do: Rastreo.registrar(r, ~D[2027-01-02], ~D[2027-01-05], {:error, :x}, ahora)
    assert Rastreo.pendientes(@hoy, 1000) == []
  end

  test "registrar guarda precio mínimo, perspectiva y vuelos" do
    r = ruta()
    {:ok, c} = Rastreo.registrar(r, ~D[2027-01-02], ~D[2027-01-05], resultado([2100, 1900, nil]))
    c = Repo.preload(c, :vuelos)

    assert {c.estado, c.precio_min, c.num_vuelos, c.tipico, length(c.vuelos)} ==
             {"ok", 1900, 2, 2000, 2}

    {:ok, vacia} = Rastreo.registrar(r, ~D[2027-01-03], ~D[2027-01-06], resultado([]))
    assert vacia.estado == "vacio"
  end

  describe "solo ida (estancia 0)" do
    test "se combina con las demás estancias y no lleva regreso" do
      r = ruta(%{estancias: "0, 3"})
      assert Ruta.modos(r) == [:redondo, :sencillo]
      assert Ruta.modos(%{r | estancias: "0"}) == [:sencillo]
      assert Ruta.modos(%{r | estancias: "3,7"}) == [:redondo]

      {idas, redondos} =
        Rastreo.pendientes(@hoy, 1000) |> Enum.split_with(fn {_, _, re} -> is_nil(re) end)

      assert {length(idas), length(redondos)} == {10, 10}
      assert Enum.all?(redondos, fn {_, s, re} -> Date.diff(re, s) == 3 end)
    end

    test "el límite de Google cuenta hasta la salida" do
      ruta(%{estancias: "0", horizonte_dias: 330})
      salidas = Rastreo.pendientes(@hoy, 10_000) |> Enum.map(fn {_, s, _} -> s end)
      assert length(salidas) == 328
      assert Date.diff(Enum.max(salidas, Date), @hoy) == 328
    end

    test "su observación y sus errores no tocan al redondo de la misma salida" do
      r = ruta(%{estancias: "0,3"})
      ahora = DateTime.new!(@hoy, ~T[08:00:00])
      tocan = fn -> Rastreo.pendientes(@hoy, 1000) |> Enum.map(fn {_, s, re} -> {s, re} end) end

      {:ok, c} = Rastreo.registrar(r, ~D[2027-01-04], nil, resultado([900]), ahora)
      assert {c.estado, c.regreso, c.precio_min} == {"ok", nil, 900}
      assert {~D[2027-01-06], nil} in tocan.()
      refute {~D[2027-01-04], nil} in tocan.()
      assert {~D[2027-01-04], ~D[2027-01-07]} in tocan.()

      for _ <- 1..3, do: Rastreo.registrar(r, ~D[2027-01-05], nil, {:error, :x}, ahora)
      refute {~D[2027-01-05], nil} in tocan.()
      assert {~D[2027-01-05], ~D[2027-01-08]} in tocan.()
    end

    test "guarda su historial sin repetir días y aparte del redondo" do
      r = ruta(%{estancias: "0,3"})
      ahora = DateTime.new!(@hoy, ~T[18:00:00])
      historial = for d <- 5..1//-1, do: {Date.add(@hoy, -d), 900 + d}
      {:ok, res} = resultado([900])
      res = {:ok, Map.put(res, :historial, historial)}

      for regreso <- [nil, nil, ~D[2027-01-07], ~D[2027-01-07]],
          do: {:ok, _} = Rastreo.registrar(r, ~D[2027-01-04], regreso, res, ahora)

      puntos = Repo.all(PuntoGoogle)
      assert Enum.count(puntos, &is_nil(&1.regreso)) == 5
      assert Enum.count(puntos, & &1.regreso) == 5
    end

    test "la base no admite dos puntos del mismo día de una ida sola" do
      # Un índice único normal no ve iguales dos NULL: lo cubre uno parcial
      r = ruta(%{estancias: "0"})
      punto = %{ruta_id: r.id, salida: ~D[2027-01-04], fecha: ~D[2026-12-30], precio: 900}

      assert {1, _} = Repo.insert_all(PuntoGoogle, [punto, punto], on_conflict: :nothing)
    end

    test "agregarla conserva la muestra horaria de los redondos y suma la suya" do
      r = ruta(%{estancias: "15,22", horizonte_dias: 330})
      redonda = Rastreo.muestra(r, @hoy)

      {idas, redondos} =
        Rastreo.muestra(%{r | estancias: "0,15,22"}, @hoy)
        |> Enum.split_with(fn {_, re} -> is_nil(re) end)

      assert redondos == redonda
      assert Enum.map(idas, &elem(&1, 0)) == Enum.map(redonda, &elem(&1, 0))
    end
  end

  test "intercala rutas para que avancen a la par" do
    ruta()
    ruta(%{nombre: "Otra", origen: "MEX", destino: "GDL"})
    [{a, _, _}, {b, _, _} | _] = Rastreo.pendientes(@hoy, 4)
    assert a.id != b.id
  end

  test "frescura según qué tan lejos sale" do
    assert Enum.map([1, 60, 61, 180, 181, 330], &Rastreo.frescura/1) == [1, 1, 3, 3, 7, 7]
  end
end

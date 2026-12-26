defmodule Ryoko.EstadisticasTest do
  use Ryoko.DataCase, async: true

  alias Ryoko.{Estadisticas, Rastreo}

  defp ruta(estancias) do
    {:ok, r} =
      Rastreo.crear_ruta(%{nombre: "P", origen: "GDL", destino: "NRT", estancias: estancias})

    r
  end

  defp salida(dias), do: Date.add(Date.utc_today(), dias)

  defp observar(ruta, dias, noches, precio, aerolinea, ahora \\ DateTime.utc_now()) do
    {:ok, _} =
      Rastreo.registrar(
        ruta,
        salida(dias),
        noches && Date.add(salida(dias), noches),
        {:ok,
         %{
           vuelos: [%{precio: precio, aerolinea: aerolinea, escalas: 1, destacado: true}],
           perspectiva: %{nivel: 2, tipico: precio, rango_min: precio - 500, rango_max: precio}
         }},
        ahora
      )
  end

  # Todo lo que el tablero calcula de una ruta en un modo
  defp todo(ruta, modo) do
    v = Estadisticas.vigentes(ruta.id, modo)

    {v, Estadisticas.resumen(ruta.id, modo), Estadisticas.evolucion(ruta.id, modo),
     Estadisticas.aerolineas(ruta.id, modo), Estadisticas.por_salida(v),
     Estadisticas.por_dia_semana(v), Estadisticas.mas_baratos(v)}
  end

  test "las idas solas no mueven ningún número de los redondos, ni al revés" do
    r = ruta("0,15")
    for d <- 10..14, do: observar(r, d, 15, 30_000 + d, "Redonda")
    redondo = todo(r, :redondo)

    # Misma salida y mucho más baratas: mezcladas hundirían el mínimo y la mediana
    for d <- 10..14, do: observar(r, d, nil, 16_000 + d, "Sencilla")
    assert todo(r, :redondo) == redondo

    ida = Estadisticas.resumen(r.id, :sencillo)
    assert {ida.minimo.precio, ida.mediana, ida.viajes} == {16_010, 16_012, 5}
    assert {ida.observaciones, ida.rango} == {5, {15_512, 16_012}}
    assert [%{aerolinea: "Sencilla", n: 5}] = Estadisticas.aerolineas(r.id, :sencillo)
    assert [%{minimo: 16_010, mediana: 16_012}] = Estadisticas.evolucion(r.id, :sencillo)
  end

  test "una ida sola vigente es su última observación, sin regreso ni noches" do
    r = ruta("0")
    observar(r, 10, nil, 17_000, "Ana")
    observar(r, 10, nil, 16_500, "Ana", DateTime.add(DateTime.utc_now(), 60))

    vigentes = Estadisticas.vigentes(r.id, :sencillo)
    assert [%{regreso: nil, noches: nil, precio: 16_500}] = vigentes
    assert [%{nombre: "Solo ida", puntos: [[_, 16_500]]}] = Estadisticas.por_salida(vigentes)
  end

  test "el resumen de las rutas trae cada modo por separado" do
    r = ruta("0,15")
    observar(r, 10, 15, 30_000, "A")
    observar(r, 10, nil, 16_000, "A")

    resumen = Estadisticas.resumen_rutas([r])
    assert map_size(resumen) == 2
    assert resumen[{r.id, :redondo}].mediana == 30_000
    assert resumen[{r.id, :sencillo}].mediana == 16_000
  end
end

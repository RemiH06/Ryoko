defmodule Ryoko.Estadisticas do
  @moduledoc """
  Números del tablero. "Vigente" es la observación más reciente de cada viaje
  (salida y regreso) que todavía no sale: el precio que hoy se vería en Google.
  Lo histórico (evolución, anticipación) usa todas las observaciones.

  Todo se pide por modo, `:redondo` (por defecto) o `:sencillo` (solo ida, con
  regreso NULL): juntos, las idas solas hundirían mínimos y medianas.

  SQLite no tiene mediana: las consultas traen los precios y la mediana se
  calcula aquí. Por ruta son a lo más unos miles de filas.
  """

  alias Ryoko.Rastreo.Ruta
  alias Ryoko.Repo

  @vigentes """
  SELECT salida, regreso, precio_min, observada_en, tipico, rango_min, rango_max, id
  FROM (
    SELECT c.*, ROW_NUMBER() OVER (PARTITION BY salida, regreso ORDER BY observada_en DESC) AS n
    FROM consultas c
    WHERE ruta_id = ?1 AND (regreso IS NULL) = ?2
      AND estado IN ('ok', 'vacio') AND salida > date('now')
  )
  WHERE n = 1 AND precio_min IS NOT NULL
  """

  @doc "Resumen por ruta y modo para el inicio, como mapa {ruta_id, modo} => resumen."
  def resumen_rutas(rutas) do
    for ruta <- rutas, modo <- Ruta.modos(ruta), into: %{} do
      {{ruta.id, modo}, resumen(ruta.id, modo)}
    end
  end

  @doc "Mínimo y mediana vigentes, cuántos viajes hay al día y la última observación."
  def resumen(ruta_id, modo \\ :redondo) do
    vigentes = vigentes(ruta_id, modo)
    precios = Enum.map(vigentes, & &1.precio)
    minimo = Enum.min_by(vigentes, & &1.precio, fn -> nil end)

    %{
      minimo: minimo,
      mediana: mediana(precios),
      viajes: length(vigentes),
      observaciones:
        valor(
          "SELECT count(*) FROM consultas WHERE ruta_id = ?1 AND (regreso IS NULL) = ?2 AND estado = 'ok'",
          [ruta_id, sin_regreso(modo)]
        ),
      ultima:
        valor(
          "SELECT max(observada_en) FROM consultas WHERE ruta_id = ?1 AND (regreso IS NULL) = ?2",
          [ruta_id, sin_regreso(modo)]
        )
        |> a_fecha_hora(),
      rango: rango_google(vigentes)
    }
  end

  @doc """
  Viajes vigentes con su precio mínimo, noches y aerolínea del vuelo más
  barato. En `:sencillo`, `regreso` y `noches` son nil.
  """
  def vigentes(ruta_id, modo \\ :redondo) do
    filas(
      """
      WITH v AS (#{@vigentes})
      SELECT v.salida, v.regreso, v.precio_min, v.observada_en, v.tipico, v.rango_min, v.rango_max,
             f.aerolinea, f.escalas, f.duracion_min
      FROM v
      LEFT JOIN vuelos f ON f.id = (
        SELECT id FROM vuelos WHERE consulta_id = v.id ORDER BY precio, duracion_min LIMIT 1
      )
      ORDER BY v.salida, v.regreso
      """,
      [ruta_id, sin_regreso(modo)]
    )
    |> Enum.map(fn [salida, regreso, precio, obs, tipico, rmin, rmax, aero, escalas, dur] ->
      salida = Date.from_iso8601!(salida)
      regreso = regreso && Date.from_iso8601!(regreso)

      %{
        salida: salida,
        regreso: regreso,
        noches: regreso && Date.diff(regreso, salida),
        precio: precio,
        observada_en: a_fecha_hora(obs),
        tipico: tipico,
        rango_min: rmin,
        rango_max: rmax,
        aerolinea: aero,
        escalas: escalas,
        duracion_min: dur
      }
    end)
  end

  @doc "Los `n` viajes vigentes más baratos."
  def mas_baratos(vigentes, n \\ 10), do: vigentes |> Enum.sort_by(& &1.precio) |> Enum.take(n)

  @doc "Precio vigente por fecha de salida, una serie por estancia."
  def por_salida(vigentes) do
    vigentes
    |> Enum.group_by(& &1.noches)
    |> Enum.sort()
    |> Enum.map(fn {noches, viajes} ->
      %{
        nombre: if(noches, do: "#{noches} noches", else: "Solo ida"),
        puntos: Enum.map(viajes, &[Date.to_iso8601(&1.salida), &1.precio])
      }
    end)
  end

  @doc """
  Por día de observación: el mínimo y la mediana de lo que se vio ese día,
  solo con salidas a 60 días o menos (las que se consultan diario), para que
  el muestreo de fechas lejanas no mueva la curva.
  """
  def evolucion(ruta_id, modo \\ :redondo) do
    filas(
      """
      SELECT date(observada_en) AS dia, precio_min
      FROM consultas
      WHERE ruta_id = ?1 AND (regreso IS NULL) = ?2 AND estado = 'ok'
        AND julianday(salida) - julianday(date(observada_en)) <= 60
      ORDER BY dia
      """,
      [ruta_id, sin_regreso(modo)]
    )
    |> Enum.group_by(fn [dia, _] -> dia end, fn [_, p] -> p end)
    |> Enum.sort()
    |> Enum.map(fn {dia, precios} ->
      %{dia: dia, minimo: Enum.min(precios), mediana: mediana(precios)}
    end)
  end

  @dias ~w(Domingo Lunes Martes Miércoles Jueves Viernes Sábado)

  @doc "Mediana vigente por día de la semana de salida, de lunes a domingo."
  def por_dia_semana(vigentes) do
    por_dia = Enum.group_by(vigentes, &rem(Date.day_of_week(&1.salida), 7), & &1.precio)

    for d <- [1, 2, 3, 4, 5, 6, 0], precios = Map.get(por_dia, d, []), precios != [] do
      %{dia: Enum.at(@dias, d), mediana: mediana(precios), n: length(precios)}
    end
  end

  @doc "Aerolíneas de los vuelos vistos en la última semana: mediana, mínimo y cuántas veces."
  def aerolineas(ruta_id, modo \\ :redondo) do
    filas(
      """
      SELECT f.aerolinea, f.precio
      FROM vuelos f JOIN consultas c ON c.id = f.consulta_id
      WHERE c.ruta_id = ?1 AND (c.regreso IS NULL) = ?2
        AND c.observada_en >= datetime('now', '-7 days') AND c.salida > date('now')
      """,
      [ruta_id, sin_regreso(modo)]
    )
    |> Enum.group_by(fn [a, _] -> a end, fn [_, p] -> p end)
    |> Enum.map(fn {a, precios} ->
      %{aerolinea: a, mediana: mediana(precios), minimo: Enum.min(precios), n: length(precios)}
    end)
    |> Enum.sort_by(& &1.mediana)
  end

  def mediana([]), do: nil

  def mediana(lista) do
    orden = Enum.sort(lista)
    n = length(orden)
    medio = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(orden, medio),
      else: div(Enum.at(orden, medio - 1) + Enum.at(orden, medio), 2)
  end

  # El rango típico de Google cambia por fecha; se resume con la mediana de sus extremos
  defp rango_google(vigentes) do
    mins = vigentes |> Enum.map(& &1.rango_min) |> Enum.reject(&is_nil/1)
    maxs = vigentes |> Enum.map(& &1.rango_max) |> Enum.reject(&is_nil/1)
    if mins == [] or maxs == [], do: nil, else: {mediana(mins), mediana(maxs)}
  end

  # Lo que vale `regreso IS NULL` en SQLite para cada modo
  defp sin_regreso(:sencillo), do: 1
  defp sin_regreso(:redondo), do: 0

  defp filas(sql, params), do: Repo.query!(sql, params).rows
  defp valor(sql, params), do: sql |> filas(params) |> hd() |> hd()

  defp a_fecha_hora(nil), do: nil

  defp a_fecha_hora(texto) when is_binary(texto) do
    case DateTime.from_iso8601(texto) do
      {:ok, dt, _} -> dt
      _ -> texto |> NaiveDateTime.from_iso8601!() |> DateTime.from_naive!("Etc/UTC")
    end
  end
end

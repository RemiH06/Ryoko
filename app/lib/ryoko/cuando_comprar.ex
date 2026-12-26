defmodule Ryoko.CuandoComprar do
  @moduledoc """
  ¿A qué hora, qué día de la semana y qué día del mes conviene comprar?

  Comparar precios crudos por hora de consulta engaña: a cada hora se
  consultan viajes distintos, y un viaje sube conforme se acerca su salida.
  Por eso cada efecto se mide dentro del mismo viaje (misma ruta, salida y
  regreso), en logaritmo del precio, para que se lea como porcentaje:

    * **Hora del día:** desviación de cada precio respecto al promedio de ese
      viaje ese mismo día. Solo cuentan los días en que el viaje se vio a 2 o
      más horas distintas (los viajes de la muestra horaria).
    * **Día de la semana y del mes:** desviación del precio del día respecto al
      promedio de 7 días centrado en ese día (3 antes, 3 después). El promedio
      móvil se lleva la tendencia de "subir al acercarse la salida", y lo que
      queda es el patrón del calendario. Solo días con la ventana completa.
      Aquí entra también el historial diario que Google trae en cada búsqueda
      (`historial_google`), así que hay ~60 días de datos desde el arranque.

    * **Anticipación:** cuánto cuesta un viaje a N semanas de su salida
      contra su propio promedio. Comparar medianas por semana mezcla viajes
      de temporadas distintas (lo lejano es otra temporada); aquí se ajusta
      `log precio = viaje + semana` por mínimos cuadrados alternados, así
      que el nivel de cada viaje se descuenta y queda solo la curva.

  Cada efecto trae su intervalo de 95 % (1.96 errores estándar) y su `n`.
  Es "claro" si el intervalo no cruza el cero. Redondo y solo ida se miden
  aparte: sus curvas no tienen por qué parecerse. Las horas y fechas son de
  Guadalajara (UTC-6). Es descriptivo: muestra patrones de lo observado, no
  promete el precio de mañana.
  """

  alias Ryoko.Repo

  @utc_offset -6 * 3600
  @minimo_n 20
  @minimo_pct 1
  @dias ~w(lun mar mié jue vie sáb dom)

  @doc """
  Efectos de una ruta en un modo. Cada lista trae `%{clave, etiqueta, efecto, ic, n}`
  (efecto e ic en porcentaje; nil si hay menos de #{@minimo_n} datos).
  """
  def efectos(ruta_id, modo \\ :redondo) do
    # Lo que vale `regreso IS NULL` en SQLite para este modo
    sin_regreso = if modo == :sencillo, do: 1, else: 0
    obs = observaciones(ruta_id, sin_regreso)
    diarias = obs |> diarias() |> con_historial(historial_google(ruta_id, sin_regreso))

    %{
      hora: hora(obs),
      semana: calendario(diarias, &Date.day_of_week/1, 1..7, &Enum.at(@dias, &1 - 1)),
      mes: calendario(diarias, & &1.day, 1..31, &Integer.to_string/1),
      anticipacion: anticipacion(diarias),
      dias_observados: obs |> Enum.map(& &1.fecha) |> Enum.uniq() |> length(),
      dias_con_historial:
        diarias |> Enum.flat_map(fn {_, f} -> Map.keys(f) end) |> Enum.uniq() |> length()
    }
  end

  # El historial de Google rellena los días que Ryoko no vio; donde hay
  # observación propia, gana la propia.
  defp con_historial(diarias, historial) do
    Map.merge(historial, diarias, fn _viaje, google, propias -> Map.merge(google, propias) end)
  end

  defp historial_google(ruta_id, sin_regreso) do
    Repo.query!(
      """
      SELECT salida, regreso, fecha, precio FROM historial_google
      WHERE ruta_id = ?1 AND (regreso IS NULL) = ?2 AND precio > 0
      """,
      [ruta_id, sin_regreso]
    ).rows
    |> Enum.group_by(fn [s, r, _, _] -> {s, r} end)
    |> Map.new(fn {viaje, filas} ->
      {viaje, Map.new(filas, fn [_, _, f, p] -> {Date.from_iso8601!(f), :math.log(p)} end)}
    end)
  end

  @doc """
  La mejor opción de una lista de efectos, solo si es clara (su intervalo no
  toca el cero) y pesa: al menos #{@minimo_pct} % más barata que el promedio.
  Con muchos datos, diferencias de 0.3 % salen "claras" y no valen la pena.
  """
  def mejor(efectos) do
    efectos
    |> Enum.filter(
      &(is_number(&1.efecto) and &1.efecto + &1.ic < 0 and &1.efecto <= -@minimo_pct)
    )
    |> Enum.min_by(& &1.efecto, fn -> nil end)
  end

  # Una fila por consulta buena: viaje, fecha y hora locales, log del precio
  defp observaciones(ruta_id, sin_regreso) do
    Repo.query!(
      """
      SELECT salida, regreso, observada_en, precio_min FROM consultas
      WHERE ruta_id = ?1 AND (regreso IS NULL) = ?2 AND estado = 'ok' AND precio_min > 0
      """,
      [ruta_id, sin_regreso]
    ).rows
    |> Enum.map(fn [salida, regreso, obs, precio] ->
      local = obs |> a_fecha_hora() |> DateTime.add(@utc_offset)

      %{
        viaje: {salida, regreso},
        fecha: DateTime.to_date(local),
        hora: local.hour,
        log: :math.log(precio)
      }
    end)
  end

  defp hora(obs) do
    obs
    |> Enum.group_by(&{&1.viaje, &1.fecha})
    |> Enum.flat_map(fn {_, grupo} ->
      if grupo |> Enum.map(& &1.hora) |> Enum.uniq() |> length() >= 2 do
        media = promedio(Enum.map(grupo, & &1.log))
        Enum.map(grupo, &{&1.hora, &1.log - media})
      else
        []
      end
    end)
    |> resumir(0..23, &"#{&1}:00")
  end

  # Precio promedio de cada viaje por día: %{viaje => %{fecha => log}}
  defp diarias(obs) do
    obs
    |> Enum.group_by(& &1.viaje)
    |> Map.new(fn {viaje, filas} ->
      {viaje,
       filas
       |> Enum.group_by(& &1.fecha, & &1.log)
       |> Map.new(fn {fecha, logs} -> {fecha, promedio(logs)} end)}
    end)
  end

  defp calendario(diarias, clave, claves, etiqueta) do
    diarias
    |> Enum.flat_map(fn {_viaje, por_fecha} ->
      for {fecha, log} <- por_fecha,
          ventana = Enum.map(-3..3, &Map.get(por_fecha, Date.add(fecha, &1))),
          Enum.all?(ventana),
          do: {clave.(fecha), log - promedio(ventana)}
    end)
    |> resumir(claves, etiqueta)
  end

  # Efectos fijos de viaje y de semana por mínimos cuadrados alternados: se
  # estima el nivel de cada viaje dada la curva, la curva dado el nivel, y se
  # repite hasta que se asienta. La curva se centra en su promedio.
  defp anticipacion(diarias) do
    filas =
      for {{salida, _} = viaje, por_fecha} <- diarias,
          s = Date.from_iso8601!(salida),
          {fecha, log} <- por_fecha,
          semana = div(Date.diff(s, fecha), 7),
          semana >= 0,
          do: {viaje, semana, log}

    ultima = filas |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)

    # Un viaje visto en una sola semana no dice nada de la curva: su nivel se
    # come esa semana entera y su desviación sale 0 exacto
    varias =
      filas
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.filter(fn {_, ws} -> ws |> Enum.uniq() |> length() >= 2 end)
      |> MapSet.new(&elem(&1, 0))

    filas = Enum.filter(filas, fn {v, _, _} -> MapSet.member?(varias, v) end)
    tramo = tramo_continuo(filas)
    filas = Enum.filter(filas, fn {_, w, _} -> w in tramo end)

    # Agrupadas una sola vez: cada vuelta solo recorre listas
    por_viaje = Enum.group_by(filas, &elem(&1, 0), fn {_, w, y} -> {w, y} end)
    por_semana = Enum.group_by(filas, &elem(&1, 1), fn {v, _, y} -> {v, y} end)
    nivel_dado = fn curva -> medias(por_viaje, curva) end

    curva = ajustar(por_semana, nivel_dado, %{}, 0)
    nivel = nivel_dado.(curva)

    # Desviación de cada viaje en cada semana (promediada dentro del viaje,
    # porque sus días seguidos no son independientes): n cuenta viajes
    pares =
      filas
      |> Enum.group_by(fn {v, w, _} -> {v, w} end, fn {v, _, y} -> y - nivel[v] end)
      |> Enum.map(fn {{_, w}, ys} -> {w, promedio(ys)} end)

    centro = if pares == [], do: 0.0, else: promedio(Enum.map(pares, &elem(&1, 1)))

    pares
    |> Enum.map(fn {w, d} -> {w, d - centro} end)
    |> resumir(0..ultima, &"#{&1} sem")
  end

  # Un viaje se ve ~9 semanas seguidas, así que dos bloques de semanas sin
  # viajes en medio no comparten ningún viaje: su diferencia de nivel no se
  # puede estimar. Se ajusta solo el tramo continuo más largo de semanas con
  # al menos @minimo_n viajes; el resto queda en "pocos datos".
  defp tramo_continuo(filas) do
    con_datos =
      filas
      |> Enum.uniq_by(fn {v, w, _} -> {v, w} end)
      |> Enum.frequencies_by(&elem(&1, 1))
      |> Enum.filter(fn {_, n} -> n >= @minimo_n end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    con_datos
    |> Enum.chunk_while(
      [],
      fn
        w, [prev | _] = run when w == prev + 1 -> {:cont, [w | run]}
        w, [] -> {:cont, [w]}
        w, run -> {:cont, run, [w]}
      end,
      fn
        [] -> {:cont, []}
        run -> {:cont, run, []}
      end
    )
    |> Enum.max_by(&length/1, fn -> [] end)
  end

  # Hasta que ninguna semana se mueva más de 0.0001 (0.01 %) o 100 vueltas
  defp ajustar(por_semana, nivel_dado, curva, vuelta) do
    nueva = medias(por_semana, nivel_dado.(curva))

    cambio =
      nueva |> Enum.map(fn {w, b} -> abs(b - Map.get(curva, w, 0.0)) end) |> Enum.max(fn -> 0 end)

    if cambio < 1.0e-4 or vuelta >= 100,
      do: nueva,
      else: ajustar(por_semana, nivel_dado, nueva, vuelta + 1)
  end

  # Promedio de cada grupo después de restar el efecto del otro lado
  defp medias(grupos, otro) do
    Map.new(grupos, fn {k, pares} ->
      {k, promedio(Enum.map(pares, fn {o, y} -> y - Map.get(otro, o, 0.0) end))}
    end)
  end

  defp resumir(pares, claves, etiqueta) do
    por_clave = Enum.group_by(pares, &elem(&1, 0), &elem(&1, 1))

    for c <- claves do
      devs = Map.get(por_clave, c, [])
      n = length(devs)
      base = %{clave: c, etiqueta: etiqueta.(c), n: n, efecto: nil, ic: nil}

      if n < @minimo_n do
        base
      else
        media = promedio(devs)
        sd = :math.sqrt(Enum.sum(Enum.map(devs, &((&1 - media) ** 2))) / (n - 1))
        # De log a porcentaje: exp(d) - 1
        ic = Float.round(pct(media + 1.96 * sd / :math.sqrt(n)) - pct(media), 2)
        %{base | efecto: pct(media), ic: ic}
      end
    end
  end

  defp pct(d), do: Float.round((:math.exp(d) - 1) * 100, 2)
  defp promedio(lista), do: Enum.sum(lista) / length(lista)

  defp a_fecha_hora(texto) do
    case DateTime.from_iso8601(texto) do
      {:ok, dt, _} -> dt
      _ -> texto |> NaiveDateTime.from_iso8601!() |> DateTime.from_naive!("Etc/UTC")
    end
  end
end

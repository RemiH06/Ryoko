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

  Cada efecto trae su intervalo de 95 % (1.96 errores estándar) y su `n`.
  Es "claro" si el intervalo no cruza el cero. Las horas y fechas son de
  Guadalajara (UTC-6). Es descriptivo: muestra patrones de lo observado, no
  promete el precio de mañana.
  """

  alias Ryoko.Repo

  @utc_offset -6 * 3600
  @minimo_n 20
  @dias ~w(lun mar mié jue vie sáb dom)

  @doc """
  Efectos de una ruta. Cada lista trae `%{clave, etiqueta, efecto, ic, n}`
  (efecto e ic en porcentaje; nil si hay menos de #{@minimo_n} datos).
  """
  def efectos(ruta_id) do
    obs = observaciones(ruta_id)
    diarias = obs |> diarias() |> con_historial(historial_google(ruta_id))

    %{
      hora: hora(obs),
      semana: calendario(diarias, &Date.day_of_week/1, 1..7, &Enum.at(@dias, &1 - 1)),
      mes: calendario(diarias, & &1.day, 1..31, &Integer.to_string/1),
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

  defp historial_google(ruta_id) do
    Repo.query!(
      "SELECT salida, regreso, fecha, precio FROM historial_google WHERE ruta_id = ?1 AND precio > 0",
      [ruta_id]
    ).rows
    |> Enum.group_by(fn [s, r, _, _] -> {s, r} end)
    |> Map.new(fn {viaje, filas} ->
      {viaje, Map.new(filas, fn [_, _, f, p] -> {Date.from_iso8601!(f), :math.log(p)} end)}
    end)
  end

  @doc "La mejor opción de una lista de efectos, solo si es clara (su intervalo no toca el cero)."
  def mejor(efectos) do
    efectos
    |> Enum.filter(&(&1.efecto && &1.efecto + &1.ic < 0))
    |> Enum.min_by(& &1.efecto, fn -> nil end)
  end

  # Una fila por consulta buena: viaje, fecha y hora locales, log del precio
  defp observaciones(ruta_id) do
    Repo.query!(
      """
      SELECT salida, regreso, observada_en, precio_min FROM consultas
      WHERE ruta_id = ?1 AND estado = 'ok' AND precio_min > 0
      """,
      [ruta_id]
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
        %{base | efecto: pct(media), ic: pct(media + 1.96 * sd / :math.sqrt(n)) - pct(media)}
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

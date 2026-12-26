defmodule Ryoko.Rastreo do
  @moduledoc """
  Rutas que se rastrean, qué consultas tocan y cómo se guardan.

  ## Qué se consulta y cada cuándo

  Cada ruta activa genera un viaje por cada día de salida dentro de su
  horizonte y cada estancia (`salida + noches = regreso`; la estancia 0 es
  solo ida, con regreso nil), siempre que su último vuelo caiga a 328 días o
  menos (más lejos, Google no busca). Un viaje vuelve a
  consultarse cuando su última observación buena es más vieja que su
  frescura, que depende de qué tan lejos está la salida:

    * hasta 60 días: diario (ahí es donde el precio se mueve)
    * de 61 a 180 días: cada 3 días
    * más lejos: cada 7 días

  Con tres estancias son unas 360 consultas por ruta al día. Una consulta que
  falla se reintenta en la siguiente ronda, hasta 3 veces por día.

  Aparte, una muestra horaria (ver `muestra/2`) consulta unos 11 viajes fijos
  por ruta cada 2 horas, para medir a qué hora del día conviene comprar:
  unas 130 consultas más por ruta al día, el doble si combina redondo y solo ida.

  Cada búsqueda trae además el historial de Google del mismo viaje (un precio
  por día, ~60 días): se guarda en `historial_google` sin repetir días.
  """

  import Ecto.Query

  alias Ryoko.Repo
  alias Ryoko.Rastreo.{Consulta, PuntoGoogle, Ruta, Vuelo}

  @max_vuelos 30
  @max_errores_dia 3
  # Google no busca viajes que regresan a más de ~329 días (medido en producción
  # el 2026-12-07: con regreso más lejos, la página llega sin vuelos). Sin este
  # tope, cada estancia larga pedía hasta 3 veces al día viajes imposibles.
  @limite_google 328

  @rutas_iniciales [
    %{nombre: "Guadalajara → Tokio", origen: "GDL", destino: "/m/07dfk", estancias: "15,22,29"},
    %{nombre: "CDMX → Tokio", origen: "MEX", destino: "/m/07dfk", estancias: "15,22,29"},
    %{nombre: "Guadalajara → CDMX", origen: "GDL", destino: "MEX,NLU", estancias: "3,7"},
    %{nombre: "CDMX → Guadalajara", origen: "MEX,NLU", destino: "GDL", estancias: "3,7"}
  ]

  ## Rutas

  def listar_rutas, do: Repo.all(from r in Ruta, order_by: [desc: r.activa, asc: r.id])

  def obtener_ruta!(id), do: Repo.get!(Ruta, id)

  def cambiar_ruta(%Ruta{} = ruta, attrs \\ %{}), do: Ruta.changeset(ruta, attrs)

  def crear_ruta(attrs), do: %Ruta{} |> Ruta.changeset(attrs) |> Repo.insert()

  def actualizar_ruta(%Ruta{} = ruta, attrs), do: ruta |> Ruta.changeset(attrs) |> Repo.update()

  @doc "Siembra las rutas de arranque si la tabla está vacía. Idempotente."
  def sembrar_si_vacio do
    if Repo.aggregate(Ruta, :count) == 0 do
      Enum.each(@rutas_iniciales, &crear_ruta/1)
    end

    :ok
  end

  ## Plan

  @doc "Días entre observaciones de un viaje que sale en `dias` días."
  def frescura(dias) when dias <= 60, do: 1
  def frescura(dias) when dias <= 180, do: 3
  def frescura(_), do: 7

  ## Muestra horaria
  #
  # Para medir a qué hora conviene comprar hay que ver el MISMO viaje a horas
  # distintas del mismo día; el plan diario consulta cada viaje una vez y casi
  # siempre a la misma hora. La muestra son viajes con fecha fija (salidas cada
  # @muestra_paso días contados desde @ancla, entre 7 y 120 días adelante, con
  # la primera estancia de cada modo) que se consultan cada @muestra_horas horas.
  # Como las fechas se cuentan desde un ancla fija, un viaje sigue en la
  # muestra día tras día hasta que le faltan menos de 7 días para salir.
  @ancla ~D[2026-01-01]
  @muestra_paso 10
  @muestra_dias 7..120
  @muestra_horas 2

  @doc "Viajes de la muestra horaria de una ruta en la fecha `hoy`."
  def muestra(%Ruta{} = ruta, hoy) do
    # La primera estancia redonda y la ida sola, si están
    estancias = ruta |> Ruta.estancias_lista() |> Enum.uniq_by(&(&1 == 0))

    for dias <- @muestra_dias,
        dias <= ruta.horizonte_dias,
        salida = Date.add(hoy, dias),
        rem(Date.diff(salida, @ancla), @muestra_paso) == 0,
        noches <- estancias,
        do: Ruta.viaje(salida, noches)
  end

  @doc """
  Viajes que tocan ahora, como `{ruta, salida, regreso}`: primero los de la
  muestra horaria que ya cumplieron sus 2 horas, luego el plan diario,
  ordenado por salida más cercana y repartido entre rutas para que todas
  avancen a la par.
  """
  def pendientes(hoy \\ Date.utc_today(), limite \\ 100, ahora \\ DateTime.utc_now()) do
    rutas = Repo.all(from r in Ruta, where: r.activa)
    ids = Enum.map(rutas, & &1.id)
    ultimas = ultimas_observaciones(ids, hoy)
    errores = errores_de_hoy(ids, hoy)
    intentos = ultimos_intentos(ids, hoy)

    horarios =
      rutas
      |> Enum.map(fn ruta ->
        for {salida, regreso} <- muestra(ruta, hoy),
            toca_hora?(Map.get(intentos, {ruta.id, salida, regreso}), ahora),
            do: {ruta, salida, regreso}
      end)
      |> intercalar()

    ya = MapSet.new(horarios, fn {r, s, re} -> {r.id, s, re} end)

    diarios =
      rutas
      |> Enum.map(fn ruta ->
        for dias <- 1..ruta.horizonte_dias,
            noches <- Ruta.estancias_lista(ruta),
            # En tupla: `regreso = nil` suelto sería un filtro falso y saltaría la ida sola
            {salida, regreso} = Ruta.viaje(Date.add(hoy, dias), noches),
            Date.diff(regreso || salida, hoy) <= @limite_google,
            clave = {ruta.id, salida, regreso},
            not MapSet.member?(ya, clave),
            toca?(Map.get(ultimas, clave), hoy, frescura(dias)),
            Map.get(errores, clave, 0) < @max_errores_dia,
            do: {ruta, salida, regreso}
      end)
      |> intercalar()

    Enum.take(horarios ++ diarios, limite)
  end

  # Cuenta cualquier intento, también los fallidos: un viaje que falla espera
  # sus 2 horas igual que uno que salió bien, en vez de reintentarse cada ronda.
  # Se deja un margen de 5 min para que el ciclo no se recorra hora tras hora.
  defp toca_hora?(nil, _ahora), do: true

  defp toca_hora?(ultimo, ahora),
    do: DateTime.diff(ahora, ultimo, :minute) >= @muestra_horas * 60 - 5

  defp ultimos_intentos(ids, hoy) do
    from(c in Consulta,
      where: c.ruta_id in ^ids and c.salida > ^hoy,
      group_by: [c.ruta_id, c.salida, c.regreso],
      select: {c.ruta_id, c.salida, c.regreso, max(c.observada_en)}
    )
    |> Repo.all()
    |> Map.new(fn {r, s, re, obs} -> {{r, s, re}, a_fecha_hora(obs)} end)
  end

  defp a_fecha_hora(%DateTime{} = dt), do: dt
  defp a_fecha_hora(%NaiveDateTime{} = dt), do: DateTime.from_naive!(dt, "Etc/UTC")

  defp a_fecha_hora(texto) when is_binary(texto) do
    case DateTime.from_iso8601(texto) do
      {:ok, dt, _} -> dt
      _ -> texto |> NaiveDateTime.from_iso8601!() |> DateTime.from_naive!("Etc/UTC")
    end
  end

  defp toca?(nil, _hoy, _frescura), do: true
  defp toca?(ultima, hoy, frescura), do: Date.diff(hoy, ultima) >= frescura

  defp ultimas_observaciones(ids, hoy) do
    from(c in Consulta,
      where: c.ruta_id in ^ids and c.salida > ^hoy and c.estado in ["ok", "vacio"],
      group_by: [c.ruta_id, c.salida, c.regreso],
      select: {c.ruta_id, c.salida, c.regreso, max(c.observada_en)}
    )
    |> Repo.all()
    |> Map.new(fn {r, s, re, obs} -> {{r, s, re}, a_fecha(obs)} end)
  end

  defp errores_de_hoy(ids, hoy) do
    desde = DateTime.new!(hoy, ~T[00:00:00])

    from(c in Consulta,
      where: c.ruta_id in ^ids and c.estado == "error" and c.observada_en >= ^desde,
      group_by: [c.ruta_id, c.salida, c.regreso],
      select: {c.ruta_id, c.salida, c.regreso, count()}
    )
    |> Repo.all()
    |> Map.new(fn {r, s, re, n} -> {{r, s, re}, n} end)
  end

  # max() en SQLite regresa texto: se normaliza a fecha
  defp a_fecha(%Date{} = d), do: d
  defp a_fecha(%DateTime{} = dt), do: DateTime.to_date(dt)
  defp a_fecha(%NaiveDateTime{} = dt), do: NaiveDateTime.to_date(dt)

  defp a_fecha(texto) when is_binary(texto),
    do: texto |> String.slice(0, 10) |> Date.from_iso8601!()

  # [[a1, a2, a3], [b1, b2]] -> [a1, b1, a2, b2, a3]
  defp intercalar(listas) do
    listas
    |> Enum.map(&Enum.with_index/1)
    |> List.flatten()
    |> Enum.sort_by(fn {_, i} -> i end)
    |> Enum.map(fn {x, _} -> x end)
  end

  @doc "Consultas hechas hoy (día de Guadalajara, UTC-6), de cualquier estado."
  def consultas_de_hoy(ahora \\ DateTime.utc_now()) do
    local = DateTime.add(ahora, -6 * 3600)
    desde = local |> DateTime.to_date() |> DateTime.new!(~T[06:00:00])
    Repo.aggregate(from(c in Consulta, where: c.observada_en >= ^desde), :count)
  end

  ## Registro

  @doc "Guarda el resultado de una búsqueda (éxito o error) con sus vuelos."
  def registrar(%Ruta{} = ruta, salida, regreso, resultado, ahora \\ DateTime.utc_now()) do
    base = %Consulta{
      ruta_id: ruta.id,
      salida: salida,
      regreso: regreso,
      observada_en: DateTime.truncate(ahora, :second)
    }

    case resultado do
      {:ok, %{vuelos: vuelos, perspectiva: p} = r} ->
        con_precio = vuelos |> Enum.filter(&is_integer(&1.precio)) |> Enum.take(@max_vuelos)
        p = p || %{}

        consulta = %{
          base
          | estado: if(con_precio == [], do: "vacio", else: "ok"),
            num_vuelos: length(con_precio),
            precio_min: con_precio |> Enum.map(& &1.precio) |> Enum.min(fn -> nil end),
            nivel: p[:nivel],
            tipico: p[:tipico],
            rango_min: p[:rango_min],
            rango_max: p[:rango_max]
        }

        Repo.transact(fn ->
          consulta = Repo.insert!(consulta)
          filas = Enum.map(con_precio, &Map.put(&1, :consulta_id, consulta.id))
          if filas != [], do: Repo.insert_all(Vuelo, filas)
          guardar_historial(ruta, salida, regreso, Map.get(r, :historial, []), ahora)
          {:ok, consulta}
        end)

      {:error, motivo} ->
        Repo.insert(%{base | estado: "error", error: motivo |> inspect() |> String.slice(0, 200)})
    end
  end

  # Solo días completos (el de hoy todavía puede cambiar) y más nuevos que lo
  # ya guardado: cada búsqueda repite casi la misma ventana de 60 días, así
  # que después de la primera suele entrar un punto o ninguno.
  defp guardar_historial(_ruta, _salida, _regreso, [], _ahora), do: :ok

  defp guardar_historial(ruta, salida, regreso, puntos, ahora) do
    hoy = ahora |> DateTime.add(-6 * 3600) |> DateTime.to_date()

    ultima =
      from(p in PuntoGoogle,
        where: p.ruta_id == ^ruta.id and p.salida == ^salida,
        select: max(p.fecha)
      )
      |> con_regreso(regreso)
      |> Repo.one()

    filas =
      for {fecha, precio} <- puntos,
          Date.before?(fecha, hoy),
          is_nil(ultima) or Date.after?(fecha, a_fecha(ultima)),
          do: %{ruta_id: ruta.id, salida: salida, regreso: regreso, fecha: fecha, precio: precio}

    if filas != [], do: Repo.insert_all(PuntoGoogle, filas, on_conflict: :nothing)
    :ok
  end

  defp con_regreso(consulta, nil), do: where(consulta, [p], is_nil(p.regreso))
  defp con_regreso(consulta, regreso), do: where(consulta, [p], p.regreso == ^regreso)
end

defmodule Ryoko.Rastreo do
  @moduledoc """
  Rutas que se rastrean, qué consultas tocan y cómo se guardan.

  ## Qué se consulta y cada cuándo

  Cada ruta activa genera un viaje por cada día de salida dentro de su
  horizonte y cada estancia (`salida + noches = regreso`). Un viaje vuelve a
  consultarse cuando su última observación buena es más vieja que su
  frescura, que depende de qué tan lejos está la salida:

    * hasta 60 días: diario (ahí es donde el precio se mueve)
    * de 61 a 180 días: cada 3 días
    * más lejos: cada 7 días

  Con tres estancias son unas 360 consultas por ruta al día. Una consulta que
  falla se reintenta en la siguiente ronda, hasta 3 veces por día.
  """

  import Ecto.Query

  alias Ryoko.Repo
  alias Ryoko.Rastreo.{Consulta, Ruta, Vuelo}

  @max_vuelos 30
  @max_errores_dia 3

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

  @doc """
  Viajes que tocan hoy, como `{ruta, salida, regreso}`, ordenados por salida
  más cercana y repartidos entre rutas para que todas avancen a la par.
  """
  def pendientes(hoy \\ Date.utc_today(), limite \\ 100) do
    rutas = Repo.all(from r in Ruta, where: r.activa)
    ids = Enum.map(rutas, & &1.id)
    ultimas = ultimas_observaciones(ids, hoy)
    errores = errores_de_hoy(ids, hoy)

    rutas
    |> Enum.map(fn ruta ->
      for dias <- 1..ruta.horizonte_dias,
          noches <- Ruta.estancias_lista(ruta),
          salida = Date.add(hoy, dias),
          regreso = Date.add(salida, noches),
          clave = {ruta.id, salida, regreso},
          toca?(Map.get(ultimas, clave), hoy, frescura(dias)),
          Map.get(errores, clave, 0) < @max_errores_dia,
          do: {ruta, salida, regreso}
    end)
    |> intercalar()
    |> Enum.take(limite)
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
      {:ok, %{vuelos: vuelos, perspectiva: p}} ->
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
          {:ok, consulta}
        end)

      {:error, motivo} ->
        Repo.insert(%{base | estado: "error", error: motivo |> inspect() |> String.slice(0, 200)})
    end
  end
end

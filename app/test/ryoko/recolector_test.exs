defmodule Ryoko.RecolectorTest do
  use Ryoko.DataCase, async: false

  alias Ryoko.{Rastreo, Recolector}
  alias Ryoko.Rastreo.Consulta

  setup do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

    {:ok, _} =
      Rastreo.crear_ruta(%{
        nombre: "P",
        origen: "GDL",
        destino: "MEX",
        estancias: "3",
        horizonte_dias: 4
      })

    Phoenix.PubSub.subscribe(Ryoko.PubSub, Recolector.tema())
    :ok
  end

  defp arrancar(buscar, arranque_ms \\ 0) do
    start_supervised!(
      {Recolector,
       arranque_ms: arranque_ms,
       espera_ms: 0..0,
       concurrencia: 2,
       intervalo_ms: :timer.hours(1),
       buscar: buscar}
    )
  end

  # El lote corre en Ryoko.Tareas, fuera del recolector: si sigue vivo cuando la
  # prueba termina, escribe sin dueño del sandbox (DBConnection.OwnershipError).
  # Pausar evita rondas nuevas; luego se espera a que acabe la que esté en curso.
  defp terminar do
    :ok = Recolector.pausar()
    esperar_lote()
  end

  defp esperar_lote do
    if Recolector.estado().trabajando do
      assert_receive {:rastreo, :estado}, 2_000
      esperar_lote()
    end
  end

  test "consulta todo lo pendiente y lo guarda" do
    yo = self()

    arrancar(fn "GDL", "MEX", _s, _r ->
      send(yo, :busqueda)

      {:ok,
       %{
         vuelos: [%{precio: 1999, aerolinea: "VB", escalas: 0, destacado: true}],
         perspectiva: nil
       }}
    end)

    for _ <- 1..4, do: assert_receive({:rastreo, {:consulta, _}}, 2_000)
    assert Repo.aggregate(Consulta, :count) == 4
    assert Rastreo.pendientes(Date.utc_today(), 100) == []
    terminar()
  end

  test "una ida sola se busca sin regreso y se guarda" do
    yo = self()
    [ruta] = Rastreo.listar_rutas()
    {:ok, _} = Rastreo.actualizar_ruta(ruta, %{estancias: "0"})

    arrancar(fn "GDL", "MEX", _s, regreso ->
      send(yo, {:regreso, regreso})
      historial = [{Date.add(Date.utc_today(), -5), 950}]
      {:ok, %{vuelos: [%{precio: 999, escalas: 0}], perspectiva: nil, historial: historial}}
    end)

    for _ <- 1..4, do: assert_receive({:rastreo, {:consulta, _}}, 2_000)
    for _ <- 1..4, do: assert_receive({:regreso, nil})

    assert Repo.all(from c in Consulta, select: {c.regreso, c.precio_min}) ==
             List.duplicate({nil, 999}, 4)

    assert Rastreo.pendientes(Date.utc_today(), 100) == []
    terminar()
  end

  test "un bloqueo pausa el recolector y no se registra como error del viaje" do
    arrancar(fn _, _, _, _ -> {:error, {:bloqueo, 429}} end)

    assert_receive {:rastreo, :estado}, 2_000
    assert_receive {:rastreo, :estado}, 2_000
    estado = Recolector.estado()
    assert estado.pausado_hasta
    refute estado.trabajando
    assert Repo.aggregate(Consulta, :count) == 0
    terminar()
  end

  test "pausar y reanudar" do
    arrancar(fn _, _, _, _ -> {:error, :sin_datos} end, :timer.hours(1))
    :ok = Recolector.pausar()
    assert Recolector.estado().pausado
    # Reanudar lanza una ronda en seguida: terminar() espera su lote
    :ok = Recolector.reanudar()
    refute Recolector.estado().pausado
    terminar()
  end
end

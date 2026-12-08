defmodule RyokoWeb.SaludControllerTest do
  use RyokoWeb.ConnCase, async: false

  alias Ryoko.{Rastreo, Recolector}

  defp arrancar do
    Ecto.Adapters.SQL.Sandbox.mode(Ryoko.Repo, {:shared, self()})
    # Sin ronda durante la prueba: solo importa su estado
    start_supervised!(
      {Recolector, arranque_ms: :timer.hours(1), buscar: fn _, _, _, _ -> {:error, :x} end}
    )
  end

  test "sin recolector, 503 caído", %{conn: conn} do
    conn = get(conn, ~p"/salud/recolector")
    assert response(conn, 503) =~ "caído"
  end

  test "trabajando y sin pendientes, 200", %{conn: conn} do
    arrancar()
    conn = get(conn, ~p"/salud/recolector")
    assert response(conn, 200) =~ "recolector bien"
  end

  test "pausado a mano, 503", %{conn: conn} do
    arrancar()
    :ok = Recolector.pausar()
    conn = get(conn, ~p"/salud/recolector")
    assert response(conn, 503) =~ "pausado a mano"
  end

  test "con pendientes y nada guardado en 3 h, 503 atorado", %{conn: conn} do
    arrancar()

    {:ok, _} =
      Rastreo.crear_ruta(%{
        nombre: "P",
        origen: "GDL",
        destino: "MEX",
        estancias: "3",
        horizonte_dias: 4
      })

    conn = get(conn, ~p"/salud/recolector")
    assert response(conn, 503) =~ "sin consultas"
  end
end

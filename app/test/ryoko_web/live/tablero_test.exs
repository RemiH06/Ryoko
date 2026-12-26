defmodule RyokoWeb.TableroTest do
  use RyokoWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias Ryoko.Rastreo

  setup do
    {:ok, ruta} =
      Rastreo.crear_ruta(%{nombre: "GDL a CDMX", origen: "GDL", destino: "MEX", estancias: "3,7"})

    salida = Date.add(Date.utc_today(), 10)

    for {noches, precio} <- [{3, 1900}, {7, 2400}] do
      Rastreo.registrar(
        ruta,
        salida,
        Date.add(salida, noches),
        {:ok,
         %{
           vuelos: [
             %{
               precio: precio,
               aerolinea: "Viva",
               origen: "GDL",
               destino: "MEX",
               escalas: 0,
               duracion_min: 80,
               destacado: true
             }
           ],
           perspectiva: %{nivel: 2, tipico: 2000, rango_min: 1500, rango_max: 2500}
         }}
      )
    end

    %{ruta: ruta}
  end

  test "inicio muestra la ruta con su mínimo vigente", %{conn: conn, ruta: ruta} do
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#ruta-#{ruta.id}", "$1,900")
    assert has_element?(view, "#recolector")
  end

  test "alta de ruta valida códigos y guarda", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    view |> element("#boton-alta") |> render_click()

    assert view
           |> form("#form-ruta",
             ruta: %{nombre: "Mala", origen: "Lima", destino: "MEX", estancias: "7"}
           )
           |> render_change() =~ "código no válido"

    view
    |> form("#form-ruta",
      ruta: %{nombre: "GDL a Lima", origen: "gdl", destino: "lim", estancias: "10"}
    )
    |> render_submit()

    assert Enum.any?(Rastreo.listar_rutas(), &(&1.destino == "LIM"))
  end

  test "pausar una ruta la saca del plan", %{conn: conn, ruta: ruta} do
    {:ok, view, _} = live(conn, ~p"/")
    view |> element("#activa-#{ruta.id}") |> render_click()
    refute Rastreo.obtener_ruta!(ruta.id).activa
  end

  test "detalle muestra resumen, gráficas y tablas", %{conn: conn, ruta: ruta} do
    {:ok, view, _} = live(conn, ~p"/rutas/#{ruta.id}")
    assert has_element?(view, "#dato-minimo", "$1,900")
    assert has_element?(view, "#dato-rango", "Dentro del rango")

    for g <- ~w(g-salidas g-evolucion g-anticipacion g-dias),
        do: assert(has_element?(view, "##{g}"))

    assert has_element?(view, "#tabla-baratos", "Viva")
    assert has_element?(view, "#tabla-aerolineas", "Viva")
  end

  test "editar la ruta", %{conn: conn, ruta: ruta} do
    {:ok, view, _} = live(conn, ~p"/rutas/#{ruta.id}")
    view |> element("#boton-editar") |> render_click()
    view |> form("#form-editar", ruta: %{estancias: "2,4"}) |> render_submit()
    assert Rastreo.obtener_ruta!(ruta.id).estancias == "2,4"
  end

  describe "solo ida" do
    setup %{ruta: ruta} do
      {:ok, ruta} = Rastreo.actualizar_ruta(ruta, %{estancias: "0,3,7"})

      Rastreo.registrar(
        ruta,
        Date.add(Date.utc_today(), 10),
        nil,
        {:ok,
         %{
           vuelos: [%{precio: 800, aerolinea: "Volaris", escalas: 0, duracion_min: 80}],
           perspectiva: %{nivel: 2, tipico: 900, rango_min: 850, rango_max: 1000}
         }}
      )

      %{ruta: ruta}
    end

    test "inicio la muestra en su propia fila, sin tocar la del redondo", %{conn: conn, ruta: r} do
      {:ok, view, _} = live(conn, ~p"/")
      assert has_element?(view, "#ruta-#{r.id}", "$1,900")
      assert has_element?(view, "#ruta-#{r.id}", "3,7 noches")
      refute has_element?(view, "#ruta-#{r.id}", "$800")
      assert has_element?(view, "#ruta-#{r.id}-ida", "$800")
      assert has_element?(view, "#ruta-#{r.id}-ida", "solo ida")
      refute has_element?(view, "#ruta-#{r.id}-ida", "$1,900")
    end

    test "el detalle cambia entre redondo y solo ida", %{conn: conn, ruta: r} do
      {:ok, view, _} = live(conn, ~p"/rutas/#{r.id}")
      assert has_element?(view, "#dato-minimo", "$1,900")
      assert has_element?(view, "#tabla-baratos th", "Regresa")
      refute has_element?(view, "#tabla-aerolineas", "Volaris")

      view |> element("#modos a", "Solo ida") |> render_click()
      assert_patch(view, ~p"/rutas/#{r.id}?viaje=ida")
      assert has_element?(view, "#dato-minimo", "$800")
      assert has_element?(view, "#dato-mediana", "$800")
      assert has_element?(view, "#dato-rango", "Abajo del rango")
      assert has_element?(view, "#tabla-aerolineas", "Volaris")
      refute has_element?(view, "#tabla-aerolineas", "Viva")
      refute has_element?(view, "#tabla-baratos th", "Regresa")

      # La gráfica ya montada se entera por evento
      assert_push_event(view, "grafica", %{
        id: "g-salidas",
        datos: %{series: [%{nombre: "Solo ida"}]}
      })
    end

    test "quitarle la ida sola a la ruta regresa al redondo", %{conn: conn, ruta: r} do
      {:ok, view, _} = live(conn, ~p"/rutas/#{r.id}?viaje=ida")
      view |> element("#boton-editar") |> render_click()
      view |> form("#form-editar", ruta: %{estancias: "3"}) |> render_submit()
      assert has_element?(view, "#dato-minimo", "$1,900")
      refute has_element?(view, "#modos")
    end

    test "una ruta que solo es de ida abre en ese modo", %{conn: conn} do
      {:ok, r} =
        Rastreo.crear_ruta(%{nombre: "Vuelta", origen: "NRT", destino: "GDL", estancias: "0"})

      {:ok, view, html} = live(conn, ~p"/rutas/#{r.id}")
      assert html =~ "solo ida"
      refute has_element?(view, "#modos")

      {:ok, view, _} = live(conn, ~p"/")
      assert has_element?(view, "#ruta-#{r.id}-ida #activa-#{r.id}")
    end
  end

  test "ruta sin datos no truena", %{conn: conn} do
    {:ok, vacia} =
      Rastreo.crear_ruta(%{nombre: "Vacía", origen: "GDL", destino: "TIJ", estancias: "5"})

    {:ok, view, _} = live(conn, ~p"/rutas/#{vacia.id}")
    assert has_element?(view, "#dato-minimo", "Sin datos")
  end
end

defmodule Ryoko.CuandoComprarTest do
  use Ryoko.DataCase, async: true

  alias Ryoko.{CuandoComprar, Rastreo}
  alias Ryoko.Rastreo.Consulta

  defp ruta(attrs \\ %{}) do
    {:ok, r} =
      Rastreo.crear_ruta(
        Map.merge(%{nombre: "P", origen: "GDL", destino: "MEX", estancias: "3,7"}, attrs)
      )

    r
  end

  # Inserta observaciones buenas: [{salida, hora_utc, precio}]
  defp observar(ruta, filas) do
    Repo.insert_all(
      Consulta,
      Enum.map(filas, fn {salida, obs, precio} ->
        %{
          ruta_id: ruta.id,
          salida: salida,
          regreso: Date.add(salida, 3),
          observada_en: obs,
          estado: "ok",
          num_vuelos: 1,
          precio_min: precio
        }
      end)
    )
  end

  describe "muestra horaria" do
    test "son fechas fijas que siguen en la muestra al pasar los días" do
      r = ruta()
      hoy = ~D[2027-01-01]
      m1 = Rastreo.muestra(r, hoy)
      m2 = Rastreo.muestra(r, Date.add(hoy, 1))

      assert length(m1) in 11..12
      assert Enum.all?(m1, fn {s, re} -> Date.diff(re, s) == 3 end)
      # Lo que no salió de la ventana sigue igual de un día al otro
      assert length(m1 -- m2) <= 1
    end

    test "los viajes de la muestra van primero y vuelven a tocar a las 2 horas" do
      r = ruta()
      hoy = Date.utc_today()
      ahora = DateTime.utc_now()
      [{s, re} | _] = Rastreo.muestra(r, hoy)

      [{_, ps, pre} | _] = Rastreo.pendientes(hoy, 5, ahora)
      assert {ps, pre} == {s, re}

      Rastreo.registrar(r, s, re, {:ok, %{vuelos: [%{precio: 1}], perspectiva: nil}}, ahora)
      pend = Rastreo.pendientes(hoy, 1000, DateTime.add(ahora, 60, :minute))
      refute Enum.any?(pend, fn {_, ps, pre} -> {ps, pre} == {s, re} end)

      pend = Rastreo.pendientes(hoy, 1000, DateTime.add(ahora, 2, :hour))
      assert Enum.any?(pend, fn {_, ps, pre} -> {ps, pre} == {s, re} end)
    end
  end

  describe "efectos" do
    test "recupera un efecto de hora conocido dentro del mismo viaje" do
      r = ruta()
      # 30 viajes, 3 días cada uno, vistos a las 08:00 y a las 20:00 de Guadalajara
      # (14:00 y 02:00 UTC del día siguiente). A las 08:00 cuestan 10 % menos.
      filas =
        for v <- 1..30, d <- 0..2 do
          salida = Date.add(~D[2027-03-01], v)
          base = 10_000 + v * 100
          dia = Date.add(~D[2027-01-01], d)

          [
            {salida, DateTime.new!(dia, ~T[14:00:00]), round(base * 0.9)},
            {salida, DateTime.new!(Date.add(dia, 1), ~T[02:00:00]), base}
          ]
        end

      observar(r, List.flatten(filas))
      %{hora: hora} = CuandoComprar.efectos(r.id)

      ocho = Enum.find(hora, &(&1.clave == 8))
      veinte = Enum.find(hora, &(&1.clave == 20))
      assert_in_delta ocho.efecto, -5.1, 0.3
      assert_in_delta veinte.efecto, 5.4, 0.3
      assert CuandoComprar.mejor(hora).clave == 8
      assert Enum.find(hora, &(&1.clave == 3)).efecto == nil
    end

    test "quita la tendencia y encuentra el martes más barato" do
      r = ruta()
      # 25 viajes vistos a diario 5 semanas; el precio sube 1 % diario y los martes baja 8 %
      filas =
        for v <- 1..25, d <- 0..34 do
          dia = Date.add(~D[2027-01-04], d)
          tendencia = :math.pow(1.01, d)
          martes = if Date.day_of_week(dia) == 2, do: 0.92, else: 1.0

          {Date.add(~D[2027-06-01], v), DateTime.new!(dia, ~T[18:00:00]),
           round(10_000 * tendencia * martes)}
        end

      observar(r, filas)
      %{semana: semana} = CuandoComprar.efectos(r.id)

      mejor = CuandoComprar.mejor(semana)
      assert mejor.etiqueta == "mar"
      assert mejor.efecto < -5
      # La tendencia de subida no se cuela como "el domingo es caro"
      assert abs(Enum.find(semana, &(&1.etiqueta == "dom")).efecto) < 3
    end

    test "el historial de Google se guarda sin repetir días y alimenta el día de la semana" do
      r = ruta()
      ahora = ~U[2027-02-10 18:00:00Z]

      # 25 viajes con 35 días de historial: los martes 8 % más baratos, y hoy no cuenta
      for v <- 1..25 do
        salida = Date.add(~D[2027-06-01], v)

        historial =
          for d <- 0..35 do
            dia = Date.add(~D[2027-01-06], d)
            martes = if Date.day_of_week(dia) == 2, do: 0.92, else: 1.0
            {dia, round(10_000 * martes)}
          end

        resultado = {:ok, %{vuelos: [%{precio: 10_000}], perspectiva: nil, historial: historial}}
        Rastreo.registrar(r, salida, Date.add(salida, 3), resultado, ahora)
        # La segunda búsqueda del mismo viaje no duplica nada
        Rastreo.registrar(r, salida, Date.add(salida, 3), resultado, ahora)
      end

      assert Repo.aggregate(Ryoko.Rastreo.PuntoGoogle, :count) == 25 * 35

      efectos = CuandoComprar.efectos(r.id)
      assert efectos.dias_observados == 1
      assert efectos.dias_con_historial == 36
      assert CuandoComprar.mejor(efectos.semana).etiqueta == "mar"
    end

    test "la anticipación sale dentro del viaje y no confunde la temporada" do
      r = ruta()
      # 40 viajes, 60 días de historial cada uno. Los que salen más lejos son
      # mucho más baratos (temporada), y todos suben 49 % (e^0.4) en su última
      # semana y 22 % (e^0.2) en la penúltima.
      filas =
        for v <- 1..40, d <- 1..60 do
          salida = Date.add(~D[2027-03-01], 3 * v)
          semana = div(d, 7)
          curva = %{0 => 0.4, 1 => 0.2}
          log = :math.log(20_000) - 0.01 * v + Map.get(curva, semana, 0.0)

          %{
            ruta_id: r.id,
            salida: salida,
            regreso: Date.add(salida, 3),
            fecha: Date.add(salida, -d),
            precio: round(:math.exp(log))
          }
        end

      Repo.insert_all(Ryoko.Rastreo.PuntoGoogle, filas)
      %{anticipacion: a} = CuandoComprar.efectos(r.id)

      razon = fn w1, w2 ->
        e = &Enum.find(a, fn x -> x.clave == &1 end).efecto
        (1 + e.(w1) / 100) / (1 + e.(w2) / 100)
      end

      assert_in_delta razon.(0, 5), :math.exp(0.4), 0.02
      assert_in_delta razon.(1, 5), :math.exp(0.2), 0.02
      assert_in_delta razon.(3, 7), 1.0, 0.02
      assert CuandoComprar.mejor(a).clave >= 2
    end

    test "dos bloques de semanas sin viajes en común no se comparan" do
      r = ruta()

      punto = fn v, d, precio ->
        salida = Date.add(~D[2027-09-01], v)

        %{
          ruta_id: r.id,
          salida: salida,
          regreso: Date.add(salida, 3),
          fecha: Date.add(salida, -d),
          precio: precio
        }
      end

      # Bloque cercano (semanas 0 a 8) y uno lejano más largo (20 a 32)
      cerca = for v <- 1..25, d <- 1..60, do: punto.(v, d, 10_000)
      lejos = for v <- 101..125, d <- 140..230, do: punto.(v, d, 30_000)
      Repo.insert_all(Ryoko.Rastreo.PuntoGoogle, cerca ++ lejos)

      %{anticipacion: a} = CuandoComprar.efectos(r.id)
      con_efecto = a |> Enum.filter(& &1.efecto) |> Enum.map(& &1.clave)
      assert con_efecto == Enum.to_list(20..32)
    end

    test "las idas solas tienen sus propios efectos y no mueven los del redondo" do
      r = ruta(%{estancias: "0,3"})

      # Mismo descuento en los dos modos, pero en días de la semana distintos
      puntos = fn regreso, barato ->
        for v <- 1..25, d <- 0..34 do
          salida = Date.add(~D[2027-06-01], v)
          dia = Date.add(~D[2027-01-04], d)
          precio = if Date.day_of_week(dia) == barato, do: 9_000, else: 10_000

          %{ruta_id: r.id, salida: salida, regreso: regreso.(salida), fecha: dia, precio: precio}
        end
      end

      Repo.insert_all(Ryoko.Rastreo.PuntoGoogle, puntos.(&Date.add(&1, 3), 2))
      redondo = CuandoComprar.efectos(r.id, :redondo)
      Repo.insert_all(Ryoko.Rastreo.PuntoGoogle, puntos.(fn _ -> nil end, 5))

      assert CuandoComprar.efectos(r.id, :redondo) == redondo
      assert CuandoComprar.mejor(redondo.semana).etiqueta == "mar"
      ida = CuandoComprar.efectos(r.id, :sencillo)
      assert CuandoComprar.mejor(ida.semana).etiqueta == "vie"
    end

    test "sin datos no hay mejor momento" do
      r = ruta()
      efectos = CuandoComprar.efectos(r.id)
      assert efectos.dias_observados == 0
      assert CuandoComprar.mejor(efectos.hora) == nil
    end
  end
end

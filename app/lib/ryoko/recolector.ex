defmodule Ryoko.Recolector do
  @moduledoc """
  Corre las consultas pendientes en segundo plano.

  Cada ronda toma un lote de `Ryoko.Rastreo.pendientes/2` y lo reparte entre
  `concurrencia` procesos. Cada proceso espera un rato al azar antes de su
  consulta: el límite real no es la máquina sino cuánto tolera Google antes
  de pedir captcha. Si una consulta regresa bloqueo, el lote deja de lanzar
  consultas nuevas y el recolector se pausa (1 h, luego 2, 4... hasta 12 h).

  El lote corre en un `Task` aparte: el GenServer sigue respondiendo al
  panel (estado, pausar, reanudar) mientras tanto. Cada consulta guardada se
  anuncia por PubSub en el tema `"rastreo"`.
  """
  use GenServer
  require Logger

  alias Ryoko.{Google.Flights, Rastreo}

  @tema "rastreo"
  @pausa_base_ms :timer.hours(1)
  @pausa_max_ms :timer.hours(12)

  def tema, do: @tema

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def estado, do: GenServer.call(__MODULE__, :estado)
  def pausar, do: GenServer.call(__MODULE__, :pausar)
  def reanudar, do: GenServer.call(__MODULE__, :reanudar)

  ## Servidor

  @impl true
  def init(opts) do
    config = Keyword.merge(Application.get_env(:ryoko, __MODULE__, []), opts)

    estado = %{
      concurrencia: Keyword.get(config, :concurrencia, 2),
      espera_ms: Keyword.get(config, :espera_ms, 3_000..8_000),
      lote: Keyword.get(config, :lote, 60),
      intervalo_ms: Keyword.get(config, :intervalo_ms, :timer.minutes(10)),
      buscar: Keyword.get(config, :buscar, &Flights.buscar/4),
      tarea: nil,
      pausado: false,
      pausado_hasta: nil,
      bloqueos_seguidos: 0,
      hechas_hoy: {Date.utc_today(), 0},
      ultimo_error: nil
    }

    Process.send_after(self(), :ronda, Keyword.get(config, :arranque_ms, 5_000))
    {:ok, estado}
  end

  @impl true
  def handle_call(:estado, _from, s) do
    {fecha, n} = s.hechas_hoy

    {:reply,
     %{
       trabajando: s.tarea != nil,
       pausado: s.pausado,
       pausado_hasta: s.pausado_hasta,
       hechas_hoy: if(fecha == Date.utc_today(), do: n, else: 0),
       ultimo_error: s.ultimo_error,
       concurrencia: s.concurrencia
     }, s}
  end

  def handle_call(:pausar, _from, s) do
    s = %{s | pausado: true, pausado_hasta: nil}
    anunciar(:estado)
    {:reply, :ok, s}
  end

  def handle_call(:reanudar, _from, s) do
    s = %{s | pausado: false, pausado_hasta: nil, bloqueos_seguidos: 0}
    send(self(), :ronda)
    anunciar(:estado)
    {:reply, :ok, s}
  end

  @impl true
  def handle_info(:ronda, %{tarea: tarea} = s) when tarea != nil, do: {:noreply, s}

  def handle_info(:ronda, s) do
    cond do
      s.pausado_hasta && DateTime.compare(DateTime.utc_now(), s.pausado_hasta) == :lt ->
        programar(DateTime.diff(s.pausado_hasta, DateTime.utc_now(), :millisecond))
        {:noreply, s}

      s.pausado ->
        {:noreply, s}

      true ->
        case Rastreo.pendientes(Date.utc_today(), s.lote) do
          [] ->
            programar(s.intervalo_ms)
            {:noreply, %{s | pausado_hasta: nil}}

          lote ->
            tarea = Task.Supervisor.async_nolink(Ryoko.Tareas, fn -> correr_lote(lote, s) end)
            anunciar(:estado)
            {:noreply, %{s | tarea: tarea.ref, pausado_hasta: nil}}
        end
    end
  end

  def handle_info({ref, resumen}, %{tarea: ref} = s) do
    Process.demonitor(ref, [:flush])
    s = %{s | tarea: nil} |> sumar(resumen.hechas)

    s =
      if resumen.bloqueo do
        n = s.bloqueos_seguidos + 1
        espera = min(@pausa_base_ms * Integer.pow(2, n - 1), @pausa_max_ms)
        hasta = DateTime.add(DateTime.utc_now(), espera, :millisecond)
        Logger.warning("Google bloqueó (#{inspect(resumen.bloqueo)}); pausa hasta #{hasta}")
        programar(espera)

        %{
          s
          | bloqueos_seguidos: n,
            pausado_hasta: hasta,
            ultimo_error: {DateTime.utc_now(), resumen.bloqueo}
        }
      else
        programar(1_000)
        %{s | bloqueos_seguidos: 0}
      end

    anunciar(:estado)
    {:noreply, s}
  end

  def handle_info({:DOWN, ref, :process, _, motivo}, %{tarea: ref} = s) do
    Logger.error("El lote del recolector murió: #{inspect(motivo)}")
    programar(:timer.minutes(1))
    anunciar(:estado)
    {:noreply, %{s | tarea: nil, ultimo_error: {DateTime.utc_now(), :lote_caido}}}
  end

  def handle_info(_, s), do: {:noreply, s}

  ## Lote

  defp correr_lote(lote, s) do
    # Bandera compartida: en cuanto un proceso ve bloqueo, los demás ya no consultan
    bandera = :atomics.new(1, [])

    resultados =
      lote
      |> Task.async_stream(&consultar(&1, s, bandera),
        max_concurrency: s.concurrencia,
        timeout: :infinity,
        ordered: false
      )
      |> Enum.map(fn {:ok, r} -> r end)

    %{
      hechas: Enum.count(resultados, &(&1 != :omitida)),
      bloqueo:
        Enum.find_value(resultados, fn
          {:bloqueo, motivo} -> motivo
          _ -> nil
        end)
    }
  end

  defp consultar({ruta, salida, regreso}, s, bandera) do
    Process.sleep(Enum.random(s.espera_ms))

    if :atomics.get(bandera, 1) == 1 do
      :omitida
    else
      case s.buscar.(ruta.origen, ruta.destino, salida, regreso) do
        {:error, {:bloqueo, motivo}} ->
          :atomics.put(bandera, 1, 1)
          # El bloqueo no es culpa del viaje: no se registra como su error
          {:bloqueo, motivo}

        resultado ->
          {:ok, _} = Rastreo.registrar(ruta, salida, regreso, resultado)
          anunciar({:consulta, ruta.id})
          :ok
      end
    end
  end

  defp sumar(%{hechas_hoy: {fecha, n}} = s, hechas) do
    hoy = Date.utc_today()
    %{s | hechas_hoy: if(fecha == hoy, do: {hoy, n + hechas}, else: {hoy, hechas})}
  end

  defp programar(ms), do: Process.send_after(self(), :ronda, max(ms, 0))

  defp anunciar(mensaje), do: Phoenix.PubSub.broadcast(Ryoko.PubSub, @tema, {:rastreo, mensaje})
end

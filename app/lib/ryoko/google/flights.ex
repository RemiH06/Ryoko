defmodule Ryoko.Google.Flights do
  @moduledoc """
  Consulta Google Flights por HTTP, sin navegador, y lee los vuelos del JSON
  que la página trae embebido (`AF_initDataCallback` con `key: 'ds:1'`).

  Leer ese JSON es más estable que los selectores CSS del scraper viejo
  (`legacy/scraper.py`): las clases ofuscadas cambian seguido, la forma de
  los datos casi no. Las posiciones de cada campo están documentadas en
  `parsear/1`; si Google las mueve, `parsear/1` regresa vuelos con campos
  nil en vez de tronar, y las pruebas con el HTML guardado lo delatan.
  """

  alias Ryoko.Google.Tfs

  @agente "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36"

  @type resultado :: %{
          vuelos: [map()],
          perspectiva: map() | nil,
          historial: [{Date.t(), integer()}]
        }

  @doc """
  Busca un viaje. Regresa `{:ok, resultado}`, `{:error, {:bloqueo, motivo}}`
  si Google respondió con captcha o límite (hay que pausar), o
  `{:error, motivo}` para fallas de una sola consulta.
  """
  @spec buscar(String.t() | [String.t()], String.t() | [String.t()], Date.t(), Date.t() | nil) ::
          {:ok, resultado()} | {:error, term()}
  def buscar(origen, destino, salida, regreso) do
    url = Tfs.url(origen, destino, salida, regreso)

    opciones =
      [
        headers: [{"user-agent", @agente}, {"accept-language", "en-US,en;q=0.9"}],
        max_redirects: 3,
        retry: false,
        receive_timeout: 30_000
      ] ++ Application.get_env(:ryoko, :req_opciones, [])

    case Req.get(url, opciones) do
      {:ok, %{status: 200, body: html}} -> parsear(html)
      {:ok, %{status: status}} when status in [403, 429, 503] -> {:error, {:bloqueo, status}}
      {:ok, %{status: status}} -> {:error, {:http, status}}
      {:error, excepcion} -> {:error, {:red, Exception.message(excepcion)}}
    end
  end

  @doc """
  Lee el HTML de una búsqueda. Posiciones dentro de `ds:1` (verificadas el
  2026-12-07):

    * `[2]` mejores vuelos y `[3]` el resto: `[[vuelo, ...], ...]`
    * vuelo `[0]` itinerario, `[1][0][1]` precio total en pesos
    * itinerario `[1]` aerolíneas, `[2]` tramos, `[3]`/`[6]` aeropuertos,
      `[4]`/`[7]` fechas `[a, m, d]`, `[5]`/`[8]` horas `[h, min]`,
      `[9]` minutos totales, `[13]` escalas, `[22][7]` gramos de CO2
    * `[5]` perspectiva de precio de Google: `[nivel, [_, actual],
      [_, típico], _, [_, rango_min], [_, rango_max], ...]`
    * `[5][10][0]` historial de Google: `[[ms, precio], ...]`, un punto
      diario de unos 60 días; el último es el precio más barato de hoy
  """
  @spec parsear(String.t()) :: {:ok, resultado()} | {:error, term()}
  def parsear(html) do
    with {:ok, datos} <- extraer_ds1(html) do
      vuelos =
        [{at(datos, [2, 0]), true}, {at(datos, [3, 0]), false}]
        |> Enum.flat_map(fn {lista, destacado} ->
          for v <- List.wrap(lista), is_list(v), do: vuelo(v, destacado)
        end)

      {:ok,
       %{
         vuelos: vuelos,
         perspectiva: perspectiva(at(datos, [5])),
         historial: historial(at(datos, [5, 10, 0]))
       }}
    end
  end

  # [[ms, precio], ...] con ms en la medianoche de Guadalajara (06:00 UTC):
  # se pasa a la fecha local para no correr un día.
  defp historial(puntos) when is_list(puntos) do
    for [ms, precio] <- puntos, is_integer(ms), is_integer(precio) do
      fecha =
        ms
        |> DateTime.from_unix!(:millisecond)
        |> DateTime.add(-6 * 3600)
        |> DateTime.to_date()

      {fecha, precio}
    end
  end

  defp historial(_), do: []

  defp extraer_ds1(html) do
    with [_, resto] <- :binary.split(html, "AF_initDataCallback({key: 'ds:1'"),
         [_, resto] <- :binary.split(resto, "data:"),
         [json | _] <- :binary.split(resto, ", sideChannel: {}});"),
         {:ok, datos} <- Jason.decode(json) do
      {:ok, datos}
    else
      _ ->
        if String.contains?(html, "/sorry/") or String.contains?(html, "unusual traffic"),
          do: {:error, {:bloqueo, :captcha}},
          else: {:error, :sin_datos}
    end
  end

  defp vuelo(v, destacado) do
    it = at(v, [0])
    escalas = at(it, [13]) |> List.wrap()

    %{
      aerolinea: at(it, [1]) |> List.wrap() |> Enum.join(", "),
      origen: at(it, [3]),
      destino: at(it, [6]),
      sale: hora(at(it, [5])),
      llega: hora(at(it, [8])),
      dias_de_mas: dias_entre(at(it, [4]), at(it, [7])),
      duracion_min: at(it, [9]),
      escalas: length(escalas),
      conexiones: escalas |> Enum.map(&at(&1, [1])) |> Enum.reject(&is_nil/1) |> Enum.join(","),
      co2_kg:
        case at(it, [22, 7]) do
          g when is_integer(g) -> div(g, 1000)
          _ -> nil
        end,
      precio: at(v, [1, 0, 1]),
      destacado: destacado
    }
  end

  defp perspectiva(p) when is_list(p) do
    %{
      nivel: at(p, [0]),
      tipico: at(p, [2, 1]),
      rango_min: at(p, [4, 1]),
      rango_max: at(p, [5, 1])
    }
  end

  defp perspectiva(_), do: nil

  # [6] es 6:00, [nil, 20] es 0:20, [15, 48] es 15:48
  defp hora([h]) when is_integer(h), do: hora([h, 0])
  defp hora([nil, m]), do: hora([0, m])

  defp hora([h, m]) when is_integer(h) and is_integer(m),
    do: :io_lib.format("~2..0B:~2..0B", [h, m]) |> to_string()

  defp hora(_), do: nil

  defp dias_entre([a1, m1, d1], [a2, m2, d2]) do
    with {:ok, f1} <- Date.new(a1, m1, d1), {:ok, f2} <- Date.new(a2, m2, d2) do
      Date.diff(f2, f1)
    else
      _ -> nil
    end
  end

  defp dias_entre(_, _), do: nil

  @doc false
  def at(dato, []), do: dato
  def at(lista, [i | resto]) when is_list(lista), do: at(Enum.at(lista, i), resto)
  def at(_, _), do: nil
end

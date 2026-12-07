defmodule Ryoko.Google.Tfs do
  @moduledoc """
  Arma el parámetro `tfs` de una búsqueda de Google Flights.

  `tfs` es un mensaje protobuf en base64 url-safe. Se escribe a mano (unas
  cuantas funciones de varint y longitud) para no cargar una librería de
  protobuf por seis campos. Estructura deducida de URLs reales (ver
  `legacy/Cypher.txt`):

      1: 28                  constante
      2: 2                   constante
      3: tramo (repetido)    2: "AAAA-MM-DD", 13: origen, 14: destino
      8: 1                   pasajeros adultos
      9: 1                   clase turista
      14: 1, 16: {1: -1}     constantes
      19: 1 redondo, 2 sencillo

  Cada lugar es `{1: tipo, 2: código}`: tipo 1 para un aeropuerto IATA
  ("GDL") y 3 para una ciudad con su id de Freebase ("/m/07dfk" es Tokio,
  que cubre Narita y Haneda). Un tramo acepta varios lugares por lado.
  """

  @base "https://www.google.com/travel/flights/search"

  @doc "URL de búsqueda redonda (o sencilla si `regreso` es nil), en pesos y en inglés."
  def url(origen, destino, %Date{} = salida, regreso) do
    @base <>
      "?" <>
      URI.encode_query(%{
        "tfs" => tfs(origen, destino, salida, regreso),
        "hl" => "en",
        "curr" => "MXN"
      })
  end

  def tfs(origen, destino, salida, regreso) do
    origen = lugares(origen)
    destino = lugares(destino)

    tramos =
      [tramo(salida, origen, destino)] ++
        if regreso, do: [tramo(regreso, destino, origen)], else: []

    IO.iodata_to_binary([
      varint(1, 28),
      varint(2, 2),
      tramos,
      varint(8, 1),
      varint(9, 1),
      varint(14, 1),
      bytes(16, varint(1, 0xFFFFFFFFFFFFFFFF)),
      varint(19, if(regreso, do: 1, else: 2))
    ])
    |> Base.url_encode64(padding: false)
  end

  @doc """
  Separa "NRT, HND" o "/m/07dfk" en códigos limpios. Un código IATA son tres
  letras; un id de Freebase empieza con "/m/" o "/g/".
  """
  def lugares(texto) when is_binary(texto) do
    texto
    |> String.split([",", " "], trim: true)
    |> Enum.map(&normalizar/1)
  end

  def lugares(lista) when is_list(lista), do: Enum.map(lista, &normalizar/1)

  def codigo_valido?(codigo) do
    Regex.match?(~r/^[A-Z]{3}$/, codigo) or Regex.match?(~r{^/[mg]/[0-9a-z_]+$}, codigo)
  end

  defp normalizar("/" <> _ = mid), do: String.downcase(mid)
  defp normalizar(iata), do: String.upcase(iata)

  defp tramo(fecha, origen, destino) do
    cuerpo = [
      bytes(2, Date.to_iso8601(fecha)),
      Enum.map(origen, &bytes(13, lugar(&1))),
      Enum.map(destino, &bytes(14, lugar(&1)))
    ]

    bytes(3, cuerpo)
  end

  defp lugar("/" <> _ = mid), do: [varint(1, 3), bytes(2, mid)]
  defp lugar(iata), do: [varint(1, 1), bytes(2, iata)]

  # Tipo de cable 0: varint. Tipo 2: longitud + bytes.
  defp varint(campo, valor), do: [encode_varint(Bitwise.bsl(campo, 3)), encode_varint(valor)]

  defp bytes(campo, contenido) do
    contenido = IO.iodata_to_binary(contenido)
    [encode_varint(Bitwise.bsl(campo, 3) + 2), encode_varint(byte_size(contenido)), contenido]
  end

  defp encode_varint(n) when n < 0x80, do: <<n>>

  defp encode_varint(n),
    do: <<Bitwise.bor(Bitwise.band(n, 0x7F), 0x80)>> <> encode_varint(Bitwise.bsr(n, 7))
end

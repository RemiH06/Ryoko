defmodule RyokoWeb.Formato do
  @moduledoc """
  Formato de cifras y fechas para el tablero, en español de México.

  La hora local es la de Guadalajara y CDMX: UTC-6 fijo desde que México dejó
  el horario de verano (2022), así que no hace falta una base de zonas.
  """

  @dias ~w(lun mar mié jue vie sáb dom)
  @meses ~w(ene feb mar abr may jun jul ago sep oct nov dic)

  def pesos(nil), do: "sin dato"

  def pesos(n) when is_integer(n) do
    entero =
      n
      |> Integer.to_string()
      |> String.reverse()
      |> String.graphemes()
      |> Enum.chunk_every(3)
      |> Enum.join(",")
      |> String.reverse()

    "$" <> entero
  end

  @doc "sáb 10 abr (y el año si no es el actual)"
  def fecha(nil), do: "sin dato"

  def fecha(%Date{} = d) do
    base = "#{Enum.at(@dias, Date.day_of_week(d) - 1)} #{d.day} #{Enum.at(@meses, d.month - 1)}"
    if d.year == Date.utc_today().year, do: base, else: "#{base} #{d.year}"
  end

  def local(%DateTime{} = dt), do: DateTime.add(dt, -6 * 3600)

  @doc "hace 5 min, hace 3 h, hace 2 días"
  def hace(nil), do: "nunca"

  def hace(%DateTime{} = dt) do
    s = DateTime.diff(DateTime.utc_now(), dt)

    cond do
      s < 90 -> "hace un momento"
      s < 3600 -> "hace #{div(s, 60)} min"
      s < 86_400 -> "hace #{div(s, 3600)} h"
      s < 2 * 86_400 -> "ayer"
      true -> "hace #{div(s, 86_400)} días"
    end
  end

  def hora(%DateTime{} = dt) do
    l = local(dt)
    "#{fecha(DateTime.to_date(l))}, #{l.hour |> pad()}:#{l.minute |> pad()}"
  end

  def hora(nil), do: "sin dato"

  @doc ~s(Estancias de una ruta en un modo: "15,22 noches" o "solo ida")
  def estancias(_texto, :sencillo), do: "solo ida"

  def estancias(texto, :redondo) do
    noches = texto |> String.split(",", trim: true) |> Enum.reject(&(String.to_integer(&1) == 0))
    Enum.join(noches, ",") <> " noches"
  end

  @doc ~s("sáb 10 abr a dom 25 abr", o "sale sáb 10 abr" si es solo ida)
  def viaje(%{salida: salida, regreso: nil}), do: "sale #{fecha(salida)}"
  def viaje(%{salida: salida, regreso: regreso}), do: "#{fecha(salida)} a #{fecha(regreso)}"

  def duracion(nil), do: ""
  def duracion(min) when min < 60, do: "#{min} min"
  def duracion(min) when rem(min, 60) == 0, do: "#{div(min, 60)} h"
  def duracion(min), do: "#{div(min, 60)} h #{rem(min, 60)} min"

  def escalas(nil), do: ""
  def escalas(0), do: "directo"
  def escalas(1), do: "1 escala"
  def escalas(n), do: "#{n} escalas"

  @doc """
  Compara un precio con el rango típico de Google. Regresa `{clase, ícono,
  texto}` o nil sin rango: el color nunca va solo, siempre con ícono y texto.
  """
  def frente_al_rango(_precio, nil), do: nil
  def frente_al_rango(nil, _), do: nil

  def frente_al_rango(precio, {min, max}) do
    cond do
      precio < min -> {"text-bajo", "hero-arrow-trending-down-mini", "Abajo del rango típico"}
      precio > max -> {"text-alto", "hero-arrow-trending-up-mini", "Arriba del rango típico"}
      true -> {"text-tinta-2", "hero-minus-mini", "Dentro del rango típico"}
    end
  end

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")
end

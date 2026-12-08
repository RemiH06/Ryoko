defmodule Ryoko.Rastreo.PuntoGoogle do
  @moduledoc """
  Un día del historial de precios que Google trae en cada búsqueda: el precio
  más barato que Google vio para ese mismo viaje ese día (sin hora). Sirve
  para los efectos por fecha (día de la semana, del mes, anticipación) desde
  el primer día; la hora del día solo sale de las consultas propias.
  """
  use Ecto.Schema

  schema "historial_google" do
    belongs_to :ruta, Ryoko.Rastreo.Ruta
    field :salida, :date
    field :regreso, :date
    field :fecha, :date
    field :precio, :integer
  end
end

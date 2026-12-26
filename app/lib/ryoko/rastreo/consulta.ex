defmodule Ryoko.Rastreo.Consulta do
  @moduledoc "Una búsqueda hecha en un momento: la unidad de observación del panel de precios."
  use Ecto.Schema

  schema "consultas" do
    belongs_to :ruta, Ryoko.Rastreo.Ruta
    field :salida, :date
    # nil si es solo ida
    field :regreso, :date
    field :observada_en, :utc_datetime
    # "ok", "vacio" (Google no regresó vuelos) o "error"
    field :estado, :string
    field :error, :string
    field :num_vuelos, :integer, default: 0
    field :precio_min, :integer
    # Perspectiva de Google: nivel del precio actual y su rango típico
    field :nivel, :integer
    field :tipico, :integer
    field :rango_min, :integer
    field :rango_max, :integer
    has_many :vuelos, Ryoko.Rastreo.Vuelo
  end
end

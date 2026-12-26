defmodule Ryoko.Rastreo.Vuelo do
  @moduledoc "Un itinerario de ida que Google ofreció en una consulta, con el precio del viaje completo (redondo o solo ida)."
  use Ecto.Schema

  schema "vuelos" do
    belongs_to :consulta, Ryoko.Rastreo.Consulta
    field :aerolinea, :string
    field :origen, :string
    field :destino, :string
    field :sale, :string
    field :llega, :string
    field :dias_de_mas, :integer
    field :duracion_min, :integer
    field :escalas, :integer
    field :conexiones, :string
    field :co2_kg, :integer
    field :precio, :integer
    field :destacado, :boolean, default: false
  end
end

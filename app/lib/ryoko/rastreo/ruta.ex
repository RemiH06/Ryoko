defmodule Ryoko.Rastreo.Ruta do
  @moduledoc """
  Un par origen-destino que se rastrea. `origen` y `destino` aceptan uno o
  varios códigos (IATA o id de Freebase de ciudad), separados por comas.
  `estancias` son las noches de cada viaje, separadas por comas; la estancia 0
  es solo ida (sin regreso) y se puede combinar con las demás: "0,15".

  Una ida sola cuesta otra cosa que un redondo, así que sus números nunca se
  juntan: cada ruta tiene uno o dos `modos/1` y las estadísticas piden uno.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Ryoko.Google.Tfs

  schema "rutas" do
    field :nombre, :string
    field :origen, :string
    field :destino, :string
    field :estancias, :string, default: "15,22,29"
    field :horizonte_dias, :integer, default: 330
    field :activa, :boolean, default: true
    has_many :consultas, Ryoko.Rastreo.Consulta
    timestamps(type: :utc_datetime)
  end

  @type modo :: :redondo | :sencillo

  def changeset(ruta, attrs) do
    ruta
    |> cast(attrs, [:nombre, :origen, :destino, :estancias, :horizonte_dias, :activa])
    |> update_change(:origen, &limpiar_lugares/1)
    |> update_change(:destino, &limpiar_lugares/1)
    |> update_change(:estancias, &limpiar_estancias/1)
    |> validate_required([:nombre, :origen, :destino, :estancias])
    |> validate_length(:nombre, max: 60)
    |> validate_lugares(:origen)
    |> validate_lugares(:destino)
    |> validate_format(:estancias, ~r/^\d{1,2}(,\d{1,2})*$/,
      message: "noches separadas por comas, por ejemplo 15,22,29 (0 es solo ida)"
    )
    # Google Flights no vende más allá de ~330 días
    |> validate_number(:horizonte_dias, greater_than: 0, less_than_or_equal_to: 330)
    |> unique_constraint([:origen, :destino], message: "esa ruta ya existe")
  end

  def estancias_lista(%__MODULE__{estancias: e}),
    do: e |> String.split(",", trim: true) |> Enum.map(&String.to_integer/1)

  @doc "Modos que rastrea la ruta, el redondo primero."
  @spec modos(%__MODULE__{}) :: [modo()]
  def modos(%__MODULE__{} = ruta) do
    {idas, redondos} = ruta |> estancias_lista() |> Enum.split_with(&(&1 == 0))
    if(redondos == [], do: [], else: [:redondo]) ++ if(idas == [], do: [], else: [:sencillo])
  end

  @doc "Viaje `{salida, regreso}` de una estancia; sin regreso (nil) si es solo ida."
  def viaje(salida, 0), do: {salida, nil}
  def viaje(salida, noches), do: {salida, Date.add(salida, noches)}

  defp limpiar_lugares(nil), do: nil
  defp limpiar_lugares(texto), do: texto |> Tfs.lugares() |> Enum.join(",")

  defp limpiar_estancias(nil), do: nil
  defp limpiar_estancias(texto), do: String.replace(texto, ~r/\s/, "")

  defp validate_lugares(changeset, campo) do
    validate_change(changeset, campo, fn _, valor ->
      malos = valor |> String.split(",") |> Enum.reject(&Tfs.codigo_valido?/1)

      if malos == [],
        do: [],
        else: [
          {campo,
           "código no válido: #{Enum.join(malos, ", ")} (usa IATA como GDL o un id como /m/07dfk)"}
        ]
    end)
  end
end

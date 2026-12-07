defmodule Ryoko.Repo.Migrations.CrearRastreo do
  use Ecto.Migration

  def change do
    create table(:rutas) do
      add :nombre, :string, null: false
      add :origen, :string, null: false
      add :destino, :string, null: false
      add :estancias, :string, null: false
      add :horizonte_dias, :integer, null: false, default: 330
      add :activa, :boolean, null: false, default: true
      timestamps(type: :utc_datetime)
    end

    create unique_index(:rutas, [:origen, :destino])

    create table(:consultas) do
      add :ruta_id, references(:rutas, on_delete: :delete_all), null: false
      add :salida, :date, null: false
      add :regreso, :date
      add :observada_en, :utc_datetime, null: false
      add :estado, :string, null: false
      add :error, :string
      add :num_vuelos, :integer, null: false, default: 0
      add :precio_min, :integer
      add :nivel, :integer
      add :tipico, :integer
      add :rango_min, :integer
      add :rango_max, :integer
    end

    create index(:consultas, [:ruta_id, :salida, :regreso, :observada_en])
    create index(:consultas, [:ruta_id, :observada_en])

    create table(:vuelos) do
      add :consulta_id, references(:consultas, on_delete: :delete_all), null: false
      add :aerolinea, :string
      add :origen, :string
      add :destino, :string
      add :sale, :string
      add :llega, :string
      add :dias_de_mas, :integer
      add :duracion_min, :integer
      add :escalas, :integer
      add :conexiones, :string
      add :co2_kg, :integer
      add :precio, :integer
      add :destacado, :boolean, null: false, default: false
    end

    create index(:vuelos, [:consulta_id])
  end
end

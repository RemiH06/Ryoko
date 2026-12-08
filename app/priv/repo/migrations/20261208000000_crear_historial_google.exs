defmodule Ryoko.Repo.Migrations.CrearHistorialGoogle do
  use Ecto.Migration

  # Serie diaria de ~60 días que Google trae en cada búsqueda: el precio más
  # barato de ese mismo viaje cada día. Un punto por viaje y día.
  def change do
    create table(:historial_google) do
      add :ruta_id, references(:rutas, on_delete: :delete_all), null: false
      add :salida, :date, null: false
      add :regreso, :date
      add :fecha, :date, null: false
      add :precio, :integer, null: false
    end

    create unique_index(:historial_google, [:ruta_id, :salida, :regreso, :fecha])
  end
end

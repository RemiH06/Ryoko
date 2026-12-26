defmodule Ryoko.Repo.Migrations.HistorialSoloIdaSinRepetir do
  use Ecto.Migration

  # En un índice único SQLite trata cada NULL como distinto, así que el de
  # (ruta, salida, regreso, fecha) no impide repetir días en una ida sola
  # (regreso NULL). Este cubre solo esas filas; el otro no cambia.
  def change do
    create unique_index(:historial_google, [:ruta_id, :salida, :fecha],
             where: "regreso IS NULL",
             name: :historial_google_solo_ida_index
           )
  end
end

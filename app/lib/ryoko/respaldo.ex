defmodule Ryoko.Respaldo do
  @moduledoc """
  Respaldo diario de la base con `VACUUM INTO`: SQLite escribe una copia
  consistente aunque el recolector esté guardando en ese momento (copiar el
  archivo a mano podría agarrar una escritura a medias). Conserva los últimos
  7 días en `carpeta`.

  La copia queda en el mismo disco que la base: protege contra borrados y
  corrupción, no contra perder el disco. La copia fuera de Pixilate es aparte.
  """
  use GenServer
  require Logger

  @conservar 7

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Hace un respaldo ahora y regresa su ruta."
  def respaldar(carpeta, fecha \\ Date.utc_today()) do
    File.mkdir_p!(carpeta)
    destino = Path.join(carpeta, "ryoko-#{Date.to_iso8601(fecha)}.db")
    File.rm(destino)
    Ryoko.Repo.query!("VACUUM INTO ?1", [destino])
    limpiar(carpeta)
    destino
  end

  defp limpiar(carpeta) do
    carpeta
    |> File.ls!()
    |> Enum.filter(&String.match?(&1, ~r/^ryoko-\d{4}-\d\d-\d\d\.db$/))
    |> Enum.sort(:desc)
    |> Enum.drop(@conservar)
    |> Enum.each(&File.rm!(Path.join(carpeta, &1)))
  end

  @impl true
  def init(opts) do
    carpeta =
      Keyword.fetch!(Keyword.merge(Application.get_env(:ryoko, __MODULE__, []), opts), :carpeta)

    # El primero a los 10 min de arrancar; luego cada 24 h
    Process.send_after(self(), :respaldar, :timer.minutes(10))
    {:ok, carpeta}
  end

  @impl true
  def handle_info(:respaldar, carpeta) do
    try do
      Logger.info("Respaldo en #{respaldar(carpeta)}")
    rescue
      e -> Logger.error("Falló el respaldo: #{Exception.message(e)}")
    end

    Process.send_after(self(), :respaldar, :timer.hours(24))
    {:noreply, carpeta}
  end
end

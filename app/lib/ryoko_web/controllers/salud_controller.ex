defmodule RyokoWeb.SaludController do
  use RyokoWeb, :controller

  import Ecto.Query

  @doc "Para el healthcheck: responde si la base contesta."
  def show(conn, _params) do
    Ryoko.Repo.query!("SELECT 1")
    text(conn, "ok")
  end

  # Más que esto sin guardar nada, con viajes pendientes, es un recolector atorado
  @atorado_h 3

  @doc """
  Para el latido del panel de Bakery (`ops/salud.sh`): 200 si el recolector
  trabaja, 503 si está caído, pausado (a mano o por bloqueo de Google) o
  atorado. El cuerpo es un renglón para el panel y el aviso de ntfy.
  """
  def recolector(conn, _params) do
    {codigo, texto} = revisar(DateTime.utc_now())
    conn |> put_status(codigo) |> text(texto)
  end

  defp revisar(ahora) do
    case estado() do
      :caido ->
        {503, "recolector caído"}

      %{pausado: true} ->
        {503, "recolector pausado a mano"}

      %{pausado_hasta: %DateTime{} = hasta, ultimo_error: error} ->
        {503, "recolector pausado por Google hasta #{hasta}: #{motivo(error)}"}

      %{} ->
        ultima =
          Ryoko.Repo.one(
            from c in Ryoko.Rastreo.Consulta, select: type(max(c.observada_en), :utc_datetime)
          )

        if atorado?(ultima, ahora) and Ryoko.Rastreo.pendientes(Date.utc_today(), 1) != [],
          do: {503, "recolector sin consultas desde #{ultima}, con viajes pendientes"},
          else: {200, "recolector bien: #{Ryoko.Rastreo.consultas_de_hoy()} consultas hoy"}
    end
  end

  defp estado do
    if Process.whereis(Ryoko.Recolector), do: Ryoko.Recolector.estado(), else: :caido
  catch
    :exit, _ -> :caido
  end

  defp atorado?(nil, _ahora), do: true

  defp atorado?(ultima, ahora),
    do: DateTime.diff(ahora, ultima, :hour) >= @atorado_h

  defp motivo({_cuando, motivo}), do: inspect(motivo)
  defp motivo(_), do: "sin detalle"
end

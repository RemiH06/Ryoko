defmodule RyokoWeb.SoloTailnet do
  @moduledoc """
  Deja pasar solo a las cuentas de Tailscale permitidas.

  `tailscale serve` agrega `Tailscale-User-Login` a cada petición que llega
  por la tailnet. Con `RYOKO_USUARIOS` definido (logins separados por comas),
  cualquier otra petición recibe 403, incluidas las que llegan directo al
  puerto local sin pasar por `tailscale serve`. `/salud` y
  `/salud/recolector` quedan abiertas para el healthcheck de Docker y el
  latido del panel de Bakery (no traen datos de precios). Sin la variable (desarrollo, pruebas) no filtra.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(%Plug.Conn{request_path: ruta} = conn, _) when ruta in ["/salud", "/salud/recolector"],
    do: conn

  def call(conn, _) do
    case Application.get_env(:ryoko, :usuarios_permitidos) do
      nil ->
        conn

      permitidos ->
        if get_req_header(conn, "tailscale-user-login") |> Enum.any?(&(&1 in permitidos)),
          do: conn,
          else: conn |> send_resp(403, "Solo para la tailnet de Remi") |> halt()
    end
  end
end

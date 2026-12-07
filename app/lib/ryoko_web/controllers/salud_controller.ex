defmodule RyokoWeb.SaludController do
  use RyokoWeb, :controller

  @doc "Para el healthcheck: responde si la base contesta."
  def show(conn, _params) do
    Ryoko.Repo.query!("SELECT 1")
    text(conn, "ok")
  end
end

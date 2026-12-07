defmodule RyokoWeb.PageController do
  use RyokoWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end

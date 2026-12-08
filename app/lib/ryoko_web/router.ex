defmodule RyokoWeb.Router do
  use RyokoWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {RyokoWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", RyokoWeb do
    pipe_through :browser

    live "/", RutasLive
    live "/rutas/:id", RutaLive
  end

  scope "/", RyokoWeb do
    get "/salud", SaludController, :show
    get "/salud/recolector", SaludController, :recolector
  end

  # Other scopes may use custom stacks.
  # scope "/api", RyokoWeb do
  #   pipe_through :api
  # end
end

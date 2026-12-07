defmodule Ryoko.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        RyokoWeb.Telemetry,
        Ryoko.Repo,
        {Ecto.Migrator,
         repos: Application.fetch_env!(:ryoko, :ecto_repos), skip: skip_migrations?()},
        {DNSCluster, query: Application.get_env(:ryoko, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Ryoko.PubSub},
        {Task.Supervisor, name: Ryoko.Tareas}
      ] ++
        recolector() ++
        respaldo() ++
        [
          RyokoWeb.Endpoint
        ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Ryoko.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    RyokoWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # En pruebas no corre: las pruebas lo arrancan con su propia función de búsqueda.
  # La siembra va antes (y después de las migraciones) para que la primera
  # ronda ya encuentre rutas.
  defp recolector do
    if Application.get_env(:ryoko, Ryoko.Recolector, [])[:activo] == false,
      do: [],
      else: [{Task, &Ryoko.Rastreo.sembrar_si_vacio/0}, Ryoko.Recolector]
  end

  defp respaldo do
    if Application.get_env(:ryoko, Ryoko.Respaldo), do: [Ryoko.Respaldo], else: []
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end

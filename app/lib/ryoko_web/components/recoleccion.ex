defmodule RyokoWeb.Recoleccion do
  @moduledoc "Barra con el estado del recolector y sus controles."
  use RyokoWeb, :html

  alias Ryoko.Recolector

  @doc "Estado del recolector, o nil si no está corriendo (pruebas, RYOKO_RECOLECTOR=0)."
  def estado do
    # El contador sale de la base: el del proceso se reinicia con cada despliegue
    if Process.whereis(Recolector),
      do: Map.put(Recolector.estado(), :hechas_hoy, Ryoko.Rastreo.consultas_de_hoy())
  end

  def ejecutar("pausar"), do: Process.whereis(Recolector) && Recolector.pausar()
  def ejecutar("reanudar"), do: Process.whereis(Recolector) && Recolector.reanudar()

  attr :recolector, :map, default: nil

  def barra(assigns) do
    ~H"""
    <div
      id="recolector"
      class="flex flex-wrap items-center justify-between gap-3 rounded-md border border-borde bg-sup px-4 py-3"
    >
      <%= if @recolector do %>
        <div class="flex items-center gap-2.5 text-sm">
          <span
            aria-hidden="true"
            class={[
              "inline-block size-2.5 rounded-full",
              cond do
                @recolector.pausado or @recolector.pausado_hasta -> "bg-alto"
                @recolector.trabajando -> "latiendo bg-bajo"
                true -> "bg-tinta-2"
              end
            ]}
          />
          <span>
            <%= cond do %>
              <% @recolector.pausado -> %>
                Recolector en pausa
              <% @recolector.pausado_hasta -> %>
                Google pidió bajar el ritmo: sigue {F.hora(@recolector.pausado_hasta)}
              <% @recolector.trabajando -> %>
                Consultando precios
              <% true -> %>
                Al día: espera la siguiente ronda
            <% end %>
          </span>
           <span class="cifra text-tinta-2">· {@recolector.hechas_hoy} consultas hoy</span>
        </div>
        
        <button
          id="boton-recolector"
          phx-click={
            if @recolector.pausado or @recolector.pausado_hasta, do: "reanudar", else: "pausar"
          }
          class="inline-flex items-center gap-1.5 rounded-md border border-borde px-3 py-1.5 text-sm transition-colors hover:border-ambar hover:text-ambar"
        >
          <%= if @recolector.pausado or @recolector.pausado_hasta do %>
            <.icon name="hero-play-mini" class="size-4" /> Reanudar
          <% else %>
            <.icon name="hero-pause-mini" class="size-4" /> Pausar todo
          <% end %>
        </button>
      <% else %>
        <span class="text-sm text-tinta-2">El recolector está apagado en este servidor.</span>
      <% end %>
    </div>
    """
  end
end

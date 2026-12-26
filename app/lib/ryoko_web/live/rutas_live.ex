defmodule RyokoWeb.RutasLive do
  @moduledoc "Inicio: una fila por ruta y modo (redondo, solo ida), el estado del recolector y el alta de rutas."
  use RyokoWeb, :live_view

  alias Ryoko.{Estadisticas, Rastreo, Recolector}
  alias Ryoko.Rastreo.Ruta
  alias RyokoWeb.Recoleccion

  @refresco_ms 3_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Ryoko.PubSub, Recolector.tema())

    {:ok,
     socket
     |> assign(page_title: "Rutas", refresco: false)
     |> assign(form: to_form(Rastreo.cambiar_ruta(%Ruta{})), mostrar_alta: false)
     |> cargar()}
  end

  defp cargar(socket) do
    rutas = Rastreo.listar_rutas()

    assign(socket,
      filas: for(ruta <- rutas, modo <- Ruta.modos(ruta), do: {ruta, modo}),
      resumen: Estadisticas.resumen_rutas(rutas),
      recolector: Recoleccion.estado()
    )
  end

  @impl true
  def handle_event("alternar_alta", _, socket),
    do: {:noreply, update(socket, :mostrar_alta, &(!&1))}

  def handle_event("validar", %{"ruta" => attrs}, socket) do
    cs = Rastreo.cambiar_ruta(%Ruta{}, attrs)
    {:noreply, assign(socket, form: to_form(cs, action: :validate))}
  end

  def handle_event("guardar", %{"ruta" => attrs}, socket) do
    case Rastreo.crear_ruta(attrs) do
      {:ok, ruta} ->
        {:noreply,
         socket
         |> put_flash(:info, "#{ruta.nombre} entra a la siguiente ronda de consultas")
         |> assign(form: to_form(Rastreo.cambiar_ruta(%Ruta{})), mostrar_alta: false)
         |> cargar()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(cs))}
    end
  end

  def handle_event("alternar_activa", %{"id" => id}, socket) do
    ruta = Rastreo.obtener_ruta!(id)
    {:ok, _} = Rastreo.actualizar_ruta(ruta, %{activa: !ruta.activa})
    {:noreply, cargar(socket)}
  end

  def handle_event(evento, _, socket) when evento in ["pausar", "reanudar"] do
    Recoleccion.ejecutar(evento)
    {:noreply, cargar(socket)}
  end

  # Cada consulta guardada avisa; se junta lo que llegue en 3 s en una sola recarga
  @impl true
  def handle_info({:rastreo, _}, %{assigns: %{refresco: true}} = socket), do: {:noreply, socket}

  def handle_info({:rastreo, _}, socket) do
    Process.send_after(self(), :refrescar, @refresco_ms)
    {:noreply, assign(socket, refresco: true)}
  end

  def handle_info(:refrescar, socket),
    do: {:noreply, socket |> assign(refresco: false) |> cargar()}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <Recoleccion.barra recolector={@recolector} />

      <section class="mt-6" aria-labelledby="titulo-rutas">
        <div class="mb-3 flex items-end justify-between gap-4">
          <h1 id="titulo-rutas" class="text-xl font-semibold">Rutas</h1>
          <button
            id="boton-alta"
            phx-click="alternar_alta"
            class="inline-flex items-center gap-1.5 rounded-md border border-borde px-3 py-1.5 text-sm transition-colors hover:border-ambar hover:text-ambar"
          >
            <.icon
              name={if @mostrar_alta, do: "hero-x-mark-mini", else: "hero-plus-mini"}
              class="size-4"
            />
            {if @mostrar_alta, do: "Cerrar", else: "Agregar ruta"}
          </button>
        </div>

        <.alta :if={@mostrar_alta} form={@form} />

        <%!-- Encabezados de columna solo en pantallas anchas; en celular cada fila es una tarjeta --%>
        <div class="hidden grid-cols-[minmax(0,1.6fr)_1.1fr_0.8fr_1fr_0.9fr_7rem] gap-4 px-4 pb-2 text-xs text-tinta-2 md:grid">
          <span>Ruta</span>
          <span>Más barato hoy</span>
          <span>Mediana</span>
          <span>Frente a Google</span>
          <span>Actualizado</span>
          <span class="sr-only">Acciones</span>
        </div>

        <ul
          id="rutas"
          class="divide-y divide-borde overflow-hidden rounded-md border border-borde bg-sup"
        >
          <li
            :for={{ruta, modo} <- @filas}
            id={if modo == :sencillo, do: "ruta-#{ruta.id}-ida", else: "ruta-#{ruta.id}"}
          >
            <.fila ruta={ruta} modo={modo} resumen={@resumen[{ruta.id, modo}]} />
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :ruta, Ruta, required: true
  attr :modo, :atom, required: true
  attr :resumen, :map, required: true

  defp fila(assigns) do
    ~H"""
    <div class={[
      "grid grid-cols-2 items-center gap-x-4 gap-y-2 px-4 py-3 md:grid-cols-[minmax(0,1.6fr)_1.1fr_0.8fr_1fr_0.9fr_7rem]",
      !@ruta.activa && "opacity-60"
    ]}>
      <.link
        navigate={
          if @modo == :sencillo, do: ~p"/rutas/#{@ruta.id}?viaje=ida", else: ~p"/rutas/#{@ruta.id}"
        }
        class="col-span-2 min-w-0 md:col-span-1 group"
      >
        <span class="block truncate font-medium group-hover:text-ambar">{@ruta.nombre}</span>
        <span class="cifra block truncate text-xs text-tinta-2">
          {@ruta.origen} → {@ruta.destino} ·
          <span class={@modo == :sencillo && "font-medium text-tinta"}>{F.estancias(
            @ruta.estancias,
            @modo
          )}</span>
        </span>
      </.link>

      <div>
        <span class="text-xs text-tinta-2 md:hidden">Más barato hoy</span>
        <%= if @resumen.minimo do %>
          <span class="cifra block text-lg font-semibold text-ambar">{F.pesos(@resumen.minimo.precio)}</span>
          <span class="block text-xs text-tinta-2">
            sale {F.fecha(@resumen.minimo.salida)}{if @resumen.minimo.noches,
              do: ", #{@resumen.minimo.noches} noches"}
          </span>
        <% else %>
          <span class="block text-sm text-tinta-2">Sin datos todavía</span>
        <% end %>
      </div>

      <div>
        <span class="text-xs text-tinta-2 md:hidden">Mediana</span>
        <span class="cifra block">{F.pesos(@resumen.mediana)}</span>
        <span class="block text-xs text-tinta-2">{@resumen.viajes} viajes</span>
      </div>

      <div class="text-sm">
        <span class="text-xs text-tinta-2 md:hidden">Frente a Google</span>
        <%= case @resumen.minimo && F.frente_al_rango(@resumen.minimo.precio, @resumen.rango) do %>
          <% {clase, icono, texto} -> %>
            <span class={["flex items-center gap-1", clase]}>
              <.icon name={icono} class="size-4 shrink-0" />{texto}
            </span>
            <span class="cifra block text-xs text-tinta-2">
              {F.pesos(elem(@resumen.rango, 0))} a {F.pesos(elem(@resumen.rango, 1))}
            </span>
          <% _ -> %>
            <span class="text-tinta-2">Sin rango</span>
        <% end %>
      </div>

      <div class="text-sm">
        <span class="text-xs text-tinta-2 md:hidden">Actualizado</span>
        <span class="block">{F.hace(@resumen.ultima)}</span>
        <span class="block text-xs text-tinta-2">{@resumen.observaciones} consultas</span>
      </div>

      <%!-- Pausa la ruta entera, así que va una sola vez aunque tenga dos filas --%>
      <button
        :if={@modo == hd(Ruta.modos(@ruta))}
        id={"activa-#{@ruta.id}"}
        phx-click="alternar_activa"
        phx-value-id={@ruta.id}
        class="col-span-2 inline-flex items-center justify-center gap-1 rounded-md border border-borde px-2.5 py-1.5 text-xs text-tinta-2 transition-colors hover:border-ambar hover:text-ambar md:col-span-1"
      >
        <.icon name={if @ruta.activa, do: "hero-pause-mini", else: "hero-play-mini"} class="size-4" />
        {if @ruta.activa, do: "Pausar ruta", else: "Rastrear"}
      </button>
    </div>
    """
  end

  attr :form, Phoenix.HTML.Form, required: true

  defp alta(assigns) do
    ~H"""
    <.form
      for={@form}
      id="form-ruta"
      phx-change="validar"
      phx-submit="guardar"
      class="mb-4 grid gap-x-4 rounded-md border border-borde bg-sup p-4 sm:grid-cols-2"
    >
      <.input field={@form[:nombre]} label="Nombre" placeholder="Guadalajara → Lima" />
      <.input
        field={@form[:estancias]}
        label="Noches de cada viaje, separadas por comas (0 es solo ida)"
        placeholder="15,22,29"
      />
      <.input
        field={@form[:origen]}
        label="Origen"
        placeholder="GDL o MEX,NLU"
      />
      <.input
        field={@form[:destino]}
        label="Destino"
        placeholder="LIM, o /m/07dfk para una ciudad"
      />
      <p class="text-sm text-tinta-2 sm:col-span-2">
        Usa códigos IATA de aeropuerto (varios separados por comas) o el id de ciudad de Google
        (aparece en la URL de Google Flights al buscar la ciudad). Cada ruta agrega unas 120 consultas
        al día por estancia.
      </p>
      <div class="mt-3 sm:col-span-2">
        <button
          type="submit"
          id="guardar-ruta"
          phx-disable-with="Guardando..."
          class="rounded-md bg-ambar px-4 py-2 text-sm font-semibold text-[#1a1407] transition-opacity hover:opacity-90"
        >
          Rastrear esta ruta
        </button>
      </div>
    </.form>
    """
  end
end

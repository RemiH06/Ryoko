defmodule RyokoWeb.RutaLive do
  @moduledoc """
  Estadísticas de una ruta: qué cuesta hoy cada fecha y cómo se ha movido el
  precio. Muestra un solo modo a la vez, redondo o solo ida (`?viaje=ida`).
  """
  use RyokoWeb, :live_view

  alias Ryoko.{CuandoComprar, Estadisticas, Rastreo, Recolector}
  alias Ryoko.Rastreo.Ruta
  alias RyokoWeb.Recoleccion

  @refresco_ms 5_000
  # Los efectos de "Cuándo comprar" ajustan un modelo sobre toda la historia
  # de la ruta y cambian despacio: se recalculan cada 10 minutos, no en cada consulta
  @efectos_ms :timer.minutes(10)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    ruta = Rastreo.obtener_ruta!(id)
    if connected?(socket), do: Phoenix.PubSub.subscribe(Ryoko.PubSub, Recolector.tema())

    {:ok,
     socket
     |> assign(ruta: ruta, page_title: ruta.nombre, refresco: false, editando: false)
     |> assign(form: to_form(Rastreo.cambiar_ruta(ruta)))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    pedido = if params["viaje"] == "ida", do: :sencillo, else: :redondo
    {:noreply, socket |> assign(modo: elegir_modo(socket.assigns.ruta, pedido)) |> cargar()}
  end

  # El modo pedido, o el único que tiene la ruta
  defp elegir_modo(ruta, pedido) do
    modos = Ruta.modos(ruta)
    if pedido in modos, do: pedido, else: hd(modos)
  end

  defp cargar(socket) do
    %{ruta: %{id: id}, modo: modo} = socket.assigns
    vigentes = Estadisticas.vigentes(id, modo)
    efectos = efectos(socket.assigns[:efectos], id, modo)

    graficas = %{
      "g-hora" => divergente(efectos.hora),
      "g-semana" => divergente(efectos.semana),
      "g-mes" => divergente(efectos.mes),
      "g-salidas" => %{series: Estadisticas.por_salida(vigentes)},
      "g-evolucion" => evolucion(Estadisticas.evolucion(id, modo)),
      "g-anticipacion" => divergente(efectos.anticipacion),
      "g-dias" => barras(Estadisticas.por_dia_semana(vigentes), & &1.dia, &"#{&1.n} viajes")
    }

    # Las gráficas ya montadas se actualizan por evento (el hook ignora el DOM)
    socket =
      if socket.assigns[:graficas],
        do:
          Enum.reduce(graficas, socket, fn {gid, d}, s ->
            push_event(s, "grafica", %{id: gid, datos: d})
          end),
        else: socket

    assign(socket,
      resumen: Estadisticas.resumen(id, modo),
      baratos: Estadisticas.mas_baratos(vigentes),
      aerolineas: Estadisticas.aerolineas(id, modo) |> Enum.take(8),
      efectos: efectos,
      graficas: graficas,
      recolector: Recoleccion.estado()
    )
  end

  defp efectos(%{calculados: t, modo: modo} = previos, id, modo) do
    if System.monotonic_time(:millisecond) - t < @efectos_ms,
      do: previos,
      else: efectos(nil, id, modo)
  end

  defp efectos(_, id, modo) do
    CuandoComprar.efectos(id, modo)
    |> Map.merge(%{calculados: System.monotonic_time(:millisecond), modo: modo})
  end

  defp evolucion(dias) do
    %{
      series: [
        %{nombre: "Mínimo del día", puntos: Enum.map(dias, &[&1.dia, &1.minimo])},
        %{nombre: "Mediana del día", puntos: Enum.map(dias, &[&1.dia, &1.mediana])}
      ]
    }
  end

  defp divergente(efectos) do
    %{
      categorias: Enum.map(efectos, & &1.etiqueta),
      valores: Enum.map(efectos, & &1.efecto),
      ic: Enum.map(efectos, & &1.ic),
      n: Enum.map(efectos, & &1.n)
    }
  end

  defp barras(filas, categoria, nota) do
    %{
      categorias: Enum.map(filas, categoria),
      valores: Enum.map(filas, & &1.mediana),
      nota: Enum.map(filas, nota)
    }
  end

  @impl true
  def handle_event("editar", _, socket), do: {:noreply, update(socket, :editando, &(!&1))}

  def handle_event("validar", %{"ruta" => attrs}, socket) do
    cs = Rastreo.cambiar_ruta(socket.assigns.ruta, attrs)
    {:noreply, assign(socket, form: to_form(cs, action: :validate))}
  end

  def handle_event("guardar", %{"ruta" => attrs}, socket) do
    case Rastreo.actualizar_ruta(socket.assigns.ruta, attrs) do
      {:ok, ruta} ->
        {:noreply,
         socket
         |> put_flash(:info, "Ruta actualizada")
         |> assign(ruta: ruta, page_title: ruta.nombre, editando: false)
         |> assign(modo: elegir_modo(ruta, socket.assigns.modo))
         |> assign(form: to_form(Rastreo.cambiar_ruta(ruta)))
         |> cargar()}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(cs))}
    end
  end

  def handle_event(evento, _, socket) when evento in ["pausar", "reanudar"] do
    Recoleccion.ejecutar(evento)
    {:noreply, assign(socket, recolector: Recoleccion.estado())}
  end

  @impl true
  def handle_info(
        {:rastreo, {:consulta, id}},
        %{assigns: %{ruta: %{id: id}, refresco: false}} = socket
      ) do
    Process.send_after(self(), :refrescar, @refresco_ms)
    {:noreply, assign(socket, refresco: true)}
  end

  def handle_info({:rastreo, :estado}, socket),
    do: {:noreply, assign(socket, recolector: Recoleccion.estado())}

  def handle_info({:rastreo, _}, socket), do: {:noreply, socket}

  def handle_info(:refrescar, socket),
    do: {:noreply, socket |> assign(refresco: false) |> cargar()}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <Recoleccion.barra recolector={@recolector} />
      <div class="mt-6 flex flex-wrap items-end justify-between gap-3">
        <div class="min-w-0">
          <.link navigate={~p"/"} class="text-sm text-tinta-2 hover:text-ambar">← Rutas</.link>
          <h1 class="text-2xl font-semibold">{@ruta.nombre}</h1>

          <p class="cifra text-sm text-tinta-2">
            {@ruta.origen} → {@ruta.destino} · {F.estancias(@ruta.estancias, @modo)} · {@ruta.horizonte_dias} días hacia adelante
            <span :if={!@ruta.activa} class="text-alto">· en pausa</span>
          </p>
        </div>

        <button
          id="boton-editar"
          phx-click="editar"
          class="inline-flex items-center gap-1.5 rounded-md border border-borde px-3 py-1.5 text-sm transition-colors hover:border-ambar hover:text-ambar"
        >
          <.icon name="hero-pencil-square-mini" class="size-4" /> {if @editando,
            do: "Cerrar",
            else: "Editar ruta"}
        </button>
      </div>

      <.form
        :if={@editando}
        for={@form}
        id="form-editar"
        phx-change="validar"
        phx-submit="guardar"
        class="mt-4 grid gap-x-4 rounded-md border border-borde bg-sup p-4 sm:grid-cols-2"
      >
        <.input field={@form[:nombre]} label="Nombre" />
        <.input field={@form[:estancias]} label="Noches de cada viaje (0 es solo ida)" />
        <.input
          field={@form[:horizonte_dias]}
          type="number"
          label="Días hacia adelante (máximo 330)"
        /> <.input field={@form[:activa]} type="checkbox" label="Rastrear esta ruta" />
        <div class="sm:col-span-2">
          <button
            type="submit"
            id="guardar-edicion"
            class="mt-2 rounded-md bg-ambar px-4 py-2 text-sm font-semibold text-[#1a1407] hover:opacity-90"
          >
            Guardar
          </button>
        </div>
      </.form>

      <nav
        :if={length(Ruta.modos(@ruta)) > 1}
        id="modos"
        aria-label="Tipo de viaje"
        class="mt-4 inline-flex divide-x divide-borde overflow-hidden rounded-md border border-borde text-sm"
      >
        <.link
          :for={
            {modo, texto, icono, destino} <- [
              {:redondo, "Redondo", "hero-arrows-right-left-mini", ~p"/rutas/#{@ruta.id}"},
              {:sencillo, "Solo ida", "hero-arrow-right-mini", ~p"/rutas/#{@ruta.id}?viaje=ida"}
            ]
          }
          patch={destino}
          aria-current={@modo == modo && "page"}
          class={[
            "inline-flex items-center gap-1.5 px-3 py-1.5 transition-colors",
            if(@modo == modo,
              do: "bg-sup-2 font-medium text-ambar",
              else: "text-tinta-2 hover:text-ambar"
            )
          ]}
        >
          <.icon name={icono} class="size-4" /> {texto}
        </.link>
      </nav>

      <section aria-label="Resumen" class="mt-6 grid grid-cols-2 gap-3 lg:grid-cols-4">
        <.dato titulo="Más barato hoy" id="dato-minimo">
          <%= if @resumen.minimo do %>
            <span class="cifra text-2xl font-semibold text-ambar">{F.pesos(@resumen.minimo.precio)}</span>
            <span class="text-xs text-tinta-2">
              {F.viaje(@resumen.minimo)}
            </span>
          <% else %>
            <span class="text-tinta-2">Sin datos todavía</span>
          <% end %>
        </.dato>

        <.dato titulo="Mediana de todas las fechas" id="dato-mediana">
          <span class="cifra text-2xl font-semibold">{F.pesos(@resumen.mediana)}</span>
          <span class="text-xs text-tinta-2">{@resumen.viajes} viajes con precio</span>
        </.dato>

        <.dato titulo="Rango típico según Google" id="dato-rango">
          <%= if @resumen.rango do %>
            <span class="cifra text-lg font-semibold">
              {F.pesos(elem(@resumen.rango, 0))} a {F.pesos(elem(@resumen.rango, 1))}
            </span>

            <%= if r = @resumen.minimo && F.frente_al_rango(@resumen.minimo.precio, @resumen.rango) do %>
              <span class={["flex items-center gap-1 text-xs", elem(r, 0)]}>
                <.icon name={elem(r, 1)} class="size-4" />{elem(r, 2)}
              </span>
            <% end %>
          <% else %>
            <span class="text-tinta-2">Sin rango</span>
          <% end %>
        </.dato>

        <.dato titulo="Consultas guardadas" id="dato-consultas">
          <span class="cifra text-2xl font-semibold">{@resumen.observaciones}</span>
          <span class="text-xs text-tinta-2">última {F.hace(@resumen.ultima)}</span>
        </.dato>
      </section>
      <.cuando_comprar efectos={@efectos} graficas={@graficas} />
      <div class="mt-6 grid gap-4 lg:grid-cols-2">
        <.panel
          id="g-salidas"
          titulo="Precio hoy por fecha de salida"
          nota={
            if @modo == :sencillo,
              do: "La ida sola más barata para cada salida, según la última consulta.",
              else:
                "El viaje redondo más barato para cada salida, según la última consulta. Una línea por estancia."
          }
          tipo="tiempo"
          datos={@graficas["g-salidas"]}
          ancho
        />
        <.panel
          id="g-evolucion"
          titulo="Cómo se ha movido el precio"
          nota="Por día de consulta, entre salidas a 60 días o menos (las que se consultan a diario)."
          tipo="tiempo"
          datos={@graficas["g-evolucion"]}
        />
        <.panel
          id="g-dias"
          titulo="Día de la semana en que sale el vuelo"
          nota="Mediana del precio vigente según el día en que sale el vuelo (no el día en que compras)."
          tipo="barras"
          datos={@graficas["g-dias"]}
        />
        <section class="rounded-md border border-borde bg-sup p-4" aria-labelledby="t-aerolineas">
          <h2 id="t-aerolineas" class="font-medium">Aerolíneas de la última semana</h2>

          <p class="text-xs text-tinta-2">
            Precio {if @modo == :sencillo, do: "de la ida sola", else: "del viaje redondo"} en los itinerarios que mostró Google.
          </p>

          <table id="tabla-aerolineas" class="mt-3 w-full text-sm">
            <thead class="text-left text-xs text-tinta-2">
              <tr>
                <th class="pb-1 font-normal">Aerolínea</th>

                <th class="pb-1 text-right font-normal">Mediana</th>

                <th class="pb-1 text-right font-normal">Mínimo</th>
              </tr>
            </thead>

            <tbody class="divide-y divide-borde">
              <tr :for={a <- @aerolineas}>
                <td class="py-1.5 pr-2">{a.aerolinea}</td>

                <td class="cifra py-1.5 text-right">{F.pesos(a.mediana)}</td>

                <td class="cifra py-1.5 text-right text-tinta-2">{F.pesos(a.minimo)}</td>
              </tr>
            </tbody>
          </table>

          <p :if={@aerolineas == []} class="mt-2 text-sm text-tinta-2">
            Sin vuelos en la última semana.
          </p>
        </section>
      </div>

      <section class="mt-6 rounded-md border border-borde bg-sup" aria-labelledby="t-baratos">
        <h2 id="t-baratos" class="px-4 pt-4 font-medium">Los 10 viajes más baratos hoy</h2>

        <div class="overflow-x-auto">
          <table id="tabla-baratos" class="mt-2 w-full min-w-[640px] text-sm">
            <thead class="text-left text-xs text-tinta-2">
              <tr>
                <th class="px-4 pb-2 font-normal">Sale</th>

                <th :if={@modo == :redondo} class="pb-2 font-normal">Regresa</th>

                <th :if={@modo == :redondo} class="pb-2 font-normal">Noches</th>

                <th class="pb-2 text-right font-normal">Precio</th>

                <th class="pb-2 pl-4 font-normal">Vuelo más barato</th>

                <th class="px-4 pb-2 font-normal">Consultado</th>
              </tr>
            </thead>

            <tbody class="divide-y divide-borde">
              <tr :for={v <- @baratos}>
                <td class="px-4 py-2">{F.fecha(v.salida)}</td>

                <td :if={@modo == :redondo} class="py-2">{F.fecha(v.regreso)}</td>

                <td :if={@modo == :redondo} class="cifra py-2">{v.noches}</td>

                <td class="cifra py-2 text-right font-semibold text-ambar">{F.pesos(v.precio)}</td>

                <td class="py-2 pl-4">
                  {v.aerolinea}
                  <span class="text-tinta-2">· {F.escalas(v.escalas)} · {F.duracion(v.duracion_min)}</span>
                </td>

                <td class="px-4 py-2 text-tinta-2">{F.hace(v.observada_en)}</td>
              </tr>
            </tbody>
          </table>
        </div>

        <p :if={@baratos == []} class="px-4 pb-4 text-sm text-tinta-2">
          Todavía no hay consultas de esta ruta.
        </p>
      </section>
    </Layouts.app>
    """
  end

  attr :efectos, :map, required: true
  attr :graficas, :map, required: true

  defp cuando_comprar(assigns) do
    assigns =
      assign(assigns,
        hora: CuandoComprar.mejor(assigns.efectos.hora),
        semana: CuandoComprar.mejor(assigns.efectos.semana),
        mes: CuandoComprar.mejor(assigns.efectos.mes),
        anticipacion: CuandoComprar.mejor(assigns.efectos.anticipacion)
      )

    ~H"""
    <section id="cuando-comprar" class="mt-6" aria-labelledby="t-cuando">
      <h2 id="t-cuando" class="text-lg font-semibold">Cuándo comprar</h2>

      <p class="max-w-3xl text-sm text-tinta-2">
        Cuánto cambia el precio del mismo viaje según el momento en que lo consultas, contra su promedio.
        Azul es más barato, rojo más caro y gris, sin diferencia clara todavía (el margen cruza el cero).
        Hora de Guadalajara. Ryoko lleva {@efectos.dias_observados} días observando; con el historial
        que trae Google suman {@efectos.dias_con_historial} días por fecha. La hora solo sale de lo que
        Ryoko observa y se ve en unos días; el día de la semana se apoya en el historial de Google y
        el día del mes necesita varios meses.
      </p>

      <div class="mt-3 grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <.dato titulo="Mejor anticipación" id="mejor-anticipacion">
          <.mejor efecto={@anticipacion} />
        </.dato>

        <.dato titulo="Mejor hora para comprar" id="mejor-hora">
          <.mejor efecto={@hora} />
        </.dato>

        <.dato titulo="Mejor día de la semana" id="mejor-semana">
          <.mejor efecto={@semana} />
        </.dato>

        <.dato titulo="Mejor día del mes" id="mejor-mes">
          <.mejor efecto={@mes} />
        </.dato>
      </div>

      <div class="mt-4 grid gap-4 lg:grid-cols-2">
        <.panel
          id="g-anticipacion"
          titulo="Con cuánta anticipación compras"
          nota="Semanas entre la compra y la salida, contra el promedio del mismo viaje: se descuenta cuánto cuesta cada viaje para que no se mezclen temporadas. Incluye el historial de Google. Con pocos meses de datos, también carga si el mercado entero subió o bajó en ese tiempo."
          tipo="divergente"
          datos={@graficas["g-anticipacion"]}
          ancho
        />
        <.panel
          id="g-hora"
          titulo="Hora del día en que compras"
          nota="Contra el promedio del mismo viaje ese mismo día. Sale de la muestra que se consulta cada 2 horas."
          tipo="divergente"
          datos={@graficas["g-hora"]}
          ancho
        />
        <.panel
          id="g-semana"
          titulo="Día de la semana en que compras"
          nota="Contra el promedio de 7 días del mismo viaje, para quitar la subida natural al acercarse la salida."
          tipo="divergente"
          datos={@graficas["g-semana"]}
        />
        <.panel
          id="g-mes"
          titulo="Día del mes en que compras"
          nota="Igual que el día de la semana. Necesita varios meses de datos para que cada día tenga suficientes."
          tipo="divergente"
          datos={@graficas["g-mes"]}
        />
      </div>
    </section>
    """
  end

  attr :efecto, :map, default: nil

  defp mejor(assigns) do
    ~H"""
    <%= if @efecto do %>
      <span class="cifra text-2xl font-semibold text-ambar">{@efecto.etiqueta}</span>
      <span class="text-xs text-tinta-2">
        {String.replace(Float.to_string(@efecto.efecto), "-", "−")} % (± {@efecto.ic}) contra el promedio · {@efecto.n} comparaciones
      </span>
    <% else %>
      <span class="text-tinta-2">Sin diferencia clara todavía</span>
    <% end %>
    """
  end

  attr :titulo, :string, required: true
  attr :id, :string, required: true
  slot :inner_block, required: true

  defp dato(assigns) do
    ~H"""
    <div id={@id} class="flex flex-col gap-1 rounded-md border border-borde bg-sup p-4">
      <span class="text-xs text-tinta-2">{@titulo}</span> {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, required: true
  attr :titulo, :string, required: true
  attr :nota, :string, required: true
  attr :tipo, :string, required: true
  attr :datos, :map, required: true
  attr :ancho, :boolean, default: false

  defp panel(assigns) do
    ~H"""
    <section
      class={["rounded-md border border-borde bg-sup p-4", @ancho && "lg:col-span-2"]}
      aria-labelledby={"t-#{@id}"}
    >
      <h2 id={"t-#{@id}"} class="font-medium">{@titulo}</h2>

      <p class="text-xs text-tinta-2">{@nota}</p>

      <div
        id={@id}
        phx-hook="Grafica"
        phx-update="ignore"
        data-tipo={@tipo}
        data-datos={Jason.encode!(@datos)}
        role="img"
        aria-label={@titulo}
        class={["mt-3 w-full", if(@ancho, do: "h-72", else: "h-60")]}
      />
    </section>
    """
  end
end

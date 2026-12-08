// Hook de gráficas: el servidor manda datos ya calculados, aquí solo se dibujan.
//
//   <div id="g-salidas" phx-hook="Grafica" phx-update="ignore"
//        data-tipo="tiempo" data-datos={Jason.encode!(datos)}></div>
//
// Tipos:
//   tiempo  {series: [{nombre, puntos: [[iso, precio], ...]}]}  líneas sobre fechas
//   barras  {categorias: [...], valores: [...], nota: [...]}      barras con n en el tooltip
//
// Actualizaciones: push_event(socket, "grafica", %{id: id, datos: datos}).
import * as echarts from "../vendor/echarts.esm.min.mjs"

const css = name => getComputedStyle(document.documentElement).getPropertyValue(name).trim()

const pesos = v =>
  v == null ? "sin dato" : "$" + Math.round(v).toLocaleString("es-MX")

// Arriba de $10,000 se abrevia; abajo, la cifra completa para que no se repitan etiquetas
const pesosCortos = v =>
  v >= 10000
    ? "$" + (v / 1000).toLocaleString("es-MX", {maximumFractionDigits: 1}) + " mil"
    : "$" + Math.round(v).toLocaleString("es-MX")

// Las fechas llegan como "AAAA-MM-DD" (medianoche UTC): se formatean en UTC para no correr un día
const fechaCorta = v => {
  const d = new Date(v)
  const otroAño = d.getUTCFullYear() !== new Date().getFullYear()
  return d.toLocaleDateString("es-MX", {day: "numeric", month: "short", year: otroAño ? "2-digit" : undefined, timeZone: "UTC"})
}

function base() {
  const tinta2 = css("--color-tinta-2")
  return {
    animation: false,
    textStyle: {fontFamily: css("--font-sans"), color: css("--color-tinta")},
    grid: {left: 8, right: 16, top: 36, bottom: 8, containLabel: true},
    tooltip: {
      backgroundColor: css("--color-sup-2"),
      borderColor: css("--color-borde"),
      textStyle: {color: css("--color-tinta"), fontSize: 13},
      confine: true,
    },
    legend: {top: 0, left: 0, textStyle: {color: tinta2}, itemWidth: 14, itemHeight: 3, icon: "rect"},
    color: [css("--color-serie-1"), css("--color-serie-2"), css("--color-serie-3")],
    axisCommon: {
      axisLine: {lineStyle: {color: css("--color-borde")}},
      axisLabel: {color: tinta2, fontSize: 12},
      splitLine: {lineStyle: {color: css("--color-borde"), opacity: 0.6}},
    },
  }
}

function opcionesTiempo(datos) {
  const b = base()
  return {
    ...b,
    legend: {...b.legend, show: datos.series.length > 1},
    tooltip: {
      ...b.tooltip,
      trigger: "axis",
      axisPointer: {type: "line", lineStyle: {color: css("--color-tinta-2")}},
      valueFormatter: pesos,
    },
    xAxis: {
      type: "time",
      minInterval: 86400000,
      ...b.axisCommon,
      axisLabel: {...b.axisCommon.axisLabel, formatter: fechaCorta, hideOverlap: true},
      splitLine: {show: false},
    },
    yAxis: {
      type: "value",
      scale: true,
      ...b.axisCommon,
      axisLabel: {...b.axisCommon.axisLabel, formatter: pesosCortos},
    },
    series: datos.series.map(s => ({
      name: s.nombre,
      type: "line",
      data: s.puntos,
      showSymbol: s.puntos.length < 40,
      symbolSize: 8,
      lineStyle: {width: 2},
      emphasis: {focus: "series"},
      connectNulls: false,
    })),
  }
}

function opcionesBarras(datos) {
  const b = base()
  return {
    ...b,
    legend: {show: false},
    tooltip: {
      ...b.tooltip,
      trigger: "item",
      formatter: p => `${p.name}<br><b>${pesos(p.value)}</b>` + (datos.nota ? `<br>${datos.nota[p.dataIndex]}` : ""),
    },
    xAxis: {type: "category", data: datos.categorias, ...b.axisCommon, splitLine: {show: false}},
    yAxis: {
      type: "value",
      scale: true,
      ...b.axisCommon,
      axisLabel: {...b.axisCommon.axisLabel, formatter: pesosCortos},
    },
    series: [{
      type: "bar",
      data: datos.valores,
      barMaxWidth: 28,
      itemStyle: {color: css("--color-serie-1"), borderRadius: [4, 4, 0, 0]},
    }],
  }
}

// Efectos en % contra el promedio: azul si es claramente más barato, rojo si es claramente
// más caro, gris si el intervalo cruza el cero. El signo va siempre en el texto, no solo en el color.
function opcionesDivergente(datos) {
  const b = base()
  // Dos decimales para efectos chicos: con uno, ±0.04 % se leería como "0 %"
  const pct = v =>
    (v > 0 ? "+" : v < 0 ? "−" : "") +
    Math.abs(v).toLocaleString("es-MX", {maximumFractionDigits: Math.abs(v) < 1 ? 2 : 1}) + " %"
  const color = (v, ic) =>
    v + ic < 0 ? css("--color-serie-1") : v - ic > 0 ? css("--color-caro") : css("--color-neutro")
  return {
    ...b,
    legend: {show: false},
    tooltip: {
      ...b.tooltip,
      trigger: "item",
      formatter: p => {
        const i = p.dataIndex
        if (datos.valores[i] == null) return `${p.name}<br>pocos datos (${datos.n[i]})`
        const v = datos.valores[i], ic = datos.ic[i]
        const lectura = v + ic < 0 ? "más barato" : v - ic > 0 ? "más caro" : "sin diferencia clara"
        return `${p.name}<br><b>${pct(v)}</b> ± ${ic.toLocaleString("es-MX", {maximumFractionDigits: 1})} · ${lectura}<br>${datos.n[i]} comparaciones`
      },
    },
    xAxis: {type: "category", data: datos.categorias, ...b.axisCommon, splitLine: {show: false}},
    yAxis: {
      type: "value",
      ...b.axisCommon,
      axisLabel: {...b.axisCommon.axisLabel, formatter: pct},
    },
    series: [{
      type: "bar",
      barMaxWidth: 22,
      data: datos.valores.map((v, i) => ({
        value: v,
        itemStyle: {
          color: v == null ? "transparent" : color(v, datos.ic[i]),
          borderRadius: v < 0 ? [0, 0, 4, 4] : [4, 4, 0, 0],
        },
      })),
      markLine: {
        silent: true,
        symbol: "none",
        label: {show: false},
        lineStyle: {color: css("--color-tinta-2"), type: "solid", width: 1},
        data: [{yAxis: 0}],
      },
    }],
  }
}

export const Grafica = {
  mounted() {
    this.grafica = echarts.init(this.el, null, {renderer: "svg"})
    this.dibujar(JSON.parse(this.el.dataset.datos))
    this.alCambiarTamano = () => this.grafica.resize()
    window.addEventListener("resize", this.alCambiarTamano)
    this.handleEvent("grafica", ({id, datos}) => id === this.el.id && this.dibujar(datos))
  },
  dibujar(datos) {
    const tipo = this.el.dataset.tipo
    const opciones =
      tipo === "barras" ? opcionesBarras(datos) : tipo === "divergente" ? opcionesDivergente(datos) : opcionesTiempo(datos)
    this.grafica.setOption(opciones, true)
  },
  destroyed() {
    window.removeEventListener("resize", this.alCambiarTamano)
    this.grafica.dispose()
  },
}

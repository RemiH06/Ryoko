"""Plantilla de Plotly con la paleta del tablero (app/assets/css/app.css), para que
las gráficas de los notebooks se vean como las de la app."""
import plotly.graph_objects as go
import plotly.io as pio

SUP, BORDE, TINTA, TINTA_2 = "#16181d", "#2a2d35", "#ece6da", "#a39f96"
SERIES = ["#338ced", "#e76624", "#00a888", "#f0b43c", "#f08a7a", "#7fd4a8"]

pio.templates["ryoko"] = go.layout.Template(
    layout=dict(
        paper_bgcolor=SUP,
        plot_bgcolor=SUP,
        font=dict(family="IBM Plex Sans, system-ui, sans-serif", color=TINTA, size=13),
        colorway=SERIES,
        xaxis=dict(gridcolor=BORDE, linecolor=BORDE, zerolinecolor=BORDE, tickfont=dict(color=TINTA_2)),
        yaxis=dict(gridcolor=BORDE, linecolor=BORDE, zerolinecolor=BORDE, tickfont=dict(color=TINTA_2)),
        legend=dict(font=dict(color=TINTA_2)),
        margin=dict(l=60, r=20, t=60, b=50),
    )
)
pio.templates.default = "ryoko"


def historial_y_propias(historial, consultas, viaje: str):
    """Serie diaria de Google de un viaje y, encima, los precios mínimos que observó Ryoko."""
    import plotly.express as px

    h = historial[historial["viaje"] == viaje]
    c = consultas[(consultas["viaje"] == viaje) & (consultas["estado"] == "ok")]
    fig = px.line(h, x="fecha", y="precio", labels={"fecha": "Día", "precio": "Precio más barato (MXN)"},
                  title=f"{h['ruta'].iloc[0]}: salida {viaje.split('|')[1]}, regreso {viaje.split('|')[2]}")
    fig.data[0].name = "Historial de Google"
    fig.data[0].showlegend = True
    fig.add_scatter(x=c["observada_en"], y=c["precio_min"], mode="markers", name="Observado por Ryoko",
                    marker=dict(size=9, color=SERIES[1]))
    return fig

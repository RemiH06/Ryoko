"""Carga del SQLite de Ryoko para los notebooks.

La base es la de producción (`data/ryoko.db`) o una copia de un respaldo; se
abre de solo lectura. Otra ruta: variable de entorno RYOKO_DB.

Solo carga viajes redondos: una ida sola (regreso NULL) cuesta otra cosa y
mezclarla falsea los modelos.
"""
import os
import sqlite3
from pathlib import Path

import numpy as np
import pandas as pd

RUTA_DB = Path(os.environ.get("RYOKO_DB", Path(__file__).resolve().parent.parent / "data" / "ryoko.db"))


def conectar(ruta: Path = RUTA_DB) -> sqlite3.Connection:
    if not Path(ruta).exists():
        raise FileNotFoundError(f"No está {ruta}: copia un respaldo de data/respaldos/ o define RYOKO_DB")
    return sqlite3.connect(f"file:{ruta}?mode=ro", uri=True)


def _hora_local(texto: pd.Series) -> pd.Series:
    """Hora de Guadalajara sin zona: la anticipación se cuenta en días de allá, como en la app."""
    return pd.to_datetime(texto, utc=True, format="ISO8601").dt.tz_convert("America/Mexico_City").dt.tz_localize(None)


def _viaje(df: pd.DataFrame, momento: str) -> pd.DataFrame:
    """Columnas comunes de un viaje observado en `momento`: noches y anticipación en días."""
    df["salida"] = pd.to_datetime(df["salida"])
    df["regreso"] = pd.to_datetime(df["regreso"])
    df["noches"] = (df["regreso"] - df["salida"]).dt.days
    df["anticipacion"] = (df["salida"] - df[momento].dt.normalize()).dt.days
    df["mes_salida"] = df["salida"].dt.month
    df["dow_salida"] = df["salida"].dt.dayofweek
    df["viaje"] = df["ruta_id"].astype(str) + "|" + df["salida"].dt.strftime("%F") + "|" + df["regreso"].dt.strftime("%F")
    return df


def rutas(con) -> pd.DataFrame:
    return pd.read_sql("select id as ruta_id, nombre as ruta, origen, destino, estancias, activa from rutas", con)


def consultas(con) -> pd.DataFrame:
    """Una fila por búsqueda (cualquier estado), con su ruta."""
    df = pd.read_sql("select * from consultas where regreso is not null", con).merge(rutas(con), on="ruta_id")
    df["observada_en"] = _hora_local(df["observada_en"])
    df["version"] = np.where(df["observada_en"].dt.year < 2026, "v1", "v2")
    return _viaje(df, "observada_en")


def vuelos(con) -> pd.DataFrame:
    """Una fila por itinerario de una consulta buena, con los datos del viaje."""
    df = pd.read_sql(
        """select v.*, c.ruta_id, c.salida, c.regreso, c.observada_en
           from vuelos v join consultas c on c.id = v.consulta_id
           where c.estado = 'ok' and v.precio is not null and c.regreso is not null""",
        con,
    ).merge(rutas(con)[["ruta_id", "ruta"]], on="ruta_id")
    df["observada_en"] = _hora_local(df["observada_en"])
    df["version"] = np.where(df["observada_en"].dt.year < 2026, "v1", "v2")
    df["log_precio"] = np.log(df["precio"])
    return _viaje(df, "observada_en")


def historial(con) -> pd.DataFrame:
    """Serie diaria de Google: el precio más barato de cada viaje, un punto por día."""
    df = pd.read_sql("select * from historial_google where regreso is not null", con).merge(rutas(con)[["ruta_id", "ruta"]], on="ruta_id")
    df["fecha"] = pd.to_datetime(df["fecha"])
    df["dow_fecha"] = df["fecha"].dt.dayofweek
    df["log_precio"] = np.log(df["precio"])
    return _viaje(df, "fecha")

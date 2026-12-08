"""Modelos de precio sobre el SQLite.

Gradient boosting por histogramas (HistGradientBoostingRegressor) en vez del
Random Forest de la v1: acepta nulos (co2 falta en varios vuelos) y categorías
(aerolínea, ruta) sin one-hot, y entrena en segundos con cientos de miles de filas.

La partición es por viaje (ruta, salida, regreso), no por fila: un mismo viaje se
observa muchas veces, y si unas observaciones caen en entrenamiento y otras en
prueba el modelo se aprende el viaje y la métrica sale inflada.
"""
import numpy as np
import pandas as pd
from sklearn.ensemble import HistGradientBoostingRegressor
from sklearn.inspection import partial_dependence
from sklearn.metrics import mean_absolute_error, r2_score
from sklearn.model_selection import GroupShuffleSplit

SEMILLA = 42


def separar(df: pd.DataFrame, prueba: float = 0.2, semilla: int = SEMILLA):
    """Índices de entrenamiento y prueba, con cada viaje entero de un solo lado."""
    gss = GroupShuffleSplit(n_splits=1, test_size=prueba, random_state=semilla)
    entreno, test = next(gss.split(df, groups=df["viaje"]))
    return df.iloc[entreno], df.iloc[test]


def _matriz(df: pd.DataFrame, numericas: list[str], categoricas: list[str]) -> pd.DataFrame:
    X = df[numericas + categoricas].copy()
    # En flotante: partial_dependence redondea (y pronto rechaza) las columnas enteras
    X[numericas] = X[numericas].astype(float)
    for c in categoricas:
        X[c] = X[c].astype("category")
    return X


def entrenar(entreno: pd.DataFrame, numericas: list[str], categoricas: list[str], objetivo: str = "log_precio"):
    X = _matriz(entreno, numericas, categoricas)
    modelo = HistGradientBoostingRegressor(
        categorical_features="from_dtype", max_iter=400, learning_rate=0.08, random_state=SEMILLA
    )
    return modelo.fit(X, entreno[objetivo])


def evaluar(modelo, df: pd.DataFrame, numericas, categoricas, objetivo: str = "log_precio") -> dict:
    """R² y MAE en logaritmo, y el error típico en % del precio (exp del MAE en log)."""
    # Una categoría que no vio al entrenar (aerolínea nueva) la trata como faltante
    pred = modelo.predict(_matriz(df, numericas, categoricas))
    mae = mean_absolute_error(df[objetivo], pred)
    return {"r2": r2_score(df[objetivo], pred), "mae_log": mae, "error_%": 100 * (np.exp(mae) - 1)}


def comparar(df: pd.DataFrame, numericas, categoricas, extra: list[str], objetivo: str = "log_precio"):
    """Entrena con y sin las columnas `extra` sobre la misma partición. Regresa (tabla, modelo con extra)."""
    entreno, test = separar(df)
    filas, modelo_con = [], None
    for nombre, num in [("sin " + ", ".join(extra), numericas), ("con " + ", ".join(extra), numericas + extra)]:
        m = entrenar(entreno, num, categoricas, objetivo)
        filas.append({"modelo": nombre, "entreno": evaluar(m, entreno, num, categoricas, objetivo)["r2"],
                      **evaluar(m, test, num, categoricas, objetivo)})
        modelo_con = m
    tabla = pd.DataFrame(filas).rename(columns={"entreno": "r2 entreno", "r2": "r2 prueba"}).set_index("modelo")
    return tabla.round(3), modelo_con, entreno


def curva(modelo, df: pd.DataFrame, numericas, categoricas, columna: str) -> pd.DataFrame:
    """Dependencia parcial de `columna`: cuánto cambia el precio predicho, en %, contra su promedio."""
    X = _matriz(df, numericas, categoricas)
    # brute: el método por recursión regresa ~0 constante con categorías (scikit-learn 1.7)
    pd_ = partial_dependence(modelo, X, [columna], kind="average", method="brute", grid_resolution=60,
                             percentiles=(0.01, 0.99))
    valores, efecto = pd_["grid_values"][0], pd_["average"][0]
    return pd.DataFrame({columna: valores, "efecto_%": 100 * (np.exp(efecto - efecto.mean()) - 1)})

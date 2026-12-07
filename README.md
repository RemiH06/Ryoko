![Made with Elixir](https://img.shields.io/badge/Made%20with-Elixir-4B275F?style=for-the-badge&logo=elixir&logoColor=white)
![Phoenix LiveView](https://img.shields.io/badge/Phoenix-LiveView-FD4F00?style=for-the-badge&logo=phoenixframework&logoColor=white)
![SQLite](https://img.shields.io/badge/SQLite-003B57?style=for-the-badge&logo=sqlite&logoColor=white)
![Build with Love](http://ForTheBadge.com/images/badges/built-with-love.svg)

```ascii
██████╗ ██╗   ██╗ ██████╗ ██╗  ██╗ ██████╗ 
██╔══██╗╚██╗ ██╔╝██╔═══██╗██║ ██╔╝██╔═══██╗
██████╔╝ ╚████╔╝ ██║   ██║█████╔╝ ██║   ██║
██╔══██╗  ╚██╔╝  ██║   ██║██╔═██╗ ██║   ██║
██║  ██║   ██║   ╚██████╔╝██║  ██╗╚██████╔╝
╚═╝  ╚═╝   ╚═╝    ╚═════╝ ╚═╝  ╚═╝ ╚═════╝ 

       by RemLam (@RemiH06)          version 2.0
```

![Maintained](https://img.shields.io/badge/Maintained%3F-yes-green.svg?style=for-the-badge)

### General Description

Ryoko (旅行, "trip") tracks Google Flights prices every day and answers one question: when is it cheapest to buy a given trip?

A supervised Elixir process queries Google Flights in the background, without a browser, and stores every observation in SQLite: the same trip (route, departure and return dates) is observed again and again, so the dataset shows how its price moves as the departure gets closer. A Phoenix LiveView dashboard shows the statistics per route and lets you add new destinations.

Version 1 (Python + Playwright, 2024–2025) lives in `legacy/`; its Excel datasets were imported as history.

## How it works

- **No browser.** The search URL carries a protobuf (`tfs`) that Ryoko encodes itself (`app/lib/ryoko/google/tfs.ex`). The response page embeds the flight data as JSON, which is parsed directly instead of scraping CSS classes. One query takes about one second.
- **What gets queried.** Each active route generates one trip per departure day within its horizon (up to 330 days) and per stay length. A trip is queried again when its last observation is older than its freshness: daily up to 60 days ahead, every 3 days up to 180, weekly beyond that.
- **Concurrency.** Queries run in parallel processes (`Task.async_stream`) with random pauses, because the real limit is how much Google tolerates, not the machine. If Google blocks, the collector pauses itself (1 h, doubling up to 12 h).
- **Dashboard.** Cheapest current price per route compared with Google's typical range, price by departure date, daily evolution, how far in advance to buy, departure weekday, airlines and the 10 cheapest trips. It updates live while the collector works.

## Layout

```
app/        Phoenix app: collector (lib/ryoko), dashboard (lib/ryoko_web), tests
analisis/   notebooks (predict, analysis, Quarto in R), genetic algorithm, Excel importer
legacy/     the v1 Python scraper
ops/        deploy and import scripts for Pixilate
compose.yml production (Docker)
data/       SQLite database and Excel files (not versioned)
```

## Installation

Development runs in Docker (no local Elixir needed):

```bash
cd app
docker run --rm -it -v "$PWD:/app" -w /app -p 127.0.0.1:4000:4000 elixir:1.18 \
  bash -c "mix local.hex --force && mix setup && mix phx.server"
```

The collector only queries Google in development if `RYOKO_RECOLECTOR=1`. Tests: `MIX_ENV=test mix test`.

Production (on the server, with a `.env` based on `.env.example`):

```bash
bash ops/desplegar.sh
```

It listens only on `127.0.0.1:8007` and is meant to be published privately (for example with `tailscale serve`); `RYOKO_USUARIOS` restricts it to the listed Tailscale logins. The database is backed up daily to `data/respaldos/` (last 7 days).

## Features

- Background price collection for any number of routes, with several airports per side (`MEX,NLU`) or a whole city (`/m/07dfk` is Tokyo).
- Dashboard with statistics per destination and a form to add routes.
- History imported from the v1 Excel datasets (Guadalajara to Tokyo and to Mexico City, 2025).
- `analisis/predict.ipynb`: models that predict flight prices from the v1 Tokyo dataset.

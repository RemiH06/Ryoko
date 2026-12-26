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
- **What gets queried.** Each active route generates one trip per departure day within its horizon (up to 330 days) and per stay length in nights; stay 0 means one way and can be combined with the others (`0,15,22`). A trip is queried again when its last observation is older than its freshness: daily up to 60 days ahead, every 3 days up to 180, weekly beyond that.
- **Concurrency.** Queries run in parallel processes (`Task.async_stream`) with random pauses, because the real limit is how much Google tolerates, not the machine. If Google blocks, the collector pauses itself (1 h, doubling up to 12 h).
- **One way and round trip never mix.** Every statistic is computed for one of the two: the home page has a row for each and the route page switches between them (`?viaje=ida`).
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

### Continuous deployment

Pull-based, with Bakery's `cd.sh`: GitHub never reaches the server. `.github/workflows/ci.yml` compiles without warnings, checks formatting and runs the tests on every push; when they pass on `main`, a second job fast-forwards the `verde` branch. Every 5 minutes the server fetches `verde` and, in manual mode, waits for «Desplegar ya» in the Bakery panel (in automatic mode it deploys on its own). New migrations always wait for approval and get a backup first. If the deploy or its health check fails, it goes back to the previous commit.

`ops/salud.sh` is the health check for both: after a deploy it only checks the web and the container; every 5 minutes it also checks `/salud/recolector`, which answers 503 if the collector is down, paused (by hand or because Google blocked it) or has saved nothing for 3 hours while trips are pending. Bakery's agent sends a ntfy notification when that changes.

`ops/desplegar.sh` is only for the first install: after that the clone stays on a detached commit and deploys go through `cd.sh ryoko --aprobar`.

### Backups

The app writes a consistent copy every day with `VACUUM INTO` to `data/respaldos/`, on the same disk as the database. `ops/respaldo-remoto.sh` sends the newest one, gzipped, to another machine over SSH and checks the sha256 it answers. On the receiving side the key is limited to `ops/recibir-respaldo-ryoko`:

```
restrict,command="/usr/local/bin/recibir-respaldo-ryoko" ssh-ed25519 AAAA... respaldo-ryoko@server
```

The receiver gets the expected sha256 as the SSH command, stores stdin only if it matches (a cut connection leaves nothing behind), keeps the last 14 and has a 2 GiB cap. Whoever takes the server and its key gets no shell and cannot read or delete older copies. Cron on the server, with an `@reboot` line in case the machine was off:

```
30 4 * * * bash $HOME/srv/ryoko/ops/respaldo-remoto.sh >> $HOME/srv/ryoko-respaldo.log 2>&1
@reboot sleep 900; bash $HOME/srv/ryoko/ops/respaldo-remoto.sh --si-falta >> $HOME/srv/ryoko-respaldo.log 2>&1
```

Restore: `gunzip -c ryoko-*.db.gz > data/ryoko.db` with the service stopped, owned by 65534; check it first with `pragma integrity_check` and by starting the image on a copy with `RYOKO_RECOLECTOR=0` and `--network none`.

## Features

- Background price collection for any number of routes, with several airports per side (`MEX,NLU`) or a whole city (`/m/07dfk` is Tokyo), round trip, one way or both.
- Dashboard with statistics per destination and a form to add routes.
- History imported from the v1 Excel datasets (Guadalajara to Tokyo and to Mexico City, 2025).
- `analisis/precios.ipynb`: reads the SQLite database (`data/ryoko.db` or `RYOKO_DB`) and trains price models with days before departure as a feature, on the flights and on Google's daily price history (`pip install -r analisis/requirements.txt`).
- `analisis/predict.ipynb`: the v1 models on the 2025 Tokyo dataset, kept as a record.

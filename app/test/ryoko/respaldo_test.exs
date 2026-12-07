defmodule Ryoko.RespaldoTest do
  use Ryoko.DataCase, async: false

  alias Ryoko.Respaldo

  @tag :tmp_dir
  test "el respaldo se puede abrir y trae los datos; conserva 7 días", %{tmp_dir: dir} do
    # VACUUM no corre dentro de la transacción del sandbox; no se insertan datos para no
    # dejar filas confirmadas que vean las demás pruebas
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :auto)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual) end)

    for d <- 1..9, do: Respaldo.respaldar(dir, Date.new!(2027, 1, d))
    assert length(File.ls!(dir)) == 7
    refute File.exists?(Path.join(dir, "ryoko-2027-01-01.db"))

    {:ok, conn} = Exqlite.Sqlite3.open(Path.join(dir, "ryoko-2027-01-09.db"))
    {:ok, st} = Exqlite.Sqlite3.prepare(conn, "SELECT count(*) FROM schema_migrations")
    assert {:row, [n]} = Exqlite.Sqlite3.step(conn, st)
    assert n >= 1
  end
end

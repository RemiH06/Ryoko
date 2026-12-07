defmodule Ryoko.Repo do
  use Ecto.Repo,
    otp_app: :ryoko,
    adapter: Ecto.Adapters.SQLite3
end

defmodule Sense.Release do
  @moduledoc "Called before a release starts, where mix isn't available."

  def migrate do
    Application.load(:sense)
    {:ok, _, _} = Ecto.Migrator.with_repo(Sense.Repo, &Ecto.Migrator.run(&1, :up, all: true))
  end
end

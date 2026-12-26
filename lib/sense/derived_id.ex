defmodule Sense.DerivedId do
  @doc "A UUID that is always the same for the same parts."
  def from(parts), do: :md5 |> :crypto.hash(Enum.join(parts, "/")) |> Ecto.UUID.load!()
end

defmodule Sense.PostgresTypes.TextUUID do
  @moduledoc "Reads and writes uuids as text. Postgrex uses 16-byte binaries."

  use Postgrex.BinaryExtension, send: "uuid_send"

  def encode(_state) do
    quote location: :keep, generated: true do
      text when is_binary(text) and byte_size(text) == 36 ->
        [<<16::signed-32>> | Ecto.UUID.dump!(text)]

      other ->
        raise DBConnection.EncodeError, Postgrex.Utils.encode_msg(other, "a uuid as text")
    end
  end

  def decode(_state) do
    quote location: :keep do
      <<16::signed-32, uuid::binary-16>> -> Ecto.UUID.load!(uuid)
    end
  end
end

Postgrex.Types.define(
  Sense.PostgresTypes,
  [Sense.PostgresTypes.TextUUID | Ecto.Adapters.Postgres.extensions()]
)

defmodule Bonfire.Common.HTTP.Error do
  @moduledoc """
  Raised while a streamed response body is read (see `Bonfire.Common.HTTP.get_stream/3`) when the body ends incomplete, so that a halt never stands for a whole body. The `reason` is, for example, `:body_too_large`, `:deadline_exceeded`, `:timeout` or the transport's own error.
  """
  defexception [:reason]

  @impl true
  def message(%{reason: reason}),
    do: "The response body could not be read to its end: #{inspect(reason)}"
end

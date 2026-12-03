# TODO: a work-in-progress sample of `extend_module/1`, compiled but never called (only a doc example in `extend.ex` names it); before re-enabling, give it a caller or move it into a test as the example
# defmodule Bonfire.Common.TextExtended do
#   import Bonfire.Common.Extend
#   extend_module(Bonfire.Common.Text)
#
#   def blank?(str_or_nil) do
#     require Logger
#     Logger.info("Check if #{str_or_nil} is considered blank")
#     # call function from original module:
#     super(str_or_nil)
#   end
#
#   def blank?(str_or_nil), do: "" == str_or_nil |> to_string() |> String.trim()
#
#   @doc """
#   Returns the length of the input based on its type.
#
#   ## Examples
#
#       iex> strlen("hello")
#       5
#
#       iex> strlen([1, 2, 3])
#       3
#
#       iex> strlen(%{})
#       0
#
#       iex> strlen(nil)
#       0
#
#       iex> strlen(0)
#       0
#
#       iex> strlen(123)
#       1
#   """
# end

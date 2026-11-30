defmodule Bonfire.Common.SecretTest do
  @moduledoc """
  `Bonfire.Common.Secret` hides a secret by default: it is not shown by `inspect`, wherever the wrapper is (alone, inside a struct, or in the arguments of a crash report), and it cannot be encoded as JSON. Only `Bonfire.Common.Secret.reveal/1` gives the value.
  """
  use ExUnit.Case, async: true

  alias Bonfire.Common.Secret

  @value "sk_live_the_value_that_must_not_leak"

  # a function that takes a number only, so a secret given to it makes a crash report with the secret among the arguments
  defp numbers_only(number) when is_number(number), do: number

  defp secret, do: Secret.new(@value)

  test "inspect shows that it is redacted, and not the value" do
    assert "**redacted**" == inspect(secret())
    refute inspect(secret(), structs: false) =~ @value

    refute inspect(secret(), structs: false, limit: :infinity, printable_limit: :infinity) =~
             @value

    refute inspect(secret(), pretty: true) =~ @value
  end

  test "inspect of a struct or a map that holds it never shows the value" do
    # a changeset holds what is being saved, as one of an account's would hold its key
    holder = %Ecto.Changeset{changes: %{secret_key: secret()}, data: %{}, valid?: true}
    nested = %{account: %{keys: [secret(), {:tagged, secret()}]}}

    for term <- [holder, nested] do
      shown = inspect(term)
      refute shown =~ @value
      assert shown =~ "**redacted**"
      refute inspect(term, structs: false) =~ @value
    end
  end

  test "a crash report's arguments, as the stacktrace and the exception message format them, never show the value" do
    {error, stacktrace} =
      try do
        # called through a variable so the compiler does not see the call can never match
        fun = &numbers_only/1
        fun.(secret())
      rescue
        error -> {error, __STACKTRACE__}
      end

    assert %FunctionClauseError{} = error

    for text <- [
          Exception.format(:error, error, stacktrace),
          Exception.message(error),
          Exception.format_stacktrace(stacktrace),
          Exception.format_stacktrace_entry({__MODULE__, :fun, [secret(), "other"], []})
        ] do
      refute text =~ @value
    end

    # and the secret was in the arguments, so it is the formatting that hides it
    assert Exception.format(:error, error, stacktrace) =~ "**redacted**"
  end

  test "it cannot be encoded as JSON, alone or inside something else" do
    # `encode/1` gives the error, `encode!/1` raises it
    assert {:error, %Protocol.UndefinedError{} = error} = Jason.encode(secret())
    assert {:error, %Protocol.UndefinedError{}} = Jason.encode(%{key: secret()})
    assert_raise Protocol.UndefinedError, fn -> Jason.encode!(secret()) end
    assert_raise Protocol.UndefinedError, fn -> Jason.encode!(%{key: secret()}) end

    # and the error shows no value
    refute Exception.message(error) =~ @value

    # control: the same map without the secret encodes
    assert {:ok, ~s({"key":"plain"})} == Jason.encode(%{key: "plain"})
  end

  test "it cannot be put in a string by accident" do
    assert_raise Protocol.UndefinedError, fn -> "#{secret()}" end
  end

  test "reveal gives the value, and nothing for no secret" do
    assert @value == Secret.reveal(secret())
    assert nil == Secret.reveal(nil)
  end

  test "two secrets of one value are equal, and of two values are not" do
    assert secret() == secret()
    refute secret() == Secret.new("another")
  end
end

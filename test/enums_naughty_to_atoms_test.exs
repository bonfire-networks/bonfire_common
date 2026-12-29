defmodule Bonfire.Common.EnumsNaughtyToAtomsTest do
  use ExUnit.Case, async: true
  @moduletag :backend

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias Bonfire.Common.Enums
  alias Bonfire.Common.Types

  defp unseen, do: "unseen_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  defp refute_atom(text),
    do: assert_raise(ArgumentError, fn -> String.to_existing_atom(text) end)

  test "at runtime, a string or a map's key that has no atom is an error" do
    text = unseen()
    key = unseen()

    capture_io(:stderr, fn ->
      assert_raise RuntimeError, ~r/Creating an atom at runtime/, fn ->
        Types.naughty_to_atom!(text)
      end

      assert_raise RuntimeError, ~r/Creating an atom at runtime/, fn ->
        Enums.naughty_to_atoms!(%{key => "value"})
      end
    end)

    refute_atom(text)
    refute_atom(key)
  end

  # ends with a `for`, so `run/1` itself is no longer among the current calls when the atom is created
  defmodule Elixir.Mix.Tasks.Bonfire.NaughtyToAtomsTest do
    use Mix.Task
    def run(args), do: for(arg <- args, do: Bonfire.Common.Types.naughty_to_atom!(arg))
  end

  test "a Mix task gets the atom, silently" do
    text = unseen()

    log =
      capture_log(fn ->
        assert [atom] = Mix.Task.run("bonfire.naughty_to_atoms_test", [text])
        assert is_atom(atom) and to_string(atom) == text
      end)

    refute log =~ text
  end

  # `:require` is how scripts are loaded, such as test files
  for how <- [:compile, :require] do
    @tag :tmp_dir
    test "creates it silently while a module compiles, loaded with #{how}", %{tmp_dir: dir} do
      text = unseen()
      path = Path.join(dir, "compiled.exs")

      File.write!(path, """
      defmodule #{inspect(__MODULE__)}.Compiled.#{unquote(how |> to_string() |> String.capitalize())} do
        @name Bonfire.Common.Types.naughty_to_atom!("#{text}")
        def name, do: @name
      end
      """)

      log =
        capture_log(fn ->
          assert {:ok, [compiled], _} =
                   apply(Kernel.ParallelCompiler, unquote(how), [
                     [path],
                     [return_diagnostics: true]
                   ])

          assert to_string(compiled.name()) == text
        end)

      refute log =~ text
    end
  end

  test "an atom that exists is returned" do
    assert Types.naughty_to_atom!("backend") == :backend
    assert Enums.naughty_to_atoms!(%{"backend" => 1}) == %{backend: 1}
  end

  test "the other conversions create none, forced or not" do
    text = unseen()

    assert Types.maybe_to_atom(text) == text
    assert Types.maybe_to_atom_or_module(text, true) == text
    assert Types.maybe_to_atom_or_module(text, true, true) == nil
    refute_atom(text)
  end
end

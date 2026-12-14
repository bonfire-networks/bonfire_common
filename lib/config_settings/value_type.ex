# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.Common.Settings.ValueType do
  @moduledoc """
  The value types a setting's declaration can name with `type:` (see `Bonfire.Common.Settings.declare_and_get/4`), and the casting and checking that every write of a declared key goes through.

  `cast/3` takes the value as it arrives (a form sends text, code sends terms) and returns it as it is stored, or why it can't be:

    * `:boolean` - `true`/`false`, or the texts `"true"`, `"on"`, `"1"`, `"yes"` and their opposites (`Bonfire.Common.Types.maybe_to_boolean/1`)
    * `:integer` - an integer, or a text that is one; `min:` and `max:` bound it
    * `:float` - a number (stored as a float), or a text that is one in the form `Float.parse/1` reads (`"1.5"`, `"2"`, `"1e3"`; a decimal comma, a thousands separator, `"NaN"` and `"Infinity"` are refused); `min:` and `max:` bound it. An ordinary binary float, so it carries no exact decimal precision and nothing is rounded to a number of places: for money or an exact decimal, use `:string` and parse it where it is read, and for a count, use `:integer`
    * `:string`, `:text` - a text (an atom or a number is turned into its text); `max:` bounds its length
    * `:markdown` - a text written in Markdown, checked as `:text`
    * `{:enum, values}` - one of `values`, stored exactly as declared: a string enum stores strings and an atom enum atoms, whichever form the value arrives in
    * `{:enum_from, keys}` - one of the values listed in the app config at `keys` when the value is written (eg. `{:enum_from, [:ui, :font_families]}`), checked as `{:enum, values}`
    * `{:enum_from_fun, {module, fun}}` - an option of `module.fun(context)`, a list of `{value, label}` worked out for whoever views the setting (eg. the groups they can see). A write (or boot) has no viewer to ask, so only the shape is checked: a text, stored trimmed, or with `stored_as: :atom` the existing atom of that text, never a new one
    * `:atom` - an atom, or a text naming an atom that exists
    * `:domain` - a domain name, stored trimmed, lowercased and without a leading `@` (`Bonfire.Common.Text.normalize_domain/1`), so a comparison with a domain normalised the same way matches however it was typed; a `{:list, :domain}` drops items left empty and repeats
    * `{:ordered_subset, options}` - some of `options`, in the order given: a list of them as texts (stored as texts, repeats dropped), where `options` is a list of values, checked here, or `{module, fun}` as for `{:enum_from_fun, {module, fun}}` (`module.fun(context)`, a list of `{value, label}`), of which only the shape is checked on a write. The settings page shows it as a "Shown, in order" list and a "Hidden" one (what is not in the value). A write replaces the list, so an option that is added to the options later is hidden for whoever saved a list before. An empty list shows nothing
    * `{:list, type}` - a list (or a form's `%{"0" => ..., "1" => ...}`) of values of `type`; `max:` bounds its length. A list replaces what is stored rather than merging into it
    * `:link` - a `%{name: label, url: address}` with a label, going to a safe address (`Bonfire.Common.URIs.safe_link?/1`)
    * `:url` - an address alone, a web address or a page of this instance (`Bonfire.Common.URIs.safe_link?/1`), stored trimmed
    * `:image` - the address of an image: a web address or a path of this instance (`Bonfire.Common.URIs.safe_link?/1`), as an upload stores it
    * `:map` - a map

  `nil` (how a key is removed) and `""` (how a form unsets a key) always pass.

  Modelled on `Bonfire.Common.InstanceTuning`'s typed knobs (`normalize_typed/2`), which return `nil` for a value they refuse; here the reason comes back instead, so a write can say what was refused.
  """
  use Bonfire.Common.Localise
  alias Bonfire.Common.Types

  @scalar_types [
    :boolean,
    :integer,
    :float,
    :string,
    :text,
    :markdown,
    :atom,
    :domain,
    :link,
    :url,
    :image,
    :map
  ]

  @doc "Whether `type` is a value type this module knows."
  def known?(type) when type in @scalar_types, do: true
  def known?({:enum, values}) when is_list(values) and values != [], do: true
  def known?({:enum_from, keys}) when is_list(keys) and keys != [], do: true
  def known?({:enum_from_fun, {module, fun}}) when is_atom(module) and is_atom(fun), do: true
  def known?({:ordered_subset, values}) when is_list(values) and values != [], do: true
  def known?({:ordered_subset, {module, fun}}) when is_atom(module) and is_atom(fun), do: true
  def known?({:list, type}), do: known?(type)
  def known?(_), do: false

  @doc "Whether a value of `type` replaces what is stored rather than being merged into it."
  def replaces?({:list, _}), do: true
  def replaces?({:ordered_subset, _}), do: true
  def replaces?(_), do: false

  @doc """
  Casts `value` to `type`, checking the `min:` and `max:` of the declaration (`opts`), returning `{:ok, value}` or `{:error, reason}`. An unknown type lets the value through as it is (the registry warns about the declaration).
  """
  def cast(type, value, opts \\ [])

  def cast(_type, nil, _opts), do: {:ok, nil}
  def cast(_type, "", _opts), do: {:ok, ""}

  def cast(:boolean, value, _opts) do
    case Types.maybe_to_boolean(value) do
      nil -> {:error, l("must be on or off")}
      bool -> {:ok, bool}
    end
  end

  def cast(:integer, value, opts) when is_integer(value), do: bounded(value, value, opts)

  def cast(:integer, value, opts) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} -> bounded(int, int, opts)
      _ -> {:error, l("must be a whole number")}
    end
  end

  def cast(:integer, _value, _opts), do: {:error, l("must be a whole number")}

  def cast(:float, value, opts) when is_number(value), do: bounded(value / 1, value, opts)

  def cast(:float, value, opts) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {float, ""} -> bounded(float, float, opts)
      _ -> {:error, l("must be a number")}
    end
  end

  def cast(:float, _value, _opts), do: {:error, l("must be a number")}

  def cast(:markdown, value, opts), do: cast(:text, value, opts)

  def cast(type, value, opts) when type in [:string, :text] do
    case to_text(value) do
      text when is_binary(text) ->
        if max = opts[:max],
          do:
            if(String.length(text) > max,
              do: {:error, l("must be at most %{max} characters", max: max)},
              else: {:ok, text}
            ),
          else: {:ok, text}

      _ ->
        {:error, l("must be text")}
    end
  end

  def cast(:domain, value, _opts) when is_binary(value),
    do: {:ok, Bonfire.Common.Text.normalize_domain(value)}

  def cast(:domain, _value, _opts), do: {:error, l("must be a domain name")}

  def cast({:enum, values}, value, _opts) do
    text = to_text(value)

    case Enum.find(values, &(&1 == value or (is_binary(text) and enum_text(&1) == text))) do
      nil ->
        {:error,
         l("must be one of: %{values}", values: Enum.map_join(values, ", ", &enum_text/1))}

      declared ->
        {:ok, declared}
    end
  end

  def cast({:enum_from, keys}, value, opts) do
    # keys known only at runtime: `__get__/2` rather than the `get` macro, which registers its keys at compile time
    case Bonfire.Common.Config.__get__(keys, []) do
      [_ | _] = values -> cast({:enum, values}, value, opts)
      _ -> {:error, l("has no options to pick from")}
    end
  end

  def cast({:enum_from_fun, _fun}, value, opts) when is_binary(value) do
    text = String.trim(value)
    if opts[:stored_as] == :atom, do: existing_atom(text), else: {:ok, text}
  end

  def cast({:enum_from_fun, _fun}, value, opts)
      when is_atom(value) and not is_boolean(value) do
    if opts[:stored_as] == :atom,
      do: {:ok, value},
      else: {:error, l("is not one of the options")}
  end

  def cast({:enum_from_fun, _fun}, _value, _opts), do: {:error, l("is not one of the options")}

  def cast(:atom, value, _opts) when is_atom(value), do: {:ok, value}

  def cast(:atom, value, _opts) when is_binary(value) do
    case Types.maybe_to_atom!(value) do
      atom when is_atom(atom) and not is_nil(atom) -> {:ok, atom}
      _ -> {:error, l("is not a known value")}
    end
  end

  def cast(:atom, _value, _opts), do: {:error, l("is not a known value")}

  def cast({:ordered_subset, source}, value, opts) do
    with {:ok, items} <- cast({:list, :string}, value, opts) do
      items = items |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

      # a list of options is checked here; options worked out when viewed (`{module, fun}`) have no viewer to ask, so only the shape is
      case source do
        values when is_list(values) ->
          allowed = Enum.map(values, &enum_text/1)

          case Enum.reject(items, &(&1 in allowed)) do
            [] ->
              {:ok, items}

            unknown ->
              {:error,
               l("is not one of the options: %{values}", values: Enum.join(unknown, ", "))}
          end

        _ ->
          {:ok, items}
      end
    end
  end

  def cast({:list, type}, %{} = value, opts) when not is_struct(value) do
    case indexed_list(value) do
      {:ok, list} -> cast({:list, type}, list, opts)
      :error -> {:error, l("must be a list")}
    end
  end

  def cast({:list, type}, value, opts) when is_list(value) do
    max = opts[:max]

    if max && length(value) > max do
      {:error, l("can have at most %{max} items", max: max)}
    else
      value
      |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
        case cast(type, item, []) do
          {:ok, item} -> {:cont, {:ok, [item | acc]}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:ok, items} -> {:ok, items |> Enum.reverse() |> tidy_list(type)}
        error -> error
      end
    end
  end

  def cast({:list, _type}, _value, _opts), do: {:error, l("must be a list")}

  def cast(:link, %{} = value, _opts) when not is_struct(value) do
    name = value |> field(:name) |> to_text() |> trim()
    url = value |> field(:url) |> to_text() |> trim()

    cond do
      name in [nil, ""] ->
        {:error, l("every link needs a label")}

      not Bonfire.Common.URIs.safe_link?(url) ->
        {:error,
         l("a link must go to an address starting with http(s):// or to a page here, like /about")}

      true ->
        {:ok, %{name: name, url: url}}
    end
  end

  def cast(:link, _value, _opts), do: {:error, l("must be a link with a label and an address")}

  def cast(:url, value, _opts) when is_binary(value) do
    url = String.trim(value)

    if Bonfire.Common.URIs.safe_link?(url),
      do: {:ok, url},
      else: {:error, l("must be an address starting with http(s):// or a page here, like /about")}
  end

  def cast(:url, _value, _opts), do: {:error, l("must be an address")}

  def cast(:image, value, _opts) when is_binary(value) do
    url = String.trim(value)

    if Bonfire.Common.URIs.safe_link?(url),
      do: {:ok, url},
      else: {:error, l("must be the address of an image, starting with http(s):// or /")}
  end

  def cast(:image, _value, _opts), do: {:error, l("must be the address of an image")}

  def cast(:map, %{} = value, _opts) when not is_struct(value), do: {:ok, value}
  def cast(:map, _value, _opts), do: {:error, l("must be a map")}

  def cast(_unknown, value, _opts), do: {:ok, value}

  # never a new atom: a value only ever names an option the code already has
  defp existing_atom(text) do
    {:ok, String.to_existing_atom(text)}
  rescue
    ArgumentError -> {:error, l("is not one of the options")}
  end

  # "@" normalises to "", which would turn the signup domain gate on with nothing allowed
  defp tidy_list(items, :domain), do: items |> Enum.reject(&(&1 == "")) |> Enum.uniq()
  defp tidy_list(items, _type), do: items

  defp bounded(value, number, opts) do
    cond do
      is_number(opts[:min]) and number < opts[:min] ->
        {:error, l("must be at least %{min}", min: opts[:min])}

      is_number(opts[:max]) and number > opts[:max] ->
        {:error, l("must be at most %{max}", max: opts[:max])}

      true ->
        {:ok, value}
    end
  end

  defp to_text(value) when is_binary(value), do: value
  defp to_text(value) when is_boolean(value) or is_nil(value), do: nil
  defp to_text(value) when is_atom(value), do: Atom.to_string(value)
  defp to_text(value) when is_integer(value) or is_float(value), do: to_string(value)
  defp to_text(_), do: nil

  # a form sends a declared enum value as text, so a boolean one (autoplay's `[true, false]`) is matched by its text; `to_text/1` keeps refusing booleans, since `true` is not a `:string`
  defp enum_text(value) when is_boolean(value), do: to_string(value)
  defp enum_text(value), do: to_text(value)

  defp trim(text) when is_binary(text), do: String.trim(text)
  defp trim(other), do: other

  defp field(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))

  # a form sends a list as a map of indexes (`%{"0" => ..., "1" => ...}`, or atoms where the atoms exist)
  defp indexed_list(map) do
    map
    |> Enum.reduce_while({:ok, []}, fn {key, value}, {:ok, acc} ->
      case Integer.parse(to_string(key)) do
        {index, ""} -> {:cont, {:ok, [{index, value} | acc]}}
        _ -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, indexed} -> {:ok, indexed |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))}
      :error -> :error
    end
  end
end

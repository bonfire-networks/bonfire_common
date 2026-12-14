# SPDX-License-Identifier: AGPL-3.0-only
defmodule Bonfire.Common.ConfigSettingsRegistration do
  @moduledoc """
  Shared functionality for registering configuration and settings keys at compile time.
  """
  use Untangle

  @doc """
  Create a registration map based on the specified order of keys.
  """
  def create_registration_map(keys_order, a, b, c) do
    case keys_order do
      {:keys, :default, :opts} ->
        %{
          keys: a,
          default: b,
          opts: c
        }

      {:keys, :opts, :default} ->
        %{
          keys: a,
          default: c,
          opts: b
        }

      {:keys, :default, :app} ->
        %{
          app: c,
          keys: a,
          default: b
        }

      {:keys, :app, :default} ->
        %{
          app: b,
          keys: a,
          default: c
        }

      {:app, :keys, :default} ->
        %{
          app: a,
          keys: b,
          default: c
        }

      # Fallback to a simple positional approach if all else fails
      _ ->
        %{
          a: a,
          b: b,
          c: c
        }
    end
  end

  @doc """
  Register a key at compile time.
  """
  def register_key(type, keys_order, a, b, c, caller) do
    # debug(type, "Registering key")
    # Create registration entry
    registration =
      create_registration_map(keys_order, a, b, c)
      |> Map.merge(%{
        type: type,
        env: Macro.Env.prune_compile_info(caller)
      })

    # module attributes in a key are expanded from the calling module
    registration =
      if Map.has_key?(registration, :keys),
        do: Map.update!(registration, :keys, &expand_key(&1, caller)),
        else: registration

    # a key only known at runtime (a variable, a call...) has no fixed value to list, so it is not registered
    if literal_key?(registration[:keys]) do
      ensure_secret_read_consistent!(registration, caller)

      # Store in module attribute
      Module.put_attribute(caller.module, :bonfire_config_keys, registration)
    end
  end

  # A secret is read with `type: :secret` everywhere: a read without it gets the stored ciphertext. A module that reads one key both ways fails to compile; the reads of other modules are compared when the registry is built (`:secret_read_without_type`), as a compile error can only see one module.
  defp ensure_secret_read_consistent!(registration, caller) do
    with true <- literal_key?(registration[:keys]),
         false <- is_nil(caller.module),
         true <- Module.has_attribute?(caller.module, :bonfire_config_keys),
         secret? when is_boolean(secret?) <- secret_read?(registration) do
      keys = without_meta(registration[:keys])

      registered = caller.module |> Module.get_attribute(:bonfire_config_keys) |> List.wrap()

      if Enum.any?(registered, fn existing ->
           is_map(existing) and without_meta(existing[:keys]) == keys and
             is_boolean(secret_read?(existing)) and secret_read?(existing) != secret?
         end) do
        raise CompileError,
          file: caller.file,
          line: caller.line,
          description:
            "#{inspect(keys)} is read with and without `type: :secret` in this module: a secret is read with `type: :secret` at every read site, or the read gets the stored ciphertext"
      end
    end
  end

  # whether a read site says `type: :secret`, or `nil` when its options aren't known at compile time (not a literal list) or it isn't a read
  defp secret_read?(%{read_site: false}), do: nil

  defp secret_read?(registration) do
    case registration[:opts] || registration[:app] do
      opts when is_list(opts) ->
        if Keyword.keyword?(opts), do: opts[:type] == :secret

      opts when is_nil(opts) or is_atom(opts) ->
        false

      _ ->
        nil
    end
  end

  defp without_meta(keys), do: Macro.prewalk(keys, &Macro.update_meta(&1, fn _ -> [] end))

  # replaces `@attr` with the attribute's value when the calling module has set it, and joins `list ++ list`
  defp expand_key({:@, _, [{name, _, ctx}]} = ast, caller) when is_atom(name) and is_atom(ctx) do
    if Module.has_attribute?(caller.module, name),
      do: Module.get_attribute(caller.module, name),
      else: ast
  end

  defp expand_key({:++, meta, [left, right]}, caller) do
    case {expand_key(left, caller), expand_key(right, caller)} do
      {left, right} when is_list(left) and is_list(right) -> left ++ right
      {left, right} -> {:++, meta, [left, right]}
    end
  end

  defp expand_key(keys, caller) when is_list(keys), do: Enum.map(keys, &expand_key(&1, caller))
  defp expand_key(key, _caller), do: key

  defp literal_key?(key) when is_atom(key) or is_binary(key) or is_number(key), do: true
  defp literal_key?({:__aliases__, _, parts}) when is_list(parts), do: true
  defp literal_key?({:__MODULE__, _, ctx}) when is_atom(ctx), do: true
  defp literal_key?(keys) when is_list(keys), do: Enum.all?(keys, &literal_key?/1)
  defp literal_key?({a, b}), do: literal_key?(a) and literal_key?(b)
  defp literal_key?(_), do: false

  @doc """
  Registers, at compile time, a read site that also declares the setting: as `register_key/6`, plus the declaration (a keyword list of metadata such as `name:`, `category:`, `type:` and `scopes:`), kept as AST so that `l()` strings are translated when they are read, not when they are registered. Returns code to put before the read (`nil` when there's none, see `register_or_quote/2`).

  Unlike a bare read, a declaration that cannot be registered is a compile error: a module that only `require`s `Bonfire.Common.Config` or `Bonfire.Common.Settings` has no `@bonfire_config_keys` to collect it, and a lost declaration would leave its key's writes unchecked.
  """
  def register_declaration(type, keys_order, declaration, a, b, c, caller) do
    ensure_valid_declaration!(declaration, caller)

    registration = create_registration_map(keys_order, a, b, c)

    if(Map.has_key?(registration, :keys),
      do: Map.update!(registration, :keys, &declared_key!(&1, caller)),
      else: registration
    )
    |> Map.merge(%{type: type, declaration: declaration})
    |> tap(&ensure_secret_read_consistent!(&1, caller))
    |> register_or_quote(caller)
  end

  @doc """
  Registers a declaration with no read site (see `Bonfire.Common.Settings.declare_key/2`), or a settings category (`type: :category`, see `Bonfire.Common.Settings.declare_settings_category/2`), or an instance settings tab (`type: :instance_tab`, see `Bonfire.Common.Settings.declare_instance_tab/2`). Returns the code to put in the module body (see `register_or_quote/2`).
  """
  def register_declaration_only(type, keys, declaration, caller) do
    if type != :category, do: ensure_valid_declaration!(declaration, caller)

    # a category or tab slug is not a setting's key: no write is checked by it (decision 1 of `team-docs/plans/settings-bug-batch-3.md`)
    keys = if type in [:category, :instance_tab], do: keys, else: declared_key!(keys, caller)

    register_or_quote(
      %{type: type, keys: keys, declaration: declaration, read_site: false},
      caller
    )
  end

  # A declaration's key is expanded as a read's is (`register_key/6`), but one that isn't literal is a compile error instead of being left out: a lost declaration would leave the key's writes unchecked. That includes a module attribute in the module body, which isn't set yet when the declaration is expanded (decision on unit 1 of `team-docs/plans/settings-bug-batch-3.md`).
  defp declared_key!(keys, caller) do
    keys = expand_key(keys, caller)

    if not literal_key?(keys) do
      raise CompileError,
        file: caller.file,
        line: caller.line,
        description:
          "a settings declaration needs its key written in the code: a list of atoms, or a module attribute when declared inside a function (in the module body it isn't set yet), not #{Macro.to_string(keys)}, or its writes would go unchecked"
    end

    keys
  end

  # `scopes:` is a list, and `scope:` (plan v2's single scope) is not a declaration key: either would read as "scoped" while `Settings` checks no scope. A `type:` written as a literal must be a value type (`Bonfire.Common.Settings.ValueType.known?/1`): a widget name (`:toggle`, `:select`) or a typo would leave the key's writes unchecked while looking checked. A type the compiler can't see (a variable, a call) is checked when the registry is built (an `:unknown_type` warning).
  defp ensure_valid_declaration!(declaration, caller) when is_list(declaration) do
    if Keyword.has_key?(declaration, :scope) do
      raise CompileError,
        file: caller.file,
        line: caller.line,
        description:
          "a settings declaration takes `scopes:` (a list, eg. `scopes: [:instance]`), not `scope:`"
    end

    case Keyword.fetch(declaration, :scopes) do
      {:ok, scopes} when is_atom(scopes) and not is_nil(scopes) ->
        raise CompileError,
          file: caller.file,
          line: caller.line,
          description: "`scopes:` is a list, eg. `scopes: [#{inspect(scopes)}]`"

      _ ->
        :ok
    end

    with {:ok, type} <- Keyword.fetch(declaration, :type),
         false <- literal_type_known?(type) do
      raise CompileError,
        file: caller.file,
        line: caller.line,
        description:
          "#{Macro.to_string(type)} is not a settings value type (see Bonfire.Common.Settings.ValueType): types are semantic, not widget names, eg. :boolean rather than :toggle"
    end

    # `labels:` is a map of value to text: a settings page reads it as one (`Bonfire.UI.Common.DeclaredSettingLive.options/1`), and the registry keeps only a map literal of texts and `l/1` texts (`ConfigSettingsRegistry.localise/1`), so anything else (a list, a computed map, `l/2` with bindings) would reach the page as code and break it rather than only look different
    case Keyword.fetch(declaration, :labels) do
      {:ok, labels} ->
        if not literal_labels?(labels) do
          raise CompileError,
            file: caller.file,
            line: caller.line,
            description:
              "`labels:` is a map written out, of each value to a text or `l(\"text\")`, eg. `labels: %{nested: l(\"Nested\"), 3 => l(\"3 levels\")}`: not a list, a computed map, or `l/2` with bindings, which the settings registry can't keep (got #{Macro.to_string(labels)})"
        end

      :error ->
        :ok
    end

    ensure_valid_access!(declaration, caller)
  end

  defp ensure_valid_declaration!(_declaration, _caller), do: :ok

  # `access:` is the verbs a role needs on the instance to change (`edit:`) or see (`read:`) the key, in the forms `Bonfire.Boundaries.can?/3` takes, as `Bonfire.UI.Me.InstanceSettings` tabs declare them: a wrong shape would only show at runtime, as a save refused with no reason given. A verb's spelling can't be checked here: the verbs are known to bonfire_boundaries, not to this extension. `edit: false` is refused too: it would lock out admins as well (the instance check grants nothing for `false`), so nobody could change the key; `read: false` (nobody only looks) is fine
  defp ensure_valid_access!(declaration, caller) do
    case Keyword.fetch(declaration, :access) do
      {:ok, access} ->
        if not valid_access?(access) do
          raise CompileError,
            file: caller.file,
            line: caller.line,
            description:
              "`access:` is a keyword list of `edit:` and `read:` verbs, each a verb, a list of verbs or `{:any, verbs}` (`read:` may also be `false`), eg. `access: [edit: :configure, read: :mediate]`"
        end

        :ok

      :error ->
        :ok
    end
  end

  defp valid_access?([_ | _] = access) do
    Keyword.keyword?(access) and
      Enum.all?(access, fn
        {:edit, false} -> false
        {level, verbs} -> level in [:edit, :read] and valid_verbs?(verbs)
      end)
  end

  # a variable, attribute or call: only evaluation shows its value
  defp valid_access?({_, _, args}) when is_list(args) or is_atom(args), do: true
  defp valid_access?(_), do: false

  defp valid_verbs?(false), do: true
  defp valid_verbs?(verb) when is_atom(verb) and not is_nil(verb) and verb != true, do: true
  defp valid_verbs?([_ | _] = verbs), do: Enum.all?(verbs, &valid_verbs?/1) and false not in verbs
  # a tuple literal is AST: a 2-tuple stays as written
  defp valid_verbs?({:any, [_ | _] = verbs}), do: valid_verbs?(verbs)
  defp valid_verbs?({_, _, args}) when is_list(args) or is_atom(args), do: true
  defp valid_verbs?(_), do: false

  defp literal_type_known?(type) when is_atom(type),
    do: Bonfire.Common.Settings.ValueType.known?(type)

  # the values are AST here (eg. `~w(...)`), checked when the registry is built
  defp literal_type_known?({:enum, _values}), do: true
  defp literal_type_known?({:enum_from, _keys}), do: true
  defp literal_type_known?({:enum_from_fun, _fun}), do: true
  defp literal_type_known?({:ordered_subset, _options}), do: true
  defp literal_type_known?({:list, inner}), do: literal_type_known?(inner)
  defp literal_type_known?(_not_literal), do: :unknown

  # `labels:` as AST: a map literal whose keys are literal values and whose texts are strings or `l("text")`
  defp literal_labels?({:%{}, _, pairs}),
    do:
      Enum.all?(pairs, fn {value, text} ->
        literal_label_value?(value) and literal_label_text?(text)
      end)

  defp literal_labels?(_not_a_map_literal), do: false

  defp literal_label_value?(value),
    do: is_atom(value) or is_binary(value) or is_number(value)

  defp literal_label_text?(text) when is_binary(text), do: true
  defp literal_label_text?({:l, _, [text]}) when is_binary(text), do: true
  defp literal_label_text?(_), do: false

  @unregistrable "settings declarations need `use Bonfire.Common.Settings` (or `use Bonfire.Common.Config`) in the module, not only `require`, or the declaration is never registered"

  # Inside a function, the module's `@bonfire_config_keys` is set up already (by `use`), so the declaration is registered now, as `register_key/6` does. In the module body it is not yet: the body is expanded before `use`'s setup runs, so there the registration is code that runs in the body, after it.
  defp register_or_quote(entry, %{function: function} = caller) when not is_nil(function) do
    if not Module.has_attribute?(caller.module, :bonfire_config_keys) do
      raise CompileError, file: caller.file, line: caller.line, description: @unregistrable
    end

    Module.put_attribute(
      caller.module,
      :bonfire_config_keys,
      Map.put(entry, :env, Macro.Env.prune_compile_info(caller))
    )

    nil
  end

  defp register_or_quote(entry, caller) do
    if is_nil(caller.module) do
      raise CompileError, file: caller.file, line: caller.line, description: @unregistrable
    end

    quote do
      if not Module.has_attribute?(__MODULE__, :bonfire_config_keys) do
        raise CompileError,
          file: __ENV__.file,
          line: __ENV__.line,
          description: unquote(@unregistrable)
      end

      Module.put_attribute(
        __MODULE__,
        :bonfire_config_keys,
        Map.put(unquote(Macro.escape(entry)), :env, Macro.Env.prune_compile_info(__ENV__))
      )
    end
  end

  @doc """
  Create a macro that registers keys and delegates to implementation.
  """
  defmacro def_registered_macro(macro_name, fn_name, type, keys_order, module) do
    quote do
      # Define the macros that registers and delegates
      defmacro unquote(macro_name)(a, b \\ nil, c \\ nil) do
        # Register at compile time
        Bonfire.Common.ConfigSettingsRegistration.register_key(
          unquote(type),
          unquote(keys_order),
          a,
          b,
          c,
          __CALLER__
        )

        # Capture the variables in this scope for use in the inner quote
        mod = unquote(module)
        fun = unquote(fn_name)

        # Delegate to implementation
        quote do
          apply(unquote(mod), unquote(fun), [unquote(a), unquote(b), unquote(c)])
        end
      end
    end
  end

  @doc """
  Create a macro that takes a declaration first, then the same arguments as the read macro made by `def_registered_macro/5`: it registers the declaration with the read site, and expands to exactly the same call (the declaration is never passed on at runtime).
  """
  defmacro def_declared_macro(macro_name, fn_name, type, keys_order, module) do
    quote do
      defmacro unquote(macro_name)(declaration, a, b \\ nil, c \\ nil) do
        registration =
          Bonfire.Common.ConfigSettingsRegistration.register_declaration(
            unquote(type),
            unquote(keys_order),
            declaration,
            a,
            b,
            c,
            __CALLER__
          )

        mod = unquote(module)
        fun = unquote(fn_name)

        quote do
          unquote(registration)
          apply(unquote(mod), unquote(fun), [unquote(a), unquote(b), unquote(c)])
        end
      end
    end
  end

  @doc """
  Module attribute initialization for config/settings modules.
  """
  defmacro __using__(_opts) do
    quote do
      # NOTE: we nest the __using__ because this code should be included in the modules that use the Config or Settings modules
      defmacro __using__(_opts) do
        called_in_module? = not is_nil(__CALLER__.module)

        quote do
          # use Bonfire.Common.Localise
          alias Bonfire.Common.Config
          alias Bonfire.Common.Settings

          if unquote(called_in_module?) do
            # Set up the module attribute to collect keys
            Module.register_attribute(__MODULE__, :bonfire_config_keys, accumulate: true)

            @before_compile Bonfire.Common.ConfigSettingsRegistration
          end
        end
      end
    end
  end

  @doc """
  Before compile hook to add __bonfire_config_keys__ function.
  """
  defmacro __before_compile__(_env) do
    quote do
      def __bonfire_config_keys__ do
        @bonfire_config_keys
      end
    end
  end
end

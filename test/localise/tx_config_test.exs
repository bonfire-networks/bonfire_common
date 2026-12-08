defmodule Bonfire.Common.Localise.TxConfigTest do
  @moduledoc """
  `mix bonfire.localise.tx_config` points the committed `.tx/config` at the repo that keeps each domain, so `tx pull` writes each extension's translations into its own repo, and `tx push` sends the sources the sync gathers into the app.
  """
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  alias Mix.Tasks.Bonfire.Localise.TxConfig

  @config """
  [main]
  host = https://www.transifex.com

  [o:bonfire:p:bonfire:r:bonfire]
  file_filter            = priv/localisation/<lang>/LC_MESSAGES/bonfire.po
  source_file            = priv/localisation/bonfire.po
  type                   = PO

  [o:bonfire:p:bonfire:r:bonfire-app]
  file_filter            = priv/localisation/<lang>/LC_MESSAGES/bonfire.po
  source_file            = priv/localisation/bonfire.po
  source_lang            = en

  [o:bonfire:p:bonfire:r:bonfire_ui_social]
  file_filter            = priv/localisation/<lang>/LC_MESSAGES/bonfire_ui_social.po
  source_file            = priv/localisation/bonfire_ui_social.po
  type                   = PO
  minimum_perc           = 0

  [o:bonfire:p:bonfire:r:bonfire_git_dep]
  file_filter            = priv/localisation/<lang>/LC_MESSAGES/bonfire_git_dep.po
  source_file            = priv/localisation/bonfire_git_dep.po
  """

  # Transifex identifies a resource by its section header, so a changed or added header would make a duplicate resource there
  # an app domain keeps its translations in the app, but its source is pushed from the `.pot` copy the sync makes, which is the one CI annotates
  test "changes only the paths of the domains a path dep keeps, and app domains' sources, never a section" do
    rewritten =
      TxConfig.rewrite(
        @config,
        %{
          "bonfire_ui_social" => "extensions/bonfire_ui_social",
          "not_on_tx" => "extensions/not_on_tx"
        },
        ["bonfire"]
      )

    expected =
      @config
      |> String.replace(
        """
        [o:bonfire:p:bonfire:r:bonfire]
        file_filter            = priv/localisation/<lang>/LC_MESSAGES/bonfire.po
        source_file            = priv/localisation/bonfire.po
        """,
        """
        [o:bonfire:p:bonfire:r:bonfire]
        file_filter            = priv/localisation/<lang>/LC_MESSAGES/bonfire.po
        source_file            = priv/localisation/bonfire.pot
        """
      )
      |> String.replace(
        """
        file_filter            = priv/localisation/<lang>/LC_MESSAGES/bonfire_ui_social.po
        source_file            = priv/localisation/bonfire_ui_social.po
        """,
        """
        file_filter            = extensions/bonfire_ui_social/priv/localisation/<lang>/LC_MESSAGES/bonfire_ui_social.po
        source_file            = priv/localisation/bonfire_ui_social.pot
        """
      )

    assert rewritten == expected
  end

  test "rewriting twice changes nothing more" do
    owners = %{"bonfire_ui_social" => "extensions/bonfire_ui_social"}
    once = TxConfig.rewrite(@config, owners, ["bonfire"])

    assert once == TxConfig.rewrite(once, owners, ["bonfire"])
  end
end
